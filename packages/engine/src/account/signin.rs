//! Signing in, and getting this device onto the list.

use std::{
    sync::{Arc, atomic::Ordering},
    time::Duration,
};

use hyper::Method;
use serde_json::{Value, json};
use tiptop_account::{
    AccountLog, AppleSignIn, Change, Entry, Id, Nonce, RecoveryCode, entry_message, join_code,
    join_commit, signin_message, write_recover,
};
use tokio::time::{Instant, sleep};

use super::{
    AccountPhase, AccountProblem, AppleBrowser, AppleWay, Asking, Claims, Fault, Held, Inner,
    Introduction, Joining, Question, SLOWEST_LEAVING, State, new_code, now, random, sign, text,
    wire::{Asked, Collected, Head, Nothing, SignIns, SignedIn, Standing},
};
use crate::{error::PlatformError, keys::SignReason};

/// What our apps are called at Apple when they sign in with a browser.
const SERVICES_ID: &str = "com.biskremer.tiptop.web";

/// Who signed in, as the provider named them.
pub(super) struct Person {
    provider: String,
    name: Option<String>,
    introduction: Introduction,
}

/// The one that they didn't use.
fn other_way(provider: &str) -> Option<&'static str> {
    match provider {
        "apple" => Some("google"),
        "google" => Some("apple"),
        _ => None,
    }
}

fn unanswered(error: PlatformError) -> Fault {
    match error {
        PlatformError::Cancelled => Fault::Cancelled,
        PlatformError::Failed { .. } => Fault::Problem(AccountProblem::SignInFailed),
    }
}

impl Inner {
    /// `instead_of`: with new keys, after `start_own` found the old ones on that account's list.
    pub(super) async fn sign_in(
        self: &Arc<Self>,
        era: u64,
        asking: &Asking,
        instead_of: Option<Id>,
    ) -> Result<(), Fault> {
        let (mut body, person) = self.identify(era, asking, instead_of).await?;
        if instead_of.is_none() {
            body["sameAddress"] = json!("ask");
        }
        let reply = (self.server)
            .call::<SignedIn>(Method::POST, "signin", Some(&body), None)
            .await;
        let reply = match (reply, other_way(&person.provider)) {
            (Err(Fault::Refused { status: 409, code }), Some(other_way))
                if code == "sameAddress" && instead_of.is_none() =>
            {
                return self.change(era, |state| {
                    state.question = Some(Question {
                        other_way,
                        body,
                        person,
                        is_answered: false,
                    });
                    Ok(())
                });
            }
            (reply, _) => reply?,
        };
        if Some(reply.account) == instead_of {
            // An older server. Nobody there gets to see these keys.
            return Err(Fault::Problem(AccountProblem::SameAccount));
        }
        self.go_in(era, reply, person).await
    }

    /// Sends the same once more, with the person's answer.
    pub(super) async fn answer(
        self: &Arc<Self>,
        era: u64,
        mut body: Value,
        waits: bool,
    ) -> Result<(), Fault> {
        body["sameAddress"] = json!(if waits { "wait" } else { "own" });
        self.is_still(era)?;
        let reply = (self.server)
            .call::<SignedIn>(Method::POST, "signin", Some(&body), None)
            .await;
        let reply = match reply {
            // It never left, so they can answer once more, also differently.
            Err(Fault::OFFLINE) => {
                return self.change(era, |state| {
                    if let Some(question) = &mut state.question {
                        question.is_answered = false;
                    }
                    state.problem = Some(AccountProblem::Offline);
                    Ok(())
                });
            }
            // They thought about it for longer than the server remembers.
            Err(Fault::Refused { status: 400, code }) if code == "nonce" => {
                return Err(Fault::Problem(AccountProblem::SignInFailed));
            }
            reply => reply?,
        };
        let question = self.change(era, |state| Ok(state.question.take()))?;
        let person = question.ok_or(Fault::Outdated)?.person;
        self.go_in(era, reply, person).await
    }

