//! Fits the picture to the line: how many may be on the way, and how big they are. Nothing else decides this.
//!
//! The same rules and numbers as `LineFit.swift` in RemoteKit. Change both together.

/// It only knows when a picture left and when the viewer confirmed it. Times are in seconds and come from outside, so a test can run
/// it on a pretend line.
///
/// - A confirmation is late when it took 40 ms longer than the quickest one lately.
/// - Late: at once back to three on the way. If it isn't just a hiccup, they also get smaller, down to what got through.
/// - Smaller pictures are a try. If they don't get through faster, the line wasn't full: the viewer is slow, or the line uneven. Then
///   the size comes back, and that much lateness is allowed. Every ten seconds a few smaller ones ask whether it is still so.
/// - On time: one more on the way, up to what the round trip needs for 60 a second. Bigger pictures too, but slowly.
///
/// On a short, clean line it stays at three pictures and the highest rate, and nothing here changes anything.
pub(crate) struct LineFit {
    pictures: usize,
    bits_per_second: f64,
    most_bits: f64,
    flights: Vec<Flight>,
    /// In bytes.
    on_the_way: usize,
    quickest: Quickest,
    /// How big pictures have been lately, in bytes.
    usual_size: f64,
    /// Late pictures up to this one are one and the same event.
    warned: Option<u32>,
    /// Late rounds in a row, with nothing on time in between.
    late_rounds: u32,
    late_in_a_row: u32,
    last_confirmed: f64,
    last_cut: f64,
    last_growth: f64,
    /// The rate at which the line last had enough. Close to it, growing gets much slower, so the size doesn't swing.
    enough: f64,
    /// Of the late ones in a row.
    late_ones: Sum,
    trial: Option<Trial>,
    last_trial: f64,
    /// What every picture takes, however small, when the viewer is slow. And what they take now.
    each: f64,
    pace: f64,
    /// How late even small ones came: an uneven line. That much is no reason to make them smaller.
    loose: f64,
    /// The round trip of the empty line.
    empty: f64,
}

/// Pictures, and how long each kept the others waiting.
#[derive(Clone, Copy, Default)]
struct Sum {
    count: u32,
    bits: f64,
    time: f64,
}

/// Pictures of another size than before: does that change how fast they get through?
struct Trial {
    /// The rate to keep if it doesn't, and the one if it does.
    otherwise: f64,
    back: Option<f64>,
    /// Nothing is late, it only asks whether the viewer is still the slow one.
    is_check: bool,
    before: Sum,
    /// Only those that left after this one count.
    since: u32,
    now: Sum,
    /// How late the latest of them was.
    latest: f64,
}

struct Flight {
    number: u32,
    bytes: usize,
    left: f64,
    /// Everything that was on the way when it left, itself included.
    on_the_way: usize,
    /// How many that was.
    count: usize,
    is_repeat: bool,
}

/// The quickest confirmation in this stretch of ten seconds and in the one before: a line can change for good.
struct Quickest {
    now: f64,
    before: f64,
    since: f64,
}

/// The most that pictures take, in bits a second.
pub const MOST_BITS: u32 = 40_000_000;
/// The server passes on 20 Mbit/s each way and slows down what is above. This leaves room for everything that isn't a picture.
pub const RELAY_BITS: u32 = 16_000_000;
const HIGHEST: f64 = MOST_BITS as f64;
const LOWEST: f64 = 2_000_000.0;
const LATE_AFTER: f64 = 0.04;
/// So many pictures show whether their size matters.
const TRIED: u32 = 8;
/// When they take this much longer than the slow viewer did, it isn't only the viewer any more.
const WORSE: f64 = 1.25;
/// Seconds until the next try, when even the smallest are late.
const AGAIN: f64 = 5.0;
/// Lines more uneven than this are rare, and allowing more would hide a full one.
const LOOSEST: f64 = 0.1;

