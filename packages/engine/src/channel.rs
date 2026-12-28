//! Encrypted, ordered message pipe. `PROTOCOL.md` explains the handshake and why it is shaped this way.
//!
//! A channel is private but NOT yet trusted: who is on the other end is settled by the authenticators.

use std::{
    collections::VecDeque,
    sync::{
        Arc, Mutex, MutexGuard, PoisonError,
        atomic::{AtomicBool, Ordering::Relaxed},
    },
    time::Duration,
};

use bytes::{Buf, BytesMut};
use chacha20poly1305::{ChaCha20Poly1305, KeyInit, Nonce, aead::AeadInOut};
use hkdf::Hkdf;
use serde::{Serialize, de::DeserializeOwned};
use sha2::{Digest, Sha256};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, WriteHalf},
    sync::{Notify, oneshot, watch},
    time::{Instant, sleep, timeout},
};
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::Zeroizing;

use crate::{error::Error, message::MessageType};

const HEADER: [u8; 5] = *b"TTOP\x01";
const TAG: usize = 16;
/// `length` and `type`, in front of every payload.
const FRAME_START: usize = 5;
const SMALL_FRAMES: usize = 64 * 1024;
/// Unknown messages in a row, from someone who hasn't proved who they are.
const MOST_SKIPPED: u32 = 64;
const LARGE_FRAMES: usize = 32 * 1024 * 1024;
/// More than this waiting to go out means the other side stopped reading.
const MAX_WAITING: usize = 2 * LARGE_FRAMES;
/// How long the last messages, such as "denied", get to arrive after closing.
const LINGER: Duration = Duration::from_secs(1);

type Reader = Box<dyn AsyncRead + Send + Unpin>;

pub struct Channel {
    pub sender: Sender,
    pub receiver: Receiver,
    transcript: [u8; 32],
    code: String,
}

/// One side's fresh key and nonce.
struct Ephemeral {
    key: StaticSecret,
    nonce: [u8; 32],
}

impl Ephemeral {
    fn new() -> Result<Self, Error> {
        let (mut key, mut nonce) = (Zeroizing::new([0; 32]), [0; 32]);
        for bytes in [&mut *key, &mut nonce] {
            getrandom::fill(bytes).map_err(|error| Error::Platform {
                why: error.to_string(),
            })?;
        }
        Ok(Self {
            key: StaticSecret::from(*key),
            nonce,
        })
    }

    fn reveal(&self) -> [u8; 64] {
        join(PublicKey::from(&self.key).as_bytes(), &self.nonce)
    }
}

