//! What the relay may pass on, and how fast. Someone pays for its traffic, and other things may share the machine.
use crate::error::{Fail, Result};
use std::{
    collections::HashMap,
    sync::{Mutex, MutexGuard, PoisonError},
    time::{Duration, Instant},
};
use tiptop_account::Hash;
use tokio::time::sleep;

const DAY: Duration = Duration::from_secs(24 * 60 * 60);
/// A keyframe goes through at once.
const BURST: Duration = Duration::from_secs(2);
/// What a message costs on top of its bytes, so that many small ones aren't cheaper than a few large ones.
const OVERHEAD: usize = 64;

/// Who pays for a relay: a hash of who the person is, not the account, because that can be deleted and made again.
pub type Person = Hash;

#[derive(Clone, Copy)]
pub enum Way {
    ToHost,
    ToViewer,
}

/// Bytes relayed since the day began, both ways together. In memory only: a restart begins a new day.
pub struct Traffic {
    per_person: u64,
    in_all: Option<u64>,
    bytes_per_second: f64,
    today: Mutex<Today>,
}

struct Today {
    began: Instant,
    in_all: u64,
    people: HashMap<Person, Used>,
}

#[derive(Default)]
struct Used {
    bytes: u64,
    /// For each way, when everything sent so far is paid for at the speed that is allowed.
    paid: [Option<Instant>; 2],
}

impl Today {
    fn new() -> Self {
        Today {
            began: Instant::now(),
            in_all: 0,
            people: HashMap::new(),
        }
    }
}

impl Traffic {
    pub fn new(per_person: u64, in_all: Option<u64>, bytes_per_second: u32) -> Self {
        Traffic {
            per_person,
            in_all,
            bytes_per_second: f64::from(bytes_per_second.max(1)),
            today: Mutex::new(Today::new()),
        }
    }

    fn today(&self) -> MutexGuard<'_, Today> {
        let mut today = self.today.lock().unwrap_or_else(PoisonError::into_inner);
        if today.began.elapsed() >= DAY {
            *today = Today::new();
        }
        today
    }

    /// Forgets yesterday, also when nobody uses the relay today.
    pub fn clean(&self) {
        drop(self.today());
    }

    /// Refuses once the day's share is used up.
    pub fn check(&self, person: &Person) -> Result<()> {
        self.has_left(&self.today(), person)
    }

    fn has_left(&self, today: &Today, person: &Person) -> Result<()> {
        let used = today.people.get(person).map_or(0, |used| used.bytes);
        if used >= self.per_person || self.in_all.is_some_and(|most| today.in_all >= most) {
            Err(Fail::BUSY)
        } else {
            Ok(())
        }
    }

    /// Counts one message, whatever is in it. Pass on what it returns to [`rest`] once the message is on its way.
    /// All relays of one person share one speed each way.
    pub fn count(&self, person: &Person, way: Way, bytes: usize) -> Result<Instant> {
        let mut today = self.today();
        self.has_left(&today, person)?;
        let bytes = bytes + OVERHEAD;
        today.in_all += bytes as u64;
        let used = today.people.entry(*person).or_default();
        used.bytes += bytes as u64;
        let now = Instant::now();
        let before = used.paid[way as usize].map_or(now, |paid| paid.max(now));
        let paid = before + Duration::from_secs_f64(bytes as f64 / self.bytes_per_second);
        used.paid[way as usize] = Some(paid);
        Ok(paid)
    }
}

/// Waits until no more than a burst is unpaid. Waiting here slows the sender down, like a slow network would.
pub async fn rest(paid: Instant) {
    if let Some(ahead) = paid.checked_duration_since(Instant::now() + BURST) {
        sleep(ahead).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_day_has_a_share_for_each_person_and_one_for_everyone() {
        let (a, b, c) = ([1; 32], [2; 32], [3; 32]);
        let traffic = Traffic::new(100, Some(150), 1000);
        let count = |person, bytes| traffic.count(person, Way::ToHost, bytes).map(drop);
        assert_eq!(count(&a, 100 - OVERHEAD), Ok(()));
        assert_eq!(traffic.check(&a), Err(Fail::BUSY));
        assert_eq!(count(&b, 0), Ok(()));
        assert_eq!(traffic.check(&c), Err(Fail::BUSY));
        traffic.today.lock().unwrap().began -= DAY;
        traffic.clean();
        assert!(traffic.today.lock().unwrap().people.is_empty());
        assert_eq!(count(&a, 1), Ok(()));
    }
}