impl LineFit {
    pub const FEWEST: usize = 3;
    /// More than six gives a little more at 160 ms, but when the line suddenly gets narrow they are all in the way.
    /// PROTOCOL.md promises viewers this number.
    pub const MOST: usize = 6;

    /// `round_trip`: of the empty line. Without it, one that is full from the first picture on would look as if it were always that
    /// slow.
    pub fn new(most_bits: u32, round_trip: Option<f64>) -> Self {
        let most_bits = f64::from(most_bits.min(MOST_BITS));
        Self {
            pictures: Self::FEWEST,
            bits_per_second: most_bits,
            most_bits,
            flights: Vec::new(),
            on_the_way: 0,
            quickest: Quickest {
                now: round_trip.unwrap_or(f64::INFINITY),
                before: f64::INFINITY,
                since: 0.0,
            },
            usual_size: 0.0,
            warned: None,
            late_rounds: 0,
            late_in_a_row: 0,
            last_confirmed: 0.0,
            last_cut: f64::NEG_INFINITY,
            last_growth: 0.0,
            enough: f64::INFINITY,
            late_ones: Sum::default(),
            trial: None,
            last_trial: f64::NEG_INFINITY,
            each: 0.0,
            pace: 0.0,
            loose: 0.0,
            empty: round_trip.unwrap_or_default(),
        }
    }

    /// How many may be on the way.
    pub fn pictures(&self) -> usize {
        self.pictures
    }

    pub fn bits_per_second(&self) -> u32 {
        self.bits_per_second as u32
    }

    fn is_relay(&self) -> bool {
        self.most_bits < HIGHEST
    }

    // MARK: Standing still

    /// A repeated picture adds what was left out while things moved. On a tight line each adds very little, about 1 KB, and only after
    /// this many small text is as sharp as at home.
    pub fn most_repeats(&self) -> u32 {
        if self.bits_per_second < self.most_bits {
            300
        } else {
            90
        }
    }

    /// More than usual, because nothing else needs the line now. Below 20 Mbit/s the encoder adds so little to a still picture that
    /// small text takes twice as long to get sharp.
    pub fn repeat_bits(&self) -> u32 {
        (self.bits_per_second * 2.5).clamp(20_000_000.0, HIGHEST) as u32
    }

    /// Always leaves a place for a picture with something new.
    pub fn repeats_on_the_way(&self) -> usize {
        self.pictures - 1
    }

    // MARK: The line

    pub fn sent(&mut self, number: u32, bytes: usize, is_repeat: bool, now: f64) {
        self.on_the_way += bytes;
        self.flights.push(Flight {
            number,
            bytes,
            left: now,
            on_the_way: self.on_the_way,
            count: self.flights.len() + 1,
            is_repeat,
        });
    }

    pub fn confirmed(&mut self, number: u32, now: f64) {
        let Some(index) = self.flights.iter().position(|one| one.number == number) else {
            return;
        };
        let flight = self.flights.remove(index);
        self.on_the_way -= flight.bytes;
        if !flight.is_repeat {
            self.usual_size += (flight.bytes as f64 - self.usual_size) / 8.0;
        }

        let (took, gap) = (now - flight.left, now - self.last_confirmed);
        let before = std::mem::replace(&mut self.last_confirmed, now);
        if now - self.quickest.since > 10.0 {
            self.quickest = Quickest {
                now: f64::INFINITY,
                before: self.quickest.now,
                since: now,
            };
        }
        self.quickest.now = self.quickest.now.min(took);
        let usual = self.quickest.now.min(self.quickest.before);
        let extra = took - usual;
        // The handshake may have had bad luck.
        self.empty = self.empty.min(took);
        // Since the one before it was through, or since it could be there itself.
        let alone = (now - before.max(flight.left + self.empty)).max(0.0);
        if flight.count > 1 {
            self.pace += (alone - self.pace) / 8.0;
            // No longer true: the viewer got quicker, or now the line is slow too.
            if !(self.each * 0.5..=self.each * WORSE).contains(&self.pace) {
                self.each = 0.0;
            }
        }
        // At a slow viewer they wait for each other.
        let waits = self.empty + self.each.min(self.pace) * flight.count as f64 - usual;
        // A big picture may take longer, as long as a line of the current rate needs for it.
        let allowed = LATE_AFTER
            + (bits(flight.bytes) / self.bits_per_second).min(0.02)
            + if self.each > 0.0 {
                waits.max(self.loose)
            } else {
                self.loose
            };
        if !flight.is_repeat {
            self.late_ones.add(flight.bytes, alone);
            self.tried(&flight, alone, extra, now);
            self.check(now);
        }
        if extra > allowed {
            self.late(&flight, extra, gap, now);
        } else {
            self.on_time(usual, now);
        }
    }

