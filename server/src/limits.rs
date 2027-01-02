use crate::error::{Fail, Result};
use axum::http::HeaderMap;
use std::{
    collections::HashMap,
    net::IpAddr,
    sync::{Mutex, PoisonError},
    time::{Duration, Instant},
};
use tiptop_account::Id;

/// Callers in one table. When it is full, whoever is new in it is refused.
pub const MOST_REMEMBERED: usize = 200_000;

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub enum Rule {
    /// Anything at all, per address.
    Request,
    /// Challenges, sign-ins and tokens, per address.
    SignIn,
    /// Anything at all, per device.
    Device,
    /// Changes to the list, per device on it.
    Entry,
    /// Changes to the name, picture and device names, per device.
    Profile,
    /// Changes to the list from devices that aren't on it, per address. Each one costs a check of the whole log.
    Outsider,
    /// Devices that sign in to an account for the first time, per account and address.
    Newcomer,
    /// Where Apple reaches a device, per device. An app says it at every start.
    Push,
    /// Requests to be added, per device.
    Join,
    /// Relay calls, per device.
    Call,
    /// Weekly notes, per address. What is remembered of it is gone after a day, so it has a table of its own: whoever fills that one locks nobody out.
    Note,
}

impl Rule {
    /// How many at once, and how long until one more is allowed.
    fn rate(self) -> (u32, Duration) {
        match self {
            Rule::Request => (300, Duration::from_millis(50)),
            Rule::SignIn => (90, Duration::from_millis(700)),
            Rule::Device => (300, Duration::from_millis(50)),
            Rule::Entry => (60, Duration::from_secs(60)),
            Rule::Profile => (60, Duration::from_secs(10)),
            Rule::Outsider => (30, Duration::from_secs(10)),
            Rule::Newcomer => (6, Duration::from_secs(120)),
            Rule::Push => (10, Duration::from_secs(60)),
            Rule::Join => (20, Duration::from_secs(30)),
            Rule::Call => (30, Duration::from_secs(2)),
            Rule::Note => (3, Duration::from_secs(8 * 60 * 60)),
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub enum Who {
    Address(IpAddr),
    Device(Id),
    /// Someone at this address, on this account.
    Visitor(Id, IpAddr),
}

impl Who {
    /// The caller, but only as far as this account goes.
    pub fn on(self, account: Id) -> Who {
        match self {
            Who::Address(address) => Who::Visitor(account, address),
            who => who,
        }
    }
}

/// Rate limits. For each key it keeps one moment: when everything used so far will be paid back.
pub struct Limits {
    /// For testing the apps, where many pretend devices share one address.
    loose: bool,
    most: usize,
    paid: Mutex<HashMap<(Rule, Who), Instant>>,
}

impl Limits {
    pub fn new(loose: bool, most: usize) -> Self {
        Limits {
            loose,
            most,
            paid: Mutex::default(),
        }
    }

    pub fn check(&self, rule: Rule, who: Who) -> Result<()> {
        let (most, each) = rule.rate();
        let most = if self.loose { most * 50 } else { most };
        let now = Instant::now();
        let mut limits = self.paid.lock().unwrap_or_else(PoisonError::into_inner);
        if limits.len() >= self.most {
            limits.retain(|_, paid| *paid > now);
            if limits.len() >= self.most {
                return Err(Fail::BUSY);
            }
        }
        let paid = limits.entry((rule, who)).or_insert(now);
        let next = (*paid).max(now) + each;
        if next - now > each * most {
            return Err(Fail::BUSY);
        }
        *paid = next;
        Ok(())
    }

    pub fn clean(&self) {
        let now = Instant::now();
        self.paid
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .retain(|_, paid| *paid > now);
    }
}

/// Who to count a request against. Behind a proxy that is the last address it added, because a caller can
/// write anything it likes before that one.
pub fn caller(peer: IpAddr, headers: &HeaderMap, behind_proxy: bool) -> Who {
    let forwarded = || {
        let last = headers
            .get_all("x-forwarded-for")
            .iter()
            .next_back()?
            .to_str()
            .ok()?;
        last.rsplit(',').next()?.trim().parse().ok()
    };
    let address = if behind_proxy {
        forwarded().unwrap_or(peer)
    } else {
        peer
    };
    Who::Address(match address.to_canonical() {
        // One customer usually has a whole /64.
        IpAddr::V6(v6) => IpAddr::V6((u128::from(v6) >> 64 << 64).into()),
        v4 => v4,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_limit_refuses_after_its_burst_and_only_for_that_caller() {
        let limits = Limits::new(false, MOST_REMEMBERED);
        let (a, b) = (Who::Device(Id([1; 16])), Who::Device(Id([2; 16])));
        for _ in 0..20 {
            assert_eq!(limits.check(Rule::Join, a), Ok(()));
        }
        assert_eq!(limits.check(Rule::Join, a), Err(Fail::BUSY));
        assert_eq!(limits.check(Rule::Join, b), Ok(()));
        assert_eq!(limits.check(Rule::Entry, a), Ok(()));
    }

    #[test]
    fn only_the_proxys_own_word_counts() {
        let who = |peer: &str, forwarded: &str, behind_proxy| {
            let headers = [(
                "x-forwarded-for".parse().unwrap(),
                forwarded.parse().unwrap(),
            )];
            caller(
                peer.parse().unwrap(),
                &headers.into_iter().collect(),
                behind_proxy,
            )
        };
        let address = |text: &str| Who::Address(text.parse().unwrap());
        assert!(who("10.0.0.1", "1.1.1.1, 2.2.2.2", true) == address("2.2.2.2"));
        assert!(who("10.0.0.1", "1.1.1.1, 2.2.2.2", false) == address("10.0.0.1"));
        assert!(who("10.0.0.1", "rubbish", true) == address("10.0.0.1"));
        assert!(who("10.0.0.1", "2001:db8:1:2:3:4:5:6", true) == address("2001:db8:1:2::"));
        assert!(who("::ffff:10.0.0.1", "", false) == address("10.0.0.1"));
    }
}
