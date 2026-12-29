//! Keys and sealed files, kept by Windows and the PC's security chip (TPM 2.0).
//!
//! The protocol needs P-256, and Windows Hello can only make RSA keys (its key provider answers "not supported" to P-256,
//! checked on Windows 11's build 26100). So the viewer key is two keys in a row:
//!
//! 1. The viewer key itself, P-256, made inside the TPM. It can't be copied out, and the **TPM** refuses every signature
//!    unless it also gets a 32 byte secret.
//! 2. That secret, encrypted with an RSA key of Windows Hello whose cache is turned off. **Windows Hello** gives it back only
//!    after a face, a fingerprint or the Windows PIN, every single time.
//!
//! What this doesn't stop: a program already running as the same user that reads this one's memory in the moment of signing
//! could take the secret, and then use the key on this PC without asking. The key itself still can't leave the PC.

use std::{
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex, PoisonError,
        atomic::{AtomicIsize, Ordering::Relaxed},
    },
};

use chacha20poly1305::{
    ChaCha20Poly1305, KeyInit,
    aead::{Aead, Payload},
};
use sha2::{Digest, Sha256};
use windows::{
    Win32::{
        Foundation::{CloseHandle, HANDLE, HLOCAL, LocalFree},
        Security::{
            Authorization::ConvertSidToStringSidW, Cryptography::*, GetTokenInformation,
            OBJECT_SECURITY_INFORMATION, TOKEN_QUERY, TOKEN_USER, TokenUser,
        },
        System::Threading::{GetCurrentProcess, OpenProcessToken},
    },
    core::{HSTRING, PCWSTR, PWSTR, w},
};
use zeroize::Zeroizing;

use crate::{
    error::PlatformError,
    keys::{SignReason, SigningKey, is_valid},
    peers::Storage,
};

pub(super) const CHIP: PCWSTR = w!("Microsoft Platform Crypto Provider");
const HELLO: PCWSTR = w!("Microsoft Passport Key Storage Provider");

const ALGORITHM_P256: PCWSTR = w!("ECDSA_P256");
const ALGORITHM_RSA: PCWSTR = w!("RSA");
const LENGTH: PCWSTR = w!("Length");
const KEY_USAGE: PCWSTR = w!("Key Usage");
const ONLY_DECRYPT: u32 = 1;
const ONLY_SIGN: u32 = 2;
/// Text the TPM wants to see before it uses the key, set the way Microsoft's own sample does it (`PCPTool` in `TSS.MSR`).
const PASSWORD: PCWSTR = NCRYPT_PIN_PROPERTY;
/// 1: Hello never reuses an earlier gesture for this key.
const HELLO_CACHE: PCWSTR = w!("NgcCacheType");
const HELLO_CACHE_OLD_NAME: PCWSTR = w!("NgcCacheTypeProperty");
/// 1: this use needs a gesture of its own.
const HELLO_GESTURE: PCWSTR = w!("PinCacheIsGestureRequired");
const WINDOW: PCWSTR = w!("HWND Handle");
const USE_CONTEXT: PCWSTR = w!("Use Context");

const PKCS1: NCRYPT_FLAGS = NCRYPT_FLAGS(2);
const SILENT: NCRYPT_FLAGS = NCRYPT_FLAGS(0x40);
const OVERWRITE: NCRYPT_FLAGS = NCRYPT_FLAGS(0x80);
const NO_FLAGS: NCRYPT_FLAGS = NCRYPT_FLAGS(0);

/// Next to the sealed files: what opens them, locked with a key of the chip, and how long that is.
pub(super) const STORAGE_KEY: &str = "storage.key";
pub(super) const SEALED_KEY: usize = 256;

pub(super) type Result<T> = std::result::Result<T, PlatformError>;

fn failed(what: &str, error: windows::core::Error) -> PlatformError {
    match error.code().0 as u32 {
        // NTE_USER_CANCELLED, ERROR_CANCELLED, SCARD_W_CANCELLED_BY_USER
        0x8009_0036 | 0x8007_04C7 | 0x8010_006E => PlatformError::Cancelled,
        code => PlatformError::Failed {
            why: format!("{what} ({code:08X})"),
        },
    }
}

pub(super) fn failed_because(why: &str) -> PlatformError {
    PlatformError::Failed { why: why.into() }
}

