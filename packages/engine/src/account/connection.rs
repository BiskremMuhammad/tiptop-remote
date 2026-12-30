//! Staying connected to the server, and hearing about changes.

use std::{sync::Arc, time::Duration};

use futures_util::{SinkExt, StreamExt};
use hyper::Method;
use serde_json::json;
use tokio::time::{Instant, MissedTickBehavior, interval, sleep, sleep_until, timeout};
use tokio_tungstenite::tungstenite::Message;

use super::{
    ANSWER_WITHIN, AccountPhase, AccountProblem, Connection, Fault, Inner, LOOK_AGAIN, LOOK_ANYWAY,
    PING_EVERY, RelayStream, SLOWEST_RETRY, State, now, random, relay,
    wire::{Devices, Hint, Standing},
};

/// How long the next look waits by itself after this many refused ones in a row. A hint from the server never waits.
fn pause_after(refusals: u32) -> Duration {
    match refusals {
        0 => Duration::ZERO,
        _ => (LOOK_AGAIN * 2u32.saturating_pow(refusals.min(5))).min(SLOWEST_RETRY),
    }
}

impl State {
    /// Whether the wait after the last refused look is over.
    fn may_look(&self) -> bool {
        (self.refused_at).is_none_or(|at| at.elapsed() >= pause_after(self.refused_looks))
    }
}

impl Inner {
    pub(super) fn connect(self: &Arc<Self>, state: &mut State) {
        if state.is_paused || state.connection.is_some() {
            return;
        }
        state.visit += 1;
        let (era, visit) = (state.era, state.visit);
        let stay = self.runtime.spawn(self.clone().stay_connected(era, visit));
        let sync = self.runtime.spawn(self.clone().stay_in_sync(era));
        state.connection = Some(Connection([stay.abort_handle(), sync.abort_handle()]));
    }

    pub(super) async fn stay_connected(self: Arc<Self>, era: u64, visit: u64) {
        let mut delay = Duration::from_secs(1);
        loop {
            if self.stay(era, visit, &mut delay).await == Err(Fault::NOT_ON_ACCOUNT) {
                self.fail(era, Fault::NOT_ON_ACCOUNT);
                return;
            }
            if self.connected(era, visit, false).is_err() {
                return;
            }
            // Spread out, so that a restarted server isn't hit by everyone at once.
            let spread = random::<1>().map_or(1.0, |[byte]| 0.7 + f64::from(byte) / 255.0 * 0.6);
            sleep(delay.mul_f64(spread)).await;
            delay = (delay * 2).min(SLOWEST_RETRY);
        }
    }

    pub(super) fn connected(&self, era: u64, visit: u64, is_connected: bool) -> Result<(), Fault> {
        self.change(era, |state| {
            if state.visit != visit {
                return Err(Fault::Outdated);
            }
            state.is_connected = is_connected;
            Ok(())
        })
    }

    /// One connection from beginning to end.
    pub(super) async fn stay(
        self: &Arc<Self>,
        era: u64,
        visit: u64,
        delay: &mut Duration,
    ) -> Result<(), Fault> {
        self.check_standing(era).await?;
        let mut socket = self.server.socket("live").await?;
        let mut hosting = self.hosting.subscribe();
        hosting.mark_changed();
        let mut pings = interval(PING_EVERY);
        pings.set_missed_tick_behavior(MissedTickBehavior::Delay);
        let mut looks = interval(LOOK_AGAIN);
        looks.set_missed_tick_behavior(MissedTickBehavior::Delay);
        let (mut greeted, mut looked) = (false, Instant::now());
        let mut answer_by: Option<Instant> = None;
        loop {
            let say = tokio::select! {
                message = socket.next() => {
                    match message {
                        Some(Ok(Message::Text(text))) => self.hear(era, &text),
                        Some(Ok(Message::Pong(_))) => {
                            answer_by = None;
                            if !greeted {
                                greeted = true;
                                *delay = Duration::from_secs(1);
                                self.connected(era, visit, true)?;
                                self.wake.notify_one();
                            }
                        }
                        Some(Ok(Message::Ping(_) | Message::Binary(_) | Message::Frame(_))) => {}
                        Some(Ok(Message::Close(_)) | Err(_)) | None => return Ok(()),
                    }
                    continue;
                }
                // A sleeping computer or a changed network leaves a dead connection behind; a ping finds out.
                _ = pings.tick() => {
                    answer_by.get_or_insert(Instant::now() + ANSWER_WITHIN);
                    Message::Ping(Default::default())
                }
                () = sleep_until(answer_by.unwrap_or_else(Instant::now)), if answer_by.is_some() => return Ok(()),
                _ = looks.tick(), if greeted => {
                    let is_due = self.change(era, |state| {
                        let is_waiting = state.is_behind || state.joining.is_some() || !state.held.is_empty() || state.request.is_some();
                        Ok(is_waiting && state.may_look())
                    })?;
                    if is_due || looked.elapsed() > LOOK_ANYWAY {
                        looked = Instant::now();
                        self.wake.notify_one();
                    }
                    continue;
                }
                _ = hosting.changed() => {
                    Message::text(json!({ "hosting": *hosting.borrow_and_update() }).to_string())
                }
            };
            if !matches!(timeout(ANSWER_WITHIN, socket.send(say)).await, Ok(Ok(()))) {
                return Ok(());
            }
        }
    }