impl Channel {
    /// The viewer commits to its key before seeing the host's. That is what makes a six-digit code enough:
    /// an attacker in the middle gets one blind guess instead of unlimited offline tries.
    pub async fn connect<S: AsyncRead + AsyncWrite + Send + 'static>(
        stream: S,
    ) -> Result<Self, Error> {
        Self::connect_as(stream, Ephemeral::new()?).await
    }

    async fn connect_as<S: AsyncRead + AsyncWrite + Send + 'static>(
        stream: S,
        own: Ephemeral,
    ) -> Result<Self, Error> {
        let (mut reader, mut writer) = tokio::io::split(stream);
        let reveal = own.reveal();
        let hello: [u8; 37] = join(&HEADER, &commitment(&reveal));
        write(&mut writer, &hello).await?;
        let answer: [u8; 69] = read(&mut reader).await?;
        let theirs = body(&answer)?;
        write(&mut writer, &reveal).await?;
        Self::start(
            reader,
            writer,
            &own,
            theirs,
            [&hello, &answer, &reveal],
            None,
        )
    }

    pub async fn accept<S: AsyncRead + AsyncWrite + Send + 'static>(
        stream: S,
    ) -> Result<Self, Error> {
        Self::accept_as(stream, Ephemeral::new()?).await
    }

    async fn accept_as<S: AsyncRead + AsyncWrite + Send + 'static>(
        stream: S,
        own: Ephemeral,
    ) -> Result<Self, Error> {
        let (mut reader, mut writer) = tokio::io::split(stream);
        let hello: [u8; 37] = read(&mut reader).await?;
        let promised = body(&hello)?;
        let answer: [u8; 69] = join(&HEADER, &own.reveal());
        let asked = Instant::now();
        write(&mut writer, &answer).await?;
        let reveal: [u8; 64] = read(&mut reader).await?;
        let round_trip = asked.elapsed();
        if commitment(&reveal) != promised {
            return Err(Error::broken("the viewer changed its key"));
        }
        Self::start(
            reader,
            writer,
            &own,
            &reveal,
            [&hello, &answer, &reveal],
            Some(round_trip),
        )
    }

    /// Only the host measures the round trip.
    fn start<S: AsyncRead + AsyncWrite + Send + 'static>(
        reader: impl AsyncRead + Send + Unpin + 'static,
        writer: WriteHalf<S>,
        own: &Ephemeral,
        theirs: &[u8],
        handshake: [&[u8]; 3],
        round_trip: Option<Duration>,
    ) -> Result<Self, Error> {
        let theirs: [u8; 32] = theirs
            .get(..32)
            .and_then(|key| key.try_into().ok())
            .ok_or(Error::broken("no key"))?;
        let secret = own.key.diffie_hellman(&PublicKey::from(theirs));
        if !secret.was_contributory() {
            return Err(Error::broken("not a usable key"));
        }
        let transcript = sha256(&[
            b"tiptop handshake v1",
            handshake[0],
            handshake[1],
            handshake[2],
        ]);
        let keys = Hkdf::<Sha256>::new(Some(&transcript), secret.as_bytes());
        let (to_host, to_viewer) = (
            cipher(&keys, b"tiptop viewer-to-host v1")?,
            cipher(&keys, b"tiptop host-to-viewer v1")?,
        );
        let (seal, open) = if round_trip.is_some() {
            (to_viewer, to_host)
        } else {
            (to_host, to_viewer)
        };
        let digits = u64::from_be_bytes(*derive::<8>(&keys, b"tiptop code v1")?);

        let shared = Arc::new(Shared {
            outbox: Mutex::default(),
            wake: Notify::new(),
            closed: watch::Sender::new(false),
            is_relayed: AtomicBool::new(false),
            round_trip,
        });
        let (give_back, reader_back) = oneshot::channel();
        tokio::spawn(write_frames(
            shared.clone(),
            writer,
            Cipher {
                cipher: seal,
                counter: 0,
            },
            reader_back,
        ));
        Ok(Self {
            sender: Sender(shared.clone()),
            receiver: Receiver {
                stream: Some(Box::new(reader)),
                give_back: Some(give_back),
                buffer: BytesMut::new(),
                cipher: Cipher {
                    cipher: open,
                    counter: 0,
                },
                limit: SMALL_FRAMES,
                skipped: 0,
                heard: Instant::now(),
                arriving: Instant::now(),
                closed: shared.closed.subscribe(),
                shared,
            },
            transcript,
            code: format!("{:06}", digits % 1_000_000),
        })
    }

    /// Hash of the whole handshake. Signatures cover it, so they can't be replayed on another connection.
    pub fn transcript(&self) -> &[u8; 32] {
        &self.transcript
    }

    /// Six digits that match on both screens only if nobody sits in the middle.
    pub fn code(&self) -> &str {
        &self.code
    }

    /// Strangers only get small frames. Call once the other side has proved who it is.
    pub fn allow_large_frames(&mut self) {
        self.receiver.limit = LARGE_FRAMES;
    }
}

// MARK: Sending

/// Never blocks. A dead connection shows up as an error from [`Receiver::receive`].
#[derive(Clone)]
pub struct Sender(Arc<Shared>);

struct Shared {
    outbox: Mutex<Outbox>,
    wake: Notify,
    closed: watch::Sender<bool>,
    is_relayed: AtomicBool,
    round_trip: Option<Duration>,
}