/// A full disk is the one cause a person can mend, so it has words of its own. The app looks for them.
pub(super) fn file_failed(what: &str, error: &std::io::Error) -> PlatformError {
    match error.raw_os_error() {
        // ERROR_HANDLE_DISK_FULL, ERROR_DISK_FULL
        Some(39 | 112) => failed_because(&format!("{what}: the disk is full")),
        _ => failed_because(&format!("{what}: {error}")),
    }
}

// MARK: Windows' key store

pub(super) struct Provider(NCRYPT_PROV_HANDLE);

impl Provider {
    pub(super) fn open(name: PCWSTR) -> Result<Self> {
        let mut handle = NCRYPT_PROV_HANDLE::default();
        unsafe { NCryptOpenStorageProvider(&mut handle, name, 0) }.map_err(|error| {
            // NTE_DEVICE_NOT_READY, NTE_DEVICE_NOT_FOUND
            if matches!(error.code().0 as u32, 0x8009_0030 | 0x8009_0035) {
                failed_because("This PC has no security chip (TPM 2.0), or it is turned off.")
            } else {
                failed("Windows can't open its key store", error)
            }
        })?;
        Ok(Self(handle))
    }

    /// Replaces a key with the same name. `window`: whose question it is, if Windows has one. Otherwise 0.
    fn create(
        &self,
        algorithm: PCWSTR,
        name: &HSTRING,
        settings: &[(PCWSTR, &[u8])],
        flags: NCRYPT_FLAGS,
        window: isize,
    ) -> Result<Key> {
        let mut handle = NCRYPT_KEY_HANDLE::default();
        unsafe {
            NCryptCreatePersistedKey(
                self.0,
                &mut handle,
                algorithm,
                name,
                CERT_KEY_SPEC(0),
                OVERWRITE,
            )
        }
        .map_err(|error| failed("Windows can't make a key", error))?;
        let key = Key(handle);
        for (property, value) in settings {
            key.set(*property, value)?;
        }
        key.ask_over(window);
        unsafe { NCryptFinalizeKey(key.0, flags) }
            .map_err(|error| failed("Windows can't keep a key", error))?;
        Ok(key)
    }

    /// `None` if there is no such key.
    pub(super) fn key(&self, name: &HSTRING) -> Result<Option<Key>> {
        let mut handle = NCRYPT_KEY_HANDLE::default();
        match unsafe { NCryptOpenKey(self.0, &mut handle, name, CERT_KEY_SPEC(0), NO_FLAGS) } {
            Ok(()) => Ok(Some(Key(handle))),
            // NTE_NO_KEY, NTE_BAD_KEYSET, NTE_NOT_FOUND
            Err(error)
                if matches!(
                    error.code().0 as u32,
                    0x8009_000D | 0x8009_0016 | 0x8009_0011
                ) =>
            {
                Ok(None)
            }
            Err(error) => Err(failed("Windows can't open a key", error)),
        }
    }
}

impl Drop for Provider {
    fn drop(&mut self) {
        let _ = unsafe { NCryptFreeObject(NCRYPT_HANDLE(self.0.0)) };
    }
}

pub(super) struct Key(NCRYPT_KEY_HANDLE);

impl Key {
    fn set(&self, property: PCWSTR, value: &[u8]) -> Result<()> {
        unsafe { NCryptSetProperty(NCRYPT_HANDLE(self.0.0), property, value, NO_FLAGS) }.map_err(
            |error| {
                failed(
                    &format!("Windows refused the setting {}", unsafe {
                        property.display()
                    }),
                    error,
                )
            },
        )
    }

    /// It is gone from the chip for good.
    pub(super) fn delete(self) -> Result<()> {
        unsafe { NCryptDeleteKey(self.0, 0) }
            .map_err(|error| failed("Windows can't delete a key", error))?;
        // Windows has let go of it already.
        std::mem::forget(self);
        Ok(())
    }

    fn number(&self, property: PCWSTR) -> Option<u32> {
        let (mut value, mut size) = ([0; 4], 0);
        let own = NCRYPT_HANDLE(self.0.0);
        let flags = OBJECT_SECURITY_INFORMATION(0);
        unsafe { NCryptGetProperty(own, property, Some(&mut value), &mut size, flags) }.ok()?;
        (size == 4).then_some(u32::from_le_bytes(value))
    }

    /// Whether Windows itself says that it asks for this key each time.
    fn always_asks(&self) -> bool {
        self.number(HELLO_CACHE)
            .or_else(|| self.number(HELLO_CACHE_OLD_NAME))
            == Some(1)
    }

