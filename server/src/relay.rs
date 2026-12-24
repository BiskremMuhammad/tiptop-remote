//! `GET /relay`: passes bytes between two devices of one account. They are encrypted end to end, so there is
//! nothing to look at. It holds at most one message each way: a slow receiver slows the sender down instead.
use crate::{
    App, Token,
    challenge::random,
    error::{Fail, Result},
    hub::{Closed, DONE, NOT_ALLOWED, TRY_LATER},
    limits::{Rule, Who},
    live::{NOT_A_WEBSOCKET, Upgrade},
    store::{self, Caller, Standing},
    traffic::{Person, Way, rest},
};
use axum::{
    extract::{
        Query, State,
        rejection::QueryRejection,
        ws::{CloseFrame, Message, WebSocket},
    },
    response::Response,
};
use futures_util::{
    SinkExt, StreamExt,
    stream::{SplitSink, SplitStream},
};
use serde::Deserialize;
use std::{
    sync::Arc,
    time::{Duration, Instant},
};
use tiptop_account::Id;
use tokio::{
    join, select,
    sync::oneshot,
    time::{MissedTickBehavior, interval, timeout},
};

const LARGEST_MESSAGE: usize = 64 * 1024;

#[derive(Deserialize)]
pub struct Target {
    to: Option<Id>,
    call: Option<Id>,
}

pub async fn open(
    State(app): State<Arc<App>>,
    token: Token,
    target: Result<Query<Target>, QueryRejection>,
    ws: Upgrade,
) -> Result<Response> {
    let caller = app.signed_in(token, |db, caller| {
        let caller = caller.active()?;
        Ok((caller, store::person(db, caller.account)?))
    });
    let (caller, person) = caller.await?;
    let Query(target) = target.map_err(|_| Fail::MALFORMED)?;
    let ws = ws.map_err(|_| NOT_A_WEBSOCKET)?;
    let ws = ws
        .max_message_size(LARGEST_MESSAGE)
        .max_frame_size(LARGEST_MESSAGE)
        .read_buffer_size(LARGEST_MESSAGE);
    let ws = ws
        .write_buffer_size(0)
        .max_write_buffer_size(4 * LARGEST_MESSAGE);
    match target {
        Target {
            to: Some(host),
            call: None,
        } => {
            app.limits.check(Rule::Call, Who::Device(caller.device))?;
            app.traffic.check(&person)?;
            let slot = app
                .relay_slots
                .clone()
                .try_acquire_owned()
                .map_err(|_| Fail::FULL)?;
            let id = Id(random());
            let called = app.hub.call(caller.account, caller.device, host, id);
            let (host_comes, closed) = called.ok_or(Fail::missing("offline"))?;
            let call = Call {
                app,
                caller,
                person,
                host,
                id,
            };
            Ok(ws.on_upgrade(async move |viewer| {
                let _slot = slot;
                call.serve(viewer, host_comes, closed).await;
            }))
        }
        Target {
            to: None,
            call: Some(id),
        } => {
            let viewer = app
                .hub
                .take_call(caller.account, caller.device, id)
                .ok_or(Fail::missing("noCall"))?;
            Ok(ws.on_upgrade(async move |host| drop(viewer.send(host))))
        }
        _ => Err(Fail::MALFORMED),
    }
}

struct Call {
    app: Arc<App>,
    caller: Caller,
    person: Person,
    host: Id,
    id: Id,
}

impl Drop for Call {
    fn drop(&mut self) {
        self.app.hub.end_call(self.caller.account, self.id);
    }
}

impl Call {
    /// What the viewer sends before the computer comes stays in its own network buffers.
    async fn serve(
        self,
        viewer: WebSocket,
        host_comes: oneshot::Receiver<WebSocket>,
        mut closed: Closed,
    ) {
        let (mut to_viewer, mut from_viewer) = viewer.split();
        let host = select! {
            biased;
            code = closed.wait() => Err(code),
            host = timeout(self.app.config.call_wait, host_comes) => host.ok().and_then(Result::ok).ok_or(TRY_LATER),
        };
        let host = match host {
            Ok(host) => host,
            Err(code) => return bye(&mut to_viewer, &mut from_viewer, code).await,
        };
        let (mut to_host, mut from_host) = host.split();
        let (app, person) = (&*self.app, &self.person);
        let code = if self.is_allowed().await {
            select! {
                biased;
                code = closed.wait() => code,
                code = pass(&mut from_viewer, &mut to_host, app, person, Way::ToHost) => code,
                code = pass(&mut from_host, &mut to_viewer, app, person, Way::ToViewer) => code,
            }
        } else {
            NOT_ALLOWED
        };
        join!(
            bye(&mut to_viewer, &mut from_viewer, code),
            bye(&mut to_host, &mut from_host, code)
        );
    }

    /// Once more, for a removal that came between the first check and the call.
    async fn is_allowed(&self) -> bool {
        let (account, viewer, host) = (self.caller.account, self.caller.device, self.host);
        let both = self.app.store.run(move |db| {
            Ok((
                store::standing(db, account, viewer)?,
                store::standing(db, account, host)?,
            ))
        });
        both.await == Ok((Standing::Active, Standing::Active))
    }
}

type Sink = SplitSink<WebSocket, Message>;
type Stream = SplitStream<WebSocket>;

/// One direction. Reads the next message only when the last one is on its way.
async fn pass(from: &mut Stream, to: &mut Sink, app: &App, person: &Person, way: Way) -> u16 {
    let heartbeat = app.config.heartbeat;
    let patience = heartbeat * 3;
    let mut tick = interval(heartbeat);
    tick.set_missed_tick_behavior(MissedTickBehavior::Delay);
    let mut heard = Instant::now();
    loop {
        let (size, send) = select! {
            message = from.next() => match message {
                Some(Ok(Message::Binary(bytes))) => (bytes.len(), Some(Message::Binary(bytes))),
                Some(Ok(Message::Ping(bytes) | Message::Pong(bytes))) => (bytes.len(), None),
                Some(Ok(Message::Text(_))) => return NOT_ALLOWED,
                _ => return DONE,
            },
            _ = tick.tick() => {
                if heard.elapsed() > patience {
                    return DONE;
                }
                if !deliver(to, Message::Ping(Default::default()), patience).await {
                    return DONE;
                }
                continue;
            }
        };
        let Ok(paid) = app.traffic.count(person, way, size) else {
            return TRY_LATER;
        };
        if let Some(message) = send
            && !deliver(to, message, patience).await
        {
            return DONE;
        }
        rest(paid).await;
        // After sending, so that a slow receiver doesn't make the sender look silent.
        heard = Instant::now();
    }
}

async fn deliver(to: &mut Sink, message: Message, patience: Duration) -> bool {
    matches!(timeout(patience, to.send(message)).await, Ok(Ok(())))
}

/// Says why, then waits a moment for the other side to close. Closing first could destroy the last bytes on their way.
async fn bye(to: &mut Sink, from: &mut Stream, code: u16) {
    let close = Message::Close(Some(CloseFrame {
        code,
        reason: "".into(),
    }));
    if deliver(to, close, Duration::from_secs(1)).await {
        let _ = timeout(Duration::from_secs(2), async {
            while let Some(Ok(_)) = from.next().await {}
        })
        .await;
    }
}
