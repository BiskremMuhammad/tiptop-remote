//! How much pictures may take on the way through the relay: all it lets through, or on a line that is clearly too narrow for that, a fixed
//! smaller step. Now and then it tries the big one again. At home, on the direct way, nothing ever changes.
//!
//! It only looks at how much later than the quickest one a picture is confirmed. `NarrowLine.swift` does the same.

use std::time::Duration;

use tokio::time::Instant;

use crate::video::{MOST_BITS, RELAY_BITS};

pub(crate) const NARROW_BITS: u32 = 4_000_000;
const LATE: Duration = Duration::from_millis(90);
const IN_A_ROW: u32 = 8;
const FIRST_WAIT: Duration = Duration::from_secs(10);
const LONGEST_WAIT: Duration = Duration::from_secs(60);
/// The way may change, so older ones are forgotten.
const REMEMBERED: Duration = Duration::from_secs(30);

pub(crate) struct NarrowLine {
    is_relay: bool,
    is_narrow: bool,
    /// Before `since`, and from then on.
    quickest: [Duration; 2],
    since: Option<Instant>,
    late_ones: u32,
    wait: Duration,
    changed: Option<Instant>,
}

impl NarrowLine {
    pub fn new(is_relay: bool) -> Self {
        Self {
            is_relay,
            is_narrow: false,
            quickest: [Duration::MAX; 2],
            since: None,
            late_ones: 0,
            wait: FIRST_WAIT,
            changed: None,
        }
    }

    pub fn bits_per_second(&self) -> u32 {
        match (self.is_relay, self.is_narrow) {
            (true, true) => NARROW_BITS,
            (true, false) => RELAY_BITS,
            (false, _) => MOST_BITS,
        }
    }

    /// A new picture was confirmed that long after it left.
    pub fn confirmed(&mut self, took: Duration, now: Instant) {
        if !self.is_relay {
            return;
        }
        if now.duration_since(*self.since.get_or_insert(now)) > REMEMBERED {
            (self.quickest, self.since) = ([self.quickest[1], Duration::MAX], Some(now));
        }
        self.quickest[1] = self.quickest[1].min(took);
        let quickest = self.quickest[0].min(self.quickest[1]);
        self.late_ones = if took - quickest > LATE {
            self.late_ones + 1
        } else {
            0
        };
        let ago = self.changed.map(|changed| now.duration_since(changed));
        if self.is_narrow {
            if ago.is_some_and(|ago| ago < self.wait) {
                return;
            }
        } else {
            if self.late_ones < IN_A_ROW {
                return;
            }
            // The last try was for nothing.
            let is_again = ago.is_some_and(|ago| ago < FIRST_WAIT);
            self.wait = if is_again {
                (self.wait * 2).min(LONGEST_WAIT)
            } else {
                FIRST_WAIT
            };
        }
        self.is_narrow = !self.is_narrow;
        (self.changed, self.late_ones) = (Some(now), 0);
    }
}

#[cfg(test)]
mod tests {
    use std::collections::VecDeque;

    use super::*;

    /// In pretend time, so how busy this computer is doesn't matter. Three pictures on the way at most, one after the other through the
    /// line and the viewer.
    struct Line {
        rule: NarrowLine,
        start: Instant,
        bits: f64,
        viewer: f64,
        encoder: f64,
        uneven: f64,
        /// No picture gets smaller than this, whatever the rate.
        smallest: f64,
        now: f64,
        free: f64,
        ready: f64,
        coming: VecDeque<(f64, f64)>,
        random: u64,
    }

    impl Line {
        fn new(is_relay: bool, bits: f64) -> Self {
            Self {
                rule: NarrowLine::new(is_relay),
                start: Instant::now(),
                bits,
                viewer: 0.0,
                encoder: 0.0,
                uneven: 0.0,
                smallest: 0.0,
                now: 0.0,
                free: 0.0,
                ready: 0.0,
                coming: VecDeque::new(),
                random: 1,
            }
        }

        fn stall(&mut self) -> f64 {
            self.random =
                (self.random.wrapping_mul(6364136223846793005)).wrapping_add(1442695040888963407);
            (self.random >> 40) as f64 / (1u64 << 24) as f64 * self.uneven
        }

