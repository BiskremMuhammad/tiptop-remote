//! Signing in, and getting this device onto the list.

use std::sync::Arc;

use hyper::Method;
use serde_json::json;
use tiptop_account::{
    AccountLog, Change, Entry, Id, RecoveryCode, entry_message, join_code, join_commit,
    signin_message, write_recover,
};
use tokio::time::Instant;

use super::{
    AccountPhase, AccountProblem, Fault, Held, IdTokens, Inner, JOIN_LIFE, Joining, State,
    new_code, now, person, random, sign, text,
    wire::{Asked, Head, Nothing, SignedIn, Standing},
};
use crate::{error::PlatformError, keys::SignReason};

impl Inner {
    pub(super) async fn sign_in(
        self: &Arc<Self>,
        era: u64,
        provider: &str,
        tokens: &dyn IdTokens,
    ) -> Result<(), Fault> {
        let nonce = self.challenge().await?;
        let id_token = tokens.ask(text(nonce)).await.map_err(|error| match error {
            PlatformError::Cancelled => Fault::Cancelled,
            PlatformError::Failed { .. } => Fault::Problem(AccountProblem::SignInFailed),
        })?;
        let message = signin_message(&self.server.host, &nonce, &self.record);
        let signature = sign(&self.device_key, message, SignReason::Unattended).await?;
        let body = json!({
            "provider": provider, "idToken": id_token, "nonce": text(nonce),
            "device": text(&self.record), "signature": text(signature),
        });
        let reply: SignedIn = (self.server)
            .call(Method::POST, "signin", Some(&body), None)
            .await?;
        self.change(era, |state| {
            self.server.use_token(Some(reply.token));
            state.account = Some(reply.account);
            state.person = person(&id_token);
            Ok(())
        })?;
        match reply.state {
            Standing::New => self.start_account(era, reply.account).await,
            Standing::Pending => self.ask_to_join(era).await,
            Standing::Active => self.take_up(era, reply.account).await,
        }
    }

    pub(super) async fn start_account(
        self: &Arc<Self>,
        era: u64,
        account: Id,
    ) -> Result<(), Fault> {
        let (code, mut log) = (new_code()?, AccountLog::new(account));
        let change = Change::Start {
            record: &self.record,
            recovery_key: &code.key().public(),
        };
        let entry = self
            .viewer_entry(log.write(&change, now()), SignReason::StartAccount)
            .await?;
        log.append(entry.clone())?;
        self.hold(era, 0, &entry, code)?;
        match self.post(era, &entry).await {
            Ok(()) => self.change(era, |state| self.adopt(state, log)),
            // Another new device was quicker, so this one has to ask it.
            Err(fault) if fault.is_refusal(409) => self.ask_to_join(era).await,
            Err(fault) => Err(fault),
        }
    }

    /// The server has this device on a list that this device doesn't hold, for example because its files were lost.
    pub(super) async fn take_up(self: &Arc<Self>, era: u64, account: Id) -> Result<(), Fault> {
        let list = self.read_on(era, AccountLog::new(account)).await;
        if let Ok(log) = &list
            && matches!(log.devices(), [only] if only.id == self.id && only.record.viewer_key == self.viewer_public)
        {
            // A list of only this device asks us to trust nobody, and leaving it would lock the owner out for good.
            // But its code may never have been shown: the connection may have broken while the account was being made.
            return self.change(era, |state| {
                state
                    .unsaved
                    .extend(log.recovery_key().map(|key| key.to_vec()));
                self.adopt(state, log.clone())
            });
        }
        match list {
            // Otherwise the server's word isn't enough: leave, and ask to be added like any new device.
            Ok(_)
            | Err(Fault::Problem(AccountProblem::UntrustedList | AccountProblem::NeedsUpdate)) => {}
            Err(fault) => return Err(fault),
        }
        let Head { sequence, previous } = self.head(era).await?;
        let body = json!({
            "version": 1, "account": account, "sequence": sequence, "previous": text(previous), "time": now(),
            "action": "remove", "deviceId": self.id,
        });
        let entry = self.device_entry(body.to_string().into_bytes()).await?;
        self.post(era, &entry).await?;
        self.renew(era).await?;
        self.ask_to_join(era).await
    }

    // MARK: This device is new

    pub(super) async fn ask_to_join(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let nonce = random()?;
        let commit = join_commit(&nonce, &self.record);
        let body = json!({ "commit": text(commit) });
        let Asked { id } = self.ask(era, Method::POST, "joins", Some(body)).await?;
        self.change(era, |state| {
            state.joining = Some(Joining {
                id,
                nonce,
                commit,
                head: None,
                agreed: false,
                started: Instant::now(),
            });
            state.phase = AccountPhase::Waiting { code: None };
            self.connect(state);
            Ok(())
        })
    }

