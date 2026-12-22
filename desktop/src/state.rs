use crate::{bridge::Bridge, music::*};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};

#[derive(Default, Clone, Copy, PartialEq, Debug, Hash)]
pub enum Page {
    #[default]
    Catalog,
    Likes,
    Transfer,
    Queue,
    Settings,
}
#[derive(Clone, Copy, PartialEq)]
pub enum Dialog {
    Code,
    Queue,
    Import,
    Save,
    Cloud,
    Remove,
    Restore,
    Clear,
    Resolve,
    Test,
    Reset,
    Forget,
    Close,
    Update,
    Choose(usize),
}

#[derive(Default)]
pub struct Session {
    pub name: String,
    pub uid: String,
    pub likes: Vec<Song>,
    pub saved: HashSet<String>,
    pub hits: Vec<Hit>,
}
#[derive(Default)]
pub struct Transfer {
    pub link: String,
    pub rows: Vec<Row>,
    pub expected: usize,
    pub from_link: bool,
    pub window: HashMap<String, Vec<Song>>,
    seen: HashSet<String>,
    pub filter: usize,
}
impl Transfer {
    pub fn visible(&self, s: &Song) -> bool {
        self.window
            .get(&s.key())
            .is_some_and(|group| group.iter().any(|t| t.same(s)))
    }
    pub fn pending(&self, saved: &HashSet<String>) -> Vec<String> {
        let mut seen = HashSet::new();
        self.rows
            .iter()
            .filter_map(|r| r.selection())
            .filter(|s| !saved.contains(&s.id) && seen.insert(&s.id))
            .map(|s| s.id.clone())
            .collect()
    }
    pub fn files(&self) -> Vec<usize> {
        self.rows
            .iter()
            .filter(|r| r.pick == Pick::File)
            .filter_map(|r| r.file)
            .collect()
    }
    pub fn complete(&self) -> bool {
        !self.rows.is_empty() && self.rows.iter().all(|r| r.searched)
    }
}
#[derive(Default)]
pub struct Queue {
    pub tracks: Vec<usize>,
    pub identity: String,
    pub previous: HashMap<usize, String>,
    pub checked: HashSet<usize>,
    pub cleanup: bool,
    pub processing: HashSet<usize>,
    pub received: HashSet<usize>,
    pub skipped: HashSet<usize>,
    pub unconfirmed: HashSet<usize>,
    pub recovered: usize,
    pub unresolved: usize,
    pub retry: Vec<usize>,
    pub review_names: String,
    pub removed: HashSet<String>,
    pub installed: bool,
    pub blocked: bool,
}
impl Queue {
    pub fn pending(&self) -> impl Iterator<Item = usize> + '_ {
        self.tracks.iter().copied().filter(|i| {
            !self.received.contains(i) && !self.skipped.contains(i) && !self.unconfirmed.contains(i)
        })
    }
    pub fn finished(&self) -> bool {
        !self.tracks.is_empty() && self.pending().next().is_none()
    }
    pub fn can_edit(&self) -> bool {
        !self.blocked
            && self.removed.is_empty()
            && self.received.is_empty()
            && self.skipped.is_empty()
            && self.unconfirmed.is_empty()
            && !self.installed
    }
    pub fn eligible(&self, i: usize) -> bool {
        self.cleanup
            && self.finished()
            && !self.blocked
            && self.received.contains(&i)
            && self
                .previous
                .get(&i)
                .is_some_and(|id| valid_id(id) && !self.removed.contains(id))
    }
    pub fn removal(&self) -> Vec<String> {
        self.checked
            .iter()
            .filter(|&&i| self.eligible(i))
            .filter_map(|i| self.previous.get(i))
            .cloned()
            .collect::<HashSet<_>>()
            .into_iter()
            .collect()
    }
}
pub struct App {
    pub updates: crate::update::Updater,
    pub library: Library,
    pub bridge: Bridge,
    pub page: Page,
    pub popup: Option<Dialog>,
    pub code: String,
    pub query: String,
    pub artist_sort: bool,
    pub see_review: bool,
    pub session: Session,
    pub transfer: Transfer,
    pub queue: Queue,
    pub prepared: Vec<usize>,
    pub from_scan: bool,
    pub prefer: bool,
    pub scroll: bool,
    pub spotify: String,
    pub yandex: String,
    pub open_clients: [bool; 2],
    pub trusted: bool,
    pub busy: String,
    pub status: String,
    pub failed: bool,
    pub count: usize,
    pub batch: String,
    pub stopped: bool,
    pub close: bool,
    pub featured: Vec<usize>,
    pub shelf: usize,
    pub art: crate::theme::Art,
    pub transfer_login: bool,
}
fn songs(v: &mut Value) -> Vec<Song> {
    serde_json::from_value(v["songs"].take()).unwrap_or_default()
}
fn ids(v: &mut Value) -> Vec<String> {
    serde_json::from_value(v["ids"].take()).unwrap_or_default()
}
fn text(v: &Value, k: &str) -> String {
    v[k].as_str().unwrap_or_default().into()
}
impl App {
    pub fn new(ctx: &egui::Context, bridge: Bridge) -> Self {
        let library = Library::load();
        let featured="78121932 25168291 45239755 83950837 118841489 48592437 93556490 40498606 69125202 27317251 44121115 148716967 119923185".split_whitespace().filter_map(|id|library.ids.get(id).copied()).collect();
        Self {
            updates: Default::default(),
            art: crate::theme::Art::new(ctx, &library),
            library,
            bridge,
            page: Page::Catalog,
            popup: None,
            code: String::new(),
            query: String::new(),
            artist_sort: false,
            see_review: false,
            session: Session::default(),
            transfer: Transfer::default(),
            queue: Queue::default(),
            prepared: vec![],
            from_scan: false,
            prefer: true,
            scroll: false,
            spotify: "Проверяем…".into(),
            yandex: "Проверяем…".into(),
            open_clients: [false; 2],
            trusted: cfg!(windows),
            busy: String::new(),
            status: String::new(),
            failed: false,
            count: 0,
            batch: String::new(),
            stopped: false,
            close: false,
            featured,
            shelf: 0,
            transfer_login: false,
        }
    }
    pub fn idle(&self) -> bool {
        self.busy.is_empty() && !self.updates.installing()
    }
    pub fn refresh_devices(&mut self) {
        if matches!(self.page, Page::Transfer | Page::Settings)
            && self.idle()
            && self.popup.is_none()
            && self.bridge.connected()
            && !self.failed
        {
            self.cmd(json!({"cmd":"detect"}), "")
        }
    }
    pub fn navigate(&mut self, p: Page) {
        self.page = p;
        self.query.clear();
        self.see_review = false;
        if self.idle() && !self.failed {
            self.status.clear()
        }
        self.refresh_devices();
    }
    pub fn error(&mut self, s: &str) {
        self.status = s.into();
        self.failed = true;
    }
    pub fn cmd(&mut self, v: Value, message: &str) {
        if self.close || !self.idle() {
            return;
        }
        self.failed = false;
        self.stopped = false;
        self.batch.clear();
        self.count = 0;
        self.status = message.into();
        self.busy = text(&v, "cmd");
        if let Err(e) = self.bridge.send(v) {
            self.error(&e);
            self.busy.clear();
        }
    }
    pub fn stop(&mut self) {
        if self.stopped || self.busy.is_empty() {
            return;
        }
        self.stopped = true;
        let _ = self.bridge.send(json!({"cmd":"cancel"}));
    }
    pub fn login(&mut self, transfer: bool) {
        self.transfer_login = transfer;
        let identity = &self.session.uid;
        self.cmd(
            json!({"cmd":"login","identity":identity}),
            "Подключаем Spotify…",
        );
    }
    pub fn read(&mut self, kind: &str) {
        self.cmd(
            json!({"cmd":kind,"scroll":self.scroll}),
            "Читаем видимые строки. Листайте список в приложении.",
        );
    }
    pub fn compare(&mut self) {
        if self.session.uid.is_empty() {
            self.login(true);
            return;
        }
        let mut existing = HashMap::<String, Vec<Song>>::new();
        for s in &self.session.likes {
            existing.entry(s.key()).or_default().push(s.clone())
        }
        let mut queries = vec![];
        for (i, row) in self.transfer.rows.iter_mut().enumerate() {
            if row.searched {
                continue;
            }
            let options = existing.get(&row.song.key()).cloned().unwrap_or_default();
            if options.iter().any(|s| row.song.same(s))
                || row.song.title.is_empty()
                || row.song.artist.is_empty()
            {
                row.resolve(options, &self.session.saved, self.prefer);
            } else {
                row.options = options;
                queries.push(json!({"index":i,"title":row.song.title,"artist":row.song.artist}));
            }
        }
        if queries.is_empty() {
            self.status = "Сверка завершена. Проверьте выбранные версии.".into()
        } else {
            self.cmd(
                json!({"cmd":"search","identity":self.session.uid,"queries":queries}),
                "Ищем треки в Spotify…",
            );
        }
    }
    pub fn toggle(&mut self, i: usize) {
        if !self.idle() {
            return;
        }
        if !self.queue.can_edit() {
            self.navigate(Page::Queue);
            self.error("Сначала завершите текущую очередь или очистите её.");
            return;
        }
        if let Some(at) = self.queue.tracks.iter().position(|&n| n == i) {
            self.queue.tracks.remove(at);
            self.queue.previous.remove(&i);
            self.queue.checked.remove(&i);
            if self.queue.tracks.is_empty() {
                self.queue = Queue::default()
            }
        } else if self
            .queue
            .tracks
            .iter()
            .any(|&n| self.library.rows[n].oid == self.library.rows[i].oid)
        {
            self.error("Такая запись уже в очереди.")
        } else {
            self.queue.tracks.push(i)
        }
    }
    pub fn prepare(&mut self, tracks: Vec<usize>, from_scan: bool) {
        if !self.idle() || self.queue.blocked || !self.queue.removed.is_empty() {
            self.error("Сначала завершите действия в текущей очереди.");
            return;
        }
        self.prepared = self.library.unique(tracks);
        if self.prepared.is_empty() {
            return;
        }
        self.from_scan = from_scan;
        self.popup = Some(Dialog::Queue);
    }
    pub fn load_code(&mut self, code: &str) {
        match self.library.decode(code) {
            Ok(rows) => {
                self.failed = false;
                self.status.clear();
                self.prepare(rows, false)
            }
            Err(e) => self.error(&e),
        }
    }
    pub fn accept(&mut self) {
        self.queue = Queue {
            tracks: std::mem::take(&mut self.prepared),
            ..Default::default()
        };
        if self.from_scan {
            self.queue.identity = self.session.uid.clone();
            let mut keys = HashMap::new();
            for hit in &self.session.hits {
                *keys.entry(&hit.old).or_insert(0) += 1;
            }
            for hit in &self.session.hits {
                if !hit.check
                    && hit.chosen
                    && keys[&hit.old] == 1
                    && self.queue.tracks.contains(&hit.track)
                {
                    self.queue.previous.insert(hit.track, hit.old.clone());
                }
            }
        }
        self.code.clear();
        self.failed = false;
        self.navigate(Page::Queue);
    }
    pub fn execute(&mut self, d: Dialog) {
        self.popup = None;
        match d {
            Dialog::Code => self.load_code(&self.code.clone()),
            Dialog::Queue => self.accept(),
            Dialog::Import | Dialog::Cloud => {
                let cloud = d == Dialog::Cloud;
                if self.queue.blocked
                    || self.queue.tracks.is_empty()
                    || self.queue.finished()
                    || !self.idle()
                    || cloud && !cfg!(windows)
                {
                    return;
                }
                let keys: Vec<_> = self
                    .queue
                    .pending()
                    .map(|i| &self.library.rows[i].id)
                    .collect();
                let cmd = if !cloud {
                    "import"
                } else if self.queue.installed {
                    "cloud"
                } else {
                    "auto"
                };
                self.cmd(
                    json!({"cmd":cmd,"identity":self.queue.identity,"ids":keys}),
                    "Готовим очередь…",
                );
            }
            Dialog::Save => {
                let ids = self.transfer.pending(&self.session.saved);
                if self.transfer.complete() && !ids.is_empty() {
                    self.cmd(
                        json!({"cmd":"save","ids":ids,"identity":self.session.uid}),
                        "Подтвердите добавление лайков в браузере…",
                    )
                }
            }
            Dialog::Remove | Dialog::Restore => {
                let restore = d == Dialog::Restore;
                let ids = if restore {
                    self.queue.removed.iter().cloned().collect()
                } else {
                    self.queue.removal()
                };
                if !ids.is_empty()
                    && !self.queue.identity.is_empty()
                    && self.queue.identity == self.session.uid
                {
                    self.cmd(json!({"cmd":if restore{"restore"}else{"remove"},"ids":ids,"identity":self.queue.identity}),"Подтвердите доступ к тому же аккаунту Spotify…")
                }
            }
            Dialog::Clear => {
                if !self.queue.blocked {
                    self.queue = Queue::default();
                    self.status.clear();
                    self.failed = false
                }
            }
            Dialog::Resolve => self.cmd(json!({"cmd":"resolve"}), "Сверяем журнал…"),
            Dialog::Test => self.cmd(json!({"cmd":"test"}), "Проверяем очередь без отправки…"),
            Dialog::Reset => {
                self.transfer = Transfer::default();
                self.status.clear();
                self.failed = false
            }
            Dialog::Forget => {
                self.cmd(json!({"cmd":"forget"}), "Завершаем сеанс…");
            }
            Dialog::Update => {
                if self.idle() && !self.queue.blocked && self.queue.removed.is_empty() {
                    self.page = Page::Settings;
                    self.updates.install()
                }
            }
            Dialog::Close => {
                self.close = true;
                if !self.idle() {
                    self.stop()
                }
            }
            Dialog::Choose(_) => {}
        }
    }
    pub fn poll(&mut self) {
        while let Ok(mut event) = self.bridge.rx.try_recv() {
            let kind = text(&event, "kind");
            match kind.as_str() {
                "code" => {
                    let code = text(&event, "text");
                    if self.idle() && self.popup.is_none() {
                        self.load_code(&code)
                    } else {
                        self.code = code;
                    }
                }
                "devices" => {
                    self.trusted = event["trusted"] == true;
                    self.open_clients = [event["yandexOpen"] == true, event["spotifyOpen"] == true];
                    self.yandex = text(&event, "yandex");
                    self.spotify = text(&event, "spotify");
                }
                "error" => self.error(&text(&event, "text")),
                "progress" => self.status = text(&event, "text"),
                "batch" => self.batch = text(&event, "text"),
                "count" => self.count = event["n"].as_u64().unwrap_or(0) as usize,
                "source" | "yandex" => {
                    let t = &mut self.transfer;
                    if kind == "source" {
                        t.rows.clear();
                        t.seen.clear();
                        t.expected = event["expected"].as_u64().unwrap_or(0) as usize;
                        t.from_link = true;
                        t.filter = 0;
                    }
                    for s in songs(&mut event) {
                        let key = if s.id.is_empty() {
                            format!("{}|{}|{}", s.key(), s.album, s.ms)
                        } else {
                            s.id.clone()
                        };
                        if t.seen.insert(key) {
                            t.rows.push(self.library.transfer(s, self.prefer))
                        }
                    }
                    self.status = format!("Яндекс Музыка · {} треков", t.rows.len());
                }
                "spotify" => {
                    for s in songs(&mut event) {
                        let group = self.transfer.window.entry(s.key()).or_default();
                        if !group.iter().any(|t| t.same(&s)) {
                            group.push(s)
                        }
                    }
                    self.status = format!("В окне Spotify · {}", self.transfer.window.len());
                }
                "library" => {
                    let likes = songs(&mut event);
                    let mut hits = self.library.match_likes(&likes);
                    let saved = likes.iter().map(|s| s.id.clone()).collect();
                    hits.retain(|h| !self.queue.received.contains(&h.track));
                    self.session = Session {
                        name: text(&event, "account"),
                        uid: text(&event, "identity"),
                        hits,
                        saved,
                        likes,
                    };
                    self.status = format!("Проверено лайков · {}", self.session.likes.len());
                    self.see_review = false;
                }
                "result" => {
                    let ix = event["index"].as_u64().unwrap_or(u64::MAX) as usize;
                    if let Some(r) = self.transfer.rows.get_mut(ix) {
                        let mut options = std::mem::take(&mut r.options);
                        options.extend(songs(&mut event).into_iter().filter(|s| {
                            norm(&s.title).contains(&norm(&r.song.title))
                                || norm(&s.artist).contains(&norm(&r.song.artist))
                        }));
                        r.resolve(options, &self.session.saved, self.prefer);
                        self.status = format!(
                            "Сверка Spotify · {} из {}",
                            ix + 1,
                            self.transfer.rows.len()
                        );
                    }
                }
                "receipt" => {
                    for id in ids(&mut event) {
                        self.count += 1;
                        if self.busy == "remove" {
                            self.queue.removed.insert(id.clone());
                            self.session.saved.remove(&id);
                        } else {
                            self.session.saved.insert(id.clone());
                            self.queue.removed.remove(&id);
                        }
                    }
                    for row in &mut self.transfer.rows {
                        if let Some(song) = row.selection() {
                            row.known = self.session.saved.contains(&song.id)
                        }
                    }
                    self.status = format!("Spotify · обработано {}", self.count);
                }
                "blocked" => {
                    self.queue.blocked = true;
                    self.queue.recovered = event["found"].as_u64().unwrap_or_default() as usize;
                    self.queue.unresolved =
                        event["remaining"].as_u64().unwrap_or_default() as usize;
                    self.queue.review_names = text(&event, "text");
                    self.queue.retry = event["retry"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .filter_map(|id| self.library.ids.get(id.as_str()?).copied())
                        .filter(|ix| self.queue.tracks.contains(ix))
                        .collect();
                }
                "resolved" => {
                    let matched = ids(&mut event);
                    if (!matched.is_empty() || !self.queue.retry.is_empty())
                        && matched.len() == self.queue.recovered
                    {
                        for i in self.queue.retry.drain(..) {
                            self.queue.skipped.remove(&i);
                        }
                        self.queue.skipped.extend(
                            matched
                                .iter()
                                .filter_map(|id| self.library.ids.get(id).copied()),
                        );
                        self.queue.blocked = false;
                        self.status =
                            "Совпадения помечены. Проверьте очередь перед продолжением.".into();
                    } else {
                        self.queue = Queue::default();
                        self.status = "Создайте очередь только из недостающих треков.".into()
                    }
                }
                "reset_files" => self.queue.installed = false,
                "installed" => {
                    self.queue.installed = true;
                    self.status = "Файлы сохранены в «Музыка / Origin».".into()
                }
                "processing" | "skipped" | "received" | "unconfirmed" => {
                    for id in ids(&mut event) {
                        if let Some(i) = self.library.ids.get(&id) {
                            if kind == "processing" {
                                self.queue.processing.insert(*i);
                                continue;
                            }
                            self.queue.processing.remove(i);
                            if kind == "received" {
                                self.queue.received.insert(*i);
                            } else if kind == "unconfirmed" {
                                self.queue.unconfirmed.insert(*i);
                            } else {
                                self.queue.skipped.insert(*i);
                            }
                        }
                    }
                }
                "done" => {
                    self.queue.processing.clear();
                    let cmd = std::mem::take(&mut self.busy);
                    if self.stopped {
                        self.failed = false;
                        self.status = if cmd == "spotify" {
                            format!(
                                "Остановлено. В окне Spotify · {}",
                                self.transfer.window.len()
                            )
                        } else {
                            "Остановлено. Полученные результаты сохранены.".into()
                        };
                    }
                    if self.stopped || self.failed {
                        continue;
                    }
                    if cmd == "detect"
                        && self.popup.is_none()
                        && self.code.starts_with("origin-import://queue/")
                    {
                        let code = std::mem::take(&mut self.code);
                        self.load_code(&code);
                        continue;
                    }
                    match cmd.as_str() {
                        "resume" => self.cmd(json!({"cmd":"detect"}), ""),
                        "forget" => {
                            self.session = Session::default();
                            self.transfer = Transfer::default();
                            self.queue = Queue::default();
                            self.status.clear();
                        }
                        "login" if self.transfer_login => self.compare(),
                        "save" | "remove" | "restore" => {
                            self.queue.checked.clear();
                            self.status = format!("Spotify · обработано {}", self.count);
                        }
                        "search" => {
                            self.status =
                                "Сверка завершена. Проверьте версии перед переносом.".into()
                        }
                        "import" | "cloud" | "auto" if self.queue.finished() => {
                            self.status = format!(
                                "Передано · {}. Ранее отправлено · {}. Проверить · {}.",
                                self.queue.received.len(),
                                self.queue.skipped.len(),
                                self.queue.unconfirmed.len()
                            )
                        }
                        "detect" | "access" => self.status.clear(),
                        _ => {}
                    }
                }
                _ => {}
            }
        }
    }
}