/// Frames not yet encrypted: four empty bytes for the length, the type, the payload.
#[derive(Default)]
struct Outbox {
    waiting: VecDeque<Vec<u8>>,
    bytes: usize,
    stopped: bool,
}

impl Sender {
    pub fn send(&self, kind: MessageType, payload: &[u8]) -> Result<(), Error> {
        let mut frame = start_frame(kind, payload.len());
        frame.extend_from_slice(payload);
        self.send_frame(frame)
    }

    pub fn send_json(&self, kind: MessageType, message: &impl Serialize) -> Result<(), Error> {
        let mut frame = start_frame(kind, 256);
        serde_json::to_writer(&mut frame, message).map_err(|error| Error::Platform {
            why: error.to_string(),
        })?;
        self.send_frame(frame)
    }

    /// `frame` comes from [`start_frame`], with the payload added.
    pub(crate) fn send_frame(&self, frame: Vec<u8>) -> Result<(), Error> {
        if frame.len() - 4 + TAG > LARGE_FRAMES {
            return Err(Error::broken("message too large to send"));
        }
        let mut outbox = self.0.outbox();
        if outbox.stopped || *self.0.closed.borrow() {
            return Ok(());
        }
        // A slow network must not replay where the pointer has been: only the newest position waits.
        let is_pointer = |frame: &Vec<u8>| frame[4] == MessageType::Pointer as u8;
        if is_pointer(&frame) && outbox.waiting.back().is_some_and(is_pointer) {
            outbox.bytes -= outbox.waiting.pop_back().map_or(0, |old| old.len());
        }
        outbox.bytes += frame.len();
        outbox.waiting.push_back(frame);
        let stuck = outbox.bytes > MAX_WAITING;
        drop(outbox);
        if stuck {
            self.close()
        } else {
            self.0.wake.notify_one()
        }
        Ok(())
    }

    /// Takes effect at once for this side. What was already sent still gets a moment to arrive.
    pub fn close(&self) {
        self.0.close();
    }

    /// This connection goes through the server's relay. Say so before [`VideoSender::start`](crate::VideoSender::start).
    pub fn set_relayed(&self) {
        self.0.is_relayed.store(true, Relaxed);
    }

    pub fn is_relayed(&self) -> bool {
        self.0.is_relayed.load(Relaxed)
    }

    /// How long the viewer's answer took in the handshake: the line while it was still empty. `None` on the viewer's side.
    pub(crate) fn round_trip(&self) -> Option<Duration> {
        self.0.round_trip
    }

    pub fn is_closed(&self) -> bool {
        *self.0.closed.borrow()
    }
}

impl Shared {
    fn outbox(&self) -> MutexGuard<'_, Outbox> {
        self.outbox.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn close(&self) {
        self.closed.send_replace(true);
        self.wake.notify_one();
    }

    fn next(&self) -> Option<Vec<u8>> {
        let mut outbox = self.outbox();
        let frame = outbox.waiting.pop_front()?;
        outbox.bytes -= frame.len();
        Some(frame)
    }
}

pub(crate) fn start_frame(kind: MessageType, payload: usize) -> Vec<u8> {
    let mut frame = Vec::with_capacity(FRAME_START + payload + TAG);
    frame.extend_from_slice(&[0, 0, 0, 0, kind as u8]);
    frame
}

