//! The owner's name and picture and what they call their devices, the same on all of them.
//!
//! For showing only. The server could change it, so nothing depends on it: see "Name, picture and device names" in `ACCOUNT.md`.

use std::{collections::BTreeMap, sync::Arc};

use hyper::Method;
use serde::{Deserialize, Serialize};
use serde_json::json;
use tiptop_account::{Id, Record};

use super::{
    AccountPhase, AccountProblem, Fault, Inner, State, text,
    wire::{Nothing, ServedProfile},
};
use crate::{b64, peers::device_name};

const LARGEST: usize = 128 * 1024;
const LARGEST_PHOTO: usize = 64 * 1024;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub(super) struct Profile {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    /// A small square JPEG that one of the apps made.
    #[serde(with = "b64::option", skip_serializing_if = "Option::is_none")]
    pub photo: Option<Vec<u8>>,
    /// By device id. A device that isn't here goes by the name it gave itself.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub devices: Option<BTreeMap<String, String>>,
}

/// Name and picture from Google, for an account that has none.
#[derive(Clone, Default)]
pub(super) struct Introduction {
    pub name: Option<String>,
    pub picture: Option<String>,
}

impl Profile {
    /// From the server, so not to be believed. One we can't read is as good as none.
    fn read(body: Option<Vec<u8>>) -> Self {
        let mut profile = body
            .filter(|body| body.len() <= LARGEST)
            .and_then(|body| serde_json::from_slice::<Self>(&body).ok())
            .unwrap_or_default();
        profile.name = profile.name.as_deref().and_then(clean);
        profile.photo.take_if(|photo| !is_photo(photo));
        profile.devices = profile.devices.map(|names| {
            let known = names.into_iter().filter(|(id, _)| id.parse::<Id>().is_ok());
            known
                .filter_map(|(id, name)| Some((id, clean(&name)?)))
                .collect()
        });
        profile
    }
}

/// Without anything that could disguise it. `None` when nothing is left.
fn clean(name: &str) -> Option<String> {
    Some(device_name(name)).filter(|name| name != "Unnamed device")
}

fn is_photo(photo: &[u8]) -> bool {
    photo.len() <= LARGEST_PHOTO && photo.starts_with(&[0xFF, 0xD8, 0xFF])
}

/// Only Google's own pictures are fetched.
fn is_googles(address: &str) -> bool {
    let Ok(address) = address.parse::<hyper::Uri>() else {
        return false;
    };
    let is_plain = address
        .authority()
        .is_some_and(|authority| !authority.as_str().contains(['@', ':']));
    let host = address.host().unwrap_or_default();
    is_plain && address.scheme_str() == Some("https") && host.ends_with(".googleusercontent.com")
}

impl State {
    /// What the owner calls it, or the name it gave itself.
    pub(super) fn name_of(&self, id: Id, record: &Record) -> String {
        let names = self.profile.devices.as_ref();
        let given = names.and_then(|names| names.get(&id.to_string()));
        given.cloned().unwrap_or_else(|| device_name(&record.name))
    }

    /// With the signed name too: a wrong one could make someone remove the wrong device.
    pub(super) fn full_name_of(&self, id: Id, record: &Record) -> String {
        let (name, own) = (self.name_of(id, record), device_name(&record.name));
        if name == own {
            own
        } else {
            format!("{name} ({own})")
        }
    }
}

impl Inner {
    pub(super) async fn rename(&self, era: u64, name: &str) -> Result<(), Fault> {
        self.edit(era, |_, profile| profile.name = clean(name))
            .await
    }

    pub(super) async fn set_photo(&self, era: u64, photo: Option<Vec<u8>>) -> Result<(), Fault> {
        if photo.as_ref().is_some_and(|photo| !is_photo(photo)) {
            let why = "that isn't a small JPEG".into();
            return Err(Fault::Problem(AccountProblem::Device { why }));
        }
        self.edit(era, |_, profile| profile.photo.clone_from(&photo))
            .await
    }

    /// An empty name gives a device back its own.
    pub(super) async fn rename_device(&self, era: u64, id: Id, name: &str) -> Result<(), Fault> {
        self.edit(era, |state, profile| {
            let Some(log) = &state.log else { return };
            let mut names = profile.devices.take().unwrap_or_default();
            // Those that left the account go too.
            names.retain(|id, _| id.parse().is_ok_and(|id| log.device(id).is_some()));
            names.remove(&id.to_string());
            if let Some(device) = log.device(id)
                && let Some(name) = clean(name)
                && name != device_name(&device.record.name)
            {
                names.insert(id.to_string(), name);
            }
            profile.devices = Some(names);
        })
        .await
    }