    pub(super) async fn check_join(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        if self.finish_recovery(era).await? {
            return Ok(());
        }
        let mine = |state: &State| {
            let joining = state.joining.as_ref()?;
            let is_new = joining.head.is_none();
            Some((joining.id, joining.nonce, joining.commit, is_new))
        };
        let Some((id, nonce, commit, _)) = self.change(era, |state| Ok(mine(state)))? else {
            return Ok(());
        };
        let joins = self.joins(era).await?;
        let join = joins.into_iter().find(|join| join.id == id);
        // It may have been withdrawn meanwhile, by recovering the account instead.
        let is_new = match self.change(era, |state| Ok(mine(state)))? {
            Some((now, .., is_new)) if now == id => is_new,
            _ => return Ok(()),
        };
        if join.as_ref().is_some_and(|join| join.declined) {
            return Err(Fault::Problem(AccountProblem::Declined));
        }
        if let Some(answer) = join.and_then(|join| join.answer)
            && is_new
        {
            let body = json!({ "nonce": text(nonce), "device": text(&self.record) });
            let path = format!("joins/{id}/reveal");
            match self
                .ask::<Nothing>(era, Method::POST, &path, Some(body))
                .await
            {
                // It got there before, but we never heard.
                Err(fault) if fault.is_refusal(409) => {}
                reply => {
                    reply?;
                }
            }
            self.change(era, |state| {
                let Some(account) = state.account else {
                    return Ok(());
                };
                if let Some(joining) = &mut state.joining
                    && joining.head.is_none()
                {
                    joining.head = Some(answer.head);
                    let (nonce, record) = (&joining.nonce, &self.record);
                    let code =
                        join_code(account, &commit, &answer.nonce, &answer.head, nonce, record);
                    state.phase = AccountPhase::Waiting { code: Some(code) };
                }
                Ok(())
            })?;
        }

        let (agreed, is_late, account) = self.change(era, |state| {
            let joining = state.joining.as_ref();
            let agreed = joining
                .filter(|mine| mine.agreed)
                .and_then(|mine| mine.head);
            let is_late = joining.is_some_and(|mine| mine.started.elapsed() > JOIN_LIFE);
            Ok((agreed, is_late, state.account))
        })?;
        let not_yet = || match is_late {
            true => Err(Fault::Problem(AccountProblem::Expired)),
            false => Ok(()),
        };
        let (Some(head), Some(account)) = (agreed, account) else {
            return not_yet();
        };
        let log = match self.read_on(era, AccountLog::new(account)).await {
            // The server shows the list only to devices that are on it.
            Err(fault) if fault.is_refusal(403) => return not_yet(),
            log => log?,
        };
        if log.device(self.id).is_none() || !log.continues(&head, &self.record) {
            return Err(Fault::UNTRUSTED);
        }
        self.change(era, |state| self.adopt(state, log))
    }

    pub(super) async fn recover(self: &Arc<Self>, era: u64, typed: &str) -> Result<(), Fault> {
        let wrong = Fault::Problem(AccountProblem::WrongRecoveryCode);
        let account = self.change(era, |state| {
            state.problem = None;
            let is_waiting = matches!(state.phase, AccountPhase::Waiting { .. });
            Ok(state.account.filter(|_| is_waiting))
        })?;
        let Some(account) = account else {
            return Ok(());
        };
        let code = RecoveryCode::read(typed).ok_or(wrong.clone())?;
        // An earlier try may have worked without our knowing.
        if self.finish_recovery(era).await? {
            return Ok(());
        }
        // The entry is signed by the code. This only makes sure that the owner is here.
        let present = [b"tiptop present v1".as_slice(), &random::<32>()?].concat();
        sign(&self.viewer_key, present, SignReason::Recover).await?;

        let next = new_code()?;
        let Head { sequence, previous } = self.head(era).await?;
        let body = write_recover(
            account,
            sequence,
            &previous,
            &self.record,
            &next.key().public(),
            now(),
        );
        let key = code.key();
        let entry = Entry {
            signature: key.sign(&entry_message(&body)),
            signer: key.public(),
            body,
        };
        self.hold(era, sequence as usize, &entry, next)?;
        match self.post(era, &entry).await {
            Err(Fault::Refused { status: 400, .. }) => return Err(wrong),
            result => result?,
        }
        // If the list can't be read just now, the next look at the server finishes it.
        self.wake.notify_one();
        self.finish_recovery(era).await.map(|_| ())
    }

    /// Whether this device has recovered the account: then the list ends with its own entry, and it is the only one on it.
    pub(super) async fn finish_recovery(self: &Arc<Self>, era: u64) -> Result<bool, Fault> {
        let account = self.change(era, |state| {
            Ok(state.account.filter(|_| !state.held.is_empty()))
        })?;
        let Some(account) = account else {
            return Ok(false);
        };
        let log = match self.read_on(era, AccountLog::new(account)).await {
            Err(fault) if fault.is_refusal(403) => return Ok(false),
            log => log?,
        };
        self.change(era, |state| {
            if state.phase == AccountPhase::Active {
                return Ok(true);
            }
            let is_ours = |held: &Held| Some(&held.entry) == log.entries().last();
            if !state.held.iter().any(is_ours) {
                return Ok(false);
            }
            // Let go of it first: our own "no" must not look like someone else's.
            if let Some(joining) = state.joining.take() {
                self.decline_later(joining.id);
            }
            self.adopt(state, log).map(|()| true)
        })
    }
}