/// The only place that encrypts, so counters reach the wire in order.
async fn write_frames<S: AsyncRead + AsyncWrite + Send + 'static>(
    shared: Arc<Shared>,
    mut stream: WriteHalf<S>,
    mut cipher: Cipher,
    reader_back: oneshot::Receiver<Reader>,
) {
    let mut closed = shared.closed.subscribe();
    let write_all = async {
        loop {
            if let Some(mut frame) = shared.next() {
                if cipher.seal(&mut frame).is_err() || stream.write_all(&frame).await.is_err() {
                    return;
                }
            } else if *shared.closed.borrow() {
                return;
            } else {
                if stream.flush().await.is_err() {
                    return;
                }
                shared.wake.notified().await;
            }
        }
    };
    let out_of_patience = async {
        let _ = closed.wait_for(|closed| *closed).await;
        sleep(LINGER).await;
    };
    tokio::select! { () = write_all => {}, () = out_of_patience => {} }
    {
        let mut outbox = shared.outbox();
        *outbox = Outbox {
            stopped: true,
            ..Default::default()
        };
    }
    // Closing a socket with unread bytes in it resets the connection, and the other side would never read our last message.
    let _ = timeout(LINGER, async {
        let _ = stream.shutdown().await;
        if let Ok(mut reader) = reader_back.await {
            let _ = tokio::io::copy(&mut reader, &mut tokio::io::sink()).await;
        }
    })
    .await;
}

// MARK: Receiving

/// Pongs and the like are smaller.
const LARGE: usize = 4096;

/// Dropping it closes the connection.
pub struct Receiver {
    stream: Option<Reader>,
    give_back: Option<oneshot::Sender<Reader>>,
    buffer: BytesMut,
    cipher: Cipher,
    limit: usize,
    /// Messages of unknown types in a row.
    skipped: u32,
    heard: Instant,
    /// When the last piece of a large message arrived.
    arriving: Instant,
    closed: watch::Receiver<bool>,
    shared: Arc<Shared>,
}

impl Receiver {
    /// The next message. Types from a newer version are skipped. Any failure closes the connection.
    /// Dropping the future loses nothing, so it can be used in `select!`.
    pub async fn receive(&mut self) -> Result<(MessageType, BytesMut), Error> {
        let mut closed = self.closed.clone();
        let result = tokio::select! {
            biased;
            _ = closed.wait_for(|closed| *closed) => Err(Error::Closed),
            message = self.next() => message,
        };
        if result.is_err() {
            self.shared.close();
        }
        result
    }

    /// When the last bytes arrived, also in the middle of a message.
    pub(crate) fn heard(&self) -> Instant {
        self.heard
    }

    /// The same, but only for pieces of a large message, such as a picture on a slow network.
    pub(crate) fn arriving(&self) -> Instant {
        self.arriving
    }

    async fn next(&mut self) -> Result<(MessageType, BytesMut), Error> {
        loop {
            // A stranger could keep this device busy with these.
            if self.skipped > MOST_SKIPPED && self.limit == SMALL_FRAMES {
                return Err(Error::broken("too many unknown messages"));
            }
            self.fill(4).await?;
            let length: [u8; 4] = self.buffer[..4].try_into().map_err(|_| Error::Closed)?;
            let count = u32::from_be_bytes(length) as usize;
            if count <= TAG {
                return Err(Error::broken("empty frame"));
            }
            if count > self.limit {
                return Err(Error::broken("frame too large"));
            }
            self.fill(4 + count).await?;
            if count > LARGE {
                // Also when all of it came at once, together with what was before it.
                self.arriving = self.heard;
            }
            let mut frame = self.buffer.split_to(4 + count);
            frame.advance(4);
            self.cipher.open(&length, &mut frame)?;
            if let Some(kind) = MessageType::from_byte(frame.get_u8()) {
                self.skipped = 0;
                return Ok((kind, frame));
            }
            self.skipped = self.skipped.saturating_add(1);
        }
    }

    /// Reads until the buffer holds `count` bytes. What was read stays there if the future is dropped.
    async fn fill(&mut self, count: usize) -> Result<(), Error> {
        let stream = self.stream.as_mut().ok_or(Error::Closed)?;
        while self.buffer.len() < count {
            self.buffer.reserve((count - self.buffer.len()).max(4096));
            if stream
                .read_buf(&mut self.buffer)
                .await
                .map_err(|_| Error::Closed)?
                == 0
            {
                return Err(Error::Closed);
            }
            self.heard = Instant::now();
            if count > LARGE {
                self.arriving = self.heard;
            }
        }
        Ok(())
    }
}

