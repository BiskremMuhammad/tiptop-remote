//! Pictures: how they look on the wire, and how neither side ever builds up a backlog.

use std::{
    collections::VecDeque,
    sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError},
};

use bytes::{Buf, BytesMut};
use tokio::sync::Notify;

use crate::{
    channel::{Sender, start_frame},
    error::Error,
    message::{MessageType, VideoAck, VideoConfig},
};

/// Unconfirmed pictures a host may have on the way.
pub const WINDOW: usize = 3;

const KEYFRAME: u8 = 1;
const START_CODE: [u8; 4] = [0, 0, 0, 1];

// MARK: Viewer

/// One encoded picture, ready for a decoder: HEVC with start codes (Annex B).
pub struct Picture {
    pub sequence: u32,
    pub is_keyframe: bool,
    /// Set on a picture that needs the decoder to be set up again: the first one, and when the size changes.
    pub config: Option<VideoConfig>,
    pub data: BytesMut,
}

impl Picture {
    /// `sequence u32 | flags u8 | NAL units, each with a u32 length`. Swaps the lengths for start codes in place.
    pub(crate) fn parse(mut payload: BytesMut) -> Result<Self, Error> {
        if payload.len() <= 5 {
            return Err(Error::broken("empty picture"));
        }
        let (sequence, flags) = (payload.get_u32(), payload.get_u8());
        let mut rest = &mut payload[..];
        while !rest.is_empty() {
            let (length, after) = rest
                .split_first_chunk_mut::<4>()
                .ok_or(Error::broken("malformed picture"))?;
            let count = u32::from_be_bytes(*length) as usize;
            if count == 0 || count > after.len() {
                return Err(Error::broken("malformed picture"));
            }
            *length = START_CODE;
            rest = &mut after[count..];
        }
        Ok(Self {
            sequence,
            is_keyframe: flags & KEYFRAME != 0,
            config: None,
            data: payload,
        })
    }
}

impl VideoConfig {
    pub(crate) fn check(self) -> Result<Self, Error> {
        let fits = |side: u32| (1..=16_384).contains(&side);
        if matches!(&*self.codec, "hevc" | "h264")
            && fits(self.width)
            && fits(self.height)
            && !self.parameter_sets.is_empty()
            && self.parameter_sets.iter().all(|set| !set.is_empty())
        {
            Ok(self)
        } else {
            Err(Error::broken("unusable video"))
        }
    }

    /// The parameter sets with start codes: Android's `csd-0`.
    pub fn annex_b(&self) -> Vec<u8> {
        self.parameter_sets
            .iter()
            .flat_map(|set| START_CODE.iter().chain(set))
            .copied()
            .collect()
    }
}

/// Pictures the decoder hasn't taken yet.
///
/// A picture is confirmed when it is taken, so a slow decoder makes the host send fewer instead of adding delay.
pub(crate) struct Pictures {
    sender: Sender,
    state: Mutex<Waiting>,
    arrived: Notify,
    taken: Notify,
}

struct Waiting {
    pictures: VecDeque<Picture>,
    /// Sent just before each keyframe.
    config: Option<VideoConfig>,
    /// What the decoder was last set up with.
    current: Option<VideoConfig>,
    /// Nothing can be decoded until one arrives.
    needs_keyframe: bool,
    asked: bool,
    over: bool,
}

impl Pictures {
    pub fn new(sender: Sender) -> Self {
        let state = Waiting {
            pictures: VecDeque::new(),
            config: None,
            current: None,
            needs_keyframe: true,
            asked: false,
            over: false,
        };
        Self {
            sender,
            state: Mutex::new(state),
            arrived: Notify::new(),
            taken: Notify::new(),
        }
    }

    pub fn configure(&self, config: VideoConfig) {
        self.lock().config = Some(config);
    }

    /// Waits only if the host ignores the window, which pushes back on it through the network.
    pub async fn put(&self, mut picture: Picture) {
        loop {
            {
                let mut state = self.lock();
                if state.over {
                    return;
                }
                if picture.is_keyframe && state.config.is_some() {
                    // It replaces everything before it.
                    for old in std::mem::take(&mut state.pictures) {
                        self.confirm(old.sequence);
                    }
                    state.needs_keyframe = false;
                    picture.config = state.config.clone();
                } else if state.needs_keyframe {
                    self.confirm(picture.sequence);
                    if !state.asked {
                        state.asked = true;
                        self.ask();
                    }
                    return;
                }
                if state.pictures.len() < WINDOW {
                    state.pictures.push_back(picture);
                    self.arrived.notify_one();
                    return;
                }
            }
            self.taken.notified().await;
        }
    }

    /// The next picture in order, or `None` when the session is over. One caller at a time.
    pub async fn next(&self) -> Option<Picture> {
        loop {
            {
                let mut state = self.lock();
                if state.over {
                    self.arrived.notify_one();
                    return None;
                }
                if let Some(mut picture) = state.pictures.pop_front() {
                    if picture.config.is_some() {
                        if picture.config == state.current {
                            picture.config = None;
                        } else {
                            state.current.clone_from(&picture.config);
                        }
                    }
                    self.confirm(picture.sequence);
                    self.taken.notify_one();
                    return Some(picture);
                }
            }
            self.arrived.notified().await;
        }
    }

