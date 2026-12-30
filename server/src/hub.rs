//! Who is connected right now. All of it is in memory: after a restart devices connect again.
use crate::store::{WAITING_BY_ADDRESS, WAITING_PER_ACCOUNT};
use axum::extract::ws::WebSocket;
use std::{
    collections::HashMap,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::Instant,
};
use tiptop_account::Id;
use tokio::sync::{Notify, oneshot, watch};

/// WebSocket close codes.
pub const DONE: u16 = 1000;
pub const GOING_AWAY: u16 = 1001;
pub const NOT_ALLOWED: u16 = 1008;
pub const TRY_LATER: u16 = 1013;

const CALLS_AT_ONCE: usize = 8;
/// Every app opens one computer at a time, and every computer lets one device in at a time.
const RELAYS_PER_ACCOUNT: usize = 4;
/// With those that were told to end, which takes a few seconds.
const RELAYS_WITH_ENDING: usize = 2 * RELAYS_PER_ACCOUNT;

/// Whose place a live connection takes. Those that wait have as many as in the database, each kind its own.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Place {
    Listed,
    Waiting,
    WaitingByAddress,
}

impl Place {
    fn most(self) -> Option<usize> {
        match self {
            Place::Listed => None,
            Place::Waiting => Some(WAITING_PER_ACCOUNT as usize),
            Place::WaitingByAddress => Some(WAITING_BY_ADDRESS as usize),
        }
    }
}

#[derive(Default)]
pub struct Hub(Mutex<HashMap<Id, Room>>);

/// One account.
#[derive(Default)]
struct Room {
    live: HashMap<Id, Live>,
    relays: HashMap<Id, Relay>,
}

struct Live {
    /// Tells this connection from an older one of the same device.
    connection: Arc<Outbox>,
    /// When it connected.
    place: Place,
    /// On the list. Others only hear about their own join.
    active: bool,
    hosting: bool,
    close: Closer,
}

struct Relay {
    viewer: Id,
    host: Id,
    /// Taken by the host when it comes.
    waiting: Option<oneshot::Sender<WebSocket>>,
    since: Instant,
    close: Closer,
}

type Closer = watch::Sender<Option<u16>>;

/// Resolves when the connection must end, with the close code.
pub struct Closed(watch::Receiver<Option<u16>>);

impl Closed {
    pub async fn wait(&mut self) -> u16 {
        self.0
            .wait_for(Option::is_some)
            .await
            .ok()
            .and_then(|code| *code)
            .unwrap_or(DONE)
    }
}

/// What a live connection still has to be told. Hints merge, so however slow it is, this never grows.
#[derive(Default)]
pub struct Outbox {
    news: Mutex<News>,
    wake: Notify,
}

#[derive(Default)]
pub struct News {
    pub changed: Vec<Hint>,
    pub calls: Vec<Id>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Hint {
    Entries,
    Joins,
    Devices,
    Profile,
}

impl Hint {
    pub fn name(self) -> &'static str {
        match self {
            Hint::Entries => "entries",
            Hint::Joins => "joins",
            Hint::Devices => "devices",
            Hint::Profile => "profile",
        }
    }
}

impl Outbox {
    pub async fn next(&self) -> News {
        loop {
            let news = std::mem::take(&mut *lock(&self.news));
            if !news.changed.is_empty() || !news.calls.is_empty() {
                return news;
            }
            self.wake.notified().await;
        }
    }

    fn hint(&self, hint: Hint) {
        let mut news = lock(&self.news);
        if !news.changed.contains(&hint) {
            news.changed.push(hint);
        }
        self.wake.notify_one();
    }