    /// Where Hello's dialog appears. Without it, it still appears.
    fn ask_over(&self, window: isize) {
        if window != 0 {
            let _ = self.set(WINDOW, &window.to_le_bytes());
        }
    }

    /// Raw `r|s`, what the protocol wants.
    fn sign(&self, message: &[u8]) -> Result<Vec<u8>> {
        let (mut signature, mut size) = (vec![0; 64], 0);
        unsafe {
            NCryptSignHash(
                self.0,
                None,
                &Sha256::digest(message),
                Some(&mut signature),
                &mut size,
                SILENT,
            )
        }
        .map_err(|error| failed("The security chip didn't sign", error))?;
        (size == 64).then_some(signature).ok_or(failed_because(
            "The security chip made an unknown signature",
        ))
    }

    /// X9.63 from `magic u32 | size u32 | x | y`.
    fn public(&self) -> Result<Vec<u8>> {
        let (mut blob, mut size) = ([0; 72], 0);
        unsafe {
            NCryptExportKey(
                self.0,
                None,
                w!("ECCPUBLICBLOB"),
                None,
                Some(&mut blob),
                &mut size,
                NO_FLAGS,
            )
        }
        .map_err(|error| failed("Windows can't read a public key", error))?;
        if size != 72 || blob[4..8] != 32u32.to_le_bytes() {
            return Err(failed_because("Windows made a key of another kind"));
        }
        Ok([&[4], &blob[8..]].concat())
    }

    /// RSA, 2048 bits.
    fn lock(&self, secret: &[u8]) -> Result<Vec<u8>> {
        let (mut locked, mut size) = (vec![0; 256], 0);
        unsafe {
            NCryptEncrypt(
                self.0,
                Some(secret),
                None,
                Some(&mut locked),
                &mut size,
                PKCS1,
            )
        }
        .map_err(|error| failed("Windows can't encrypt", error))?;
        locked.truncate(size as usize);
        Ok(locked)
    }

    /// 32 bytes, wiped when dropped.
    pub(super) fn unlock(&self, locked: &[u8]) -> Result<Zeroizing<[u8; 32]>> {
        // Some providers want room for a whole block.
        let (mut room, mut size) = (Zeroizing::new([0u8; 256]), 0);
        unsafe {
            NCryptDecrypt(
                self.0,
                Some(locked),
                None,
                Some(&mut *room),
                &mut size,
                PKCS1,
            )
        }
        .map_err(|error| failed("Windows can't decrypt", error))?;
        if size != 32 {
            return Err(failed_because("A stored secret is damaged"));
        }
        let mut secret = Zeroizing::new([0; 32]);
        secret.copy_from_slice(&room[..32]);
        Ok(secret)
    }
}

impl Drop for Key {
    fn drop(&mut self) {
        let _ = unsafe { NCryptFreeObject(NCRYPT_HANDLE(self.0.0)) };
    }
}

fn number(value: u32) -> [u8; 4] {
    value.to_le_bytes()
}

fn text(value: &str) -> Vec<u8> {
    value
        .encode_utf16()
        .chain([0])
        .flat_map(u16::to_le_bytes)
        .collect()
}

/// The secret as the TPM's key store takes it.
fn password(secret: &[u8; 32]) -> Zeroizing<Vec<u8>> {
    const DIGITS: [u8; 16] = *b"0123456789abcdef";
    let digits = secret.iter().flat_map(|byte| {
        [
            DIGITS[usize::from(byte >> 4)],
            DIGITS[usize::from(byte & 15)],
        ]
    });
    // Exactly as long as needed: growing would leave copies in memory.
    let mut text = Zeroizing::new(Vec::with_capacity(130));
    text.extend(digits.chain([0]).flat_map(|digit| [digit, 0]));
    text
}

fn random() -> Result<Zeroizing<[u8; 32]>> {
    let mut bytes = Zeroizing::new([0; 32]);
    getrandom::fill(&mut *bytes).map_err(|error| failed_because(&error.to_string()))?;
    Ok(bytes)
}

// MARK: The keys

/// Signs unattended. Also this PC's host key.
pub struct DeviceKey(Arc<Stored>);

struct Stored {
    provider: PCWSTR,
    name: HSTRING,
    public: Vec<u8>,
}

// The names are constants.
unsafe impl Send for Stored {}
unsafe impl Sync for Stored {}

impl Stored {
    fn sign(&self, message: &[u8]) -> Result<Vec<u8>> {
        Provider::open(self.provider)?
            .key(&self.name)?
            .ok_or(failed_because("This PC's key is gone"))?
            .sign(message)
    }
}

