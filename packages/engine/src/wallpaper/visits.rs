//! On the computer whose wallpaper it is.

use std::{
    collections::HashMap,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::Duration,
};

use tokio::time::{Instant, timeout};

use super::{LARGEST, LARGEST_SIGN, PIECE, PlainJpeg, SIGN_SIDE, pieces};
use crate::{
    HostPrompts,
    channel::{Channel, decode, sha256},
    error::Error,
    host::deny,
    keys::{is_valid, proof},
    message::{DenialReason, MessageType, WallpaperAck, WallpaperAnswer, WallpaperRequest},
    peers::{Peer, PeerStore},
};

const MOST_AT_A_TIME: usize = 2;
const PICTURES_AN_HOUR: usize = 10;
const HOUR: Duration = Duration::from_secs(3600);
/// For one visit.
pub(super) const LONGEST: Duration = Duration::from_secs(60);

/// Ready to go out: the picture, and on a Windows PC its Start sign right behind it.
#[derive(Clone, PartialEq, Eq)]
pub struct WallpaperFile {
    data: Vec<u8>,
    fingerprint: [u8; 32],
    /// How many of the last bytes are the sign, and whether the bar is light.
    sign: Option<(usize, bool)>,
}

impl WallpaperFile {
    pub fn new(picture: &PlainJpeg) -> Self {
        Self::of(picture.data().to_vec(), None)
    }

    /// `None` when the sign isn't as the protocol wants it, or both together are too big.
    pub fn with_sign(picture: &PlainJpeg, sign: &PlainJpeg, light_bar: bool) -> Option<Self> {
        let size = sign.data().len();
        let fits = sign.size() == (SIGN_SIDE, SIGN_SIDE)
            && size <= LARGEST_SIGN
            && picture.data().len() + size <= LARGEST;
        let data = || [picture.data(), sign.data()].concat();
        fits.then(|| Self::of(data(), Some((size, light_bar))))
    }

    fn of(data: Vec<u8>, sign: Option<(usize, bool)>) -> Self {
        Self {
            fingerprint: sha256(&[&data]),
            data,
            sign,
        }
    }

    pub fn fingerprint(&self) -> &[u8; 32] {
        &self.fingerprint
    }
}

/// The file to show, and who is fetching it right now.
///
/// The app puts the file here beforehand. A visit only reads it, so nobody can make this computer do anything.
pub struct WallpaperVisits {
    longest: Duration,
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    /// The outer `None`: not known yet. The inner one: there is none to show.
    file: Option<Option<Arc<WallpaperFile>>>,
    visitors: Vec<Vec<u8>>,
    /// When each device got a picture, for the last hour.
    given: HashMap<Vec<u8>, Vec<Instant>>,
}

impl Default for WallpaperVisits {
    fn default() -> Self {
        Self::new(LONGEST)
    }
}

/// Gives its place back however the visit ends.
struct Visitor<'a>(&'a WallpaperVisits, &'a [u8]);

impl Drop for Visitor<'_> {
    fn drop(&mut self) {
        self.0.lock().visitors.retain(|key| key != self.1);
    }
}

impl WallpaperVisits {
    /// `longest`: for one visit. Normally a minute, as in `default`.
    pub fn new(longest: Duration) -> Self {
        Self {
            longest,
            state: Mutex::default(),
        }
    }

    /// `None` when there is none, or when the owner doesn't want it shown. Until the first call visits aren't answered.
    pub fn show(&self, file: Option<WallpaperFile>) {
        self.lock().file = Some(file.map(Arc::new));
    }

