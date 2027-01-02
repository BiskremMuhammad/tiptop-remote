//! What happens after a device was opened.

use std::{
    path::PathBuf,
    pin::pin,
    sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError},
    time::Duration,
};

use bytes::BytesMut;
use tokio::time::{Instant, MissedTickBehavior, interval, sleep_until};

use crate::{
    OPEN_TIMEOUT, Opened, PATIENCE,
    channel::{Receiver, Sender, decode},
    displays::Choice,
    error::{Error, PlatformError},
    files::{FileNews, FileProgress, FileTransfers},
    message::{
        Button, Clipboard, DenialReason, Display, Displays, Key, MessageType, NoPicture, Pointer,
        PreviewRequest, Scroll, ShowDisplay, Text, VideoAck, VideoConfig, VideoRequest,
    },
    peers::{Peer, PeerStore},
    previews::{Asking, Previews, SmallPicture, Wish},
    screens::{Gate, Screens},
    video::{H264, HEVC, Picture, Pictures, VideoSender},
};

const PING_EVERY: Duration = Duration::from_secs(1);
/// Someone who answers pings has been gone for this long. TCP alone would take many minutes to notice, and through the relay
/// it is not even our TCP.
const SILENCE: Duration = Duration::from_secs(20);
/// After a longer break between two looks this device slept, and nothing could arrive meanwhile.
const SLEPT: Duration = Duration::from_secs(5);

/// What a viewer hears about besides pictures. Return quickly: these run on the thread that reads from the network.
#[cfg_attr(feature = "uniffi", uniffi::export(foreign))]
pub trait SessionEvents: Send + Sync {
    /// Text was copied on the other device.
    fn clipboard(&self, text: String) -> Result<(), PlatformError>;
    /// Network round trip, about once a second.
    fn round_trip(&self, milliseconds: f64) -> Result<(), PlatformError>;
    /// Files were copied on the other device and can be fetched. `count` 0: no longer.
    fn files_copied(&self, id: u32, count: u32, name: String) -> Result<(), PlatformError>;
    /// Files are on their way, arrived or didn't. For files only, these two run on a thread of their own.
    fn files_moved(&self, progress: FileProgress) -> Result<(), PlatformError>;
    /// All displays of the other computer, the main one first: at the beginning, and when something changes. A list ends the waiting for
    /// a display that was asked for. Never called when the other computer knows only its main one.
    fn displays(&self, displays: Vec<Display>) -> Result<(), PlatformError>;
    /// A small still picture of this display, after [`ViewerSession::show_previews`]. `None`: there is none, so also drop an older one.
    /// Keep it in memory only while the choice is open. This one runs on a thread of its own.
    fn preview(&self, display: u32, picture: Option<SmallPicture>) -> Result<(), PlatformError>;
    /// The other device or the network ended it. Not called when this side left.
    fn ended(&self) -> Result<(), PlatformError>;
}

/// One open device, seen from the viewer. Dropping it ends it; opening again asks again.
pub struct ViewerSession {
    pub host: Peer,
    sender: Sender,
    pictures: Arc<Pictures>,
    choice: Arc<Mutex<Choice>>,
    asking: Arc<Asking>,
    problem: Arc<OnceLock<Error>>,
    files: Option<Arc<FileTransfers>>,
}

impl ViewerSession {
    /// For an app that can show every codec. Must run inside a tokio runtime.
    pub fn start(opened: Opened, events: Arc<dyn SessionEvents>) -> Self {
        Self::showing(opened, vec![HEVC.into(), H264.into()], None, events)
    }