    async fn go_in(
        self: &Arc<Self>,
        era: u64,
        reply: SignedIn,
        person: Person,
    ) -> Result<(), Fault> {
        let (account, standing) = (reply.account, reply.state);
        self.change(era, |state| {
            self.enter(state, reply, person);
            Ok(())
        })?;
        self.get_listed(era, account, standing).await
    }

    /// Asks who the person is. Returns what to tell the server. `instead_of`: an account that isn't theirs.
    async fn identify(
        &self,
        era: u64,
        asking: &Asking,
        instead_of: Option<Id>,
    ) -> Result<(Value, Person), Fault> {
        let nonce = self.challenge().await?;
        // The person may have changed their mind meanwhile. Then no page opens, and further down nobody is signed in.
        self.is_still(era)?;
        let (provider, id_token, name) = match asking {
            Asking::Tokens { provider, tokens } => {
                let id_token = tokens.ask(text(nonce)).await.map_err(unanswered)?;
                (provider.as_str(), id_token, None)
            }
            Asking::Apple { way, browser } => {
                let answer = self.ask_apple(era, &nonce, *way, &**browser).await?;
                ("apple", answer.id_token, answer.name)
            }
        };
        let message = signin_message(&self.server.host, &nonce, &self.record);
        let signature = sign(&self.device_key, message, SignReason::Unattended).await?;
        let mut body = json!({
            "provider": provider, "idToken": id_token, "nonce": text(nonce),
            "device": text(&self.record), "signature": text(signature),
        });
        if let Some(account) = instead_of {
            body["insteadOf"] = json!(account);
        }
        let claims = Claims::read(&id_token);
        let person = Person {
            provider: provider.into(),
            name: claims.person(),
            introduction: Introduction {
                name: name.or(claims.name),
                picture: claims.picture,
            },
        };
        self.is_still(era)?;
        Ok((body, person))
    }

    /// The request to an account that isn't the person's ends, and doesn't come back.
    pub(super) fn let_go_for_good(&self, state: &mut State) {
        if let Some(id) = state.joining.as_ref().map(|mine| mine.id) {
            self.let_go_of_request(state, None);
            (state.refused, state.may_be_listed) = (Some(id), true);
        }
    }

    fn enter(&self, state: &mut State, reply: SignedIn, person: Person) {
        self.server.use_token(Some(reply.token));
        state.account = Some(reply.account);
        state.can_start_own = reply.can_start_own;
        state.provider = Some(person.provider);
        state.person = person.name;
        state.introduction = Some(person.introduction);
    }

    async fn get_listed(
        self: &Arc<Self>,
        era: u64,
        account: Id,
        standing: Standing,
    ) -> Result<(), Fault> {
        match standing {
            Standing::New => self.start_account(era, account).await,
            Standing::Pending => self.ask_to_join(era).await,
            Standing::Active => self.take_up(era, account).await,
        }
    }