impl Drop for Receiver {
    fn drop(&mut self) {
        self.shared.close();
        if let (Some(give_back), Some(stream)) = (self.give_back.take(), self.stream.take()) {
            let _ = give_back.send(stream);
        }
    }
}

/// Everything received is decoded here. A message that doesn't fit its type closes the connection.
pub(crate) fn decode<T: DeserializeOwned>(payload: &[u8]) -> Result<T, Error> {
    serde_json::from_slice(payload).map_err(|_| Error::broken("malformed message"))
}

// MARK: Cryptography

struct Cipher {
    cipher: ChaCha20Poly1305,
    counter: u64,
}

impl Cipher {
    fn nonce(&mut self) -> Nonce {
        let mut nonce = Nonce::default();
        nonce[4..].copy_from_slice(&self.counter.to_be_bytes());
        self.counter += 1;
        nonce
    }

    fn seal(&mut self, frame: &mut Vec<u8>) -> Result<(), Error> {
        let length = u32::try_from(frame.len() - 4 + TAG)
            .map_err(|_| Error::broken("message too large to send"))?
            .to_be_bytes();
        let nonce = self.nonce();
        let tag = self
            .cipher
            .encrypt_inout_detached(&nonce, &length, (&mut frame[4..]).into())
            .map_err(|_| Error::broken("couldn't encrypt"))?;
        frame[..4].copy_from_slice(&length);
        frame.extend_from_slice(&tag);
        Ok(())
    }

    fn open(&mut self, length: &[u8; 4], frame: &mut BytesMut) -> Result<(), Error> {
        let nonce = self.nonce();
        self.cipher
            .decrypt_in_place(&nonce, length, frame)
            .map_err(|_| Error::broken("tampered frame"))
    }
}

fn derive<const N: usize>(keys: &Hkdf<Sha256>, label: &[u8]) -> Result<Zeroizing<[u8; N]>, Error> {
    let mut out = Zeroizing::new([0; N]);
    keys.expand(label, &mut *out)
        .map_err(|_| Error::broken("couldn't derive a key"))?;
    Ok(out)
}

fn cipher(keys: &Hkdf<Sha256>, label: &[u8]) -> Result<ChaCha20Poly1305, Error> {
    Ok(ChaCha20Poly1305::new((&*derive::<32>(keys, label)?).into()))
}

pub(crate) fn sha256(parts: &[&[u8]]) -> [u8; 32] {
    let mut hash = Sha256::new();
    for part in parts {
        hash.update(part);
    }
    hash.finalize().into()
}

fn commitment(reveal: &[u8; 64]) -> [u8; 32] {
    sha256(&[b"tiptop commit v1", reveal])
}

fn body(message: &[u8]) -> Result<&[u8], Error> {
    if !message.starts_with(&HEADER[..4]) {
        return Err(Error::NotTiptop);
    }
    message.strip_prefix(&HEADER).ok_or(Error::WrongVersion)
}

fn join<const N: usize>(a: &[u8], b: &[u8]) -> [u8; N] {
    let mut out = [0; N];
    out[..a.len()].copy_from_slice(a);
    out[a.len()..].copy_from_slice(b);
    out
}

async fn write(stream: &mut (impl AsyncWrite + Unpin), bytes: &[u8]) -> Result<(), Error> {
    stream.write_all(bytes).await.map_err(|_| Error::Closed)?;
    stream.flush().await.map_err(|_| Error::Closed)
}

