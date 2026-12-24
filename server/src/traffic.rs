//! What the relay may pass on. Someone pays for its traffic, and other things may share the machine.
use crate::error::{Fail, Result};
use std::{
    collections::HashMap,
    sync::{Mutex, PoisonError},
    time::{Duration, Instant},
};
use tiptop_account::Id;
use tokio::time::sleep;

const DAY: Duration = Duration::from_secs(24 * 60 * 60);
/// A keyframe goes through at once.
const BURST: Duration = Duration::from_secs(2);

/// Bytes relayed since the day began, both ways together. In memory: a restart begins a new day.
pub struct Traffic {
    per_account: u64,
    in_all: Option<u64>,
    today: Mutex<Today>,
}

struct Today {
    began: Instant,
    in_all: u64,
    accounts: HashMap<Id, u64>,
}

impl Traffic {
    pub fn new(per_account: u64, in_all: Option<u64>) -> Self {
        let today = Today {
            began: Instant::now(),
            in_all: 0,
            accounts: HashMap::new(),
        };
        Traffic {
            per_account,
            in_all,
            today: Mutex::new(today),
        }
    }

    /// Counts `bytes`, and refuses once the day's share is used up. With 0 it only asks.
    pub fn count(&self, account: Id, bytes: usize) -> Result<()> {
        let mut today = self.today.lock().unwrap_or_else(PoisonError::into_inner);
        if today.began.elapsed() >= DAY {
            *today = Today {
                began: Instant::now(),
                in_all: 0,
                accounts: HashMap::new(),
            };
        }
        let used = today.accounts.get(&account).copied().unwrap_or(0);
        if used >= self.per_account || self.in_all.is_some_and(|most| today.in_all >= most) {
            return Err(Fail::BUSY);
        }
        if bytes > 0 {
            today.in_all += bytes as u64;
            today.accounts.insert(account, used + bytes as u64);
        }
        Ok(())
    }
}

/// Holds one direction of one relay to a speed. Waiting here slows the sender down, like a slow network would.
pub struct Pace {
    bytes_per_second: f64,
    paid: Instant,
}

impl Pace {
    pub fn new(bytes_per_second: u32) -> Self {
        Pace {
            bytes_per_second: f64::from(bytes_per_second.max(1)),
            paid: Instant::now(),
        }
    }

    pub async fn sent(&mut self, bytes: usize) {
        let now = Instant::now();
        self.paid =
            self.paid.max(now) + Duration::from_secs_f64(bytes as f64 / self.bytes_per_second);
        let ahead = self.paid - now;
        if ahead > BURST {
            sleep(ahead - BURST).await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_day_has_a_share_for_each_account_and_one_for_everyone() {
        let (a, b, c) = (Id([1; 16]), Id([2; 16]), Id([3; 16]));
        let traffic = Traffic::new(100, Some(150));
        assert_eq!(traffic.count(a, 100), Ok(()));
        assert_eq!(traffic.count(a, 0), Err(Fail::BUSY));
        assert_eq!(traffic.count(b, 50), Ok(()));
        assert_eq!(traffic.count(c, 0), Err(Fail::BUSY));
        traffic.today.lock().unwrap().began -= DAY;
        assert_eq!(traffic.count(a, 1), Ok(()));
    }
}