    /// The account that this device waits at isn't the person's. From the first moment on nothing that still comes from there counts,
    /// whatever happens to the rest.
    pub(super) async fn start_own(
        self: &Arc<Self>,
        era: u64,
        asking: &Asking,
    ) -> Result<(), Fault> {
        self.stop_taking_back().await;
        // When they said it during a recovery, that is over now.
        self.change(era, |state| {
            self.let_go_for_good(state);
            Ok(())
        })?;
        // They typed its recovery code before, and only the answer was missing. Then it is theirs.
        if self.finish_recovery(era).await? {
            return Ok(());
        }
        let account = self.change(era, |state| {
            state.problem = None;
            let is_waiting = matches!(state.phase, AccountPhase::Waiting { .. });
            if !is_waiting || !state.can_start_own {
                return Ok(None);
            }
            state.held.clear();
            Ok(state.account)
        })?;
        let Some(account) = account else {
            return Ok(());
        };
        // Before the person signs in once more, or that would be for nothing.
        let may_be_listed = self.change(era, |state| Ok(state.may_be_listed))?;
        if may_be_listed {
            let is_alone = match self.take_back_once(era, account).await {
                Err(Fault::Problem(AccountProblem::OnlyDevice)) => true,
                result => result.map(|()| false)?,
            };
            self.change(era, |state| {
                state.may_be_listed = false;
                state.wants_new_keys = is_alone;
                Ok(())
            })?;
        }
        let is_due = self.change(era, |state| {
            // These keys were on that list when they signed in, so they could be there again at any time.
            state.wants_new_keys |= state.was_listed;
            Ok(state.wants_new_keys)
        })?;
        if is_due {
            return Ok(());
        }
        let (body, person) = self.identify(era, asking, Some(account)).await?;
        let reply = (self.server)
            .call::<SignedIn>(Method::POST, "signin", Some(&body), None)
            .await;
        let reply = match reply {
            Ok(reply) => reply,
            // Their yes there came just now, and could come again and again for these keys. `take_back` goes on from here.
            Err(Fault::Refused { status: 403, code }) if code == "onList" => {
                return self.change(era, |state| {
                    (state.may_be_listed, state.wants_new_keys) = (true, true);
                    Ok(())
                });
            }
            // Nobody knows which account this device waits at now. The next sign-in finds out.
            Err(fault) if fault.is_unsure() || fault == Fault::server("reply") => {
                self.fail(era, fault);
                return Ok(());
            }
            Err(fault) => {
                // After `madeAccount` they can still do it with the sign-in that they came with.
                let is_final = matches!(&fault, Fault::Refused { status: 403, code } if code == "noNewAccounts");
                self.change(era, |state| {
                    state.can_start_own &= !is_final;
                    Ok(())
                })?;
                return Err(fault);
            }
        };
        let (new, standing) = (reply.account, reply.state);
        let era = self.change(era, |state| {
            if new == account {
                // An older server signed them in there once more. Whatever it says, that isn't where they want to be.
                state.can_start_own = false;
                return Err(Fault::Problem(AccountProblem::SameAccount));
            }
            // Nothing of the other account stays, and work for it that still runs has no say any more.
            self.forget(state);
            state.phase = AccountPhase::Working;
            self.enter(state, reply, person);
            Ok(state.era)
        })?;
        if let Err(fault) = self.get_listed(era, new, standing).await {
            self.fail(era, fault);
        }
        Ok(())
    }

    async fn ask_apple(
        &self,
        era: u64,
        nonce: &Nonce,
        way: AppleWay,
        browser: &dyn AppleBrowser,
    ) -> Result<Collected, Fault> {
        // Asked first, or the person would sign in at Apple for nothing.
        if !self.server.has("apple/app").await? {
            return Err(Fault::Problem(AccountProblem::NoAppleHere));
        }
        self.is_still(era)?;
        let ours = AppleSignIn::new(random()?, random()?);
        let way = match way {
            AppleWay::Android => tiptop_account::AppleWay::Android,
            AppleWay::Windows { port } => tiptop_account::AppleWay::Windows(port),
            AppleWay::Linux { port } => tiptop_account::AppleWay::Linux(port),
        };
        let page = ours.page(way, SERVICES_ID, &self.server.url, &text(nonce));
        let answer = browser.ask(page, ours.state()).await.map_err(unanswered)?;
        let code = (ours.code(&answer))
            .map_err(|_| Fault::Problem(AccountProblem::SignInFailed))?
            .ok_or(Fault::Cancelled)?;
        let body = json!({ "code": code, "secret": text(ours.secret()) });
        (self.server)
            .call(Method::POST, "apple/collect", Some(&body), None)
            .await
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
        let list = self.read_list(era, account).await?;
        // Nobody here agreed to that list, so it may not be the person's account.
        // The server says `canStartOwn` only to a device that waits, but now it can be asked.
        let made = self.made_account(era).await;
        let is_theirs = made == Ok(true) || self.made_code_of(era, list.as_ref())?;
        if is_theirs && self.take_own_list(era, list.as_ref()).await? {
            return Ok(());
        }
        let is_alone = (list.as_ref())
            .is_some_and(|log| matches!(log.devices(), [only] if only.id == self.id));
        let can_start_own = match made {
            Ok(made) => !made,
            // A lost answer says nothing about whose list it is, so they try again. An older server never knows.
            Err(fault) if is_alone && !fault.is_refusal(404) => return Err(fault),
            Err(_) => false,
        };
        self.change(era, |state| {
            (state.can_start_own, state.was_listed) = (can_start_own, true);
            Ok(())
        })?;
        if is_alone {
            // Not known to be theirs, or listed with a viewer key that it no longer has, and nobody is left who could add it. Only the
            // recovery code helps, so the list stays as it is until that code was typed.
            return self.change(era, |state| {
                state.nothing_to_take_back();
                state.request_ended = true;
                state.end_reason = Some(AccountProblem::NeedsRecoveryCode);
                state.phase = AccountPhase::Waiting { code: None };
                self.connect(state);
                Ok(())
            });
        }
        // The server's word isn't enough: leave, and ask to be added like any new device.
        self.leave_unverified(era, account, list).await?;
        match self.ask_to_join(era).await {
            // On the list again already. Whoever does that must not keep the person from saying that it isn't their account.
            Err(fault) if fault.is_refusal(403) && can_start_own => self.change(era, |state| {
                state.nothing_to_take_back();
                (state.request_ended, state.end_reason) = (true, None);
                state.phase = AccountPhase::Waiting { code: None };
                self.connect(state);
                Ok(())
            }),
            result => result,
        }
    }

