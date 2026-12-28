//! The made-up page of `rates.rs` through what the app itself sends pictures with: its encoders, its limits and its repeats. Nothing of
//! the screen is in it. For `measure.rs`, never in a release.

use std::{
    fs::File,
    io::Write,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, PoisonError},
    thread,
    time::{Duration, Instant},
};

use windows::{
    Win32::Graphics::{Direct3D11::*, Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM},
    core::Result,
};

use super::{
    encode::{ScreenEncoder, Screenshot},
    gpu::Gpu,
    measure::{answer, has_card, left, note, worked_in_all},
    rates::{Page, SIZE, scrolled},
};
use crate::{
    Channel, Error, H264, HEVC, VideoSender,
    bindings::runtime,
    channel::decode,
    message::{MessageType, VideoAck, VideoConfig},
    video::Picture,
};

const PICTURE: Duration = Duration::from_micros(16_667);
/// From the start of the program.
const LAST: Duration = Duration::from_secs(620);

/// Before the page stands still.
#[derive(Clone, Copy, Debug)]
enum Move {
    /// So many rows with each picture, for so many pictures.
    Scroll(i32, i32),
    /// Two long scrolls, two seconds apart.
    Twice,
    Jump,
    /// A cursor blinks for a minute, once a very fast scroll has emptied the store.
    Cursor,
}

/// `true`: with the relay's limit.
const MOVES: [(bool, Move, u64); 18] = [
    (false, Move::Scroll(60, 120), 20),
    (true, Move::Scroll(60, 120), 20),
    (true, Move::Scroll(24, 120), 6),
    (true, Move::Twice, 10),
    (true, Move::Jump, 4),
    (false, Move::Cursor, 0),
    (false, Move::Scroll(60, 120), 20),
    (true, Move::Scroll(60, 120), 20),
    (true, Move::Scroll(24, 120), 6),
    (true, Move::Twice, 10),
    (true, Move::Jump, 4),
    (true, Move::Cursor, 0),
    (false, Move::Scroll(60, 120), 20),
    (true, Move::Scroll(60, 120), 20),
    (true, Move::Scroll(24, 120), 6),
    (true, Move::Twice, 10),
    (true, Move::Jump, 4),
    (false, Move::Scroll(24, 120), 6),
];

/// What the viewer got.
struct Seen {
    path: PathBuf,
    /// For the kind of video that comes now: a changeover begins another one.
    file: Option<File>,
    name: String,
    config: Option<VideoConfig>,
    /// Of this file.
    count: usize,
    /// When each came, in which file and as which one, and its bytes.
    came: Vec<(Instant, String, usize, usize)>,
}

impl Seen {
    fn take(&mut self, picture: &Picture) {
        let mut data = Vec::new();
        if let Some(config) = self.config.take() {
            let end = if config.codec == H264 { "h264" } else { "h265" };
            let name = format!("{}.{end}", self.path.display());
            if name != self.name {
                (self.file, self.count) = (File::create(&name).ok(), 0);
                self.name = name;
            }
            data = config.annex_b();
        }
        data.extend_from_slice(&picture.data);
        if let Some(file) = &mut self.file {
            let _ = file.write_all(&data);
        }
        (self.came).push((Instant::now(), self.name.clone(), self.count, data.len()));
        self.count += 1;
    }
}

struct Line {
    gpu: Arc<Gpu>,
    page: Page,
    pool: Arc<Mutex<Vec<ID3D11Texture2D>>>,
    video: Arc<VideoSender<Screenshot>>,
    seen: Arc<Mutex<Seen>>,
    sender: crate::Sender,
}