impl DeviceKey {
    pub(super) fn open_in(provider: PCWSTR, name: &str) -> Result<Self> {
        let (store, name) = (Provider::open(provider)?, HSTRING::from(name));
        let key = match store.key(&name)? {
            Some(key) => key,
            None => store.create(
                ALGORITHM_P256,
                &name,
                &[(KEY_USAGE, &number(ONLY_SIGN))],
                SILENT,
                0,
            )?,
        };
        Ok(Self(Arc::new(Stored {
            provider,
            public: key.public()?,
            name,
        })))
    }

    /// The next `open` makes a new one.
    pub fn forget(&self) -> Result<()> {
        match Provider::open(self.0.provider)?.key(&self.0.name)? {
            Some(key) => key.delete(),
            None => Ok(()),
        }
    }
}

#[async_trait::async_trait]
impl SigningKey for DeviceKey {
    fn public_key(&self) -> Result<Vec<u8>> {
        Ok(self.0.public.clone())
    }

    fn existing_public_key(&self) -> Result<Option<Vec<u8>>> {
        self.public_key().map(Some)
    }

    async fn sign(&self, message: Vec<u8>, _: SignReason) -> Result<Vec<u8>> {
        // The chip is slow, and strangers can make it work. That mustn't hold up the picture.
        let own = self.0.clone();
        tokio::task::spawn_blocking(move || own.sign(&message))
            .await
            .map_err(|error| failed_because(&error.to_string()))?
    }
}

/// Signs only after Windows Hello said yes, every time. See the top of this file.
pub struct ViewerKey(Arc<Guarded>);

struct Guarded {
    chip: PCWSTR,
    name: HSTRING,
    hello_name: HSTRING,
    storage: Arc<dyn Storage>,
    /// Hello's dialog appears over it.
    window: AtomicIsize,
    /// One at a time finds the key or makes it. A new one replaces the old one in Windows' key store.
    making: Mutex<()>,
}

// The name of the chip's key store is a constant.
unsafe impl Send for Guarded {}
unsafe impl Sync for Guarded {}

const VIEWER_FILE: &str = "viewer";
const NOT_EVERY_TIME: &str = "Windows Hello doesn't promise to ask every time, so it can't be used";

impl ViewerKey {
    pub(super) fn new(chip: PCWSTR, name: &str, storage: Arc<dyn Storage>) -> Result<Self> {
        Ok(Self(Arc::new(Guarded {
            chip,
            name: name.into(),
            // How Hello names its keys: whose, then two levels of the app's own.
            hello_name: format!("{}//{name}//viewer", user()?).into(),
            storage,
            window: AtomicIsize::new(0),
            making: Mutex::default(),
        })))
    }

    pub fn set_window(&self, window: isize) {
        self.0.window.store(window, Relaxed);
    }

    /// Whether there is a key to use. Asks nobody, and doesn't wait for one that is being made.
    pub fn is_there(&self) -> bool {
        matches!(self.0.stored(), Ok(Some(_)))
    }

    /// Makes the key if there is none yet, which already asks for Windows Hello once. Slow: never on the network's threads.
    pub fn prepare(&self) -> Result<()> {
        self.0.public_or(|| self.0.create()).map(|_| ())
    }

    /// The next one is made when it is needed, and asks for Windows Hello once.
    pub fn forget(&self) -> Result<()> {
        let _making = (self.0.making.lock()).unwrap_or_else(PoisonError::into_inner);
        // Without its secret nobody can use the key, so this comes first.
        self.0.storage.remove(VIEWER_FILE.into())?;
        match Provider::open(self.0.chip)?.key(&self.0.name)? {
            Some(key) => key.delete(),
            None => Ok(()),
        }
    }
}

impl Guarded {
    /// The public key, and the locked secret.
    fn stored(&self) -> Result<Option<(Vec<u8>, Vec<u8>)>> {
        let Some(mut public) = self.storage.load(VIEWER_FILE.into())? else {
            return Ok(None);
        };
        if public.len() <= 65 {
            return Err(failed_because("The stored key is damaged"));
        }
        let locked = public.split_off(65);
        Ok(Some((public, locked)))
    }

    /// The public key of the one there is, or of the one that `make` makes and saves.
    fn public_or(&self, make: impl FnOnce() -> Result<Vec<u8>>) -> Result<Vec<u8>> {
        let _making = self.making.lock().unwrap_or_else(PoisonError::into_inner);
        match self.stored()? {
            Some((public, _)) => Ok(public),
            None => make(),
        }
    }