async fn read<const N: usize>(stream: &mut (impl AsyncRead + Unpin)) -> Result<[u8; N], Error> {
    let mut out = [0; N];
    stream
        .read_exact(&mut out)
        .await
        .map_err(|_| Error::Closed)?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|byte| format!("{byte:02x}")).collect()
    }

    /// `packages/protocol/vectors/handshake-v1.json`, byte for byte, with everything both sides put on the wire.
    #[tokio::test]
    async fn handshake_matches_the_published_vector() {
        let vector: serde_json::Value =
            serde_json::from_str(include_str!("../../protocol/vectors/handshake-v1.json")).unwrap();
        let (viewer_end, viewer_wire) = tokio::io::duplex(1024);
        let (host_end, host_wire) = tokio::io::duplex(1024);
        // Passes everything along and writes it down.
        async fn tap(mut from: impl AsyncRead + Unpin, mut to: impl AsyncWrite + Unpin) -> Vec<u8> {
            let (mut seen, mut byte) = (Vec::new(), [0]);
            while from.read_exact(&mut byte).await.is_ok() {
                seen.push(byte[0]);
                let _ = to.write_all(&byte).await;
            }
            seen
        }
        let ((from_viewer, to_viewer), (from_host, to_host)) =
            (tokio::io::split(viewer_wire), tokio::io::split(host_wire));
        let taps = (
            tokio::spawn(tap(from_viewer, to_host)),
            tokio::spawn(tap(from_host, to_viewer)),
        );

        let side = |key: u8, nonce: u8| Ephemeral {
            key: StaticSecret::from([key; 32]),
            nonce: [nonce; 32],
        };
        let (mut viewer, mut host) = tokio::try_join!(
            Channel::connect_as(viewer_end, side(0x11, 0x22)),
            Channel::accept_as(host_end, side(0x33, 0x44))
        )
        .unwrap();
        for channel in [&viewer, &host] {
            assert_eq!(hex(channel.transcript()), vector["transcript"]);
            assert_eq!(channel.code(), vector["code"]);
            channel.sender.send(MessageType::Ping, b"hello").unwrap();
        }
        assert!(host.sender.round_trip().is_some() && viewer.sender.round_trip().is_none());
        for channel in [&mut viewer, &mut host] {
            let (kind, payload) = channel.receiver.receive().await.unwrap();
            assert_eq!((kind, &payload[..]), (MessageType::Ping, &b"hello"[..]));
        }
        drop((viewer, host));
        let (viewer_sent, host_sent) = (taps.0.await.unwrap(), taps.1.await.unwrap());
        assert_eq!(hex(&viewer_sent[..101]), vector["viewerBytes"]);
        assert_eq!(hex(&viewer_sent[101..]), vector["firstViewerFrame"]);
        assert_eq!(hex(&host_sent[..69]), vector["hostBytes"]);
        assert_eq!(hex(&host_sent[69..]), vector["firstHostFrame"]);
    }

    #[tokio::test]
    async fn a_viewer_that_changes_its_key_after_seeing_the_hosts_is_refused() {
        let (mut attacker, far) = tokio::io::duplex(1024);
        let own = Ephemeral::new().unwrap();
        let attack = async {
            write(
                &mut attacker,
                &join::<37>(&HEADER, &commitment(&own.reveal())),
            )
            .await
            .unwrap();
            let _: [u8; 69] = read(&mut attacker).await.unwrap();
            write(&mut attacker, &Ephemeral::new().unwrap().reveal())
                .await
                .unwrap();
        };
        let (host, ()) = tokio::join!(Channel::accept(far), attack);
        assert_eq!(
            host.err(),
            Some(Error::broken("the viewer changed its key"))
        );
    }

    #[tokio::test]
    async fn a_key_that_makes_the_secret_known_is_refused() {
        let (mut attacker, near) = tokio::io::duplex(1024);
        let attack = async {
            let _: [u8; 37] = read(&mut attacker).await.unwrap();
            write(&mut attacker, &join::<69>(&HEADER, &[0; 64]))
                .await
                .unwrap();
            attacker
        };
        let (viewer, _attacker) = tokio::join!(Channel::connect(near), attack);
        assert_eq!(viewer.err(), Some(Error::broken("not a usable key")));
    }

    #[tokio::test]
    async fn other_programs_and_other_versions_are_told_apart() {
        for (answer, error) in [
            (*b"HTTP/", Error::NotTiptop),
            (*b"TTOP\x02", Error::WrongVersion),
        ] {
            let (mut other, near) = tokio::io::duplex(1024);
            let (viewer, ()) = tokio::join!(Channel::connect(near), async {
                write(&mut other, &join::<69>(&answer, &[9; 64]))
                    .await
                    .unwrap()
            });
            assert_eq!(viewer.err(), Some(error));
        }
    }

    #[tokio::test]
    async fn message_types_from_the_future_are_skipped() {
        let (near, far) = tokio::io::duplex(1024);
        let (viewer, mut host) =
            tokio::try_join!(Channel::connect(near), Channel::accept(far)).unwrap();
        viewer
            .sender
            .send_frame([&[0, 0, 0, 0, 200], &b"new"[..]].concat())
            .unwrap();
        viewer.sender.send(MessageType::Pong, b"").unwrap();
        assert_eq!(host.receiver.receive().await.unwrap().0, MessageType::Pong);
    }

    #[tokio::test]
    async fn a_stranger_cant_keep_us_busy_with_them() {
        for (count, is_known, fits) in [(64, false, true), (65, false, false), (65, true, true)] {
            let (near, far) = tokio::io::duplex(1024);
            let (viewer, mut host) =
                tokio::try_join!(Channel::connect(near), Channel::accept(far)).unwrap();
            if is_known {
                host.allow_large_frames();
            }
            for _ in 0..count {
                let _ = viewer.sender.send_frame(vec![0, 0, 0, 0, 200]);
            }
            let _ = viewer.sender.send(MessageType::Pong, b"");
            let kind = host.receiver.receive().await.map(|(kind, _)| kind);
            assert_eq!(kind.is_ok(), fits, "{count} {is_known} {kind:?}");
        }
    }

    #[tokio::test]
    async fn a_receive_that_was_given_up_loses_nothing() {
        let (near, far) = tokio::io::duplex(8); // so small that every message arrives in pieces
        let (viewer, mut host) =
            tokio::try_join!(Channel::connect(near), Channel::accept(far)).unwrap();
        for number in 0..50_u8 {
            viewer
                .sender
                .send(MessageType::Ping, &[number; 100])
                .unwrap();
        }
        let mut next = 0;
        while next < 50 {
            tokio::select! {
                biased;
                message = host.receiver.receive() => {
                    assert_eq!(message.unwrap().1, vec![next; 100]);
                    next += 1;
                }
                () = tokio::task::yield_now() => {}
            }
        }
    }

    #[tokio::test]
    async fn only_the_newest_pointer_position_waits() {
        let (near, far) = tokio::io::duplex(64);
        let (viewer, mut host) =
            tokio::try_join!(Channel::connect(near), Channel::accept(far)).unwrap();
        let mut moved = 0;
        for position in 0..1000_u32 {
            viewer
                .sender
                .send(MessageType::Pointer, &position.to_be_bytes())
                .unwrap();
        }
        viewer.sender.send(MessageType::Key, b"").unwrap();
        let mut last = 0;
        while let (MessageType::Pointer, position) = host.receiver.receive().await.unwrap() {
            moved += 1;
            last = u32::from_be_bytes(position[..].try_into().unwrap());
        }
        assert_eq!((moved, last), (1, 999));
    }

    #[tokio::test]
    async fn the_last_message_arrives_even_if_the_other_side_was_still_talking() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        for _ in 0..50 {
            let (near, far) =
                tokio::join!(tokio::net::TcpStream::connect(address), listener.accept());
            let (mut viewer, host) = tokio::try_join!(
                Channel::connect(near.unwrap()),
                Channel::accept(far.unwrap().0)
            )
            .unwrap();
            viewer.sender.send(MessageType::Ping, &[0; 10_000]).unwrap(); // never read
            tokio::task::yield_now().await;
            host.sender.send(MessageType::Denied, b"no").unwrap();
            drop(host);
            assert_eq!(
                viewer.receiver.receive().await.unwrap().0,
                MessageType::Denied
            );
            assert_eq!(viewer.receiver.receive().await.err(), Some(Error::Closed));
        }
    }
}
