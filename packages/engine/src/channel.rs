//! Encrypted, ordered message pipe. `PROTOCOL.md` explains the handshake and why it is shaped this way.
//!
//! A channel is private but NOT yet trusted: who is on the other end is settled by the authenticators.

use std::{
    collections::VecDeque,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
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
    time::{sleep, timeout},
};
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::Zeroizing;

use crate::{error::Error, message::MessageType};

const HEADER: [u8; 5] = *b"TTOP\x01";
const TAG: usize = 16;
/// `length` and `type`, in front of every payload.
const FRAME_START: usize = 5;
const SMALL_FRAMES: usize = 64 * 1024;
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
            getrandom::fill(bytes).map_err(|error| Error::Platform { why: error.to_string() })?;
        }
        Ok(Self { key: StaticSecret::from(*key), nonce })
    }

    fn reveal(&self) -> [u8; 64] {
        join(PublicKey::from(&self.key).as_bytes(), &self.nonce)
    }
}

impl Channel {
    /// The viewer commits to its key before seeing the host's. That is what makes a six-digit code enough:
    /// an attacker in the middle gets one blind guess instead of unlimited offline tries.
    pub async fn connect<S: AsyncRead + AsyncWrite + Send + 'static>(stream: S) -> Result<Self, Error> {
        Self::connect_as(stream, Ephemeral::new()?).await
    }

    async fn connect_as<S: AsyncRead + AsyncWrite + Send + 'static>(stream: S, own: Ephemeral) -> Result<Self, Error> {
        let (mut reader, mut writer) = tokio::io::split(stream);
        let reveal = own.reveal();
        let hello: [u8; 37] = join(&HEADER, &commitment(&reveal));
        write(&mut writer, &hello).await?;
        let answer: [u8; 69] = read(&mut reader).await?;
        let theirs = body(&answer)?;
        write(&mut writer, &reveal).await?;
        Self::start(reader, writer, &own, theirs, [&hello, &answer, &reveal], false)
    }

    pub async fn accept<S: AsyncRead + AsyncWrite + Send + 'static>(stream: S) -> Result<Self, Error> {
        Self::accept_as(stream, Ephemeral::new()?).await
    }

    async fn accept_as<S: AsyncRead + AsyncWrite + Send + 'static>(stream: S, own: Ephemeral) -> Result<Self, Error> {
        let (mut reader, mut writer) = tokio::io::split(stream);
        let hello: [u8; 37] = read(&mut reader).await?;
        let promised = body(&hello)?;
        let answer: [u8; 69] = join(&HEADER, &own.reveal());
        write(&mut writer, &answer).await?;
        let reveal: [u8; 64] = read(&mut reader).await?;
        if commitment(&reveal) != promised {
            return Err(Error::broken("the viewer changed its key"));
        }
        Self::start(reader, writer, &own, &reveal, [&hello, &answer, &reveal], true)
    }

    fn start<S: AsyncRead + AsyncWrite + Send + 'static>(
        reader: impl AsyncRead + Send + Unpin + 'static,
        writer: WriteHalf<S>,
        own: &Ephemeral,
        theirs: &[u8],
        handshake: [&[u8]; 3],
        is_host: bool,
    ) -> Result<Self, Error> {
        let theirs: [u8; 32] = theirs.get(..32).and_then(|key| key.try_into().ok()).ok_or(Error::broken("no key"))?;
        let secret = own.key.diffie_hellman(&PublicKey::from(theirs));
        if !secret.was_contributory() {
            return Err(Error::broken("not a usable key"));
        }
        let transcript = sha256(&[b"tiptop handshake v1", handshake[0], handshake[1], handshake[2]]);
        let keys = Hkdf::<Sha256>::new(Some(&transcript), secret.as_bytes());
        let (to_host, to_viewer) = (cipher(&keys, b"tiptop viewer-to-host v1")?, cipher(&keys, b"tiptop host-to-viewer v1")?);
        let (seal, open) = if is_host { (to_viewer, to_host) } else { (to_host, to_viewer) };
        let digits = u64::from_be_bytes(*derive::<8>(&keys, b"tiptop code v1")?);

        let shared = Arc::new(Shared { outbox: Mutex::default(), wake: Notify::new(), closed: watch::Sender::new(false) });
        let (give_back, reader_back) = oneshot::channel();
        tokio::spawn(write_frames(shared.clone(), writer, Cipher { cipher: seal, counter: 0 }, reader_back));
        Ok(Self {
            sender: Sender(shared.clone()),
            receiver: Receiver {
                stream: Some(Box::new(reader)),
                give_back: Some(give_back),
                buffer: BytesMut::new(),
                cipher: Cipher { cipher: open, counter: 0 },
                limit: SMALL_FRAMES,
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
        serde_json::to_writer(&mut frame, message).map_err(|error| Error::Platform { why: error.to_string() })?;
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
        if stuck { self.close() } else { self.0.wake.notify_one() }
        Ok(())
    }

    /// Takes effect at once for this side. What was already sent still gets a moment to arrive.
    pub fn close(&self) {
        self.0.close();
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
        *outbox = Outbox { stopped: true, ..Default::default() };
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

/// Dropping it closes the connection.
pub struct Receiver {
    stream: Option<Reader>,
    give_back: Option<oneshot::Sender<Reader>>,
    buffer: BytesMut,
    cipher: Cipher,
    limit: usize,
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

    async fn next(&mut self) -> Result<(MessageType, BytesMut), Error> {
        loop {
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
            let mut frame = self.buffer.split_to(4 + count);
            frame.advance(4);
            self.cipher.open(&length, &mut frame)?;
            if let Some(kind) = MessageType::from_byte(frame.get_u8()) {
                return Ok((kind, frame));
            }
        }
    }

    /// Reads until the buffer holds `count` bytes. What was read stays there if the future is dropped.
    async fn fill(&mut self, count: usize) -> Result<(), Error> {
        let stream = self.stream.as_mut().ok_or(Error::Closed)?;
        while self.buffer.len() < count {
            self.buffer.reserve((count - self.buffer.len()).max(4096));
            if stream.read_buf(&mut self.buffer).await.map_err(|_| Error::Closed)? == 0 {
                return Err(Error::Closed);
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
        let length = u32::try_from(frame.len() - 4 + TAG).map_err(|_| Error::broken("message too large to send"))?.to_be_bytes();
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
        self.cipher.decrypt_in_place(&nonce, length, frame).map_err(|_| Error::broken("tampered frame"))
    }
}

fn derive<const N: usize>(keys: &Hkdf<Sha256>, label: &[u8]) -> Result<Zeroizing<[u8; N]>, Error> {
    let mut out = Zeroizing::new([0; N]);
    keys.expand(label, &mut *out).map_err(|_| Error::broken("couldn't derive a key"))?;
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
    stream.read_exact(&mut out).await.map_err(|_| Error::Closed)?;
    Ok(out)
}