    /// Only through `public_or`.
    fn create(&self) -> Result<Vec<u8>> {
        let (chip, hello) = (Provider::open(self.chip)?, Provider::open(HELLO)?);
        let guard = hello.create(
            ALGORITHM_RSA,
            &self.hello_name,
            &[
                (LENGTH, &number(2048)),
                (KEY_USAGE, &number(ONLY_DECRYPT | ONLY_SIGN)),
                (HELLO_CACHE, &number(1)),
                (
                    USE_CONTEXT,
                    &text("Use Windows Hello to open your computers"),
                ),
            ],
            NO_FLAGS,
            self.window.load(Relaxed),
        )?;
        if !guard.always_asks() {
            return Err(failed_because(NOT_EVERY_TIME));
        }
        let secret = random()?;
        let key = chip.create(
            ALGORITHM_P256,
            &self.name,
            &[
                (KEY_USAGE, &number(ONLY_SIGN)),
                (PASSWORD, &password(&secret)),
            ],
            SILENT,
            0,
        )?;
        let public = key.public()?;
        drop(key);

        // Never trust that the chip took the setting: without the secret it must refuse, with it the signature must be right.
        let find = || {
            chip.key(&self.name)?
                .ok_or(failed_because("The key is gone"))
        };
        if find()?.sign(b"tiptop").is_ok() {
            return Err(failed_because(
                "This PC's security chip doesn't guard keys, so it can't be used",
            ));
        }
        let key = find()?;
        key.set(PASSWORD, &password(&secret))?;
        if !is_valid(&key.sign(b"tiptop")?, b"tiptop", &public) {
            return Err(failed_because("The security chip signs wrongly"));
        }

        let locked = guard.lock(&*secret)?;
        self.storage
            .save(VIEWER_FILE.into(), [&public[..], &locked].concat())?;
        Ok(public)
    }

    /// Blocks until the person answered Windows Hello.
    fn sign(&self, message: &[u8], why: &str) -> Result<Vec<u8>> {
        let (_, locked) = self
            .stored()?
            .ok_or(failed_because("This PC has no key yet"))?;
        let Some(guard) = Provider::open(HELLO)?.key(&self.hello_name)? else {
            // Windows removes Hello's keys when its PIN is reset. The next opening makes new ones.
            self.storage.save(VIEWER_FILE.into(), Vec::new())?;
            return Err(failed_because(
                "Windows Hello was set up again on this PC. Pair it with your computers again.",
            ));
        };
        if !guard.always_asks() {
            return Err(failed_because(NOT_EVERY_TIME));
        }
        guard.ask_over(self.window.load(Relaxed));
        guard.set(USE_CONTEXT, &text(why))?;
        guard.set(HELLO_GESTURE, &number(1))?;
        let secret = guard.unlock(&locked)?;

        let key = Provider::open(self.chip)?
            .key(&self.name)?
            .ok_or(failed_because("The key is gone"))?;
        key.set(PASSWORD, &password(&secret))?;
        key.sign(message)
    }
}

#[async_trait::async_trait]
impl SigningKey for ViewerKey {
    fn public_key(&self) -> Result<Vec<u8>> {
        self.0.public_or(|| self.0.create())
    }

    fn existing_public_key(&self) -> Result<Option<Vec<u8>>> {
        Ok(self.0.stored()?.map(|(public, _)| public))
    }

    async fn sign(&self, message: Vec<u8>, reason: SignReason) -> Result<Vec<u8>> {
        let why = match reason {
            SignReason::Open { device } => format!("Open {device}"),
            SignReason::Pair { device } => format!("Pair with {device}"),
            SignReason::StartAccount => "Start your account with this PC".into(),
            SignReason::AddDevice { device } => format!("Add {device} to your account"),
            SignReason::RemoveDevice { device } => format!("Remove {device} from your account"),
            SignReason::NewRecoveryCode => "Make a new recovery code".into(),
            SignReason::Join => "Add this PC to your account".into(),
            SignReason::Recover => "Make this your only device".into(),
            SignReason::DeleteAccount => "Delete your account".into(),
            SignReason::TakeOffSignIn { provider } => {
                let name = match provider.as_str() {
                    "apple" => "Apple",
                    "google" => "Google",
                    other => other,
                };
                format!("Take {name} off your account")
            }
            SignReason::SetPin => "Set your PIN".into(),
            SignReason::ChangePin => "Change your PIN".into(),
            SignReason::Unattended => {
                return Err(failed_because("The viewer key never signs unattended"));
            }
        };
        let own = self.0.clone();
        tokio::task::spawn_blocking(move || own.sign(&message, &why))
            .await
            .map_err(|error| failed_because(&error.to_string()))?
    }
}

