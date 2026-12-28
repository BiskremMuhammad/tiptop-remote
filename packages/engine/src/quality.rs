//! How finely each picture is drawn, for an encoder that takes that from us instead of a limit in bits.
//!
//! Windows' own encoder saves up bits while nothing moves and spends them on a few huge pictures, whatever buffer it is given. Here every
//! picture gets its share and no more, and a still one becomes finer with each repeat.

use std::time::{Duration, Instant};

use crate::video::{MOST_BITS, RELAY_BITS};

/// The QP: smaller is finer, and at 51 it is coarsest. Small text looks the same as on the screen at the finest one.
const FINEST: i32 = 18;
const COARSEST: i32 = 51;
/// A new picture is never finer: nobody sees more while it moves, and it says nothing about how big the next one gets.
const FINEST_NEW: i32 = 30;
/// So many steps make a picture about half as big.
const HALF: f64 = 6.0;
/// The most that the next picture may be finer.
const FINER: i32 = 4;
/// A letter or a cursor takes less than this part of what a picture may take.
const SMALL: f64 = 1.0 / 8.0;
const PICTURES_A_SECOND: u32 = 60;

pub(crate) struct Quality {
    last: Option<Made>,
    /// The last that wasn't a repeat. Repeats are small, and say nothing about new ones.
    last_new: Option<Made>,
    /// How finely the whole screen is drawn, apart from small things that changed on it.
    screen: i32,
    share: f64,
    is_new: bool,
    qp: i32,
    asked: Option<Instant>,
}

#[derive(Clone, Copy)]
struct Made {
    qp: i32,
    bits: f64,
}

impl Quality {
    /// What the encoder is set up with.
    pub const FIRST: u32 = FINEST_NEW as u32;

    pub fn new() -> Self {
        Self {
            last: None,
            last_new: None,
            screen: COARSEST,
            share: 0.0,
            is_new: true,
            qp: Self::FIRST as i32,
            asked: None,
        }
    }

    /// For the next picture. `is_new`: not the same screen once more.
    pub fn next(&mut self, is_new: bool, bits_per_second: u32, now: Instant) -> u32 {
        let shortest = Duration::from_secs(1) / PICTURES_A_SECOND;
        // On a narrow line pictures come late, and must not get bigger for that: they would come later still.
        let is_narrow = is_new && bits_per_second < RELAY_BITS;
        let time = (self.asked.filter(|_| !is_narrow)).map_or(shortest, |asked| {
            now.saturating_duration_since(asked).max(shortest)
        });
        // Time that went by unused isn't saved up.
        let share = (f64::from(bits_per_second) * time.as_secs_f64())
            .min(f64::from(MOST_BITS) / f64::from(PICTURES_A_SECOND));
        let fits = |made: Made| made.qp + (HALF * (made.bits / share).log2()).round() as i32;
        self.qp = match (is_new, self.last, self.last_new) {
            // A new letter gets as fine as the screen around it with its first repeat.
            (false, Some(last), _) => fits(last)
                .clamp(last.qp.min(self.screen) - FINER, last.qp - 1)
                .max(FINEST),
            (_, _, Some(last)) => fits(last).max(last.qp - FINER).clamp(FINEST_NEW, COARSEST),
            _ => FINEST_NEW,
        };
        (self.is_new, self.asked, self.share) = (is_new, Some(now), share);
        self.qp as u32
    }

