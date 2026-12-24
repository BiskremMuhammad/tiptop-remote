use std::{
    collections::VecDeque,
    time::{Duration, Instant},
};

/// How much may be on its way. Grows while confirmations come back quickly, and shrinks as soon as they start to queue up
/// behind each other, long before anybody notices it in the picture.
pub struct Pace {
    window: usize,
    /// Where each piece ends, and when it left.
    flights: VecDeque<(u64, Instant)>,
    best: Duration,
    slow_until: u64,
}

const LARGEST: usize = 4 << 20;

impl Default for Pace {
    fn default() -> Self {
        Self {
            window: 256 * 1024,
            flights: VecDeque::new(),
            best: Duration::from_secs(10),
            slow_until: 0,
        }
    }
}

impl Pace {
    pub fn window(&self) -> usize {
        self.window
    }

    pub fn left(&mut self, end: u64, now: Instant) {
        self.flights.push_back((end, now));
    }

    pub fn confirmed(&mut self, bytes: u64, now: Instant) {
        let newest = self.flights.back().map_or(0, |flight| flight.0);
        let mut last = None;
        while let Some(flight) = self.flights.pop_front_if(|flight| flight.0 <= bytes) {
            last = Some(flight.1);
        }
        let Some(took) = last.map(|left| now.saturating_duration_since(left)) else {
            return;
        };
        self.best = self.best.min(took);
        if took <= self.best + Duration::from_millis(40) {
            self.window = LARGEST.min(self.window + super::PIECE);
        } else if bytes >= self.slow_until {
            // Once for everything that was already on its way.
            self.window = super::PIECE.max(self.window / 2);
            self.slow_until = newest;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn follows_the_line() {
        let (mut pace, mut now, mut sent) = (Pace::default(), Instant::now(), 0);
        let mut round = |pace: &mut Pace, delay: u64| {
            sent += 65_536;
            pace.left(sent, now);
            now += Duration::from_millis(delay);
            pace.confirmed(sent, now);
        };
        (0..100).for_each(|_| round(&mut pace, 5));
        assert_eq!(pace.window(), LARGEST);
        (0..3).for_each(|_| round(&mut pace, 200));
        assert_eq!(pace.window(), LARGEST / 8);
        (0..20).for_each(|_| round(&mut pace, 200));
        assert_eq!(pace.window(), crate::files::PIECE);
        round(&mut pace, 30);
        assert!(pace.window() > crate::files::PIECE);
    }
}