/// The user's id, such as S-1-5-21-…
fn user() -> Result<String> {
    let problem = |error| failed("Windows doesn't say who is signed in", error);
    unsafe {
        let mut token = HANDLE::default();
        OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token).map_err(problem)?;
        // u64, because it starts with a pointer.
        let (mut room, mut size) = ([0u64; 32], 0);
        let found = GetTokenInformation(
            token,
            TokenUser,
            Some(room.as_mut_ptr().cast()),
            size_of_val(&room) as u32,
            &mut size,
        );
        let _ = CloseHandle(token);
        found.map_err(problem)?;
        let mut text = PWSTR::null();
        ConvertSidToStringSidW((*room.as_ptr().cast::<TOKEN_USER>()).User.Sid, &mut text)
            .map_err(problem)?;
        let id = text.to_string();
        LocalFree(Some(HLOCAL(text.0.cast())));
        id.map_err(|error| failed_because(&error.to_string()))
    }
}

// MARK: Sealed files

/// Small files, encrypted with a key that only this PC's security chip can give back.
pub struct SealedFiles {
    folder: PathBuf,
    cipher: ChaCha20Poly1305,
}

impl SealedFiles {
    pub fn open(folder: &Path, name: &str) -> Result<Self> {
        Self::open_in(CHIP, folder, name)
    }

    pub(super) fn open_in(provider: PCWSTR, folder: &Path, name: &str) -> Result<Self> {
        fs::create_dir_all(folder)
            .map_err(|error| file_failed("Tiptop can't make its folder", &error))?;
        let (store, name, file) = (
            Provider::open(provider)?,
            HSTRING::from(name),
            folder.join(STORAGE_KEY),
        );
        let secret = match (store.key(&name)?, read(&file)?) {
            (Some(key), Some(locked)) => key.unlock(&locked)?,
            (None, Some(_)) => {
                return Err(failed_because(
                    "This PC's security chip was cleared, so Tiptop can't read its files. Remove Tiptop's folder to start again.",
                ));
            }
            (_, None) => {
                let key = store.create(
                    ALGORITHM_RSA,
                    &name,
                    &[(LENGTH, &number(2048)), (KEY_USAGE, &number(ONLY_DECRYPT))],
                    SILENT,
                    0,
                )?;
                let secret = random()?;
                write(&file, &key.lock(&*secret)?)?;
                secret
            }
        };
        Ok(Self::with(folder, &secret))
    }

    /// Like `open`, but it makes nothing: what is missing is an error.
    pub(super) fn open_existing(provider: PCWSTR, folder: &Path, name: &str) -> Result<Self> {
        let gone = || failed_because("The key of Tiptop's files is gone");
        let mut locked = Vec::new();
        let read = |file: fs::File| {
            // One more, to notice that it is too long.
            file.take(SEALED_KEY as u64 + 1).read_to_end(&mut locked)
        };
        match fs::File::open(folder.join(STORAGE_KEY)).and_then(read) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Err(gone()),
            result => result.map_err(|error| failed_because(&error.to_string()))?,
        };
        if locked.len() != SEALED_KEY {
            return Err(failed_because("Tiptop's storage key is damaged"));
        }
        let key = Provider::open(provider)?.key(&name.into())?;
        Ok(Self::with(folder, &*key.ok_or_else(gone)?.unlock(&locked)?))
    }

    pub(super) fn with(folder: &Path, secret: &[u8; 32]) -> Self {
        Self {
            folder: folder.into(),
            cipher: ChaCha20Poly1305::new(secret.into()),
        }
    }

    /// What is in the sealed file `name`. Empty counts as no file.
    pub(super) fn contents(&self, name: &str, sealed: &[u8]) -> Result<Vec<u8>> {
        let damaged = || failed_because(&format!("Tiptop's file {name} is damaged"));
        let (nonce, text) = sealed.split_first_chunk::<12>().ok_or_else(damaged)?;
        // The name belongs to it, so one file can't stand in for another.
        let text = Payload {
            msg: text,
            aad: name.as_bytes(),
        };
        self.cipher
            .decrypt(nonce.into(), text)
            .map_err(|_| damaged())
    }

    pub(super) fn sealed(&self, name: &str, bytes: &[u8]) -> Result<Vec<u8>> {
        let nonce: [u8; 12] = random()?[..12].try_into().expect("12 of 32");
        let text = Payload {
            msg: bytes,
            aad: name.as_bytes(),
        };
        let text = (self.cipher.encrypt((&nonce).into(), text))
            .map_err(|_| failed_because("Tiptop can't encrypt its files"))?;
        Ok([&nonce[..], &text].concat())
    }

    fn file(&self, name: &str) -> PathBuf {
        self.folder.join(format!("{name}.sealed"))
    }
}

