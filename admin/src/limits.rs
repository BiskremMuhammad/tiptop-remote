use crate::fail::{Fail, Result};
use axum::http::HeaderMap;
use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr},
    sync::{Mutex, PoisonError},
    time::{Duration, Instant},
};

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub enum Rule {
    /// Anything at all, per address.
    Request(IpAddr),
    /// Beginning or ending a sign-in, per address.
    SignIn(IpAddr),
    /// Wrong codes, per person.
    Guess([u8; 16]),
}

impl Rule {
    /// How many at once, and how long until one more is allowed.
    fn rate(self) -> (u32, Duration) {
        match self {
            Rule::Request(_) => (200, Duration::from_millis(200)),
            Rule::SignIn(_) => (30, Duration::from_secs(10)),
            Rule::Guess(_) => (5, Duration::from_secs(180)),
        }
    }
}

/// For each key it keeps one moment: when everything used so far will be paid back.
#[derive(Default)]
pub struct Limits(Mutex<HashMap<Rule, Instant>>);

const MOST: usize = 100_000;

impl Limits {
    pub fn count(&self, rule: Rule) -> Result<()> {
        self.look(rule, true)
    }

    /// Whether one more is allowed, without counting it.
    pub fn check(&self, rule: Rule) -> Result<()> {
        self.look(rule, false)
    }

    fn look(&self, rule: Rule, counts: bool) -> Result<()> {
        let ((most, each), now) = (rule.rate(), Instant::now());
        let mut all = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        if all.len() >= MOST {
            all.retain(|_, paid| *paid > now);
            if all.len() >= MOST {
                return Err(Fail::BUSY);
            }
        }
        let next = all.get(&rule).map_or(now, |paid| (*paid).max(now)) + each;
        if next - now > each * most {
            return Err(Fail::BUSY);
        }
        if counts {
            all.insert(rule, next);
        }
        Ok(())
    }
}

/// Who asks: the last address that nginx added. A caller can write anything it likes before that one.
/// Without nginx in front all share one address.
pub fn caller(headers: &HeaderMap) -> IpAddr {
    let last = headers.get_all("x-forwarded-for").iter().next_back();
    let last = last.and_then(|line| line.to_str().ok()?.rsplit(',').next()?.trim().parse().ok());
    match last.map(|address: IpAddr| address.to_canonical()) {
        // One customer usually has a whole /64.
        Some(IpAddr::V6(v6)) => IpAddr::V6((u128::from(v6) >> 64 << 64).into()),
        Some(v4) => v4,
        None => Ipv4Addr::UNSPECIFIED.into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_limit_refuses_after_its_burst_and_only_for_that_one() {
        let limits = Limits::default();
        for _ in 0..5 {
            assert_eq!(limits.check(Rule::Guess([1; 16])), Ok(()));
            assert_eq!(limits.count(Rule::Guess([1; 16])), Ok(()));
        }
        assert_eq!(limits.check(Rule::Guess([1; 16])), Err(Fail::BUSY));
        assert_eq!(limits.count(Rule::Guess([2; 16])), Ok(()));
    }

    #[test]
    fn only_nginxs_own_word_counts() {
        let who = |text: &str| {
            let headers = [("x-forwarded-for".parse().unwrap(), text.parse().unwrap())];
            caller(&headers.into_iter().collect()).to_string()
        };
        assert_eq!(who("1.1.1.1, 2.2.2.2"), "2.2.2.2");
        assert_eq!(who("2001:db8:1:2:3:4:5:6"), "2001:db8:1:2::");
        assert_eq!(who("rubbish"), "0.0.0.0");
    }
}