    /// What 60 pictures a second would take. Not what really passed: on a long way fewer pictures arrive, and that is no reason to
    /// stay small.
    fn used(&self) -> f64 {
        self.usual_size * 8.0 * 60.0
    }

    fn late(&mut self, flight: &Flight, extra: f64, gap: f64, now: f64) {
        self.pictures = Self::FEWEST;
        self.late_in_a_row += 1;
        // The third in a row, and it came slower than its size allows: a full line. After a hiccup they come all at once.
        let is_full = self.is_relay()
            && self.late_in_a_row >= 3
            && gap * self.bits_per_second > bits(flight.bytes);
        // Repeats are bigger than the rate on purpose, so a late one says nothing about it.
        if flight.is_repeat {
            return;
        }
        let is_known = self.warned.is_some_and(|warned| flight.number <= warned);
        if is_known && !(is_full && self.late_rounds == 1) {
            return;
        }
        self.warned = Some(self.flights.last().map_or(flight.number, |one| one.number));
        self.late_rounds += if is_full { 2 } else { 1 };
        // A hiccup or an uneven line makes some pictures late, a full one makes all of them late. So a relay needs a second round with
        // nothing on time in between, and a direct line a third: a busy computer alone must not cost sharpness there.
        if self.late_rounds < if self.is_relay() { 2 } else { 3 } {
            return;
        }
        // These two end by themselves, after a few pictures.
        let is_short = |trial: &Trial| trial.is_check || trial.back.is_some();
        if self.trial.as_ref().is_some_and(is_short) {
            return;
        }
        // About as small as it gets, and still late. Maybe that is no use.
        if self.bits_per_second <= LOWEST * 1.25 {
            // The way down is a try too. It had its time when it ended here a while ago.
            let is_free = self.trial.is_none() || now - self.last_cut > 2.0;
            if now - self.last_trial > AGAIN && is_free {
                self.trial = None;
                self.last_trial = now;
                // Much bigger: with a lot on the screen the encoder can't make them as small as the lowest rate asks.
                self.bits_per_second = LOWEST * 3.0;
                self.try_from(LOWEST * 3.0, Some(LOWEST));
            }
            return;
        }
        // Less than one picture's share was on the way, so it wasn't our pictures that filled the line. Smaller ones wouldn't help.
        if bits(flight.on_the_way) <= self.bits_per_second / 60.0 {
            return;
        }
        // What was on the way, and how long the line needed for it.
        let mut fits = bits(flight.on_the_way) / extra * 0.8;
        // That can be too hopeful. If the pictures really use the rate, a step down is right in any case.
        if self.used() > self.bits_per_second / 2.0 {
            fits = fits.min(self.bits_per_second * 0.85);
        }
        if fits >= self.bits_per_second {
            return;
        }
        self.last_cut = now;
        self.enough = self.bits_per_second;
        self.try_from(self.bits_per_second, None);
        self.bits_per_second = fits.max(LOWEST);
    }

