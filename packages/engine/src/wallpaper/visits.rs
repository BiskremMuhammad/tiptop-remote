//! On the computer whose wallpaper it is.

use std::{
    collections::HashMap,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::Duration,
};

use tokio::{
    sync::watch,
    time::{Instant, timeout},
};

use super::{LARGEST, LARGEST_SIGN, PIECE, PlainJpeg, SIGN_SIDE, pieces};
use crate::{
    HostPrompts,
    channel::{Channel, decode, sha256},
    error::Error,
    host::deny,
    keys::{is_valid, proof},
    message::{DenialReason, MessageType, WallpaperAck, WallpaperAnswer, WallpaperRequest},
    peers::{Peer, PeerStore},
    viewer::soon,
};

const MOST_AT_A_TIME: usize = 2;
const PICTURES_AN_HOUR: usize = 10;
const HOUR: Duration = Duration::from_secs(3600);
/// For one visit.
pub(super) const LONGEST: Duration = Duration::from_secs(60);
/// Of that, for a picture that isn't ready yet, because the computer has only just started.
const UNTIL_READY: Duration = Duration::from_secs(10);

/// Ready to go out: the picture, and on a Windows PC its Start sign right behind it.
#[derive(Clone, PartialEq, Eq)]
pub struct WallpaperFile {
    data: Vec<u8>,
    fingerprint: [u8; 32],
    /// How many of the last bytes are the sign.
    sign: Option<usize>,
}

impl WallpaperFile {
    pub fn new(picture: &PlainJpeg) -> Self {
        Self::of(picture.data().to_vec(), None)
    }

    /// `None` when the sign isn't as the protocol wants it, or both together are too big.
    pub fn with_sign(picture: &PlainJpeg, sign: &PlainJpeg) -> Option<Self> {
        let size = sign.data().len();
        let fits = sign.size() == (SIGN_SIDE, SIGN_SIDE)
            && size <= LARGEST_SIGN
            && picture.data().len() + size <= LARGEST;
        let data = || [picture.data(), sign.data()].concat();
        fits.then(|| Self::of(data(), Some(size)))
    }

    fn of(data: Vec<u8>, sign: Option<usize>) -> Self {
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
    /// The outer `None`: not ready yet. The inner one: there is none to show.
    file: watch::Sender<Option<Option<Arc<WallpaperFile>>>>,
    /// Tells all visits that they are over.
    over: watch::Sender<()>,
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    /// Whether this PC's bar is light, if that is known.
    light_bar: Option<bool>,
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
            file: watch::Sender::default(),
            over: watch::Sender::default(),
            state: Mutex::default(),
        }
    }

    /// `None` when there is none, or when the owner doesn't want it shown. Until the first call visits wait a
    /// little for it.
    pub fn show(&self, file: Option<WallpaperFile>) {
        self.file.send_replace(Some(file.map(Arc::new)));
    }

    /// Whether this Windows PC's bar is light, for the drawn one on the owner's devices. `None`: unknown, and then nothing is said.
    pub fn show_bar(&self, is_light: Option<bool>) {
        self.lock().light_bar = is_light;
    }

    /// There was none, and now the owner wants one shown: visits wait for it again. One that is there stays.
    pub fn prepare(&self) {
        self.file.send_if_modified(|file| {
            let is_none = matches!(file, Some(None));
            if is_none {
                *file = None;
            }
            is_none
        });
    }

    /// Ends all that are going on. Later ones aren't touched.
    pub fn end_all(&self) {
        self.over.send_replace(());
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
        let mut over = self.over.subscribe();
        let _visitor = self.begin(&known.key).ok_or(Error::Closed)?;
        tokio::select! {
            biased;
            () = devices.removal(&known.key) => Err(Error::Closed),
            _ = over.changed() => Err(Error::Closed),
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
        let ready = tokio::select! {
            biased;
            ready = self.ready() => ready?,
            // The device has nothing to say before the answer, but it may hang up.
            message = channel.receiver.receive() => return Err(Error::unexpected(message?.0)),
        };
        // Also when it only has another device key now.
        let is_still_known = || {
            let now = devices.peer(&known.key);
            now.is_some_and(|now| now.device_key == known.device_key)
        };
        if !is_still_known() {
            return Err(Error::Closed);
        }
        let mut answer = WallpaperAnswer::default();
        let mut file = None;
        if let Some(ready) = ready {
            answer.fingerprint = Some(ready.fingerprint.into());
            // Also when the picture is the same: the bar changes without it.
            answer.light_bar = self.lock().light_bar;
            if answer.fingerprint != have {
                answer.size = Some(ready.data.len() as u32);
                answer.sign = ready.sign.map(|size| size as u32);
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
            if !is_still_known() {
                return Err(Error::Closed);
            }
            let rest = file.data.get(piece * PIECE..).unwrap_or_default();
            let mut bytes = rest[..rest.len().min(PIECE)].to_vec();
            bytes.resize(PIECE, 0);
            channel.sender.send(MessageType::WallpaperData, &bytes)?;
            let (kind, payload) = soon(channel.receiver.receive()).await?;
            if kind != MessageType::WallpaperAck {
                return Err(Error::unexpected(kind));
            }
            if decode::<WallpaperAck>(&payload)?.pieces as usize != piece + 1 {
                return Err(Error::broken("malformed message"));
            }
        }
        Ok(())
    }

    /// Waits a little for a picture that is still being made. Never starts making one.
    async fn ready(&self) -> Result<Option<Arc<WallpaperFile>>, Error> {
        let mut file = self.file.subscribe();
        let ready = timeout(UNTIL_READY, file.wait_for(Option::is_some)).await;
        let ready = ready.map_err(|_| Error::TimedOut)?;
        ready
            .ok()
            .and_then(|ready| ready.clone())
            .ok_or(Error::Closed)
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