impl Line {
    fn open(
        gpu: &Arc<Gpu>,
        codec: &'static str,
        relayed: bool,
        path: PathBuf,
    ) -> std::result::Result<Self, Error> {
        let runtime = runtime()?;
        let (near, far) = tokio::io::duplex(1 << 20);
        let (viewer, pc) =
            runtime.block_on(async { tokio::join!(Channel::connect(near), Channel::accept(far)) });
        let (mut viewer, mut pc) = (viewer?, pc?);
        viewer.allow_large_frames();
        pc.allow_large_frames();
        if relayed {
            pc.sender.set_relayed();
        }
        let sender = pc.sender.clone();
        let encoder = ScreenEncoder::new(gpu.clone(), codec);
        let started = VideoSender::start(encoder, sender.clone());
        let video = Arc::new(started.map_err(|_| Error::Closed)?);
        let confirmed = video.clone();
        runtime.spawn(async move {
            while let Ok((kind, payload)) = pc.receiver.receive().await {
                if kind == MessageType::VideoAck
                    && let Ok(ack) = decode::<VideoAck>(&payload)
                {
                    confirmed.confirm(ack.sequence);
                }
            }
        });
        let seen = Arc::new(Mutex::new(Seen {
            path,
            file: None,
            name: String::new(),
            config: None,
            count: 0,
            came: Vec::new(),
        }));
        let own = seen.clone();
        runtime.spawn(async move {
            while let Ok((kind, payload)) = viewer.receiver.receive().await {
                match kind {
                    MessageType::VideoConfig => {
                        let config = decode::<VideoConfig>(&payload).ok();
                        own.lock().unwrap_or_else(PoisonError::into_inner).config = config;
                    }
                    MessageType::VideoFrame => {
                        let Ok(picture) = Picture::parse(payload) else {
                            break;
                        };
                        let sequence = picture.sequence;
                        own.lock()
                            .unwrap_or_else(PoisonError::into_inner)
                            .take(&picture);
                        let ack = VideoAck { sequence };
                        if viewer
                            .sender
                            .send_json(MessageType::VideoAck, &ack)
                            .is_err()
                        {
                            break;
                        }
                    }
                    _ => {}
                }
            }
        });
        Ok(Self {
            gpu: gpu.clone(),
            page: Page::new().map_err(|_| Error::Closed)?,
            pool: Arc::default(),
            video,
            seen,
            sender,
        })
    }

    /// As if the screen had just changed to this.
    fn show(&self, y: i32, cursor: bool) -> Result<()> {
        let free = self
            .pool
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .pop();
        let kind = DXGI_FORMAT_B8G8R8A8_UNORM;
        let texture = match free {
            Some(texture) => texture,
            None => self.gpu.texture(SIZE, kind, D3D11_BIND_SHADER_RESOURCE)?,
        };
        let context = &self.gpu.context;
        unsafe {
            let from = self.page.row(y).cast();
            context.UpdateSubresource(&texture, 0, None, from, SIZE.0 * 4, 0);
            if cursor {
                let room = D3D11_BOX {
                    left: 300,
                    top: 402,
                    front: 0,
                    right: 302,
                    bottom: 418,
                    back: 1,
                };
                let dots = [0xFF00_0000u32; 32];
                context.UpdateSubresource(&texture, 0, Some(&room), dots.as_ptr().cast(), 8, 0);
            }
        }
        self.video.submit(Screenshot {
            texture,
            size: SIZE,
            pool: self.pool.clone(),
        });
        Ok(())
    }

    /// Where it ended.
    fn scroll(&self, step: i32, from: i32, pictures: i32) -> Result<i32> {
        let start = Instant::now();
        for i in 1..=pictures {
            self.show(scrolled(from + i * step), false)?;
            thread::sleep((start + PICTURE * i as u32).saturating_duration_since(Instant::now()));
        }
        Ok(scrolled(from + pictures * step))
    }

    fn since(&self, start: Instant) -> Vec<(Duration, String, usize, usize)> {
        let seen = self.seen.lock().unwrap_or_else(PoisonError::into_inner);
        (seen.came.iter())
            .filter(|(at, ..)| *at >= start)
            .map(|(at, name, count, bytes)| (*at - start, name.clone(), *count, *bytes))
            .collect()
    }