    /// A try that goes on keeps what was before its first step.
    fn try_from(&mut self, otherwise: f64, back: Option<f64>) {
        let before = self.late_ones;
        let trial = self.trial.get_or_insert(Trial {
            otherwise,
            back,
            is_check: false,
            before,
            since: 0,
            now: Sum::default(),
            latest: 0.0,
        });
        trial.since = self.warned.unwrap_or_default();
        trial.now = Sum::default();
        trial.latest = 0.0;
    }

    fn tried(&mut self, flight: &Flight, alone: f64, extra: f64, now: f64) {
        let Some(trial) = &mut self.trial else {
            return;
        };
        if flight.number <= trial.since {
            return;
        }
        trial.now.add(flight.bytes, alone);
        trial.latest = trial.latest.max(extra);
        if trial.now.count < TRIED {
            return;
        }
        let size = (trial.now.each_bits() / trial.before.each_bits()).ln();
        if size.abs() < 0.25 {
            trial.now = Sum::default();
            if trial.is_check {
                self.bits_per_second = trial.otherwise;
                self.trial = None;
            }
            return;
        }
        let time = (trial.now.each_time() / trial.before.each_time()).ln();
        // On a full line half the size takes half the time.
        if time / size < 0.5 {
            // If the bigger ones did take longer, the line can't carry all of it either.
            let part = (trial.now.each_time() / trial.before.each_time()).min(1.0);
            self.bits_per_second = self.bits_per_second.max(trial.otherwise * part);
            self.each = trial.now.each_time();
            self.pace = self.each;
            self.loose = trial.latest.min(LOOSEST);
            self.enough = f64::INFINITY;
            self.late_rounds = 0;
            self.last_trial = now;
            self.warned = Some(self.flights.last().map_or(flight.number, |one| one.number));
        } else {
            (self.each, self.loose) = (0.0, 0.0);
            if let Some(back) = trial.back {
                self.bits_per_second = back;
                self.last_cut = now;
            }
        }
        self.trial = None;
    }

    /// A narrow line can hide behind a viewer that was slow. A few pictures that are a little smaller show it.
    fn check(&mut self, now: f64) {
        let uses_it = self.used() > self.bits_per_second / 2.0;
        if (self.each == 0.0 && self.loose == 0.0)
            || self.trial.is_some()
            || now - self.last_trial < 10.0
            || !uses_it
        {
            return;
        }
        self.trial = Some(Trial {
            otherwise: self.bits_per_second,
            back: None,
            is_check: true,
            before: Sum {
                count: 1,
                bits: self.usual_size * 8.0,
                time: self.pace,
            },
            since: self.flights.last().map_or(0, |one| one.number),
            now: Sum::default(),
            latest: 0.0,
        });
        (self.last_trial, self.last_cut) = (now, now);
        self.bits_per_second = (self.bits_per_second * 0.6).max(LOWEST);
    }

    fn on_time(&mut self, usual: f64, now: f64) {
        (self.late_rounds, self.late_in_a_row) = (0, 0);
        self.late_ones = Sum::default();
        // Three are enough for 60 a second when the round trip is short. Else one is being made, one is being shown, the rest travel.
        // Measured on pretend lines: at 30 ms a relay gains from more than three. A direct line doesn't, and with losses it only waits
        // longer.
        let short = if self.is_relay() { 0.03 } else { 0.035 };
        let needed = if self.each > 0.0 {
            // More of them would only wait at the viewer.
            (self.empty / self.each.max(1.0 / 60.0)).ceil() as usize + 2
        } else if usual < short {
            Self::FEWEST
        } else {
            (usual * 60.0).ceil() as usize + 2
        };
        if self.pictures < needed.min(Self::MOST) {
            self.pictures += 1;
        }
        let is_early = now - self.last_cut <= 1.0 || now - self.last_growth <= 0.25;
        if self.bits_per_second >= self.most_bits || is_early {
            return;
        }
        self.last_growth = now;
        // Small pictures prove little about what bigger ones would do.
        if self.used() <= self.bits_per_second / 4.0 {
            return;
        }
        let is_close = (self.enough * 0.85..=self.enough * 1.2).contains(&self.bits_per_second);
        let step = if is_close { 1.02 } else { 1.08 };
        self.bits_per_second = (self.bits_per_second * step).min(self.most_bits);
        // Almost as big as before, and on time: nothing left to find out.
        if self
            .trial
            .as_ref()
            .is_some_and(|trial| self.bits_per_second > trial.otherwise * 0.8)
        {
            self.trial = None;
        }
    }
}