    /// `codecs`: what the app can show, best first. [`H264`] always belongs on it, because not every computer can make another.
    /// `inbox`: where received files go. Without it there are no files, either way.
    pub fn showing(
        opened: Opened,
        codecs: Vec<String>,
        inbox: Option<PathBuf>,
        events: Arc<dyn SessionEvents>,
    ) -> Self {
        let Opened {
            channel,
            peer,
            trusted,
            ..
        } = opened;
        let key = peer.key.clone();
        // Hosts send HEVC unless told otherwise. This goes out before anything else.
        if !codecs.iter().any(|codec| codec == HEVC) {
            let codecs = codecs.clone();
            let _ = (channel.sender).send_json(MessageType::VideoRequest, &VideoRequest { codecs });
        }
        let pictures = Arc::new(Pictures::new(channel.sender.clone(), codecs));
        let files = inbox.and_then(|inbox| {
            let events = events.clone();
            let files = FileTransfers::start(channel.sender.clone(), false, inbox, move |news| {
                let _ = match news {
                    FileNews::Copied { id, count, name } => events.files_copied(id, count, name),
                    FileNews::Moved(progress) => events.files_moved(progress),
                };
            });
            files.ok().map(Arc::new)
        });
        let choice = Arc::new(Mutex::new(Choice::default()));
        let asking = Arc::new(Asking::default());
        let problem = Arc::new(OnceLock::new());
        let session = Self {
            host: peer,
            sender: channel.sender.clone(),
            pictures: pictures.clone(),
            choice: choice.clone(),
            asking: asking.clone(),
            problem: problem.clone(),
            files: files.clone(),
        };
        tokio::spawn(async move {
            let why = tokio::select! {
                why = read(channel.receiver, &channel.sender, &pictures, &choice, &asking, files.as_deref(), &events) => why,
                why = asking.run(&channel.sender) => match why {},
                () = trusted.removal(&key) => Error::HostChanged,
            };
            channel.sender.close();
            if let Some(files) = files {
                files.close();
            }
            let _ = problem.set(why);
            // Already over means that this side left.
            if pictures.end() {
                let _ = events.ended();
            }
        });
        session
    }

    /// Over this network, and not through the account server's relay.
    pub fn is_direct(&self) -> bool {
        !self.sender.is_relayed()
    }

    /// Why it ended, or `None` while it is open. Usually `Closed`.
    pub fn problem(&self) -> Option<Error> {
        self.problem.get().cloned()
    }

    /// The next picture in order, waiting for it if needed. `None` when the session is over. One caller at a time.
    /// Taking a picture confirms it, so ask for one only when the decoder has room.
    pub async fn next_picture(&self) -> Option<Picture> {
        let picture = self.pictures.next().await?;
        self.choice().taken(picture.display, picture.is_alone);
        Some(picture)
    }

    /// Call it when the first picture is on the screen. The session ends when that takes 15 seconds from its arrival.
    pub fn shown(&self) {
        self.pictures.shown();
    }

    /// The decoder can't cope with HEVC after all. Computers too old to know this keep sending it.
    pub fn show_only_h264(&self) {
        self.pictures.begin_again();
        let codecs = vec![H264.into()];
        let _ = (self.sender).send_json(MessageType::VideoRequest, &VideoRequest { codecs });
    }

    /// For a decoder that lost its state. Skips everything until a keyframe, which comes with its `config` again.
    pub fn restart_video(&self) {
        self.pictures.restart();
    }

    /// Files both ways, if the app has a place for them.
    pub fn files(&self) -> Option<&FileTransfers> {
        self.files.as_deref()
    }

    pub fn pointer(&self, x: f64, y: f64) {
        let Some(display) = self.choice().place() else {
            return;
        };
        if let Some(pointer) = (Pointer { x, y, display }).bounded() {
            self.post(MessageType::Pointer, &pointer);
        }
    }

    /// `display` is filled in here.
    pub fn button(&self, button: Button) {
        let place = Pointer {
            x: button.x,
            y: button.y,
            display: None,
        };
        let Some(Pointer { x, y, .. }) = place.bounded() else {
            return;
        };
        let mut choice = self.choice();
        // One that is let go always counts.
        if button.down && choice.place().is_none() {
            return;
        }
        if button.down && matches!(button.button, 0 | 1) {
            choice.click();
        }
        let display = choice.display();
        // Still locked, so that nobody types before it has gone out.
        self.post(
            MessageType::Button,
            &Button {
                x,
                y,
                display,
                ..button
            },
        );
    }

    pub fn scroll(&self, scroll: Scroll) {
        let Some(display) = self.choice().place() else {
            return;
        };
        if scroll.dx.is_finite() && scroll.dy.is_finite() {
            self.post(MessageType::Scroll, &Scroll { display, ..scroll });
        }
    }

    /// Shows this one of [`SessionEvents::displays`]. `false`: it isn't on the last list. The old picture stays until the new one is there,
    /// and meanwhile no pointer, scroll or click goes out.
    pub fn show_display(&self, id: u32) -> bool {
        let is_there = self.choice().ask(id);
        if is_there {
            self.post(MessageType::ShowDisplay, &ShowDisplay { id });
        }
        is_there
    }

