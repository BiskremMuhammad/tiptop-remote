//! Random values that stand for somebody: cookies. We keep only their hash.
use axum::http::{HeaderMap, HeaderValue, header::COOKIE};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    sync::{Mutex, PoisonError},
    time::{Duration, Instant},
};

pub type Hash = [u8; 32];

pub fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("the system has random numbers");
    bytes
}

pub fn text(bytes: &[u8]) -> String {
    BASE64_URL_SAFE_NO_PAD.encode(bytes)
}

pub fn hash(text: &str) -> Hash {
    Sha256::digest(text.as_bytes()).into()
}

/// `__Host-` makes the browser refuse it from any other name, also from a neighbour of ours, and without HTTPS.
#[derive(Clone, Copy)]
pub enum Cookie {
    /// Somebody is at Google or Apple. Their answer comes from another site, so this one has to come along from there. It is good for nothing else.
    Start,
    /// The first step is done. Good only for the second one.
    Half,
    /// Somebody signs in with a passkey alone.
    Asked,
    Session,
}

impl Cookie {
    fn name(self) -> &'static str {
        match self {
            Cookie::Start => "__Host-start",
            Cookie::Half => "__Host-half",
            Cookie::Asked => "__Host-asked",
            Cookie::Session => "__Host-session",
        }
    }

    /// $seconds: 0 takes it away.
    pub fn set(self, value: &str, seconds: u64) -> HeaderValue {
        let site = if matches!(self, Cookie::Start) {
            "None"
        } else {
            "Strict"
        };
        let line = format!(
            "{}={value}; Path=/; Secure; HttpOnly; SameSite={site}; Max-Age={seconds}",
            self.name()
        );
        line.parse().expect("only plain letters")
    }

    pub fn off(self) -> HeaderValue {
        self.set("", 0)
    }

    pub fn read(self, headers: &HeaderMap) -> Option<Hash> {
        let all = headers
            .get_all(COOKIE)
            .iter()
            .filter_map(|line| line.to_str().ok());
        let mut found = all
            .flat_map(|line| line.split(';'))
            .filter_map(|one| one.trim().split_once('='))
            .filter(|(name, value)| *name == self.name() && !value.is_empty());
        found.next().map(|(_, value)| hash(value))
    }
}

/// What is under way, by the hash of a cookie. Only in memory: after a restart people start again.
pub struct Waiting<T> {
    lives: Duration,
    all: Mutex<HashMap<Hash, (Instant, T)>>,
}

const MOST: usize = 5000;

impl<T> Waiting<T> {
    pub fn new(lives: Duration) -> Self {
        Waiting {
            lives,
            all: Mutex::default(),
        }
    }

    /// Replaces what was there for this cookie. When all places are taken, the oldest one goes.
    pub fn put(&self, key: Hash, one: T) {
        let mut all = self.all.lock().unwrap_or_else(PoisonError::into_inner);
        all.retain(|_, (since, _)| since.elapsed() < self.lives);
        if all.len() >= MOST
            && let Some(oldest) = all
                .iter()
                .min_by_key(|(_, (since, _))| *since)
                .map(|(key, _)| *key)
        {
            all.remove(&oldest);
        }
        all.insert(key, (Instant::now(), one));
    }

    /// Each counts once.
    pub fn take(&self, key: &Hash) -> Option<T> {
        let mut all = self.all.lock().unwrap_or_else(PoisonError::into_inner);
        let (since, one) = all.remove(key)?;
        (since.elapsed() < self.lives).then_some(one)
    }

    pub fn look<R>(&self, key: &Hash, at: impl FnOnce(&mut T) -> R) -> Option<R> {
        let mut all = self.all.lock().unwrap_or_else(PoisonError::into_inner);
        let (since, one) = all.get_mut(key)?;
        (since.elapsed() < self.lives).then(|| at(one))
    }
}
