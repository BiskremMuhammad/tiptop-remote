use crate::error::{Fail, Result};
use hmac::{Hmac, KeyInit, Mac};
use sha2::Sha256;
use std::{
    collections::HashMap,
    sync::{Mutex, PoisonError},
    time::{Duration, Instant},
};
use tiptop_account::Nonce;

const LIFETIME: Duration = Duration::from_secs(600);

/// Nonces that are good once. A nonce carries its own expiry and seal, so asking for many costs no memory:
/// only the ones that were used are remembered, until they expire.
pub struct Challenges {
    started: Instant,
    /// Made at start, so a restart ends every nonce that is still out.
    key: [u8; 32],
    used: Mutex<HashMap<Nonce, u32>>,
}

impl Challenges {
    pub fn new() -> Self {
        Challenges {
            started: Instant::now(),
            key: random(),
            used: Mutex::default(),
        }
    }

    pub fn make(&self) -> Nonce {
        let mut nonce = random();
        nonce[12..16].copy_from_slice(&(self.now() + LIFETIME.as_secs() as u32).to_be_bytes());
        let seal = self.seal(&nonce).finalize().into_bytes();
        nonce[16..].copy_from_slice(&seal[..16]);
        nonce
    }

    /// Look first, and [`spend`](Self::spend) only when everything else about the request is right.
    pub fn check(&self, nonce: &Nonce) -> Result<()> {
        self.seal(nonce)
            .verify_truncated_left(&nonce[16..])
            .map_err(|_| Fail::NONCE)?;
        if expiry(nonce) <= self.now() || self.used().contains_key(nonce) {
            Err(Fail::NONCE)
        } else {
            Ok(())
        }
    }

    pub fn spend(&self, nonce: &Nonce) -> Result<()> {
        self.check(nonce)?;
        // Of two requests at the same moment, only one gets here first.
        if self.used().insert(*nonce, expiry(nonce)).is_some() {
            Err(Fail::NONCE)
        } else {
            Ok(())
        }
    }

    pub fn clean(&self) {
        let now = self.now();
        self.used().retain(|_, expiry| *expiry > now);
    }

    fn seal(&self, nonce: &Nonce) -> Hmac<Sha256> {
        let mut mac = Hmac::<Sha256>::new_from_slice(&self.key).expect("any length of key works");
        mac.update(&nonce[..16]);
        mac
    }

    fn now(&self) -> u32 {
        self.started.elapsed().as_secs() as u32
    }

    fn used(&self) -> std::sync::MutexGuard<'_, HashMap<Nonce, u32>> {
        self.used.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn expiry(nonce: &Nonce) -> u32 {
    u32::from_be_bytes([nonce[12], nonce[13], nonce[14], nonce[15]])
}

pub fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("the system has random numbers");
    bytes
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_nonce_works_once_and_only_if_we_made_it() {
        let challenges = Challenges::new();
        let nonce = challenges.make();
        assert_eq!(challenges.check(&nonce), Ok(()));
        assert_eq!(challenges.spend(&nonce), Ok(()));
        assert_eq!(challenges.check(&nonce), Err(Fail::NONCE));
        assert_eq!(challenges.spend(&nonce), Err(Fail::NONCE));

        let mut longer = challenges.make();
        longer[12] = 0xff;
        assert_eq!(challenges.check(&longer), Err(Fail::NONCE));
        assert_eq!(challenges.check(&random()), Err(Fail::NONCE));
        assert_eq!(
            Challenges::new().check(&challenges.make()),
            Err(Fail::NONCE)
        );
    }

    #[test]
    fn a_nonce_expires_and_is_then_forgotten() {
        let mut challenges = Challenges::new();
        let (old, used) = (challenges.make(), challenges.make());
        challenges.spend(&used).unwrap();
        challenges.clean();
        assert_eq!(challenges.used().len(), 1);
        challenges.started -= LIFETIME;
        assert_eq!(challenges.check(&old), Err(Fail::NONCE));
        challenges.clean();
        assert_eq!(challenges.used().len(), 0);
    }
}