impl Sum {
    fn add(&mut self, bytes: usize, time: f64) {
        self.count += 1;
        self.bits += bits(bytes);
        self.time += time;
    }

    fn each_bits(&self) -> f64 {
        self.bits.max(1.0) / f64::from(self.count.max(1))
    }

    fn each_time(&self) -> f64 {
        self.time.max(1e-6) / f64::from(self.count.max(1))
    }
}

fn bits(bytes: usize) -> f64 {
    bytes as f64 * 8.0
}

/// The same lines and the same limits as in `LineFitTests.swift`.
#[cfg(test)]
mod tests {
    use std::collections::VecDeque;

    use super::*;

    /// 60 pictures a second over a line with a queue in front of it, in pretend time.
    struct Line {
        fit: LineFit,
        round_trip: f64,
        bits: f64,
        now: f64,
        free: f64,
        number: u32,
        coming: VecDeque<(f64, u32)>,
        longest: f64,
        /// Of each picture, if not as big as the rate allows.
        size: Option<usize>,
        /// How long the viewer needs for each, however small.
        viewer: f64,
    }

    impl Line {
        fn new(most_bits: u32, known: Option<f64>, round_trip: f64, bits: f64) -> Self {
            Self {
                fit: LineFit::new(most_bits, known),
                round_trip,
                bits,
                now: 0.0,
                free: 0.0,
                number: 0,
                coming: VecDeque::new(),
                longest: 0.0,
                size: None,
                viewer: 0.0,
            }
        }

        fn relay(round_trip: f64, bits: f64) -> Self {
            Self::new(RELAY_BITS, Some(round_trip), round_trip, bits)
        }

        fn run(&mut self, seconds: f64) {
            self.run_with(seconds, |_| 0.0);
        }

        /// `stall`: how much longer everything takes that is sent at this moment.
        fn run_with(&mut self, seconds: f64, mut stall: impl FnMut(f64) -> f64) {
            let end = self.now + seconds;
            self.longest = 0.0;
            while self.now < end {
                while let Some((at, number)) = self.coming.pop_front_if(|next| next.0 <= self.now) {
                    self.fit.confirmed(number, at);
                }
                if self.coming.len() < self.fit.pictures() {
                    self.number += 1;
                    let share = self.fit.bits_per_second() as usize / 8 / 60;
                    let bytes = self.size.unwrap_or(share);
                    self.free = self.free.max(self.now) + bits(bytes) / self.bits;
                    let last = self.coming.back().map_or(0.0, |last| last.0);
                    let at =
                        (self.free + self.round_trip + stall(self.now)).max(last) + self.viewer;
                    self.fit.sent(self.number, bytes, false, self.now);
                    self.coming.push_back((at, self.number));
                    self.longest = self.longest.max(at - self.now);
                }
                self.now += 1.0 / 60.0;
            }
        }

        fn rate(&self) -> u32 {
            self.fit.bits_per_second()
        }
    }

    /// The same numbers every time, from 0 up to 1.
    struct Pretend(u64);

    impl Pretend {
        fn next(&mut self) -> f64 {
            self.0 = (self.0.wrapping_mul(6_364_136_223_846_793_005))
                .wrapping_add(1_442_695_040_888_963_407);
            let mut x = self.0;
            x = (x ^ (x >> 33)).wrapping_mul(0xff51_afd7_ed55_8ccd);
            ((x ^ (x >> 33)) >> 11) as f64 / (1_u64 << 53) as f64
        }
    }

