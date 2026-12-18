// Only fetch visible artwork. Never send track names, tokens or ids to the CDN.
use crate::music::Library;
use egui::{ColorImage, Rect, TextureHandle, TextureOptions, Ui};
use reqwest::blocking::Client;
use std::{
    cell::RefCell,
    collections::{HashMap, HashSet},
    io::{Cursor, Read},
    sync::mpsc::{self, Receiver, SyncSender},
    time::{Duration, Instant},
};

pub fn client() -> Option<Client> {
    Client::builder()
        .timeout(Duration::from_secs(6))
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .ok()
}

pub fn fetch(client: &Client, key: &str, size: u32) -> Option<Vec<u8>> {
    let (bucket, name) = key.split_once('/')?;
    if bucket.is_empty()
        || !bucket.bytes().all(|c| c.is_ascii_digit())
        || name.is_empty()
        || name.contains("..")
        || !name
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))
    {
        return None;
    }
    let url = format!("https://avatars.yandex.net/get-music-content/{key}/{size}x{size}");
    let res = client.get(url).send().ok()?;
    const MAX: u64 = 2 * 1024 * 1024;
    if !res.status().is_success() || res.content_length().unwrap_or(0) > MAX {
        return None;
    }
    let mut bytes = Vec::new();
    res.take(MAX + 1).read_to_end(&mut bytes).ok()?;
    if bytes.len() as u64 > MAX
        || !matches!(
            image::guess_format(&bytes).ok()?,
            image::ImageFormat::Jpeg | image::ImageFormat::Png
        )
    {
        return None;
    }
    let (w, h) = image::ImageReader::new(Cursor::new(&bytes))
        .with_guessed_format()
        .ok()?
        .into_dimensions()
        .ok()?;
    if w == 0 || h == 0 || w > 1024 || h > 1024 {
        return None;
    }
    Some(bytes)
}

type Job = (String, egui::Context);
type Reply = (String, Option<ColorImage>);
struct Loader {
    jobs: SyncSender<Job>,
    results: Receiver<Reply>,
    waiting: HashSet<String>,
    textures: HashMap<String, (TextureHandle, Instant)>,
    failures: HashMap<String, Instant>,
}
impl Loader {
    fn start() -> Self {
        let (jobs, rx) = mpsc::sync_channel::<Job>(24);
        let rx = std::sync::Arc::new(std::sync::Mutex::new(rx));
        let (tx, results) = mpsc::channel();
        for _ in 0..3 {
            let tx = tx.clone();
            let rx = rx.clone();
            std::thread::spawn(move || {
                let client = client();
                loop {
                    let job = rx.lock().unwrap().recv();
                    let Ok((key, context)) = job else { break };
                    let image = client
                        .as_ref()
                        .and_then(|c| fetch(c, &key, 100))
                        .and_then(|b| image::load_from_memory(&b).ok())
                        .map(|img| {
                            let rgba = img.thumbnail(100, 100).to_rgba8();
                            ColorImage::from_rgba_unmultiplied(
                                [rgba.width() as usize, rgba.height() as usize],
                                rgba.as_raw(),
                            )
                        });
                    if tx.send((key, image)).is_err() {
                        break;
                    }
                    context.request_repaint();
                }
            });
        }
        Self {
            jobs,
            results,
            waiting: Default::default(),
            textures: Default::default(),
            failures: Default::default(),
        }
    }
    fn texture(&mut self, ui: &Ui, key: &str) -> Option<TextureHandle> {
        let now = Instant::now();
        while let Ok((k, img)) = self.results.try_recv() {
            self.waiting.remove(&k);
            if let Some(img) = img {
                if self.textures.len() >= 192 {
                    if let Some(old) = self
                        .textures
                        .iter()
                        .min_by_key(|(_, (_, time))| *time)
                        .map(|(id, _)| id.clone())
                    {
                        self.textures.remove(&old);
                    }
                }
                let handle = ui.ctx().load_texture(&k, img, TextureOptions::LINEAR);
                self.textures.insert(k, (handle, now));
            } else {
                self.failures.insert(k, now + Duration::from_secs(60));
            }
        }
        if let Some((handle, time)) = self.textures.get_mut(key) {
            *time = now;
            return Some(handle.clone());
        }
        if let Some(until) = self.failures.get(key) {
            if *until > now {
                ui.ctx().request_repaint_after(*until - now);
                return None;
            }
            self.failures.remove(key);
        }
        if !self.waiting.contains(key) && self.jobs.try_send((key.into(), ui.ctx().clone())).is_ok()
        {
            self.waiting.insert(key.into());
        }
        None
    }
}
pub struct Covers {
    keys: HashMap<String, String>,
    loader: RefCell<Option<Loader>>,
}
impl Covers {
    pub fn new(library: &Library) -> Self {
        Self {
            keys: library
                .rows
                .iter()
                .filter(|t| !t.cover.is_empty())
                .map(|t| (t.id.clone(), t.cover.clone()))
                .collect(),
            loader: RefCell::new(None),
        }
    }
    pub fn get(&self, ui: &Ui, id: &str, r: Rect) -> Option<TextureHandle> {
        if (cfg!(test) && std::env::var_os("ORIGIN_TEST_ART").is_none()) || !ui.is_rect_visible(r) {
            return None;
        }
        let key = self.keys.get(id)?;
        self.loader
            .borrow_mut()
            .get_or_insert_with(Loader::start)
            .texture(ui, key)
    }
}