    /// Gets the newest one if the server has another than we do.
    pub(super) async fn fetch_profile(self: &Arc<Self>, era: u64) -> Result<(), Fault> {
        let had = self.change(era, |state| Ok(state.profile_version))?;
        let new = self.profile(era, had).await?;
        let version = new.version;
        let introduction = self.change(era, |state| {
            // A change made here meanwhile is newer than this answer.
            if state.profile_version != had {
                return Ok(None);
            }
            if version != had {
                self.use_profile(state, Profile::read(new.body), version)?;
            }
            Ok(state.introduction.take().filter(|_| version == 0))
        })?;
        if let Some(introduction) = introduction {
            // Nobody waits for a picture.
            let inner = self.clone();
            self.runtime.spawn(async move {
                let _ = inner.introduce(era, introduction).await;
            });
        }
        Ok(())
    }

    async fn introduce(&self, era: u64, new: Introduction) -> Result<(), Fault> {
        let name = new.name.as_deref().and_then(clean);
        let picture = new.picture.filter(|address| is_googles(address));
        let photo = match picture {
            // Google sends a small one. It has nothing in it but the picture.
            Some(address) => self.server.picture(&address, LARGEST_PHOTO).await,
            None => None,
        };
        let photo = photo.filter(|photo| is_photo(photo));
        if name.is_none() && photo.is_none() {
            return Ok(());
        }
        // Whatever a person typed meanwhile counts more.
        self.edit(era, |_, profile| {
            profile.name = profile.name.take().or_else(|| name.clone());
            profile.photo = profile.photo.take().or_else(|| photo.clone());
        })
        .await
    }

    /// Makes one change on top of the newest profile, and again if another device was quicker.
    async fn edit(
        &self,
        era: u64,
        change: impl Fn(&State, &mut Profile) + Send,
    ) -> Result<(), Fault> {
        let mut tries = 0;
        loop {
            let next = self.change(era, |state| {
                if state.phase != AccountPhase::Active {
                    return Err(Fault::Outdated);
                }
                state.problem = None;
                let mut next = state.profile.clone();
                change(state, &mut next);
                let is_new = next != state.profile || state.profile_version < 0;
                Ok(is_new.then_some((next, state.profile_version.max(0) + 1)))
            })?;
            let Some((next, version)) = next else {
                return Ok(());
            };
            let body = serde_json::to_vec(&next).map_err(|_| Fault::server("request"))?;
            let body = json!({ "version": version, "body": text(body) });
            let sent = self.ask::<Nothing>(era, Method::PUT, "profile", Some(body));
            match sent.await {
                Err(fault) if fault.is_refusal(409) && tries < 3 => {
                    tries += 1;
                    let new = self.profile(era, -1).await?;
                    self.change(era, |state| {
                        self.use_profile(state, Profile::read(new.body), new.version)
                    })?;
                }
                sent => {
                    sent?;
                    return self.change(era, |state| self.use_profile(state, next, version));
                }
            }
        }
    }

    async fn profile(&self, era: u64, have: i64) -> Result<ServedProfile, Fault> {
        let path = format!("profile?have={have}");
        self.ask(era, Method::GET, &path, None).await
    }

    fn use_profile(&self, state: &mut State, profile: Profile, version: i64) -> Result<(), Fault> {
        let is_renamed = profile.devices != state.profile.devices;
        state.profile = profile;
        state.profile_version = version;
        // Only for showing, so if this can't be saved it is merely fetched again after a restart.
        let _ = self.save(state);
        if is_renamed {
            self.trust(state)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_the_server_says_is_cleaned_up() {
        let id = "a".repeat(32);
        let read = |body: serde_json::Value| Profile::read(Some(body.to_string().into_bytes()));
        let small = [&[0xFF, 0xD8, 0xFF][..], &[0; 100]].concat();
        let profile = read(json!({
            "name": "\u{202E}Sam\n", "photo": text(&small), "devices": { &id: " Desk ", "short": "y" }, "later": 1,
        }));
        assert_eq!(profile.name.as_deref(), Some("Sam"));
        assert_eq!(profile.photo.as_ref(), Some(&small));
        assert_eq!(profile.devices, Some([(id.clone(), "Desk".into())].into()));

        let mut large = small.clone();
        large.resize(LARGEST_PHOTO + 1, 0);
        for photo in [large, b"<svg>".to_vec()] {
            assert_eq!(read(json!({ "photo": text(photo) })).photo, None);
        }
        let empty = read(json!({ "name": " \u{200B}", "devices": { id: "  " } }));
        assert_eq!((empty.name, empty.devices), (None, Some([].into())));
        for body in [
            None,
            Some(b"nonsense".to_vec()),
            Some(vec![b' '; LARGEST + 1]),
        ] {
            assert_eq!(Profile::read(body), Profile::default());
        }
    }

    #[test]
    fn only_googles_own_pictures_are_fetched() {
        assert!(is_googles("https://lh3.googleusercontent.com/a/b=s96-c"));
        for address in [
            "http://lh3.googleusercontent.com/a",
            "https://example.com/a",
            "https://googleusercontent.com.example.com/a",
            "https://lh3.googleusercontent.com:8443/a",
            "https://lh3.googleusercontent.com@example.com/a",
            "/a",
            "",
        ] {
            assert!(!is_googles(address), "{address}");
        }
    }
}