    #[test]
    fn at_home_nothing_changes() {
        for round_trip in [0.002, 0.01, 0.016] {
            let mut line = Line::new(MOST_BITS, None, round_trip, 300e6);
            for _ in 0..200 {
                line.run(0.1);
                assert!(line.fit.pictures() == 3 && line.rate() == MOST_BITS);
                assert_eq!(line.fit.repeat_bits(), MOST_BITS);
                assert_eq!(line.fit.most_repeats(), 90);
            }
        }
    }

    /// Wi-Fi stops for a tenth of a second now and then. Or the computer is so busy that two rounds in a row are late.
    #[test]
    fn a_hiccup_or_a_busy_computer_at_home_changes_nothing() {
        for (known, every, long, stall) in [(None, 2.0, 0.02, 0.1), (Some(0.004), 1.0, 0.09, 0.06)]
        {
            let mut line = Line::new(MOST_BITS, known, 0.005, 300e6);
            line.run_with(60.0, |now| if now % every < long { stall } else { 0.0 });
            assert_eq!(line.rate(), MOST_BITS);
        }
    }

    #[test]
    fn a_long_clean_line_gets_more_on_the_way() {
        for round_trip in [0.08, 0.3] {
            let mut line = Line::new(MOST_BITS, None, round_trip, 50e6);
            line.run(5.0);
            assert_eq!(line.fit.pictures(), 6, "what PROTOCOL.md promises");
        }
        let mut line = Line::new(MOST_BITS, None, 0.08, 50e6);
        line.run(5.0);
        assert_eq!(line.rate(), MOST_BITS);
    }

    /// Losses would make a fourth picture wait, and a clean direct line doesn't need it. On a relay it helps.
    #[test]
    fn at_thirty_milliseconds_only_a_relay_gets_more_than_three() {
        let mut direct = Line::new(MOST_BITS, None, 0.03, 300e6);
        let mut relay = Line::new(RELAY_BITS, None, 0.03, 50e6);
        direct.run(5.0);
        relay.run(5.0);
        assert!(direct.fit.pictures() == 3 && relay.fit.pictures() > 3);
    }

    #[test]
    fn a_narrow_line_gets_smaller_pictures_at_once_and_bigger_ones_slowly() {
        let mut line = Line::new(RELAY_BITS, None, 0.08, 50e6);
        line.run(5.0);
        assert_eq!(line.rate(), RELAY_BITS);
        line.bits = 5e6;
        line.run(1.0);
        assert!(line.rate() <= 9_000_000, "{}", line.rate());
        line.run(2.0);
        assert!(line.rate() <= 8_000_000, "{}", line.rate());
        // It then stays a little above what the line carries. That costs some pictures a second. What must not happen is a growing delay.
        for _ in 0..10 {
            line.run(3.0);
            assert!(line.longest < 0.2 && line.rate() < 10_000_000);
        }
        line.bits = 50e6;
        line.run(2.0);
        assert!(line.rate() < RELAY_BITS);
        line.run(28.0);
        assert_eq!(line.rate(), RELAY_BITS);
    }

    /// Full from the first picture on, so it is never seen empty. Only the handshake knows how quick it can be.
    #[test]
    fn a_line_that_is_narrow_from_the_start() {
        let mut line = Line::relay(0.04, 5e6);
        line.run(4.0);
        assert!(line.rate() < 7_000_000, "{}", line.rate());
        line.run(5.0);
        assert!(line.longest < 0.25, "{}", line.longest);
    }