    fn measure(&self, name: &str, round: usize, how: Move, still: u64) -> Result<()> {
        // The page is sharp, and the store nearly full again.
        self.show(0, false)?;
        thread::sleep(Duration::from_secs(4));
        let from = round as i32 * 97;
        let y = match how {
            Move::Scroll(step, pictures) => self.scroll(step, from, pictures)?,
            Move::Twice => {
                let y = self.scroll(24, from, 180)?;
                thread::sleep(Duration::from_secs(2));
                self.scroll(24, y, 180)?
            }
            Move::Jump => {
                let y = scrolled(480 + from);
                self.show(y, false)?;
                y
            }
            Move::Cursor => {
                let y = self.scroll(60, from, 120)?;
                thread::sleep(Duration::from_secs(20));
                y
            }
        };
        let start = Instant::now();
        if matches!(how, Move::Cursor) {
            let worked = worked_in_all();
            for i in 0..113 {
                self.show(y, i % 2 == 0)?;
                thread::sleep(Duration::from_millis(530));
            }
            let (time, came) = (start.elapsed(), self.since(start));
            let bytes: usize = came.iter().map(|(.., bytes)| bytes).sum();
            let halves = came.iter().filter(|(at, ..)| *at > time / 2);
            let (late, late_bytes) = halves.fold((0, 0), |sum, it| (sum.0 + 1, sum.1 + it.3));
            note(&format!(
                "CURSOR: {name}: {} pictures and {bytes} bytes in {:.1} s, in the second half {late} and {late_bytes}; processor {:.1} % of one core, both ends and the page together",
                came.len(),
                time.as_secs_f64(),
                100.0 * (worked_in_all() - worked).as_secs_f64() / time.as_secs_f64()
            ));
            return Ok(());
        }
        thread::sleep(Duration::from_secs(still));
        let came = self.since(start);
        note(&format!(
            "STOPPED AT: {name}: page from row {y}, {} pictures after it, bytes in all {}",
            came.len(),
            came.iter().map(|(.., bytes)| bytes).sum::<usize>()
        ));
        for (at, file, count, bytes) in came {
            let file = Path::new(&file).file_name().unwrap_or_default();
            note(&format!(
                "CAME: {} {count} {y} {:.0} {bytes}",
                file.display(),
                at.as_secs_f64() * 1000.0
            ));
        }
        Ok(())
    }
}

pub fn send_all(folder: &Path) -> Result<()> {
    super::start_media()?;
    if let Err(error) = Page::new()?.save(&folder.join("page.bgra")) {
        note(&format!("couldn't keep the page: {:?}", error.kind()));
    }
    let ways: &[_] = if has_card() {
        &[(HEVC, true), (H264, true), (H264, false)]
    } else {
        &[(H264, false)]
    };
    for (codec, on_card) in ways {
        let mut gpu = Gpu::new(None)?;
        if !on_card {
            // Then the app stays with Windows' own.
            gpu.manager = None;
        }
        let gpu = Arc::new(gpu);
        for (round, (relayed, how, still)) in MOVES.into_iter().enumerate() {
            let what = format!("{how:?}")
                .replace(['(', ')', ' '], "")
                .replace(',', "x");
            let name = format!(
                "{codec}-{}-{}-{what}-{round}",
                if *on_card { "card" } else { "windows" },
                if relayed { 16 } else { 40 }
            );
            if left(LAST).is_zero() {
                note(&format!("{name}: left out, no time"));
                continue;
            }
            match Line::open(&gpu, codec, relayed, folder.join(&name)) {
                Ok(line) => {
                    let done = line.measure(&name, round, how, still);
                    if done.is_err() {
                        note(&format!("{name}: {}", answer(&done)));
                    }
                    line.sender.close();
                }
                Err(error) => note(&format!("{name}: doesn't open: {error}")),
            }
        }
    }
    Ok(())
}