    pub(crate) fn is_ready(&self) -> bool {
        self.lock().file.is_some()
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Everything from the wallpaperRequest to the last confirmation. It takes the connection and never gives it back.
    /// Reads nothing of the PIN and changes no list. Dropping the future ends it at once.
    pub(crate) async fn serve(
        &self,
        mut channel: Channel,
        payload: &[u8],
        host: &[u8],
        devices: &PeerStore,
        prompts: &dyn HostPrompts,
    ) -> Result<(), Error> {
        let request: WallpaperRequest = decode(payload)?;
        if (request.have.as_ref()).is_some_and(|have| have.len() != 32) {
            return Err(Error::broken("malformed message"));
        }
        let Some(known) = devices.peer(&request.key) else {
            return Err(deny(&channel, DenialReason::UnknownDevice));
        };
        let message = proof::wallpaper(&channel, host);
        let is_genuine = |key: &Vec<u8>| is_valid(&request.signature, &message, key);
        if !known.device_key.as_ref().is_some_and(is_genuine) {
            return Err(deny(&channel, DenialReason::BadSignature));
        }
        if !prompts.visit_may_go_on() {
            return Err(Error::Closed);
        }
        let _visitor = self.begin(&known.key).ok_or(Error::Closed)?;
        tokio::select! {
            biased;
            () = devices.removal(&known.key) => Err(Error::Closed),
            result = timeout(self.longest, self.answer(&mut channel, request.have, &known, devices)) => {
                result.unwrap_or(Err(Error::TimedOut))
            }
        }
    }

    async fn answer(
        &self,
        channel: &mut Channel,
        have: Option<Vec<u8>>,
        known: &Peer,
        devices: &PeerStore,
    ) -> Result<(), Error> {
        let Some(ready) = self.lock().file.clone() else {
            return Err(Error::unexpected(MessageType::WallpaperRequest));
        };
        let mut answer = WallpaperAnswer::default();
        let mut file = None;
        if let Some(ready) = ready {
            answer.fingerprint = Some(ready.fingerprint.into());
            if answer.fingerprint != have {
                answer.size = Some(ready.data.len() as u32);
                answer.sign = ready.sign.map(|(size, _)| size as u32);
                answer.light_bar = ready.sign.map(|(_, is_light)| is_light);
                file = Some(ready);
            }
        }
        if file.is_some() && !self.may_have_picture(&known.key) {
            return Err(Error::Closed);
        }
        channel.sender.send_json(MessageType::Wallpaper, &answer)?;
        let Some(file) = file else {
            return Ok(());
        };

        for piece in 0..pieces(file.data.len()) {
            // Also when it only has another device key now.
            let now = devices.peer(&known.key);
            if now.is_none_or(|now| now.device_key != known.device_key) {
                return Err(Error::Closed);
            }
            let rest = file.data.get(piece * PIECE..).unwrap_or_default();
            let mut bytes = rest[..rest.len().min(PIECE)].to_vec();
            bytes.resize(PIECE, 0);
            channel.sender.send(MessageType::WallpaperData, &bytes)?;
            let (kind, payload) = channel.receiver.receive().await?;
            if kind != MessageType::WallpaperAck {
                return Err(Error::unexpected(kind));
            }
            if decode::<WallpaperAck>(&payload)?.pieces as usize != piece + 1 {
                return Err(Error::broken("malformed message"));
            }
        }
        Ok(())
    }

    /// Two at a time, and one for each device.
    fn begin<'a>(&'a self, key: &'a [u8]) -> Option<Visitor<'a>> {
        let mut state = self.lock();
        if state.visitors.len() >= MOST_AT_A_TIME || state.visitors.iter().any(|one| one == key) {
            return None;
        }
        state.visitors.push(key.to_vec());
        Some(Visitor(self, key))
    }

    /// Counts it at once: a visit cut off at the end has the picture too.
    fn may_have_picture(&self, key: &[u8]) -> bool {
        let now = Instant::now();
        let given = &mut self.lock().given;
        given.retain(|_, times| {
            times.retain(|time| now - *time < HOUR);
            !times.is_empty()
        });
        let times = given.entry(key.to_vec()).or_default();
        let may = times.len() < PICTURES_AN_HOUR;
        if may {
            times.push(now);
        }
        may
    }
}