    #[test]
    fn the_size_settles_instead_of_swinging() {
        let mut line = Line::new(RELAY_BITS, None, 0.04, 8e6);
        line.run(20.0);
        let mut rates = Vec::new();
        for _ in 0..400 {
            line.run(0.1);
            rates.push(line.rate());
        }
        // It touches the limit now and then to notice when the line gets better, in small steps.
        let (least, most) = (*rates.iter().min().unwrap(), *rates.iter().max().unwrap());
        assert!(f64::from(most) < f64::from(least) * 1.35 && most < 13_000_000);
        let cuts = rates.windows(2).filter(|two| two[1] < two[0]).count();
        assert!(cuts < 25, "{cuts} in 40 seconds");
    }

    /// While typing, pictures are tiny. One stop of 150 ms says nothing about what the line can carry.
    #[test]
    fn a_hiccup_on_a_relay_costs_nothing() {
        for size in [Some(3_000), None] {
            let mut line = Line::relay(0.06, 50e6);
            line.size = size;
            for _ in 0..300 {
                // Everything sent during the stop arrives right after it.
                line.run_with(0.1, |now| (0.15 - (now + 0.06) % 5.0).max(0.0));
                assert_eq!(line.rate(), RELAY_BITS);
            }
        }
    }

    /// The way itself got 100 ms longer while only a cursor blinks. Smaller pictures wouldn't make it shorter.
    #[test]
    fn a_longer_way_does_not_shrink_small_pictures() {
        let mut line = Line::relay(0.06, 50e6);
        line.size = Some(2_000);
        line.run(5.0);
        line.round_trip = 0.16;
        line.run(5.0);
        assert_eq!(line.rate(), RELAY_BITS);
    }

    /// Up to 30 ms more each way, as on a mobile network. In order, because it is one connection.
    #[test]
    fn an_uneven_line_keeps_its_rate() {
        let (mut random, mut line) = (Pretend(1), Line::relay(0.06, 50e6));
        let mut rates = Vec::new();
        for _ in 0..300 {
            line.run_with(0.1, |_| (random.next() + random.next()) * 0.03);
            rates.push(u64::from(line.rate()));
        }
        let average = rates.iter().sum::<u64>() / rates.len() as u64;
        assert!(average > 14_000_000, "{average}");
        assert!(rates.iter().all(|rate| *rate > 8_000_000));
    }

    /// And when it really gets narrow, being uneven is no excuse.
    #[test]
    fn an_uneven_line_that_gets_narrow() {
        let (mut random, mut line) = (Pretend(1), Line::relay(0.06, 50e6));
        line.run_with(5.0, |_| random.next() * 0.06);
        line.bits = 5e6;
        line.run_with(3.0, |_| random.next() * 0.06);
        assert!(line.rate() < 7_000_000, "{}", line.rate());
        line.run_with(10.0, |_| random.next() * 0.06);
        assert!(line.longest < 0.32, "{}", line.longest);
    }

    /// Few pictures arrive in a second on a long way. The rate must come back all the same.
    #[test]
    fn a_long_line_recovers() {
        for round_trip in [0.3, 0.4] {
            let mut line = Line::relay(round_trip, 3e6);
            line.run(10.0);
            assert!(line.rate() < 8_000_000, "{}", line.rate());
            line.bits = 50e6;
            line.run(45.0);
            assert_eq!(line.rate(), RELAY_BITS);
        }
    }

    /// Text has to be sharp once nothing moves, on every line.
    #[test]
    fn a_still_picture_gets_more_than_a_moving_one() {
        let mut line = Line::relay(0.04, 2e6);
        assert_eq!(line.fit.repeat_bits(), MOST_BITS);
        assert_eq!(line.fit.most_repeats(), 90);
        line.run(10.0);
        assert!(line.rate() < 5_000_000, "{}", line.rate());
        assert_eq!(line.fit.repeat_bits(), 20_000_000);
        assert_eq!(line.fit.most_repeats(), 300);
        assert_eq!(line.fit.repeats_on_the_way(), line.fit.pictures() - 1);
        // They are bigger than the line allows on purpose. That they are late must not make moving pictures even smaller.
        let (before, now) = (line.rate(), line.now);
        for number in 0..50 {
            let at = now + f64::from(number) / 60.0;
            line.fit.sent(10_000 + number, 40_000, true, at);
            line.fit.confirmed(10_000 + number, at + 0.5);
        }
        assert_eq!(line.rate(), before);
    }