    /// How big it became.
    pub fn made(&mut self, bytes: usize) {
        let made = Made {
            qp: self.qp,
            bits: bytes.max(1) as f64 * 8.0,
        };
        self.last = Some(made);
        if self.is_new {
            self.last_new = Some(made);
        }
        if !self.is_new {
            self.screen = self.screen.min(made.qp);
        } else if made.bits >= self.share * SMALL {
            self.screen = made.qp;
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::VecDeque;

    use super::*;
    use crate::line::NARROW_BITS;

    /// A page of text that is another one each time: as big as the QP makes it.
    fn page(qp: u32) -> usize {
        (450_000.0 * 2f64.powf((30.0 - f64::from(qp)) / 7.0)) as usize
    }

    #[test]
    fn scrolling_after_a_rest_stays_small() {
        for bits in [RELAY_BITS, MOST_BITS] {
            let (mut quality, mut now) = (Quality::new(), Instant::now());
            quality.next(true, bits, now);
            quality.made(page(30));
            now += Duration::from_secs(60);
            for _ in 0..100 {
                let qp = quality.next(true, bits, now);
                assert!(page(qp) < 110_000, "{} at {qp}", page(qp));
                quality.made(page(qp));
                now += Duration::from_millis(33);
            }
        }
    }

    #[test]
    fn a_still_picture_becomes_as_fine_as_it_gets() {
        let (mut quality, mut now) = (Quality::new(), Instant::now());
        for _ in 0..10 {
            let qp = quality.next(true, MOST_BITS, now);
            quality.made(page(qp));
            now += Duration::from_millis(16);
        }
        let mut before = quality.qp as u32;
        for _ in 0..40 {
            let qp = quality.next(false, MOST_BITS, now);
            assert!(qp < before || qp == FINEST as u32);
            // Only what the last one left out.
            quality.made(page(qp) - page(before));
            before = qp;
            now += Duration::from_millis(16);
        }
        assert_eq!(before, FINEST as u32);
    }

    /// Scrolls, and then stands still for so many repeats.
    fn scrolled(repeats: u32) -> (Quality, Instant) {
        let (mut quality, mut now) = (Quality::new(), Instant::now());
        for number in 0..20 + repeats {
            let before = quality.qp as u32;
            let qp = quality.next(number < 20, RELAY_BITS, now);
            quality.made(if number < 20 {
                page(qp)
            } else {
                page(qp) - page(before)
            });
            now += Duration::from_millis(33);
        }
        (quality, now)
    }

    #[test]
    fn a_letter_after_a_scroll_is_clear_with_its_first_repeat() {
        let (mut quality, mut now) = scrolled(20);
        assert!(
            quality.next(true, RELAY_BITS, now) > 40,
            "it could be a page"
        );
        quality.made(100);
        now += Duration::from_millis(100);
        assert_eq!(quality.next(false, RELAY_BITS, now), FINEST as u32);
    }

    #[test]
    fn a_letter_on_a_coarse_page_does_not_bring_the_whole_page_at_once() {
        let (mut quality, mut now) = scrolled(0);
        let coarse = quality.qp;
        quality.next(true, RELAY_BITS, now);
        quality.made(100);
        now += Duration::from_millis(100);
        assert!(quality.next(false, RELAY_BITS, now) as i32 >= coarse - 2 * FINER);
    }

    #[test]
    fn a_letter_is_clear_and_the_next_scroll_costs_one_big_picture() {
        let (mut quality, mut now) = (Quality::new(), Instant::now());
        for _ in 0..20 {
            quality.next(true, RELAY_BITS, now);
            quality.made(2_000);
            now += Duration::from_millis(200);
        }
        let mut sizes = Vec::new();
        for _ in 0..5 {
            let qp = quality.next(true, RELAY_BITS, now);
            sizes.push(page(qp));
            quality.made(page(qp));
            now += Duration::from_millis(33);
        }
        assert_eq!(sizes[0], page(FINEST_NEW as u32));
        assert!(sizes[2..].iter().all(|size| *size < 110_000), "{sizes:?}");
    }

    /// Three pictures on the way at most, 40 ms there and back, 21 ms to make each. In pretend time.
    #[test]
    fn on_a_line_below_the_narrow_step_pictures_do_not_grow() {
        for bits in [3e6, 2e6] {
            let (mut quality, start) = (Quality::new(), Instant::now());
            let (mut now, mut free, mut count) = (0.0f64, 0.0f64, 0);
            let mut coming = VecDeque::from([0.0; 3]);
            while now < 30.0 {
                now = coming.pop_front().map_or(now, |at| now.max(at));
                let qp = quality.next(true, NARROW_BITS, start + Duration::from_secs_f64(now));
                let bytes = page(qp) / 4;
                quality.made(bytes);
                now += 0.021;
                free = free.max(now) + bytes as f64 * 8.0 / bits;
                coming.push_back(free + 0.04);
                count += 1;
            }
            assert!(count > 30 * 15, "{count} on {bits}");
        }
    }
}