    /// The server only gives hints. Nothing here waits, so the socket is always being read.
    pub(super) fn hear(self: &Arc<Self>, era: u64, text: &str) {
        let Ok(hint) = serde_json::from_str::<Hint>(text) else {
            return;
        };
        if hint.changed.is_some() {
            self.wake.notify_one();
        }
        if let Some(call) = hint.call
            && *self.hosting.borrow()
            && let Ok(slot) = self.calls.clone().try_acquire_owned()
        {
            let inner = self.clone();
            self.runtime.spawn(async move {
                let stream = inner.relay(era, &format!("relay?call={call}")).await;
                drop(slot);
                if let Ok(stream) = stream {
                    (inner.called)(stream);
                }
            });
        }
    }

    pub(super) async fn check_standing(&self, era: u64) -> Result<(), Fault> {
        let standing = self.renew(era).await?;
        self.change(era, |state| match (&state.phase, standing) {
            (AccountPhase::Active, Standing::New | Standing::Pending) => Err(Fault::NOT_ON_ACCOUNT),
            _ => Ok(()),
        })
    }

    pub(super) async fn relay(&self, era: u64, path: &str) -> Result<RelayStream, Fault> {
        if !self.server.token_is_fresh() {
            self.renew(era).await?;
        }
        let socket = match self.server.socket(path).await {
            Err(fault) if fault.is_refusal(401) => {
                self.renew(era).await?;
                self.server.socket(path).await?
            }
            socket => socket?,
        };
        self.change(era, |_| Ok(relay::open(socket)))
    }

    /// Looks at the server whenever something says there may be news. One look at a time.
    pub(super) async fn stay_in_sync(self: Arc<Self>, era: u64) {
        loop {
            self.wake.notified().await;
            let phase = match self.change(era, |state| Ok(state.phase.clone())) {
                Ok(phase) => phase,
                Err(_) => return,
            };
            let result = match phase {
                AccountPhase::Waiting { .. } => match self.check_join(era).await {
                    // It reports itself how it ends.
                    Err(_) if self.lock().is_recovering => Ok(()),
                    // Also when their yes was on its way while this device said no.
                    Ok(()) => self.change(era, |state| {
                        self.take_back(state);
                        Ok(())
                    }),
                    result => result,
                },
                AccountPhase::Active => self.check_account(era).await,
                AccountPhase::SignedOut | AccountPhase::Working => Ok(()),
            };
            // Being offline or refused for a moment never throws anything away. The next look will do.
            let is_passing = matches!(
                result,
                Err(Fault::Cancelled
                    | Fault::Lost
                    | Fault::Refused { .. }
                    | Fault::Problem(
                        AccountProblem::Offline
                            | AccountProblem::Busy
                            | AccountProblem::Server { .. }
                    ))
            );
            let is_refused = matches!(
                result,
                Err(Fault::Refused { .. }
                    | Fault::Problem(AccountProblem::Busy | AccountProblem::Server { .. }))
            );
            let _ = self.change(era, |state| {
                state.is_behind = is_passing;
                if !is_refused {
                    (state.refused_looks, state.refused_at) = (0, None);
                } else if state.may_look() {
                    state.refused_looks = state.refused_looks.saturating_add(1);
                    state.refused_at = Some(Instant::now());
                }
                // Otherwise something asked for this one in between, and the next one comes when it would have come anyway.
                Ok(())
            });
            match result {
                Err(fault) if !is_passing => self.fail(era, fault),
                _ => {}
            }
        }
    }

    pub(super) async fn check_account(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let began = now();
        let result = async {
            self.fetch_entries(era).await?;
            // Before the devices, so a new one shows up with its name. Without it everything else still works.
            match self.fetch_profile(era).await {
                Ok(()) | Err(Fault::Refused { .. }) => {}
                Err(fault) => return Err(fault),
            }
            let Devices { devices } = self.ask(era, Method::GET, "devices", None).await?;
            let had_request = self.change(era, |state| {
                state.presence = devices;
                state.last_checked = Some(now());
                if let Some(warning) = state.warning.take() {
                    state.problem.take_if(|problem| *problem == warning);
                }
                Ok(state.request.is_some())
            })?;
            self.check_requests(era).await?;
            self.change(era, |state| {
                if had_request && state.request.is_none() {
                    // That one is over, and nobody has looked yet whether another one waits.
                    self.wake.notify_one();
                } else {
                    state.last_looked = Some(began);
                }
                Ok(())
            })
        }
        .await;
        match result {
            // Not on the list, says the server. Make sure, because that ends the account here.
            Err(fault) if fault.is_refusal(403) => {
                self.check_standing(era).await?;
                Err(fault)
            }
            result => result,
        }
    }

    pub(super) async fn fetch_entries(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let log = self.log(era)?;
        let known = log.entries().len();
        let log = self.read_on(era, log).await?;
        if log.entries().len() == known {
            return Ok(());
        }
        self.change(era, |state| {
            // Someone else here may have been quicker.
            let is_next = (state.log.as_ref()).is_some_and(|now| now.entries().len() == known);
            if is_next {
                self.adopt(state, log)
            } else {
                Ok(())
            }
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refused_looks_come_more_and_more_slowly() {
        let pauses = [0, 1, 2, 3, 4, 5, 6, u32::MAX].map(|count| pause_after(count).as_secs());
        assert_eq!(pauses, [0, 4, 8, 16, 32, 60, 60, 60]);
    }
}
