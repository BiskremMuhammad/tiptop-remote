//! `updates.rs` for C#. Only for a copy that no store brought: the app asks for nothing of this in a package, and here it would get nothing.

use std::{path::PathBuf, sync::Arc};

use tokio::sync::watch;

use super::moving;
use crate::{
    bindings::runtime,
    updates::{self, Loaded, Source, UpdateError, Version},
};

/// Where new versions come from. Make one and keep it.
#[derive(uniffi::Object)]
pub struct Updater {
    source: Source,
    place: PathBuf,
    own: u32,
}

/// A newer version that our key signed. Nothing of it is loaded yet.
#[derive(uniffi::Object)]
pub struct FoundUpdate {
    version: Version,
    source: Source,
    place: PathBuf,
    is_stopped: watch::Sender<bool>,
}

/// Loaded and checked. As long as it lives, nobody can change the file.
#[derive(uniffi::Object)]
pub struct LoadedUpdate(Loaded);

#[uniffi::export(with_foreign)]
pub trait UpdateProgress: Send + Sync {
    /// On a thread of the engine's.
    fn percent(&self, percent: u8);
}

#[uniffi::export]
impl Updater {
    /// `folder`: the app's own one. `own`: the build that runs. Fails in a package, or when Windows doesn't say what this is.
    #[uniffi::constructor]
    pub fn new(folder: String, own: u32) -> Result<Self, UpdateError> {
        if !matches!(moving::package(), Ok(None)) {
            return Err(UpdateError::Failed);
        }
        Ok(Self::with(
            Source::ours().ok_or(UpdateError::Failed)?,
            folder,
            own,
        ))
    }

    /// Deletes what the last update left. Not while one is loaded.
    pub fn clear(&self) {
        updates::clear(&self.place);
    }

    /// `highest`: the highest build that was ever found here.
    pub async fn look(&self, highest: u32) -> Result<Option<Arc<FoundUpdate>>, UpdateError> {
        let (source, place, own) = (self.source.clone(), self.place.clone(), self.own);
        run(async move {
            let found = updates::look(&source, own, highest).await?;
            Ok(found.map(|version| {
                Arc::new(FoundUpdate {
                    version,
                    source,
                    place,
                    is_stopped: watch::Sender::new(false),
                })
            }))
        })
        .await
    }
}

impl Updater {
    fn with(source: Source, folder: String, own: u32) -> Self {
        Self {
            source,
            place: PathBuf::from(folder).join("updates"),
            own,
        }
    }
}

#[cfg(feature = "demo")]
#[uniffi::export]
impl Updater {
    /// Takes versions from `home`, signed by `key`, so that GitHub's machine can try a whole update.
    #[uniffi::constructor]
    pub fn pretend(
        folder: String,
        own: u32,
        home: String,
        key: String,
    ) -> Result<Self, UpdateError> {
        let source = Source::pretend(&home, &key).ok_or(UpdateError::Failed)?;
        Ok(Self::with(source, folder, own))
    }
}

#[uniffi::export]
impl FoundUpdate {
    /// Such as `1.27.0105`.
    pub fn name(&self) -> String {
        self.version.name.clone()
    }
    pub fn build(&self) -> u32 {
        self.version.build
    }

    /// Ends `load` with `Failed`, and nothing of the file stays.
    pub fn stop(&self) {
        self.is_stopped.send_replace(true);
    }

    pub async fn load(
        &self,
        progress: Arc<dyn UpdateProgress>,
    ) -> Result<Arc<LoadedUpdate>, UpdateError> {
        let (source, version, place) = (
            self.source.clone(),
            self.version.clone(),
            self.place.clone(),
        );
        let mut is_stopped = self.is_stopped.subscribe();
        self.is_stopped.send_replace(false);
        run(async move {
            // The app may be slow to draw it, and that holds nothing up.
            let (told, mut hears) = watch::channel(0);
            let teller = tokio::task::spawn_blocking(move || {
                while tokio::runtime::Handle::current()
                    .block_on(hears.changed())
                    .is_ok()
                {
                    let percent = *hears.borrow_and_update();
                    progress.percent(percent);
                }
            });
            let work = updates::load(&source, &version, &place, |percent| {
                told.send_replace(percent);
            });
            let loaded = tokio::select! {
                loaded = work => loaded,
                _ = is_stopped.wait_for(|is| *is) => Err(UpdateError::Failed),
            };
            drop(told);
            let _ = teller.await;
            Ok(Arc::new(LoadedUpdate(loaded?)))
        })
        .await
    }
}

/// What happens after the installer.
#[derive(Clone, Copy, uniffi::Enum)]
pub enum AfterUpdate {
    Opens,
    /// With its window closed.
    OpensQuietly,
    StaysClosed,
}

#[uniffi::export]
impl LoadedUpdate {
    /// Checks the file again and starts the installer, with this person's rights. The app has to end right after that.
    pub fn start(&self, after: AfterUpdate) -> Result<(), UpdateError> {
        self.0.start(match after {
            AfterUpdate::Opens => &["/AFTER=opens"],
            AfterUpdate::OpensQuietly => &["/AFTER=quietly"],
            AfterUpdate::StaysClosed => &["/AFTER=closed"],
        })
    }
}

/// On the engine's threads. If the app stops waiting, it ends.
async fn run<T: Send + 'static>(
    work: impl Future<Output = Result<T, UpdateError>> + Send + 'static,
) -> Result<T, UpdateError> {
    struct EndOnDrop(tokio::task::AbortHandle);
    impl Drop for EndOnDrop {
        fn drop(&mut self) {
            self.0.abort();
        }
    }
    let task = runtime().map_err(|_| UpdateError::Failed)?.spawn(work);
    let _end = EndOnDrop(task.abort_handle());
    task.await.unwrap_or(Err(UpdateError::Failed))
}