impl Storage for SealedFiles {
    fn load(&self, name: String) -> Result<Option<Vec<u8>>> {
        let Some(sealed) = read(&self.file(&name))? else {
            return Ok(None);
        };
        let plain = self.contents(&name, &sealed)?;
        Ok((!plain.is_empty()).then_some(plain))
    }

    fn save(&self, name: String, bytes: Vec<u8>) -> Result<()> {
        write(&self.file(&name), &self.sealed(&name, &bytes)?)
    }

    fn remove(&self, name: String) -> Result<()> {
        match fs::remove_file(self.file(&name)) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(failed_because(
                &format!("Tiptop can't delete its files: {error}"),
            )),
            _ => Ok(()),
        }
    }
}

fn read(file: &Path) -> Result<Option<Vec<u8>>> {
    match fs::read(file) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(failed_because(&format!(
            "Tiptop can't read its files: {error}"
        ))),
    }
}

/// All or nothing, and on the disk when it returns.
pub(super) fn write(file: &Path, bytes: &[u8]) -> Result<()> {
    let next = file.with_extension("next");
    let write = || {
        let mut open = fs::File::create(&next)?;
        open.write_all(bytes)?;
        open.sync_all()?;
        drop(open);
        fs::rename(&next, file)
    };
    write().map_err(|error| file_failed("Tiptop can't save its files", &error))
}

/// GitHub's machines have no TPM and no Windows Hello, so these use Windows' software keys. The calls are the same ones.
#[cfg(test)]
pub(super) mod tests {
    use super::*;

    pub(in crate::windows) const SOFTWARE: PCWSTR = w!("Microsoft Software Key Storage Provider");

    #[tokio::test]
    async fn a_device_key_stays_the_same_and_signs_what_the_protocol_wants() {
        let name = format!("tiptop test {}", std::process::id());
        let key = DeviceKey::open_in(SOFTWARE, &name).unwrap();
        let public = key.public_key().unwrap();
        let signature = key
            .sign(b"open".to_vec(), SignReason::Unattended)
            .await
            .unwrap();
        assert!(is_valid(&signature, b"open", &public));
        let again = DeviceKey::open_in(SOFTWARE, &name).unwrap();
        assert_eq!(again.public_key().unwrap(), public);

        again.forget().unwrap();
        again.forget().unwrap();
        let gone = key.sign(b"open".to_vec(), SignReason::Unattended).await;
        assert!(gone.is_err());
        let new = DeviceKey::open_in(SOFTWARE, &name).unwrap();
        assert_ne!(new.public_key().unwrap(), public);
        new.forget().unwrap();
    }