    /// Pictures wait at the viewer then, whatever their size, so smaller ones are no use.
    #[test]
    fn a_slow_viewer_is_no_narrow_line() {
        for most in [RELAY_BITS, MOST_BITS] {
            for round_trip in [0.03, 0.08] {
                for (viewer, uneven) in [
                    (0.03, 0.0),
                    (0.03, 0.06),
                    (0.06, 0.0),
                    (0.06, 0.06),
                    (0.1, 0.06),
                ] {
                    let mut line = Line::new(most, Some(round_trip), round_trip, 60e6);
                    let mut random = Pretend(1);
                    line.viewer = viewer;
                    line.run_with(4.0, |_| random.next() * uneven);
                    let (mut small, mut stretch, mut longest, mut delay) = (0, 0, 0, 0.0_f64);
                    for _ in 0..1200 {
                        line.run_with(0.1, |_| random.next() * uneven);
                        stretch = if line.rate() < most / 5 * 3 {
                            stretch + 1
                        } else {
                            0
                        };
                        small += u32::from(stretch > 0);
                        longest = longest.max(stretch);
                        delay = delay.max(line.longest);
                    }
                    // Once in minutes an uneven line may cost a moment.
                    assert!(
                        small <= 12 && longest <= 10,
                        "{small}, {longest} at {viewer}, {uneven}"
                    );
                    assert!(delay < 0.32, "{delay} at {viewer}, {uneven}");
                }
            }
        }
    }

    #[test]
    fn a_viewer_becomes_slow_and_then_the_line_narrow() {
        let mut line = Line::relay(0.03, 60e6);
        line.run(20.0);
        line.viewer = 0.06;
        line.run(4.0);
        assert_eq!(line.rate(), RELAY_BITS);
        line.run(20.0);
        assert!(line.rate() >= RELAY_BITS / 5 * 3);
        (line.viewer, line.bits) = (0.0, 5e6);
        line.run(14.0);
        assert!(line.rate() < 10_000_000, "{}", line.rate());
        line.run(10.0);
        assert!(line.longest < 0.25, "{}", line.longest);
    }

    /// Small already, and then the viewer gets slow too. That must not keep them small once the line has room again.
    #[test]
    fn a_narrow_line_gets_better_while_the_viewer_is_slow() {
        for viewer in [0.03, 0.06, 0.1] {
            let mut line = Line::relay(0.03, 2e6);
            line.run(10.0);
            line.viewer = viewer;
            line.run(10.0);
            line.bits = 60e6;
            line.run(30.0);
            assert!(
                line.rate() >= RELAY_BITS / 5 * 3,
                "{} at {viewer}",
                line.rate()
            );
        }
    }

    /// Up to 120 ms more, as on bad Wi-Fi. There was room all the time.
    #[test]
    fn a_very_uneven_line_with_room_keeps_its_rate() {
        for most in [RELAY_BITS, MOST_BITS] {
            // The handshake may be the unlucky one.
            for (uneven, known) in [(0.09, 0.03), (0.12, 0.03), (0.12, 0.15)] {
                let mut small = 0;
                for seed in 1..=6 {
                    let (mut random, mut line) =
                        (Pretend(seed), Line::new(most, Some(known), 0.03, 60e6));
                    line.run_with(4.0, |_| random.next() * uneven);
                    for _ in 0..1200 {
                        line.run_with(0.1, |_| random.next() * uneven);
                        small += u32::from(line.rate() < most / 5 * 3);
                    }
                }
                // Before the tries it was nearly all of them.
                assert!(small < 7200 / 7, "{small} of 7200 at {uneven}");
            }
        }
    }
}