    /// `true` while the person has the choice open, and the app is in front and unlocked. Then the other displays are asked for small
    /// pictures, one after the other, and [`SessionEvents::preview`] brings them. A computer that knows only its main one is never asked.
    pub fn show_previews(&self, are_shown: bool) {
        let others = are_shown.then(|| self.choice().others());
        self.asking.show(others);
    }

    /// Call it when the first picture of another [`display`](Picture::display) is on the screen, and then say where the pointer is.
    pub fn seen(&self, display: u32) {
        self.choice().seen(display);
    }

    /// How long ago the last piece of a picture or of something else that is big arrived. On a slow line a new display may take long: give up
    /// only when 5 seconds passed since asking and since the last piece.
    pub fn since_piece(&self) -> Duration {
        self.sender.since_piece()
    }

    /// The display in the picture that is on the screen. `None`: the other computer knows only its main one.
    pub fn shown_display(&self) -> Option<u32> {
        self.choice().shown()
    }

    /// After a change of the display keys and text go nowhere until a left or right click. Then a paste shouldn't send the clipboard.
    pub fn typing_waits(&self) -> bool {
        self.choice().typing_waits()
    }

    fn choice(&self) -> MutexGuard<'_, Choice> {
        self.choice.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn key(&self, key: Key) {
        if key.down && self.typing_waits() {
            return;
        }
        self.post(MessageType::Key, &key);
    }

    /// What an on-screen keyboard typed. Return, Tab, the space bar and shortcuts go through [`key`](Self::key).
    pub fn type_text(&self, text: &str) {
        if self.typing_waits() {
            return;
        }
        for part in Text::parts(text) {
            self.post(MessageType::Text, &part);
        }
    }

    /// Lets go of every key and button. Call it when the app loses focus.
    pub fn release_all(&self) {
        let _ = self.sender.send(MessageType::ReleaseAll, &[]);
    }

    /// Never call it for text a password manager marked as secret. `false` if it is empty or too long to send.
    pub fn send_clipboard(&self, text: String) -> bool {
        self.sender.send_clipboard(text)
    }

    /// Closes the connection at once.
    pub fn leave(&self) {
        self.pictures.end();
        self.sender.close();
    }

    fn post(&self, kind: MessageType, message: &impl serde::Serialize) {
        let _ = self.sender.send_json(kind, message);
    }
}

impl Drop for ViewerSession {
    fn drop(&mut self) {
        self.leave();
    }
}

/// Reads until something ends it. A failure closes the connection.
async fn read(
    mut receiver: Receiver,
    sender: &Sender,
    pictures: &Pictures,
    choice: &Mutex<Choice>,
    asking: &Arc<Asking>,
    files: Option<&FileTransfers>,
    events: &Arc<dyn SessionEvents>,
) -> Error {
    let result = keep_reading(
        &mut receiver,
        sender,
        pictures,
        choice,
        asking,
        files,
        events,
    )
    .await;
    result.err().unwrap_or(Error::Closed)
}

