//! When this computer's own picture is made again.

use std::time::{Duration, Instant};

/// Looks in a row without a picture, before others are told that there is none.
const PATIENCE: u32 = 3;
/// Then one that couldn't be read gets its second and last try. Another program may only have blocked the file for a moment.
const SECOND_TRY: Duration = Duration::from_secs(3600);

/// Goes from one look at the wallpaper to the next. `L`: everything that the picture depends on.
pub(crate) struct Keeper<L> {
    shown: Option<L>,
    /// No picture came of this one. Reading it again could cost hundreds of megabytes and bring the same.
    failed: Option<Failed<L>>,
    failures: u32,
}

struct Failed<L> {
    look: L,
    first: Instant,
    had_second_try: bool,
}

impl<L> Default for Keeper<L> {
    fn default() -> Self {
        Self {
            shown: None,
            failed: None,
            failures: 0,
        }
    }
}

impl<L: PartialEq> Keeper<L> {
    /// `now`: `None` when it couldn't be found out. Returns what to show from now on, if that is something else: a picture, or
    /// `Some(None)` for none at all.
    pub fn look<P>(
        &mut self,
        now: Option<L>,
        time: Instant,
        make: impl FnOnce(&L) -> Option<P>,
    ) -> Option<Option<P>> {
        if now.is_some() && now == self.shown {
            self.failures = 0; // only those in a row count
            return None;
        }
        let failed = self.failed.as_ref();
        let failed = failed.filter(|failed| now.as_ref() == Some(&failed.look));
        let (first, is_second) = failed.map_or((time, false), |failed| (failed.first, true));
        let may_try = failed.is_none_or(|failed| {
            !failed.had_second_try && time.saturating_duration_since(first) >= SECOND_TRY
        });
        if let Some(now) = now
            && may_try
        {
            if let Some(picture) = make(&now) {
                *self = Self {
                    shown: Some(now),
                    ..Self::default()
                };
                return Some(Some(picture));
            }
            self.failed = Some(Failed {
                look: now,
                first,
                had_second_try: is_second,
            });
        }
        self.failures = self.failures.saturating_add(1);
        if self.failures != PATIENCE {
            return None;
        }
        self.shown = None;
        Some(None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Looks at wallpapers with these names, every 30 seconds. Those with an "x" can't be read. Returns what was shown, and
    /// what was read.
    fn after(looks: &[Option<&'static str>]) -> (Vec<Option<&'static str>>, Vec<&'static str>) {
        let (mut keeper, mut shown, mut read) = (Keeper::default(), vec![], vec![]);
        let (start, pause) = (Instant::now(), Duration::from_secs(30));
        for (number, look) in (0..).zip(looks) {
            shown.extend(keeper.look(*look, start + pause * number, |name| {
                read.push(*name);
                (!name.contains('x')).then_some(*name)
            }));
        }
        (shown, read)
    }

    #[test]
    fn one_that_cannot_be_read_is_tried_twice() {
        // Once in the first hour, once after it, and then never again.
        for (looks, tries) in [(120, 1), (121, 2), (1000, 2)] {
            let (shown, read) = after(&vec![Some("x"); looks]);
            assert_eq!((shown, read), (vec![None], vec!["x"; tries]));
        }
        // Something in it changed, so once more, and then it is there.
        let looks = [Some("x"), Some("x"), Some("x2"), Some("x2"), Some("a")];
        let (shown, read) = after(&looks);
        assert_eq!(shown, [None, Some("a")]);
        assert_eq!(read, ["x", "x2", "a"]);
        // Not finding out what it is in between changes nothing.
        let (_, read) = after(&[Some("x"), None, Some("x"), None, Some("x")]);
        assert_eq!(read, ["x"]);
    }

    #[test]
    fn one_that_was_only_blocked_comes_back() {
        let (mut keeper, start, mut tries) = (Keeper::default(), Instant::now(), 0);
        let mut look = |after: Duration| {
            keeper.look(Some("a"), start + after, |name| {
                tries += 1;
                (tries > 1).then_some(*name)
            })
        };
        let second = Duration::from_secs(1);
        assert_eq!(look(Duration::ZERO), None);
        assert_eq!(look(second), None);
        assert_eq!(look(2 * second), Some(None));
        assert_eq!(look(SECOND_TRY - second), None);
        assert_eq!(look(SECOND_TRY), Some(Some("a")));
        assert_eq!(look(3 * SECOND_TRY), None);
        assert_eq!(tries, 2);
    }

    #[test]
    fn a_picture_is_made_once_and_stays_for_a_while() {
        assert_eq!(after(&[Some("a"); 100]), (vec![Some("a")], vec!["a"]));
        // Twice nothing, whatever the reason: it stays.
        let (shown, read) = after(&[Some("a"), None, Some("x"), Some("a"), None, None, Some("a")]);
        assert_eq!((shown, read), (vec![Some("a")], vec!["a", "x"]));
        // Three times: gone, said once. Then the same one is made again.
        let (shown, read) = after(&[Some("a"), None, Some("x"), None, None, Some("a")]);
        assert_eq!(shown, [Some("a"), None, Some("a")]);
        assert_eq!(read, ["a", "x", "a"]);
    }
}