    /// Whether the way the person signed in made this account. If not, it can leave.
    async fn made_account(&self, era: u64) -> Result<bool, Fault> {
        let provider = self.change(era, |state| Ok(state.provider.clone()))?;
        let SignIns { sign_ins } = self.ask(era, Method::GET, "signins", None).await?;
        // One that only waits here by its address isn't among them.
        let mut ways = sign_ins.iter();
        Ok(ways.any(|way| way.made && Some(&way.provider) == provider.as_ref()))
    }

    /// Whether the recovery code of this list was made here, and nobody said they saved it.
    fn made_code_of(&self, era: u64, list: Option<&AccountLog>) -> Result<bool, Fault> {
        let Some(key) = list.and_then(AccountLog::recovery_key) else {
            return Ok(false);
        };
        self.change(era, |state| {
            let mut held = state.held.iter().map(|held| held.code.key().public());
            Ok(held.any(|own| own == *key) || state.unsaved.iter().any(|own| own[..] == key[..]))
        })
    }

    /// `None` when it can't be believed.
    async fn read_list(&self, era: u64, account: Id) -> Result<Option<AccountLog>, Fault> {
        match self.read_on(era, AccountLog::new(account)).await {
            Ok(log) => Ok(Some(log)),
            Err(Fault::Problem(AccountProblem::UntrustedList | AccountProblem::NeedsUpdate)) => {
                Ok(None)
            }
            Err(fault) => Err(fault),
        }
    }

    /// Whether this is the only device on the list, and is signed in with it now. Only for a list that is known to be the person's.
    async fn take_own_list(
        self: &Arc<Self>,
        era: u64,
        list: Option<&AccountLog>,
    ) -> Result<bool, Fault> {
        if let Some(log) = list
            && matches!(log.devices(), [only] if only.id == self.id && only.record.viewer_key == self.viewer_public)
        {
            // A list of only this device asks us to trust nobody, and leaving it would lock the owner out for good.
            // But whoever knows its recovery code could replace it, and if the server made this list up, that is the server.
            // So the code changes first. Its owner may never have seen the old one anyway.
            let (code, mut log) = (new_code()?, log.clone());
            let change = Change::Recovery {
                recovery_key: &code.key().public(),
            };
            let entry = self.viewer_entry(log.write(&change, now()), SignReason::NewRecoveryCode);
            let entry = self.asking(entry).await?;
            self.hold(era, log.entries().len(), &entry, code)?;
            log.append(entry.clone())?;
            self.post(era, &entry).await?;
            return self.change(era, |state| {
                if let Some(joining) = state.joining.take() {
                    state.dismissed.insert(joining.id);
                    self.decline_later(joining.id);
                }
                self.adopt(state, log).map(|()| true)
            });
        }
        Ok(false)
    }