async fn keep_reading(
    receiver: &mut Receiver,
    sender: &Sender,
    pictures: &Pictures,
    choice: &Mutex<Choice>,
    asking: &Arc<Asking>,
    files: Option<&FileTransfers>,
    events: &Arc<dyn SessionEvents>,
) -> Result<(), Error> {
    let started = Instant::now();
    let mut ticks = interval(PING_EVERY);
    ticks.set_missed_tick_behavior(MissedTickBehavior::Delay);
    // While pictures wait for the decoder nothing is read, and that isn't silence.
    let mut busy = started;
    let (mut looked, mut awake) = (started, started);
    loop {
        let (kind, payload) = tokio::select! {
            message = receiver.receive() => message?,
            _ = ticks.tick() => {
                if looked.max(busy).elapsed() > SLEPT {
                    awake = Instant::now();
                }
                looked = Instant::now();
                if receiver.heard().max(busy).max(awake).elapsed() > SILENCE {
                    return Err(Error::TimedOut);
                }
                if pictures.is_useless() {
                    return Err(Error::NeedsUpdate);
                }
                // However well it answers, the person looks at nothing. A picture that is still arriving may take longer.
                let since = pictures.began_again().unwrap_or(started).max(awake);
                let arriving = receiver.arriving().max(awake);
                let nothing_new = since.max(arriving).elapsed() > PATIENCE;
                let endless = since.elapsed() > OPEN_TIMEOUT && !pictures.is_shown();
                let never_came = nothing_new && !pictures.has_begun();
                if never_came || endless || pictures.stays_dark(arriving) {
                    return Err(Error::NoPicture { allowed: true });
                }
                if pictures.stays_old(receiver.arriving(), receiver.heard()) {
                    return Err(Error::NoPicture { allowed: true });
                }
                sender.send(MessageType::Ping, &(started.elapsed().as_nanos() as u64).to_be_bytes())?;
                continue;
            }
        };
        // The platform's own errors have nowhere to go, and must not end the session.
        let _ = match kind {
            MessageType::VideoConfig => {
                pictures.configure(decode::<VideoConfig>(&payload)?.check()?);
                Ok(())
            }
            MessageType::VideoFrame => {
                pictures.put(Picture::parse(payload)?).await;
                Ok(())
            }
            MessageType::NoPicture => {
                let allowed = decode::<NoPicture>(&payload)?.reason != NoPicture::NOT_ALLOWED;
                return Err(Error::NoPicture { allowed });
            }
            MessageType::Pong => match payload[..].try_into().map(u64::from_be_bytes) {
                Ok(sent) if sent <= started.elapsed().as_nanos() as u64 => events
                    .round_trip((started.elapsed().as_nanos() as u64 - sent) as f64 / 1_000_000.0),
                _ => Ok(()),
            },
            MessageType::Clipboard => {
                let Clipboard { text } = decode(&payload)?;
                if text.len() <= Clipboard::LIMIT {
                    events.clipboard(text)
                } else {
                    Ok(())
                }
            }
            // One that can't be read, or makes no sense, is ignored.
            MessageType::Displays => match Displays::read(&payload) {
                Some(Displays { displays }) => {
                    let mut own = choice.lock().unwrap_or_else(PoisonError::into_inner);
                    own.listed(displays.clone());
                    asking.listed(own.others(), &displays);
                    drop(own);
                    pictures.listed(displays.len() == 1);
                    events.displays(displays)
                }
                None => Ok(()),
            },
            MessageType::Preview => {
                asking.answered(&payload, events);
                Ok(())
            }
            _ => {
                about_files(files, kind, payload)?;
                Ok(())
            }
        };
        busy = Instant::now();
    }
}

/// Without files they are ignored, like messages from a newer version. The other side then says that this one needs an update.
fn about_files(
    files: Option<&FileTransfers>,
    kind: MessageType,
    payload: BytesMut,
) -> Result<(), Error> {
    let is_known = match files {
        Some(files) => files.receive(kind, payload)?,
        None => kind.is_about_files(),
    };
    is_known.then_some(()).ok_or(Error::unexpected(kind))
}

/// What the viewer's person does. Everything here comes from an authenticated device, and is still only as good as that device.
pub trait HostInput: Send {
    fn pointer(&mut self, pointer: Pointer);
    fn button(&mut self, button: Button);
    fn scroll(&mut self, scroll: Scroll);
    fn key(&mut self, key: Key);
    /// Type these characters, whatever this computer's keyboard language is.
    fn text(&mut self, text: String);
    /// Let go of every held key and button. Also called when the session ends, however it ends.
    fn release_all(&mut self);
    fn clipboard(&mut self, text: String);
    /// From now on `x` and `y` are parts of this display, in the platform's own places. Only for a computer that gives [`Screens`].
    fn shows(&mut self, _display: &Display) {}
    /// Let go of this button where the pointer is. Its message belongs to a picture that isn't shown any more.
    fn let_go(&mut self, _button: u8) {}
}

/// Without a first picture for this long, the host says so and ends the session. The viewer would do the same after [`PATIENCE`], but
/// without knowing that it isn't the line.
const FIRST_PICTURE: Duration = Duration::from_secs(13);