    fn call(&self, id: Id) -> bool {
        let mut news = lock(&self.news);
        let fits = news.calls.len() < CALLS_AT_ONCE;
        if fits {
            news.calls.push(id);
            self.wake.notify_one();
        }
        fits
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Hub {
    fn rooms(&self) -> MutexGuard<'_, HashMap<Id, Room>> {
        lock(&self.0)
    }

    /// Puts a device online. An older connection of the same device ends: it is usually a dead one.
    /// Refuses when all places of its kind are taken.
    pub fn connect(&self, account: Id, device: Id, place: Place) -> Option<(Arc<Outbox>, Closed)> {
        let (close, closed) = watch::channel(None);
        let connection = Arc::new(Outbox::default());
        let live = Live {
            connection: connection.clone(),
            place,
            active: false,
            hosting: false,
            close,
        };
        let older = self.change(account, |room| {
            // Those that were told to end are gone in a moment, and one of them may have made room for this device.
            let others = room.live.iter().filter(|(id, live)| {
                live.place == place
                    && !live.active
                    && **id != device
                    && live.close.borrow().is_none()
            });
            if place.most().is_some_and(|most| others.count() >= most) {
                return None;
            }
            Some(room.live.insert(device, live))
        })?;
        if let Some(older) = older {
            older.close.send_replace(Some(DONE));
        }
        Some((connection, Closed(closed)))
    }

    /// Every device on a list that is connected now.
    pub fn connected(&self) -> Vec<Id> {
        let rooms = self.rooms();
        let live = rooms.values().flat_map(|room| &room.live);
        live.filter(|(_, live)| live.active)
            .map(|(id, _)| *id)
            .collect()
    }

    pub fn disconnect(&self, account: Id, device: Id, connection: &Arc<Outbox>) {
        self.change(account, |room| {
            if room.is_current(device, connection) {
                room.live.remove(&device);
            }
        });
    }

    /// Call after reading the list, which may be a moment old. So this can only turn it on; `set_list` turns it off.
    pub fn set_active(&self, account: Id, device: Id) {
        self.change(account, |room| {
            room.live
                .get_mut(&device)
                .into_iter()
                .for_each(|live| live.active = true)
        });
    }

    /// Whether that was news to the others. What a device says while it waits to be approved counts from then on.
    pub fn set_hosting(
        &self,
        account: Id,
        device: Id,
        connection: &Arc<Outbox>,
        hosting: bool,
    ) -> bool {
        self.change(account, |room| {
            if !room.is_current(device, connection) {
                return false;
            }
            let live = room.live.get_mut(&device);
            live.is_some_and(|live| {
                std::mem::replace(&mut live.hosting, hosting) != hosting && live.active
            })
        })
    }

    /// Whether a device is connected, and whether it can be opened.
    pub fn presence(&self, account: Id, device: Id) -> (bool, bool) {
        let rooms = self.rooms();
        let live = rooms.get(&account).and_then(|room| room.live.get(&device));
        (
            live.is_some(),
            live.is_some_and(|live| live.active && live.hosting),
        )
    }

    /// Tells every device on the list, and `also` one that may not be on it.
    pub fn hint(&self, account: Id, hint: Hint, also: Option<Id>) {
        self.change(account, |room| {
            for (_, live) in room
                .live
                .iter()
                .filter(|(id, live)| live.active || Some(**id) == also)
            {
                live.connection.hint(hint);
            }
        });
    }

    /// The list changed. Ends every connection of a device that is no longer on it.
    pub fn set_list(&self, account: Id, list: &[Id]) {
        self.change(account, |room| {
            for (id, live) in &mut room.live {
                if list.contains(id) {
                    live.active = true;
                } else if live.active {
                    live.close.send_replace(Some(NOT_ALLOWED));
                }
            }
            for relay in room.relays.values() {
                if !list.contains(&relay.viewer) || !list.contains(&relay.host) {
                    relay.close.send_replace(Some(NOT_ALLOWED));
                }
            }
        });
    }

    /// Ends every connection of one device, or of the whole account.
    pub fn close(&self, account: Id, device: Option<Id>) {
        let is_it = |id: &Id| device.is_none_or(|device| device == *id);
        self.change(account, |room| {
            for (_, live) in room.live.iter().filter(|(id, _)| is_it(id)) {
                live.close.send_replace(Some(NOT_ALLOWED));
            }
            for relay in room
                .relays
                .values()
                .filter(|relay| is_it(&relay.viewer) || is_it(&relay.host))
            {
                relay.close.send_replace(Some(NOT_ALLOWED));
            }
        });
    }

    pub fn close_all(&self) {
        for room in self.rooms().values() {
            let live = room.live.values().map(|live| &live.close);
            for close in live.chain(room.relays.values().map(|relay| &relay.close)) {
                close.send_replace(Some(GOING_AWAY));
            }
        }
    }

    /// Asks a computer to come to the relay. None when it isn't connected, isn't hosting, or is too busy.
    /// If the account has all its relays, the oldest between the same two devices ends: it is usually a dead one.
    pub fn call(
        &self,
        account: Id,
        viewer: Id,
        host: Id,
        id: Id,
    ) -> Option<(oneshot::Receiver<WebSocket>, Closed)> {
        self.change(account, |room| {
            let live = room
                .live
                .get(&host)
                .filter(|live| live.active && live.hosting && viewer != host)?;
            let relays = || {
                room.relays
                    .values()
                    .filter(|relay| relay.close.borrow().is_none())
            };
            let older = if relays().count() >= RELAYS_PER_ACCOUNT {
                let same = relays().filter(|relay| relay.viewer == viewer && relay.host == host);
                Some(same.min_by_key(|relay| relay.since)?)
            } else {
                None
            };
            if room.relays.len() >= RELAYS_WITH_ENDING || !live.connection.call(id) {
                return None;
            }
            if let Some(older) = older {
                older.close.send_replace(Some(DONE));
            }
            let (close, closed) = watch::channel(None);
            let (waiting, host_comes) = oneshot::channel();
            room.relays.insert(
                id,
                Relay {
                    viewer,
                    host,
                    waiting: Some(waiting),
                    since: Instant::now(),
                    close,
                },
            );
            Some((host_comes, Closed(closed)))
        })
    }

    /// Only the computer that was called can take a call, once.
    pub fn take_call(&self, account: Id, host: Id, id: Id) -> Option<oneshot::Sender<WebSocket>> {
        self.change(account, |room| {
            room.relays
                .get_mut(&id)
                .filter(|relay| relay.host == host)?
                .waiting
                .take()
        })
    }

    pub fn end_call(&self, account: Id, id: Id) {
        self.change(account, |room| room.relays.remove(&id));
    }

    fn change<T>(&self, account: Id, change: impl FnOnce(&mut Room) -> T) -> T {
        let mut rooms = self.rooms();
        let room = rooms.entry(account).or_default();
        let result = change(room);
        if room.live.is_empty() && room.relays.is_empty() {
            rooms.remove(&account);
        }
        result
    }
}

impl Room {
    fn is_current(&self, device: Id, connection: &Arc<Outbox>) -> bool {
        self.live
            .get(&device)
            .is_some_and(|live| Arc::ptr_eq(&live.connection, connection))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The one that makes room for a new device may take a moment to go.
    #[test]
    fn a_connection_that_was_told_to_end_takes_no_place() {
        let (hub, account) = (Hub::default(), Id([0; 16]));
        for (place, first) in [(Place::Waiting, 100), (Place::WaitingByAddress, 200)] {
            let most = place.most().unwrap() as u8;
            let connect = |number: u8| hub.connect(account, Id([number; 16]), place).is_some();
            assert!((first..first + most).all(connect));
            assert!(!connect(first + most));
            // Told to end, and still there.
            hub.close(account, Some(Id([first; 16])));
            assert!(hub.presence(account, Id([first; 16])).0);
            assert!(connect(first + most));
            assert!(!connect(first + most + 1), "it made room for only one");
        }
    }
}