    /// `list`: the one that was just read. This goes right behind it, and the server refuses it when anything changed meanwhile:
    /// the others may have left, and then nobody would be on the list any more.
    async fn leave_unverified(
        &self,
        era: u64,
        account: Id,
        list: Option<AccountLog>,
    ) -> Result<(), Fault> {
        let body = match list {
            Some(log) => log.write(&Change::Remove { device: self.id }, now()),
            None => {
                let Head { sequence, previous } = self.head(era).await?;
                let body = json!({
                    "version": 1, "account": account, "sequence": sequence, "previous": text(previous), "time": now(),
                    "action": "remove", "deviceId": self.id,
                });
                body.to_string().into_bytes()
            }
        };
        let entry = self.device_entry(body).await?;
        self.post(era, &entry).await?;
        self.renew(era).await.map(|_| ())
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
            (state.request_ended, state.end_reason) = (false, None);
            state.nothing_to_take_back();
            state.phase = AccountPhase::Waiting { code: None };
            self.connect(state);
            Ok(())
        })
    }

    /// A no from the person here ends the request, and nothing else.
    pub(super) fn refuse(self: &Arc<Self>, state: &mut State) {
        let is_waiting = matches!(state.phase, AccountPhase::Waiting { .. });
        let Some(id) = state.joining.as_ref().map(|mine| mine.id) else {
            return;
        };
        if is_waiting && !state.is_recovering {
            state.problem = None;
            self.let_go_of_request(state, None);
            self.not_wanted(state, id);
        }
    }

    /// This request is over, but that doesn't say that this device isn't on the list.
    pub(super) fn not_wanted(self: &Arc<Self>, state: &mut State, join: Id) {
        (state.refused, state.may_be_listed) = (Some(join), true);
        self.take_back(state);
    }

    /// The other device may have said yes already, or says it at this very moment. Then this one is on the list, and takes itself off
    /// again, and nobody else. Without a network it goes on trying, and until it knows, `may_be_listed` says so.
    pub(super) fn take_back(self: &Arc<Self>, state: &mut State) {
        let Some(account) = state.account else {
            return;
        };
        // Once new keys are due, it doesn't matter any more what happens to the old ones.
        let is_due = match state.wants_new_keys {
            true => state.may_be_listed,
            false => state.refused.is_some(),
        };
        if !is_due {
            return;
        }
        if state.can_ask_again() && !state.is_asking_again && state.taking_back.is_none() {
            let work = self.clone().go_on_taking_back(state.era, account);
            state.taking_back = Some(self.runtime.spawn(work));
        }
    }

    async fn go_on_taking_back(self: Arc<Self>, era: u64, account: Id) {
        let mut pause = Duration::from_secs(1);
        loop {
            let result = self.take_back_once(era, account).await;
            if result == Err(Fault::NOT_ON_ACCOUNT) {
                return self.fail(era, Fault::NOT_ON_ACCOUNT);
            }
            let goes_on = self.change(era, |state| {
                // Alone on the list, which stays as it is. Then there is nothing left to do, also not at the next news.
                let is_alone = result == Err(Fault::Problem(AccountProblem::OnlyDevice));
                if is_alone {
                    state.refused = None;
                }
                if (result.is_ok() || is_alone) && state.may_be_listed {
                    state.may_be_listed = false;
                    // From asking again in between. That a recovery code was wrong stays true.
                    state.problem.take_if(|problem| {
                        matches!(
                            problem,
                            AccountProblem::Offline
                                | AccountProblem::Busy
                                | AccountProblem::SignInFailed
                                | AccountProblem::Server { .. }
                        )
                    });
                }
                if !state.may_be_listed {
                    // In the same step, so that the next news starts it again.
                    state.taking_back = None;
                }
                Ok(state.may_be_listed)
            });
            if goes_on != Ok(true) {
                return;
            }
            sleep(pause).await;
            pause = (pause * 2).min(SLOWEST_LEAVING);
        }
    }

    /// Ok only when the server has said that this device isn't on the list, or took its removal.
    async fn take_back_once(&self, era: u64, account: Id) -> Result<(), Fault> {
        if let Some(join) = self.change(era, |state| Ok(state.refused))? {
            let path = format!("joins/{join}/decline");
            // Heard there before anything else is asked.
            match self.ask::<Nothing>(era, Method::POST, &path, None).await {
                // It has ended there too.
                Err(fault) if fault.is_refusal(404) || fault.is_refusal(409) => {}
                reply => {
                    reply?;
                }
            }
        }
        let leave = async {
            let list = self.read_list(era, account).await?;
            self.change(era, |state| {
                state.may_be_listed = true;
                Ok(())
            })?;
            let is_other = |list: &AccountLog| list.devices().iter().any(|one| one.id != self.id);
            if !list.as_ref().is_none_or(is_other) {
                // All the others have left meanwhile. An empty list helps nobody, and `take_up` knows whether this one is theirs.
                return Err(Fault::Problem(AccountProblem::OnlyDevice));
            }
            self.leave_unverified(era, account, list).await
        };
        match leave.await {
            // Only in the server's own words: it shows the list to nobody who isn't on it. Others in between also say 403.
            Err(Fault::Refused { status: 403, code }) if code == "notOnList" => Ok(()),
            result => result,
        }
    }

    /// Before something that looks after the list by itself. What it was doing is over when this returns.
    pub(super) async fn stop_taking_back(&self) {
        let going_on = self.lock().taking_back.take();
        if let Some(going_on) = going_on {
            going_on.abort();
            let _ = going_on.await;
        }
    }

    pub(super) async fn ask_again(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        // A recovery may have come first.
        let account = self.change(era, |state| {
            Ok(state.account.filter(|_| state.can_ask_again()))
        })?;
        let Some(account) = account else {
            return Ok(());
        };
        self.stop_taking_back().await;
        // As when signing in: a yes that came too late counts for nothing.
        match self.renew(era).await? {
            Standing::Active => self.take_up(era, account).await,
            Standing::New | Standing::Pending => self.ask_to_join(era).await,
        }
    }

    /// The person here says that the other device shows the same code. Every device on that account will be able to open this
    /// one, so it has to be this device's owner. Returns false when there is nothing to compare any more.
    pub(super) async fn codes_match(&self, era: u64) -> Result<bool, Fault> {
        let compared = |state: &State| {
            let joining = state.joining.as_ref()?;
            joining.head.map(|_| joining.id)
        };
        let id = self.change(era, |state| {
            state.problem = None;
            Ok(compared(state))
        })?;
        if id.is_none() {
            return Ok(false);
        }
        self.owner_is_here(SignReason::Join).await?;
        self.change(era, |state| {
            let is_same = compared(state) == id;
            if let Some(joining) = &mut state.joining {
                joining.agreed |= is_same;
            }
            self.wake.notify_one();
            Ok(is_same)
        })
    }

    /// For what needs the owner but no signature of theirs.
    async fn owner_is_here(&self, reason: SignReason) -> Result<(), Fault> {
        let present = [b"tiptop present v1".as_slice(), &random::<32>()?].concat();
        let answer = self.asking(sign(&self.viewer_key, present, reason));
        answer.await.map(|_| ())
    }

    pub(super) async fn check_join(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        if self.finish_recovery(era).await? {
            return Ok(());
        }
        let mine = |state: &State| {
            let joining = state.joining.as_ref().filter(|_| !state.is_recovering)?;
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
            return self.end_request(era, id, AccountProblem::Declined);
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
                // It may have been refused meanwhile, and a new one made.
                if let Some(joining) = &mut state.joining
                    && joining.id == id
                    && joining.head.is_none()
                    && !state.is_recovering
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

        let life = Duration::from_millis(self.join_life.load(Ordering::Relaxed));
        let (agreed, is_late, account) = self.change(era, |state| {
            let joining = state.joining.as_ref().filter(|mine| mine.id == id);
            let agreed = joining
                .filter(|mine| mine.agreed)
                .and_then(|mine| mine.head);
            let is_late = joining.is_some_and(|mine| mine.started.elapsed() > life);
            Ok((agreed, is_late, state.account))
        })?;
        let not_yet = || match is_late {
            true => self.end_request(era, id, AccountProblem::Expired),
            false => Ok(()),
        };
        let (Some(head), Some(account)) = (agreed, account) else {
            return not_yet();
        };
        let list = self.read_on(era, AccountLog::new(account)).await;
        // Whatever it says, the account may have been recovered meanwhile, and then it doesn't count.
        let is_mine = |state: &State| mine(state).is_some_and(|(now, ..)| now == id);
        if !self.change(era, |state| Ok(is_mine(state)))? {
            return Ok(());
        }
        let log = match list {
            // The server shows the list only to devices that are on it.
            Err(fault) if fault.is_refusal(403) => return not_yet(),
            log => log?,
        };
        if log.device(self.id).is_none() || !log.continues(&head, &self.record) {
            return Err(Fault::UNTRUSTED);
        }
        self.change(era, |state| match is_mine(state) {
            true => self.adopt(state, log),
            false => Ok(()),
        })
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
        let mut is_listed = self.renew(era).await? == Standing::Active;
        let mut was_asked = false;
        while !self
            .recover_once(era, account, &code, is_listed, &mut was_asked)
            .await?
        {
            // It may have been added while its owner was asked.
            if is_listed || self.renew(era).await? != Standing::Active {
                return Err(wrong);
            }
            is_listed = true;
        }
        Ok(())
    }

    /// False when the code is wrong, or this device is on the list without `is_listed`.
    async fn recover_once(
        self: &Arc<Self>,
        era: u64,
        account: Id,
        code: &RecoveryCode,
        is_listed: bool,
        was_asked: &mut bool,
    ) -> Result<bool, Fault> {
        // The other device may have added this one meanwhile, and nobody on a list can recover it.
        let mut list = None;
        if is_listed {
            list = self.read_list(era, account).await?;
            let is_wrong = |log: &AccountLog| log.recovery_key() != Some(&code.key().public());
            let is_wrong = list.as_ref().is_some_and(is_wrong);
            // An earlier try may have worked without our knowing, and then the typed code isn't the current one any more.
            let is_theirs = !is_wrong || self.made_code_of(era, list.as_ref())?;
            if is_theirs && self.take_own_list(era, list.as_ref()).await? {
                return Ok(true);
            }
            // Before it leaves for nothing.
            if is_wrong {
                return Ok(false);
            }
        }
        if !*was_asked {
            // The entry is signed by the code. This only makes sure that the owner is here.
            self.owner_is_here(SignReason::Recover).await?;
            *was_asked = true;
        }
        if is_listed {
            self.is_still(era)?;
            self.leave_unverified(era, account, list).await?;
            // That "yes" is used up, and only the code helps now.
            self.change(era, |state| {
                // Still true until the account is recovered, also when the network fails on the way.
                let reason = (state.end_reason)
                    .take_if(|reason| *reason == AccountProblem::NeedsRecoveryCode);
                self.let_go_of_request(state, reason);
                Ok(())
            })?;
        }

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
            Err(Fault::Refused { status: 400, .. }) => return Ok(false),
            result => result?,
        }
        // If the list can't be read just now, the next look at the server finishes it.
        self.wake.notify_one();
        self.finish_recovery(era).await.map(|_| true)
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
            // Only in the server's own words, as in `take_back_once`. Any other 403 says nothing about the recovery.
            Err(Fault::Refused { status: 403, code }) if code == "notOnList" => return Ok(false),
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
                // Nor is it shown here as another device that asks.
                state.dismissed.insert(joining.id);
                self.decline_later(joining.id);
            }
            self.adopt(state, log).map(|()| true)
        })
    }
}

impl State {
    /// The last request ended, and this device still waits.
    pub(super) fn can_ask_again(&self) -> bool {
        matches!(self.phase, AccountPhase::Waiting { .. })
            && self.request_ended
            && !self.is_recovering
            && !self.is_starting_own
    }
}