/// One authenticated viewer, seen from the computer it opened.
pub struct HostSession {
    pub viewer: Peer,
    trusted: Arc<PeerStore>,
    sender: Sender,
    receiver: Receiver,
    first_picture: Instant,
    /// Put them here before [`run`](Self::run), to take and give files.
    pub files: Option<Arc<FileTransfers>>,
    /// Put them here before [`run`](Self::run), so that the viewer can choose between several displays.
    pub screens: Option<Arc<Screens>>,
    /// The same for small pictures of them, for all sessions together.
    pub previews: Option<Arc<Previews>>,
}

impl HostSession {
    pub fn new(opened: Opened) -> Self {
        let Opened {
            channel,
            peer,
            trusted,
            ..
        } = opened;
        Self {
            viewer: peer,
            trusted,
            sender: channel.sender,
            receiver: channel.receiver,
            first_picture: Instant::now() + FIRST_PICTURE,
            files: None,
            screens: None,
            previews: None,
        }
    }

    /// For [`VideoSender::start`], and to end the session from elsewhere: `close` takes effect at once.
    pub fn sender(&self) -> Sender {
        self.sender.clone()
    }

    /// Whether it ended before [`run`](Self::run) began: closed from elsewhere, or the device isn't trusted any more. For what takes
    /// long until then.
    pub fn is_over(&self) -> impl Fn() -> bool + Send + 'static {
        let (sender, trusted) = (self.sender.clone(), self.trusted.clone());
        let key = self.viewer.key.clone();
        move || sender.is_closed() || trusted.peer(&key).is_none()
    }

    /// The time for the first picture. [`run`](Self::run) keeps to it by itself. Whoever needs long until then does it with
    /// [`Sender::no_picture`].
    pub fn first_picture_until(&self) -> Instant {
        self.first_picture
    }

    /// Applies input until the viewer leaves or something breaks, and returns why it ended.
    pub async fn run<P: Send + Sync + 'static>(
        mut self,
        video: &VideoSender<P>,
        input: &mut dyn HostInput,
    ) -> Error {
        let input = ReleaseWhenDone(input);
        // Every viewer there ever was sends a ping each second, so one that never does is gone too.
        let started = Instant::now();
        let mut removal = pin!(self.trusted.removal(&self.viewer.key));
        let mut is_first_due = true;
        let screens = self.screens.take();
        // Which display the viewer wants a small picture of. Only the last wish waits.
        let wish = Wish::default();
        let small = self.previews.take().zip(screens.clone());
        let mut painting = pin!(async {
            if let Some((previews, screens)) = small {
                previews.serve(&wish, &screens, video, &self.sender).await;
            }
            std::future::pending::<()>().await;
        });
        let mut gate = screens.map(|screens| Gate::new(screens, self.sender.clone(), video));
        loop {
            let due = gate.as_mut().and_then(|gate| gate.look(video, input.0));
            let screens = gate.as_ref().map(Gate::screens);
            let gone = self.receiver.heard().max(started) + SILENCE;
            let message = tokio::select! {
                biased;
                () = &mut removal => Err(Error::Denied { reason: DenialReason::UnknownDevice }),
                // Before the messages, or a busy viewer could keep it from ever being looked at.
                () = sleep_until(self.first_picture), if is_first_due => {
                    is_first_due = false;
                    if video.has_sent() {
                        continue;
                    }
                    self.sender.no_picture();
                    Err(Error::NoPicture { allowed: true })
                }
                // A display came, went or has its first picture.
                () = async {
                    match &screens {
                        Some(screens) => screens.news().await,
                        None => std::future::pending().await,
                    }
                } => continue,
                () = sleep_until(due.unwrap_or(gone)), if due.is_some() => continue,
                () = &mut painting => continue,
                message = self.receiver.receive() => message,
                () = sleep_until(gone) => {
                    if self.receiver.heard().max(started) + SILENCE > gone {
                        continue;
                    }
                    Err(Error::TimedOut)
                }
            };
            if let Err(error) = message.and_then(|(kind, payload)| match kind {
                kind if kind.is_about_files() => about_files(self.files.as_deref(), kind, payload),
                MessageType::PreviewRequest => {
                    if let Some(PreviewRequest { id }) = PreviewRequest::read(&payload)
                        && let Some(gate) = &gate
                        && gate.screens().is_listed(id)
                    {
                        wish.put(id);
                    }
                    Ok(())
                }
                kind => match &mut gate {
                    Some(gate) => apply_shown(kind, &payload, &self.sender, video, input.0, gate),
                    None => apply(kind, &payload, &self.sender, video, input.0),
                },
            }) {
                self.sender.close();
                if let Some(files) = &self.files {
                    files.close();
                }
                return error;
            }
        }
    }
}