        /// How many pictures left, and how often the step changed.
        fn run(&mut self, seconds: f64, bytes: Option<f64>) -> (u32, u32) {
            let (end, mut count, mut steps) = (self.now + seconds, 0, 0);
            while self.now < end {
                while let Some((at, left)) = self.coming.pop_front_if(|next| next.0 <= self.now) {
                    let before = self.rule.is_narrow;
                    let took = Duration::from_secs_f64(at - left);
                    (self.rule).confirmed(took, self.start + Duration::from_secs_f64(at));
                    steps += u32::from(self.rule.is_narrow != before);
                }
                if self.coming.len() < 3 && self.now >= self.ready {
                    let share = f64::from(self.rule.bits_per_second()) / 8.0 / 60.0;
                    let bytes = bytes.unwrap_or(share.max(self.smallest));
                    self.free = self.free.max(self.now) + bytes * 8.0 / self.bits;
                    let last = self.coming.back().map_or(0.0, |last| last.0);
                    let at = (self.free + 0.04 + self.stall()).max(last) + self.viewer;
                    self.coming.push_back((at, self.now));
                    (count, self.ready) = (count + 1, self.now + self.encoder);
                }
                self.now += 1.0 / 60.0;
            }
            (count, steps)
        }
    }

    /// Letters first, then a page moves.
    #[test]
    fn a_narrow_line_gets_smaller_pictures_within_seconds() {
        for bits in [5e6, 3e6, 2e6] {
            let mut line = Line::new(true, bits);
            line.run(2.0, Some(2_000.0));
            line.run(3.0, None);
            assert_eq!(line.rule.bits_per_second(), NARROW_BITS);
            // It tries the big ones again, and less and less often.
            let (count, steps) = line.run(300.0, None);
            assert!((8..=20).contains(&steps), "{steps}");
            assert!(count > 300 * 20, "{count}");
            line.bits = 60e6;
            line.run(65.0, None);
            assert_eq!(line.rule.bits_per_second(), RELAY_BITS);
            assert_eq!(line.run(120.0, None).1, 0);
        }
    }

    #[test]
    fn a_line_with_room_keeps_its_rate() {
        for (bits, smallest) in [(16e6, 0.0), (20e6, 0.0), (60e6, 0.0), (16e6, 80e3)] {
            let mut line = Line::new(true, bits);
            line.smallest = smallest;
            line.run(2.0, Some(2_000.0));
            assert_eq!(line.run(300.0, None).1, 0);
        }
    }

    #[test]
    fn a_slow_computer_or_uneven_wifi_keeps_it_too() {
        for (viewer, encoder, uneven) in [
            (0.03, 0.0, 0.0),
            (0.06, 0.0, 0.0),
            (0.0, 0.06, 0.0),
            (0.0, 0.0, 0.1),
        ] {
            let mut line = Line::new(true, 60e6);
            (line.viewer, line.encoder, line.uneven) = (viewer, encoder, uneven);
            line.run(2.0, Some(2_000.0));
            assert_eq!(line.run(300.0, None).1, 0, "{viewer} {encoder} {uneven}");
        }
    }

    /// It may take a very slow viewer for a narrow line, but not for good.
    #[test]
    fn after_a_very_slow_viewer_the_rate_comes_back() {
        let mut line = Line::new(true, 60e6);
        line.run(2.0, Some(2_000.0));
        line.viewer = 0.2;
        assert!(line.run(60.0, None).1 > 0);
        line.viewer = 0.0;
        line.run(65.0, None);
        assert_eq!(line.rule.bits_per_second(), RELAY_BITS);
    }

    #[test]
    fn at_home_it_never_changes() {
        for (bits, viewer) in [(300e6, 0.0), (300e6, 0.2), (2e6, 0.0), (2e6, 0.2)] {
            let mut line = Line::new(false, bits);
            line.viewer = viewer;
            assert_eq!(line.run(120.0, None).1, 0);
            assert_eq!(line.rule.bits_per_second(), MOST_BITS);
        }
    }

    /// The way got longer for good, and there is room.
    #[test]
    fn a_longer_way_is_forgotten() {
        let (mut rule, start) = (NarrowLine::new(true), Instant::now());
        for step in 0..18_000 {
            let took = Duration::from_millis(if step < 600 { 40 } else { 200 });
            rule.confirmed(took, start + step * Duration::from_micros(16_667));
        }
        assert_eq!(rule.bits_per_second(), RELAY_BITS);
    }
}
