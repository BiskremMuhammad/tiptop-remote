//! Requests whose devices still have to be rung, for one service.
use super::Ring;
use std::{
    collections::VecDeque,
    sync::{Mutex, PoisonError},
};
use tokio::sync::Notify;

/// More are dropped: they are in the app all the same.
const MOST: usize = 64;
/// For each account, so that a few can't take all places while the service is slow. All say the same, so with more the devices would
/// only ring again for nothing new. The newest stay, because an older one may be answered or replaced by now.
const MOST_PER_ACCOUNT: usize = 2;

#[derive(Default)]
pub struct Queue {
    rings: Mutex<VecDeque<Ring>>,
    more: Notify,
}

impl Queue {
    /// Whether nothing had to be dropped for it.
    pub fn add(&self, ring: Ring) -> bool {
        let mut rings = self.rings.lock().unwrap_or_else(PoisonError::into_inner);
        let is_same = |other: &Ring| other.account == ring.account;
        let is_over = rings.iter().filter(|other| is_same(other)).count() >= MOST_PER_ACCOUNT;
        if is_over && let Some(oldest) = rings.iter().position(is_same) {
            rings.remove(oldest);
        }
        if rings.len() >= MOST {
            return false;
        }
        rings.push_back(ring);
        self.more.notify_one();
        !is_over
    }

    /// Waits until there is one. Only one task may ask.
    pub async fn next(&self) -> Ring {
        loop {
            let first = (self.rings.lock())
                .unwrap_or_else(PoisonError::into_inner)
                .pop_front();
            if let Some(ring) = first {
                return ring;
            }
            self.more.notified().await;
        }
    }
}