    /// The decoder can't go on. Drops everything until a fresh start arrives.
    pub fn restart(&self) {
        let mut state = self.lock();
        for old in std::mem::take(&mut state.pictures) {
            self.confirm(old.sequence);
        }
        state.needs_keyframe = true;
        state.asked = true;
        state.current = None;
        self.taken.notify_one();
        self.ask();
    }

    /// `false` if it was over already.
    pub fn end(&self) -> bool {
        let mut state = self.lock();
        state.pictures.clear();
        self.arrived.notify_one();
        self.taken.notify_one();
        !std::mem::replace(&mut state.over, true)
    }

    fn confirm(&self, sequence: u32) {
        let _ = self
            .sender
            .send_json(MessageType::VideoAck, &VideoAck { sequence });
    }

    fn ask(&self) {
        let _ = self.sender.send(MessageType::KeyframeRequest, &[]);
    }

    fn lock(&self) -> MutexGuard<'_, Waiting> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

// MARK: Host

/// The platform's hardware encoder, set up for delay: real time, no reordering, nothing held back.
pub trait Encoder: Send + 'static {
    /// A captured screen, such as a texture handle. Dropping it gives it back.
    type Picture: Send + Sync + 'static;

    /// Always called on the same thread. `None`: the encoder dropped it.
    fn encode(&mut self, picture: &Self::Picture, keyframe: bool) -> Option<EncodedPicture>;
}

pub struct EncodedPicture {
    pub is_keyframe: bool,
    pub config: VideoConfig,
    /// NAL units, each with a big endian u32 length in front instead of a start code.
    pub data: Vec<u8>,
}

/// Encodes and sends the newest picture, never a backlog.
///
/// At most [`WINDOW`] pictures may be unconfirmed by the viewer. While the window is full only the latest is kept, so a slow
/// network costs frame rate instead of building up delay.
pub struct VideoSender<P>(Arc<Desk<P>>);

struct Desk<P> {
    state: Mutex<Slot<P>>,
    changed: Condvar,
}

struct Slot<P> {
    latest: Option<Arc<P>>,
    latest_is_sent: bool,
    needs_keyframe: bool,
    unconfirmed: Vec<u32>,
    sequence: u32,
    over: bool,
}

impl<P: Send + Sync + 'static> VideoSender<P> {
    pub fn start(encoder: impl Encoder<Picture = P>, sender: Sender) -> std::io::Result<Self> {
        let slot = Slot {
            latest: None,
            latest_is_sent: true,
            needs_keyframe: true,
            unconfirmed: Vec::new(),
            sequence: 0,
            over: false,
        };
        let desk = Arc::new(Desk {
            state: Mutex::new(slot),
            changed: Condvar::new(),
        });
        let own = desk.clone();
        std::thread::Builder::new()
            .name("tiptop-video".into())
            .spawn(move || own.work(encoder, &sender))?;
        Ok(Self(desk))
    }

    /// Never blocks: it only replaces the picture that is waiting.
    pub fn submit(&self, picture: P) {
        self.0.change(|slot| {
            slot.latest = Some(Arc::new(picture));
            slot.latest_is_sent = false;
        });
    }

    pub(crate) fn confirm(&self, sequence: u32) {
        self.0
            .change(|slot| slot.unconfirmed.retain(|sent| *sent != sequence));
    }

    /// The screen may be still, so this sends the last picture again.
    pub(crate) fn request_keyframe(&self) {
        self.0.change(|slot| {
            slot.needs_keyframe = true;
            slot.latest_is_sent = false;
        });
    }
}

impl<P> Drop for VideoSender<P> {
    fn drop(&mut self) {
        self.0.change(|slot| {
            slot.over = true;
            slot.latest = None;
        });
    }
}

impl<P> Desk<P> {
    fn change(&self, change: impl FnOnce(&mut Slot<P>)) {
        change(&mut self.lock());
        self.changed.notify_one();
    }

    fn lock(&self) -> MutexGuard<'_, Slot<P>> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn work(&self, mut encoder: impl Encoder<Picture = P>, sender: &Sender) {
        while let Some((picture, sequence, keyframe)) = self.next() {
            match encoder.encode(&picture, keyframe) {
                Some(encoded) => {
                    if encoded.is_keyframe {
                        let _ = sender.send_json(MessageType::VideoConfig, &encoded.config);
                    }
                    let mut frame = start_frame(MessageType::VideoFrame, 5 + encoded.data.len());
                    frame.extend_from_slice(&sequence.to_be_bytes());
                    frame.push(if encoded.is_keyframe { KEYFRAME } else { 0 });
                    frame.extend_from_slice(&encoded.data);
                    let _ = sender.send_frame(frame);
                }
                None => {
                    let mut slot = self.lock();
                    slot.unconfirmed.retain(|sent| *sent != sequence);
                    slot.needs_keyframe |= keyframe;
                }
            }
        }
    }

    /// Waits until there is a new picture and room for it.
    fn next(&self) -> Option<(Arc<P>, u32, bool)> {
        let mut slot = self
            .changed
            .wait_while(self.lock(), |slot| {
                !slot.over && (slot.latest_is_sent || slot.unconfirmed.len() >= WINDOW)
            })
            .unwrap_or_else(PoisonError::into_inner);
        if slot.over {
            return None;
        }
        let picture = slot.latest.clone()?;
        slot.sequence = slot.sequence.wrapping_add(1);
        let sequence = slot.sequence;
        slot.unconfirmed.push(sequence);
        slot.latest_is_sent = true;
        Some((picture, sequence, std::mem::take(&mut slot.needs_keyframe)))
    }
}
