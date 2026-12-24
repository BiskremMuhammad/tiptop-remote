//! When this computer's own picture is made again.

/// Looks in a row without a picture, before others are told that there is none.
const PATIENCE: u32 = 3;

/// Goes from one look at the wallpaper to the next. `L`: everything that the picture depends on.
pub(crate) struct Keeper<L> {
    shown: Option<L>,
    /// No picture came of this one. Reading it again could cost hundreds of megabytes and bring the same.
    failed: Option<L>,
    failures: u32,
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
        make: impl FnOnce(&L) -> Option<P>,
    ) -> Option<Option<P>> {
        if now.is_some() && now == self.shown {
            self.failures = 0; // only those in a row count
            return None;
        }
        if let Some(now) = now
            && self.failed.as_ref() != Some(&now)
        {
            if let Some(picture) = make(&now) {
                *self = Self {
                    shown: Some(now),
                    ..Self::default()
                };
                return Some(Some(picture));
            }
            self.failed = Some(now);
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

    /// Looks at wallpapers with these names. Those with an "x" can't be read. Returns what was shown, and what was read.
    fn after(looks: &[Option<&'static str>]) -> (Vec<Option<&'static str>>, Vec<&'static str>) {
        let (mut keeper, mut shown, mut read) = (Keeper::default(), vec![], vec![]);
        for look in looks {
            shown.extend(keeper.look(*look, |name| {
                read.push(*name);
                (!name.contains('x')).then_some(*name)
            }));
        }
        (shown, read)
    }

    #[test]
    fn one_that_cannot_be_read_is_tried_once() {
        // For hours.
        let (shown, read) = after(&[Some("x"); 1000]);
        assert_eq!((shown, read), (vec![None], vec!["x"]));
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