    #[test]
    fn sealed_files_come_back_and_cannot_be_swapped() {
        let folder = std::env::temp_dir().join(format!("tiptop-test-{}", std::process::id()));
        let name = format!("tiptop storage test {}", std::process::id());
        let files = SealedFiles::open_in(SOFTWARE, &folder, &name).unwrap();
        assert_eq!(files.load("pin".into()).unwrap(), None);
        files.save("pin".into(), b"first".to_vec()).unwrap();
        files.save("pin".into(), b"second".to_vec()).unwrap();
        let again = SealedFiles::open_in(SOFTWARE, &folder, &name).unwrap();
        assert_eq!(again.load("pin".into()).unwrap().unwrap(), b"second");
        assert!(
            !fs::read(files.file("pin"))
                .unwrap()
                .windows(6)
                .any(|w| w == b"second")
        );

        fs::copy(files.file("pin"), files.file("hosts")).unwrap();
        assert!(files.load("hosts".into()).is_err());
        files.remove("hosts".into()).unwrap();
        files.remove("hosts".into()).unwrap();
        assert_eq!(files.load("hosts".into()).unwrap(), None);
        fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_full_disk_is_named() {
        // The last one is ERROR_ACCESS_DENIED.
        for (code, is_full) in [(39, true), (112, true), (5, false)] {
            let error = file_failed("Saving", &std::io::Error::from_raw_os_error(code));
            assert_eq!(
                error.to_string().contains("disk is full"),
                is_full,
                "{code}"
            );
        }
    }

    #[test]
    fn the_chip_gets_the_secret_as_text() {
        let mut secret = [0; 32];
        (secret[0], secret[31]) = (0xA7, 0x0C);
        let text = password(&secret);
        let expected = format!("a7{}0c", "00".repeat(30));
        assert_eq!(*text, super::text(&expected));
        assert_eq!(text.capacity(), text.len());
    }

    #[derive(Default)]
    struct Memory(Mutex<Option<Vec<u8>>>);

    impl Storage for Memory {
        /// An emptied file counts as none, as in `SealedFiles`.
        fn load(&self, _: String) -> Result<Option<Vec<u8>>> {
            Ok(self.0.lock().unwrap().clone().filter(|all| !all.is_empty()))
        }
        fn save(&self, _: String, bytes: Vec<u8>) -> Result<()> {
            *self.0.lock().unwrap() = Some(bytes);
            Ok(())
        }
        fn remove(&self, _: String) -> Result<()> {
            *self.0.lock().unwrap() = None;
            Ok(())
        }
    }

    /// With a key of Windows' own in place of the chip's and Hello's. Making another one would replace the first.
    #[test]
    fn asked_twice_at_once_there_is_one_key_and_it_signs() {
        let name = HSTRING::from(format!("tiptop viewer test {}", std::process::id()));
        let key = ViewerKey(Arc::new(Guarded {
            chip: SOFTWARE,
            name: name.clone(),
            hello_name: HSTRING::new(),
            storage: Arc::new(Memory::default()),
            window: AtomicIsize::new(0),
            making: Mutex::default(),
        }));
        assert!(!key.is_there());
        let made = Mutex::new(0);
        let make = || {
            *made.lock().unwrap() += 1;
            let settings: &[(PCWSTR, &[u8])] = &[(KEY_USAGE, &number(ONLY_SIGN))];
            let store = Provider::open(SOFTWARE)?;
            let public = (store.create(ALGORITHM_P256, &name, settings, SILENT, 0)?).public()?;
            // Long enough for the other one to look meanwhile.
            std::thread::sleep(std::time::Duration::from_millis(300));
            let all = [&public[..], b"locked"].concat();
            key.0.storage.save(VIEWER_FILE.into(), all)?;
            Ok(public)
        };
        let start = std::sync::Barrier::new(2);
        let ask = || {
            start.wait();
            key.0.public_or(make).unwrap()
        };
        let (one, other) = std::thread::scope(|threads| {
            let (one, other) = (threads.spawn(ask), threads.spawn(ask));
            (one.join().unwrap(), other.join().unwrap())
        });
        assert_eq!((&one, *made.lock().unwrap()), (&other, 1));
        assert!(key.is_there());
        assert_eq!(key.public_key().unwrap(), one);
        let kept = Provider::open(SOFTWARE).unwrap().key(&name).unwrap();
        let signature = kept.unwrap().sign(b"open").unwrap();
        assert!(is_valid(&signature, b"open", &one));

        // Emptied after Windows Hello was set up again, or damaged: nothing to use.
        for bytes in [vec![], vec![4; 65]] {
            key.0.storage.save(VIEWER_FILE.into(), bytes).unwrap();
            assert!(!key.is_there());
        }
    }

    #[test]
    fn without_a_chip_or_hello_there_is_no_viewer_key() {
        if Provider::open(CHIP).is_ok() {
            return;
        }
        struct Nothing;
        impl Storage for Nothing {
            fn load(&self, _: String) -> Result<Option<Vec<u8>>> {
                Ok(None)
            }
            fn save(&self, _: String, _: Vec<u8>) -> Result<()> {
                panic!("nothing may be saved")
            }
            fn remove(&self, _: String) -> Result<()> {
                Ok(())
            }
        }
        assert!(user().unwrap().starts_with("S-1-5-"));
        let key = ViewerKey::new(CHIP, "tiptop test", Arc::new(Nothing)).unwrap();
        assert!(matches!(key.prepare(), Err(PlatformError::Failed { .. })));
        assert!(key.public_key().is_err());
    }
}
