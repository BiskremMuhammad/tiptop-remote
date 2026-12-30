//! `GET /live`: hints for one device, and whether it can be opened.
use crate::{
    App, Token,
    error::{Fail, Result},
    hub::{Closed, DONE, Hint, NOT_ALLOWED, Outbox, Place, TRY_LATER},
    limits::{Rule, Who},
    store::{self, Caller, Standing},
};
use axum::{
    extract::{
        State,
        ws::{
            CloseFrame, Message, WebSocket, WebSocketUpgrade, rejection::WebSocketUpgradeRejection,
        },
    },
    response::Response,
};
use serde::Deserialize;
use std::{
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::{
    select,
    time::{MissedTickBehavior, interval, timeout},
};

const LARGEST_MESSAGE: usize = 1024;

pub type Upgrade = Result<WebSocketUpgrade, WebSocketUpgradeRejection>;
pub const NOT_A_WEBSOCKET: Fail = Fail::bad("notWebSocket");

pub async fn open(State(app): State<Arc<App>>, token: Token, ws: Upgrade) -> Result<Response> {
    let look = app.signed_in(token, |db, caller| {
        let place = match caller.standing {
            Standing::Active => Place::Listed,
            _ if store::came_by_address(db, caller.account, caller.device)? => {
                Place::WaitingByAddress
            }
            _ => Place::Waiting,
        };
        Ok((caller, place))
    });
    let (caller, place) = look.await?;
    let ws = ws.map_err(|_| NOT_A_WEBSOCKET)?;
    let slot = app
        .live_slots
        .clone()
        .try_acquire_owned()
        .map_err(|_| Fail::FULL)?;
    let ws = ws
        .max_message_size(LARGEST_MESSAGE)
        .max_frame_size(LARGEST_MESSAGE)
        .read_buffer_size(LARGEST_MESSAGE);
    Ok(ws
        .write_buffer_size(0)
        .max_write_buffer_size(64 * 1024)
        .on_upgrade(async move |mut socket| {
            let _slot = slot;
            let code = visit(&app, caller, place, &mut socket).await;
            let reason = "".into();
            let bye = Message::Close(Some(CloseFrame { code, reason }));
            let _ = timeout(Duration::from_secs(1), socket.send(bye)).await;
        }))
}

/// One connection from beginning to end. Returns the close code.
async fn visit(app: &App, caller: Caller, place: Place, socket: &mut WebSocket) -> u16 {
    let Caller {
        account, device, ..
    } = caller;
    let Some((connection, closed)) = app.hub.connect(account, device, place) else {
        return TRY_LATER;
    };
    let code = stay(app, caller, &connection, closed, socket).await;
    app.hub.disconnect(account, device, &connection);
    let _ = app.store.run(move |db| store::seen(db, device)).await;
    app.hub.hint(account, Hint::Devices, None);
    code
}

async fn stay(
    app: &App,
    caller: Caller,
    connection: &Arc<Outbox>,
    mut closed: Closed,
    socket: &mut WebSocket,
) -> u16 {
    // The device may have been removed between the check and this line, when there was no connection to end yet.
    let now = app.store.run(move |db| {
        store::seen(db, caller.device)?;
        let home = store::device(db, caller.device)?.map(|(account, _)| account);
        Ok((home, store::standing(db, caller.account, caller.device)?))
    });
    match now.await {
        Ok((Some(home), standing)) if home == caller.account => match standing {
            Standing::Active => app.hub.set_active(caller.account, caller.device),
            _ if caller.standing == Standing::Active => return NOT_ALLOWED,
            _ => {}
        },
        _ => return NOT_ALLOWED,
    }
    app.hub.hint(caller.account, Hint::Devices, None);
    select! {
        biased;
        code = closed.wait() => code,
        code = talk(app, caller, connection, socket) => code,
    }
}

async fn talk(app: &App, caller: Caller, connection: &Arc<Outbox>, socket: &mut WebSocket) -> u16 {
    let patience = app.config.heartbeat * 3;
    let mut heartbeat = interval(app.config.heartbeat);
    heartbeat.set_missed_tick_behavior(MissedTickBehavior::Delay);
    let mut heard = Instant::now();
    loop {
        let mut send = vec![];
        select! {
            news = connection.next() => {
                send.extend(news.changed.iter().map(|hint| format!(r#"{{"changed":"{}"}}"#, hint.name()).into()));
                send.extend(news.calls.iter().map(|call| format!(r#"{{"call":"{call}"}}"#).into()));
            }
            _ = heartbeat.tick() => {
                if heard.elapsed() > patience {
                    return DONE;
                }
                send.push(Message::Ping(Default::default()));
            }
            message = socket.recv() => {
                heard = Instant::now();
                let Some(Ok(message)) = message else { return DONE };
                if app.limits.check(Rule::Device, Who::Device(caller.device)).is_err() {
                    return NOT_ALLOWED;
                }
                match message {
                    Message::Text(text) => hear(app, caller, connection, &text),
                    Message::Close(_) => return DONE,
                    _ => {}
                }
            }
        }
        for message in send {
            if !matches!(timeout(patience, socket.send(message)).await, Ok(Ok(()))) {
                return DONE;
            }
        }
    }
}

fn hear(app: &App, caller: Caller, connection: &Arc<Outbox>, text: &str) {
    #[derive(Deserialize)]
    struct Status {
        hosting: bool,
    }
    if let Ok(Status { hosting }) = serde_json::from_str(text)
        && app
            .hub
            .set_hosting(caller.account, caller.device, connection, hosting)
    {
        app.hub.hint(caller.account, Hint::Devices, None);
    }
}