/// Also when the future of `run` is dropped.
struct ReleaseWhenDone<'a>(&'a mut dyn HostInput);

impl Drop for ReleaseWhenDone<'_> {
    fn drop(&mut self) {
        self.0.release_all();
    }
}

/// [`apply`] for a computer that sent a list of its displays.
fn apply_shown<P: Send + Sync + 'static>(
    kind: MessageType,
    payload: &[u8],
    sender: &Sender,
    video: &VideoSender<P>,
    input: &mut dyn HostInput,
    gate: &mut Gate,
) -> Result<(), Error> {
    match kind {
        MessageType::ShowDisplay => gate.show(payload, video),
        MessageType::Pointer => gate.pointer(pointer(payload)?, video, input),
        MessageType::Button => gate.button(button(payload)?, video, input),
        MessageType::Scroll => gate.scroll(decode(payload)?, video, input),
        MessageType::Key => gate.key(decode(payload)?, input),
        MessageType::Text => {
            let text = decode::<Text>(payload)?.plain();
            if gate.types() {
                input.text(text);
            }
        }
        MessageType::ReleaseAll => gate.release_all(input),
        _ => return apply(kind, payload, sender, video, input),
    }
    Ok(())
}

fn pointer(payload: &[u8]) -> Result<Pointer, Error> {
    let outside = || Error::broken("position outside the screen");
    (decode::<Pointer>(payload)?.bounded()).ok_or_else(outside)
}

fn button(payload: &[u8]) -> Result<Button, Error> {
    let button: Button = decode(payload)?;
    let place = Pointer {
        x: button.x,
        y: button.y,
        display: None,
    };
    let outside = || Error::broken("position outside the screen");
    let Pointer { x, y, .. } = place.bounded().ok_or_else(outside)?;
    Ok(Button { x, y, ..button })
}

fn apply<P: Send + Sync + 'static>(
    kind: MessageType,
    payload: &[u8],
    sender: &Sender,
    video: &VideoSender<P>,
    input: &mut dyn HostInput,
) -> Result<(), Error> {
    match kind {
        MessageType::VideoAck => video.confirm(decode::<VideoAck>(payload)?.sequence),
        MessageType::KeyframeRequest => video.request_keyframe(),
        MessageType::VideoRequest => video.request(decode::<VideoRequest>(payload)?.codecs),
        MessageType::Pointer => input.pointer(pointer(payload)?),
        MessageType::Button => input.button(button(payload)?),
        MessageType::Scroll => input.scroll(decode(payload)?),
        MessageType::Key => input.key(decode(payload)?),
        MessageType::Text => input.text(decode::<Text>(payload)?.plain()),
        MessageType::ReleaseAll => input.release_all(),
        MessageType::Clipboard => {
            let clipboard: Clipboard = decode(payload)?;
            if clipboard.text.len() <= Clipboard::LIMIT {
                input.clipboard(clipboard.text);
            }
        }
        MessageType::Ping => sender.send(MessageType::Pong, payload)?,
        // Not on a list, because this computer sent none.
        MessageType::ShowDisplay => {}
        _ => return Err(Error::unexpected(kind)),
    }
    Ok(())
}

impl Pointer {
    fn bounded(self) -> Option<Self> {
        (self.x.is_finite() && self.y.is_finite()).then(|| Self {
            x: self.x.clamp(0.0, 1.0),
            y: self.y.clamp(0.0, 1.0),
            ..self
        })
    }
}

impl Sender {
    /// Tells the viewer that this computer can't show its screen, and ends the session.
    pub fn no_picture(&self) {
        let reason = NoPicture::FAILED.into();
        let _ = self.send_json(MessageType::NoPicture, &NoPicture { reason });
        self.close();
    }

    /// Never call it for text a password manager marked as secret. `false` if it is empty or too long to send.
    pub fn send_clipboard(&self, text: String) -> bool {
        let fits = !text.is_empty() && text.len() <= Clipboard::LIMIT;
        fits && self
            .send_json(MessageType::Clipboard, &Clipboard { text })
            .is_ok()
    }
}
