use crate::{music::Pick, state::*, theme::*};
use egui::*;
use serde_json::json;
impl App {
    fn hero(&self, ui: &Ui, r: Rect, icon: &str, title: &str, detail: &str) {
        let mid = r.center();
        let c = mid.x;
        let y = mid.y - 62.;
        for (offset, idx) in [(-77., 1), (77., 3), (0., 0)] {
            if let Some(&i) = self.featured.get(idx) {
                let size = if offset == 0. { 132. } else { 104. };
                let b = Rect::from_center_size(pos2(c + offset, y), Vec2::splat(size));
                fill(ui, b.expand(4.), 15, BG);
                self.art.cover(ui, &self.library.rows[i].id, b);
                if offset != 0. {
                    fill(ui, b, 11, C::from_black_alpha(70))
                }
            }
        }
        let b = boxat(c + 35., y + 31., 50., 50.);
        fill(ui, b.expand(4.), 26, BG);
        fill(ui, b.translate(vec2(0., 3.)), 25, C::from_rgb(146, 153, 13));
        self.art.icon(ui, "grad", b, C::WHITE, 25);
        self.art.icon(ui, icon, b.shrink(11.), INK, 0);
        label(
            ui,
            boxat(r.left(), y + 109., r.width(), 28.),
            title,
            25.,
            true,
            FG,
        );
        label(
            ui,
            boxat(r.left(), y + 151., r.width(), 20.),
            detail,
            14.,
            false,
            SUB,
        );
    }
    pub fn likes(&mut self, ui: &mut Ui, r: Rect) {
        let x = r.left();
        let w = r.width();
        let y = r.top();
        txt(ui, x, y + 20., w - 200., "Лайки Spotify", 30., true, FG);
        if self.session.uid.is_empty() {
            let card = r.translate(vec2(0., -50.));
            self.hero(
                ui,
                card,
                "HeartFill",
                "Найдите оригиналы в своих лайках",
                "Origin сверит названия, исполнителей и длительность треков.",
            );
            let cy = card.center().y + 131.;
            if self.art.btn(
                ui,
                boxat(r.center().x - 110., cy, 220., 44.),
                "SpotifyLogo",
                "Войти через Spotify",
                Primary,
            ) {
                self.login(false)
            }
            label(
                ui,
                boxat(x, cy + 63., w, 24.),
                "Первый вход через браузер. Origin запомнит аккаунт на этом компьютере.",
                12.5,
                false,
                DIM,
            );
            return;
        }
        if self.art.btn(
            ui,
            boxat(r.right() - 172., y, 172., 39.),
            "ArrowClockwise",
            "Сверить заново",
            Secondary,
        ) {
            self.login(false)
        }
        let count = self.session.hits.len();
        let review = self.session.hits.iter().filter(|h| h.check).count();
        txt(
            ui,
            x,
            y + 67.,
            w,
            &format!(
                "{} лайков  ·  Совпадений {}  ·  Требуют проверки {}",
                self.session.likes.len(),
                count,
                review
            ),
            15.,
            false,
            SUB,
        );
        if count == 0 {
            self.hero(
                ui,
                r,
                "Check",
                "Новых совпадений нет",
                "В каталоге пока нет подходящих версий для ваших треков.",
            );
            return;
        }
        if self.art.check(
            ui,
            boxat(x, y + 96., 250., 30.),
            "Только спорные совпадения",
            self.see_review,
        ) {
            self.see_review = !self.see_review
        }
        let all = self
            .session
            .hits
            .iter()
            .filter(|h| !h.check)
            .all(|h| h.chosen);
        if self.art.btn(
            ui,
            boxat(r.right() - 194., y + 95., 194., 32.),
            "ListChecks",
            if all {
                "Снять выбор"
            } else {
                "Выбрать точные"
            },
            Flat,
        ) {
            for h in &mut self.session.hits {
                h.chosen = !all && !h.check
            }
        }
        let hits: Vec<_> = self
            .session
            .hits
            .iter()
            .enumerate()
            .filter(|(_, h)| !self.see_review || h.check)
            .map(|(i, _)| i)
            .collect();
        let bottom = r.bottom() - 67.;
        rows(
            ui,
            boxat(x, y + 143., w, bottom - y - 145.),
            ("likes", self.see_review),
            hits.len(),
            |ui, i, rr| {
                let hit = &mut self.session.hits[hits[i]];
                let t = &self.library.rows[hit.track];
                let cy = rr.center().y;
                if self
                    .art
                    .check(ui, boxat(x + 5., cy - 16., 25., 32.), "", hit.chosen)
                {
                    hit.chosen = !hit.chosen
                }
                self.art
                    .cover(ui, &t.id, boxat(x + 42., cy - 19., 38., 38.));
                pair(ui, x + 93., cy, w - 395., &t.title, &t.artist);
                txt(
                    ui,
                    rr.right() - 283.,
                    cy,
                    60.,
                    &duration(t.ms),
                    13.,
                    false,
                    SUB,
                );
                txt(
                    ui,
                    rr.right() - 211.,
                    cy,
                    208.,
                    hit.reason,
                    13.,
                    true,
                    if hit.check {
                        C::from_rgb(250, 193, 113)
                    } else {
                        LIME
                    },
                );
                if let Some(s) = self.session.likes.iter().find(|s| s.id == hit.old) {
                    ui.interact(
                        boxat(x + 38., cy - 26., w - 62., 52.),
                        ui.id().with("why"),
                        Sense::hover(),
                    )
                    .on_hover_text(format!(
                        "Spotify · {} — {} · {} · {}\nOrigin · {} — {} · {} · {}",
                        s.artist,
                        s.title,
                        s.album,
                        duration(s.ms),
                        t.artist,
                        t.title,
                        t.album,
                        duration(t.ms)
                    ));
                }
            },
        );
        let selected: Vec<_> = self
            .session
            .hits
            .iter()
            .filter(|h| h.chosen)
            .map(|h| h.track)
            .collect();
        txt(
            ui,
            x,
            bottom + 36.,
            w - 230.,
            &format!("Выбрано {} из {}", selected.len(), count),
            15.,
            true,
            FG,
        );
        if !selected.is_empty()
            && self.art.btn(
                ui,
                boxat(r.right() - 202., bottom + 15., 202., 42.),
                "Queue",
                "Собрать очередь",
                Primary,
            )
        {
            self.prepare(selected, true)
        }
    }
    pub fn queue_screen(&mut self, ui: &mut Ui, r: Rect) {
        let x = r.left();
        let w = r.width();
        let y = r.top();
        txt(ui, x, y + 20., w - 200., "Очередь", 30., true, FG);
        if self.queue.blocked {
            txt(
                ui,
                x,
                y + 75.,
                w,
                if self.queue.retry.is_empty() {
                    "Проверьте отправленные треки в разделе «Добавленные файлы» Spotify."
                } else {
                    "Spotify оставил эти треки на устройстве. После проверки их можно вернуть в очередь."
                },
                15.,
                false,
                SUB,
            );
            let recovered = self.queue.recovered > 0;
            let failures = self.queue.retry.len();
            if failures > 0 {
                let info = format!(
                    "С ошибкой — {failures}   ·   Уже отправлено — {}",
                    self.queue.recovered + self.queue.skipped.len()
                );
                txt(ui, x, y + 110., w, &info, 15., true, FG);
                rows(
                    ui,
                    boxat(x, y + 131., w, (r.height() - 208.).max(60.)),
                    "failed_imports",
                    failures,
                    |ui, i, rr| {
                        let t = &self.library.rows[self.queue.retry[i]];
                        let cy = rr.center().y;
                        self.art.cover(ui, &t.id, boxat(x + 5., cy - 19., 38., 38.));
                        pair(ui, x + 56., cy, w - 249., &t.title, &t.artist);
                        txt(
                            ui,
                            rr.right() - 178.,
                            cy,
                            176.,
                            "Только на устройстве",
                            13.,
                            false,
                            SUB,
                        );
                    },
                );
            } else if recovered {
                let info = format!(
                    "Найдено в Spotify — {}. Не подтверждено — {}.",
                    self.queue.recovered, self.queue.unresolved
                );
                txt(ui, x, y + 112., w, &info, 15., true, FG);
                txt(
                    ui,
                    x,
                    y + 142.,
                    w,
                    &self.queue.review_names,
                    14.,
                    false,
                    SUB,
                );
            }
            if self.art.btn(
                ui,
                boxat(
                    x,
                    if failures > 0 {
                        r.bottom() - 59.
                    } else {
                        y + if recovered { 178. } else { 103. }
                    },
                    265.,
                    42.,
                ),
                "CheckCircle",
                if failures > 0 {
                    "Вернуть в очередь"
                } else {
                    "Я проверил отправку"
                },
                Primary,
            ) {
                self.popup = Some(Dialog::Resolve)
            }
            return;
        }
        if self.queue.tracks.is_empty() {
            let card = r.translate(vec2(0., -46.));
            self.hero(
                ui,
                card,
                "Queue",
                "Добавьте треки в очередь",
                "Выберите версии в каталоге или вставьте код с сайта Origin.",
            );
            let cy = card.center().y + 136.;
            if self.art.btn(
                ui,
                boxat(r.center().x - 177., cy, 181., 42.),
                "VinylRecord",
                "Открыть каталог",
                Primary,
            ) {
                self.navigate(Page::Catalog)
            }
            if self.art.btn(
                ui,
                boxat(r.center().x + 18., cy, 158., 42.),
                "ClipboardText",
                "Код с сайта",
                Secondary,
            ) {
                self.popup = Some(Dialog::Code)
            }
            return;
        }
        if self.art.btn(
            ui,
            boxat(r.right() - 144., y, 144., 38.),
            "Trash",
            "Очистить",
            Secondary,
        ) {
            self.popup = Some(Dialog::Clear)
        }
        let processing = self.queue.processing.len();
        let pending = self.queue.pending().count().saturating_sub(processing);
        let size = self
            .queue
            .pending()
            .map(|i| self.library.rows[i].bytes)
            .sum::<u64>() as f64
            / 1048576.;
        txt(
            ui,
            x,
            y + 66.,
            w,
            &if processing > 0 {
                format!("Передано на обработку — {processing}   ·   Осталось отправить — {pending}")
            } else {
                format!(
                    "К отправке — {} из {}   ·   {:.1} МБ   ·   Партий — {}",
                    pending,
                    self.queue.tracks.len(),
                    size,
                    pending.div_ceil(10)
                )
            },
            14.,
            false,
            SUB,
        );
        let mut start = y + 93.;
        let done = self.queue.finished();
        if !self.queue.previous.is_empty() {
            if self.art.check(
                ui,
                boxat(x, start, w, 26.),
                "После импорта предложить удалить старые версии из лайков Spotify",
                self.queue.cleanup,
            ) {
                self.queue.cleanup = !self.queue.cleanup;
                self.queue.checked.clear();
            }
            start += 38.;
            if self.queue.cleanup && done {
                txt(
                    ui,
                    x,
                    start + 8.,
                    w,
                    "Отметьте только те версии, которые вы уже проверили в Spotify.",
                    13.,
                    false,
                    LIME,
                );
                start += 30.;
            }
        }
        let bottom = r.bottom() - 70.;
        let mut remove = None;
        rows(
            ui,
            boxat(x, start, w, bottom - start),
            "queued",
            self.queue.tracks.len(),
            |ui, i, rr| {
                let ix = self.queue.tracks[i];
                let t = &self.library.rows[ix];
                let cy = rr.center().y;
                let right = rr.right();
                self.art.cover(ui, &t.id, boxat(x + 5., cy - 19., 38., 38.));
                pair(ui, x + 56., cy, w - 345., &t.title, &t.artist);
                txt(ui, right - 272., cy, 57., &duration(t.ms), 13., false, SUB);
                if self.queue.eligible(ix) {
                    if self.art.check(
                        ui,
                        boxat(right - 195., cy - 14., 195., 28.),
                        "Убрать старый лайк",
                        self.queue.checked.contains(&ix),
                    ) && !self.queue.checked.remove(&ix)
                    {
                        self.queue.checked.insert(ix);
                    }
                } else if self.queue.received.contains(&ix) || self.queue.skipped.contains(&ix) {
                    let removed = self
                        .queue
                        .previous
                        .get(&ix)
                        .is_some_and(|id| self.queue.removed.contains(id));
                    txt(
                        ui,
                        right - 168.,
                        cy,
                        166.,
                        if removed {
                            "Лайк снят"
                        } else if self.queue.received.contains(&ix) {
                            "Передан в Spotify"
                        } else {
                            "Уже отправлен"
                        },
                        13.,
                        true,
                        LIME,
                    );
                } else if self.queue.processing.contains(&ix) {
                    txt(ui, right - 168., cy, 166., "В обработке", 13., true, SUB)
                } else if self.queue.unconfirmed.contains(&ix) {
                    txt(
                        ui,
                        right - 170.,
                        cy,
                        168.,
                        "Проверьте в Spotify",
                        13.,
                        true,
                        RED,
                    )
                } else if self.queue.installed {
                    txt(ui, right - 160., cy, 150., "На устройстве", 13., true, LIME)
                } else if self.queue.can_edit()
                    && self.art.action(
                        ui,
                        boxat(right - 34., cy - 16., 32., 32.),
                        "X",
                        "Убрать из очереди",
                        false,
                    )
                {
                    remove = Some(ix)
                }
            },
        );
        if let Some(ix) = remove {
            self.toggle(ix)
        }
        let by = bottom + 16.;
        if done {
            if !self.queue.removed.is_empty()
                && self.art.btn(
                    ui,
                    boxat(x, by, 182., 41.),
                    "ArrowCounterClockwise",
                    "Вернуть лайки",
                    Secondary,
                )
            {
                self.popup = Some(Dialog::Restore)
            }
            if !self.queue.removal().is_empty()
                && self.art.btn(
                    ui,
                    boxat(r.right() - 213., by, 213., 41.),
                    "Trash",
                    "Удалить из лайков",
                    Danger,
                )
            {
                self.popup = Some(Dialog::Remove)
            }
            if self.queue.removed.is_empty() && self.queue.removal().is_empty() {
                txt(
                    ui,
                    x,
                    by + 21.,
                    w,
                    "Проверьте треки в «Добавленных файлах» Spotify.",
                    14.,
                    false,
                    SUB,
                )
            }
        } else {
            if cfg!(windows) {
                let installed = self.queue.installed;
                if self.art.btn(
                    ui,
                    boxat(x, by, 196., 42.),
                    if installed {
                        "FolderOpen"
                    } else {
                        "DownloadSimple"
                    },
                    if installed {
                        "Открыть папку"
                    } else {
                        "Только скачать"
                    },
                    Secondary,
                ) {
                    if installed {
                        self.cmd(json!({"cmd":"folder"}), "")
                    } else {
                        self.popup = Some(Dialog::Import);
                    }
                }
            } else {
                txt(
                    ui,
                    x,
                    by + 21.,
                    w - 235.,
                    "Origin сам выберет файлы и отправит партии.",
                    13.,
                    false,
                    SUB,
                );
            }
            if self.art.btn(
                ui,
                boxat(r.right() - 213., by, 213., 42.),
                "SpotifyLogo",
                "В облако Spotify",
                Primary,
            ) {
                self.popup = Some(if cfg!(windows) {
                    Dialog::Cloud
                } else {
                    Dialog::Import
                })
            }
        }
    }
    fn devices(&mut self, ui: &mut Ui, x: f32, y: f32, w: f32, read: bool) {
        let size = (w - 14.) / 2.;
        for (i, (cmd, name, ico)) in [
            ("yandex", "Яндекс Музыка", "YandexMusic"),
            ("spotify", "Spotify", "SpotifyLogo"),
        ]
        .into_iter()
        .enumerate()
        {
            let x = x + i as f32 * (size + 14.);
            let b = boxat(x, y, size, 79.);
            fill(ui, b, 14, PANEL);
            stroke(ui, b, 14, LINE);
            let (side, color) = if i == 0 {
                (32., C::WHITE)
            } else {
                (36., C::from_rgb(30, 215, 96))
            };
            self.art.icon(
                ui,
                ico,
                Rect::from_center_size(pos2(x + 35., b.center().y), Vec2::splat(side)),
                color,
                0,
            );
            let status = if i == 0 { &self.yandex } else { &self.spotify };
            pair(
                ui,
                x + 68.,
                b.center().y,
                size - if read { 178. } else { 84. },
                name,
                status,
            );
            if read
                && self.art.device_button(
                    ui,
                    boxat(b.right() - 102., b.center().y - 17., 88., 34.),
                    name,
                    self.open_clients[i],
                    self.trusted,
                )
            {
                if self.trusted {
                    self.read(cmd)
                } else {
                    self.cmd(json!({"cmd":"access"}), "Разрешите универсальный доступ…")
                }
            }
        }
    }
    pub fn migration(&mut self, ui: &mut Ui, r: Rect) {
        let x = r.left();
        let y = r.top();
        let w = r.width();
        let right = r.right();
        txt(ui, x, y + 20., w - 150., "Из Яндекс Музыки", 29., true, FG);
        let n = self.transfer.rows.len();
        if n > 0 || !self.transfer.window.is_empty() {
            if self.art.btn(
                ui,
                boxat(right - 142., y, 142., 38.),
                "Trash",
                "Очистить",
                Secondary,
            ) {
                self.popup = Some(Dialog::Reset)
            }
        } else if self.art.action(
            ui,
            boxat(right - 35., y + 4., 33., 33.),
            "ArrowClockwise",
            "Обновить статус",
            false,
        ) {
            self.cmd(json!({"cmd":"detect"}), "")
        }
        if n == 0 {
            txt(ui, x, y + 89., w, "Открытый плейлист", 19., true, FG);
            txt(ui,x,y+119.,w,"Вставьте ссылку на плейлист из Яндекс Музыки. Для личных лайков откройте приложение.",13.5,false,SUB);
            let enter = field(
                ui,
                boxat(x, y + 146., w - 157., 42.),
                "link",
                &mut self.transfer.link,
                "https://music.yandex.ru/…",
                false,
            );
            if self.art.btn(
                ui,
                boxat(right - 144., y + 146., 144., 40.),
                "ArrowRight",
                "Загрузить",
                Primary,
            ) || enter
            {
                if self.transfer.link.trim().is_empty() {
                    self.error("Сначала вставьте ссылку на плейлист.")
                } else {
                    self.cmd(
                        json!({"cmd":"playlist","link":self.transfer.link.trim()}),
                        "Загружаем список треков…",
                    )
                }
            }
            fill(ui, boxat(x, y + 230., w, 1.), 0, LINE);
            txt(
                ui,
                x,
                y + 273.,
                w,
                "Из приложений на компьютере",
                19.,
                true,
                FG,
            );
            txt(
                ui,
                x,
                y + 305.,
                w,
                "Откройте «Мне нравится» в Яндекс Музыке или «Любимые треки» в Spotify.",
                13.5,
                false,
                SUB,
            );
            txt(
                ui,
                x,
                y + 328.,
                w,
                if self.trusted {
                    "Нажмите «Считать», прокрутите список и остановите чтение в Origin."
                } else {
                    "Нажмите «Доступ», разрешите чтение окон и вернитесь в Origin."
                },
                13.5,
                false,
                SUB,
            );
            self.devices(ui, x, y + 354., w, true);
            if self.art.check(
                ui,
                boxat(x, y + 457., w, 29.),
                "Прокручивать список автоматически",
                self.scroll,
            ) {
                self.scroll = !self.scroll
            }
            if !self.trusted {
                txt(
                    ui,
                    x,
                    y + 513.,
                    w,
                    "Для чтения окон разрешите Origin универсальный доступ в настройках macOS.",
                    13.,
                    false,
                    SUB,
                )
            }
            return;
        }
        let count = if self.transfer.from_link && self.transfer.expected != n {
            format!("{n} из {}", self.transfer.expected)
        } else {
            n.to_string()
        };
        txt(
            ui,
            x,
            y + 66.,
            w,
            &format!(
                "Треков из Яндекс Музыки · {count}     В окне Spotify · {}",
                self.transfer.window.len()
            ),
            14.,
            false,
            SUB,
        );
        self.devices(ui, x, y + 92., w, true);
        if self.art.check(
            ui,
            boxat(x, y + 183., w, 28.),
            "Выбирать оригинал из каталога при совпадении ID в Яндекс Музыке",
            self.prefer,
        ) {
            self.prefer = !self.prefer;
            for row in &mut self.transfer.rows {
                if row.exact {
                    row.choose(&self.session.saved, self.prefer)
                }
            }
        }
        let mut tx = x;
        for (i, (title, len)) in [
            ("Все", 55.),
            ("В окне Spotify", 131.),
            ("Оригиналы", 110.),
            ("Проверить", 110.),
            ("В лайках", 100.),
        ]
        .into_iter()
        .enumerate()
        {
            let b = boxat(tx, y + 226., len, 32.);
            let resp = hit(ui, b, ("filter", i), title);
            if resp.clicked() {
                self.transfer.filter = i
            }
            let sel = self.transfer.filter == i;
            if sel || resp.hovered() {
                fill(ui, b, 9, tint(if sel { 23 } else { 12 }))
            }
            label(ui, b, title, 13., true, if sel { LIME } else { SUB });
            tx += len + 6.;
        }
        let list: Vec<_> = self
            .transfer
            .rows
            .iter()
            .enumerate()
            .filter(|(_, row)| match self.transfer.filter {
                1 => self.transfer.visible(&row.song),
                2 => row.file.is_some(),
                3 => row.review(),
                4 => row.known,
                _ => true,
            })
            .map(|(i, _)| i)
            .collect();
        let bottom = r.bottom() - 67.;
        if list.is_empty() {
            label(
                ui,
                boxat(x, y + 280., w, 42.),
                "В этой группе нет треков",
                14.,
                false,
                SUB,
            )
        }
        rows(
            ui,
            boxat(x, y + 268., w, bottom - y - 268.),
            ("transfer", self.transfer.filter),
            list.len(),
            |ui, i, rr| {
                let index = list[i];
                let row = &self.transfer.rows[index];
                let cy = rr.center().y;
                self.art
                    .cover(ui, &row.song.id, boxat(x + 4., cy - 19., 38., 38.));
                pair(ui, x + 56., cy, w - 341., &row.song.title, &row.song.artist);
                txt(
                    ui,
                    rr.right() - 268.,
                    cy,
                    61.,
                    &duration(row.song.ms),
                    13.,
                    false,
                    SUB,
                );
                let desc = match row.pick {
                    Pick::File => "Оригинал",
                    Pick::Spotify(_) => "В Spotify",
                    _ if row.known => "В лайках",
                    _ if row.review() => "Проверить",
                    _ if self.transfer.visible(&row.song) => "В окне Spotify",
                    _ if !row.searched => "Выбрать",
                    _ => "Пропустить",
                };
                if self.art.btn(
                    ui,
                    boxat(rr.right() - 166., cy - 16., 165., 32.),
                    "CaretDown",
                    desc,
                    Flat,
                ) {
                    self.popup = Some(Dialog::Choose(index))
                }
            },
        );
        let files = self.transfer.files();
        let by = bottom + 14.;
        if !files.is_empty()
            && self.art.btn(
                ui,
                boxat(x, by, 202., 41.),
                "Queue",
                &format!("В очередь · {}", files.len()),
                Secondary,
            )
        {
            self.prepare(files, false)
        }
        if self.transfer.complete() {
            let pending = self.transfer.pending(&self.session.saved);
            if !pending.is_empty() {
                if self.art.btn(
                    ui,
                    boxat(right - 244., by, 244., 41.),
                    "SpotifyLogo",
                    &format!("В лайки Spotify · {}", pending.len()),
                    Primary,
                ) {
                    self.popup = Some(Dialog::Save)
                }
            } else {
                txt(
                    ui,
                    right - 260.,
                    by + 21.,
                    258.,
                    "Нет новых лайков для переноса",
                    14.,
                    false,
                    SUB,
                )
            }
        } else if self.art.btn(
            ui,
            boxat(right - 220., by, 220., 41.),
            "SpotifyLogo",
            "Сверить со Spotify",
            Primary,
        ) {
            self.compare()
        }
    }
    pub fn settings(&mut self, ui: &mut Ui, r: Rect) {
        let x = r.left();
        let y = r.top();
        let w = r.width();
        let right = r.right();
        txt(ui, x, y + 20., w - 200., "Настройки", 30., true, FG);
        if self.art.btn(
            ui,
            boxat(right - 148., y, 148., 39.),
            "ArrowClockwise",
            "Найти заново",
            Secondary,
        ) {
            self.cmd(json!({"cmd":"detect"}), "")
        }
        self.update_card(ui, boxat(x, y + 64., w, 76.));
        self.devices(ui, x, y + 155., w, false);
        let mut row = y + 245.;
        let account = self.session.name.clone();
        for (i, (icon, title, note, name)) in [
            (
                "ShieldCheck",
                "Универсальный доступ",
                if self.trusted {
                    "Доступ к окнам разрешён"
                } else {
                    "Нужен для чтения окон и импорта в Spotify"
                },
                "Настроить",
            ),
            (
                "ListChecks",
                "Проверить импорт",
                "11 тестовых файлов, без отправки в Spotify",
                "Проверить",
            ),
            (
                "SpotifyLogo",
                "Профиль Spotify",
                if self.session.uid.is_empty() {
                    "Вход через браузер"
                } else {
                    account.as_str()
                },
                if self.session.uid.is_empty() {
                    "Войти"
                } else {
                    "Выйти"
                },
            ),
            (
                "VinylRecord",
                "Каталог Origin",
                "Открыть веб-версию в браузере",
                "Открыть",
            ),
            (
                "ArrowUpRight",
                "Страница проекта",
                "Исходный код и новые версии на GitHub",
                "GitHub",
            ),
        ]
        .into_iter()
        .enumerate()
        {
            if cfg!(windows) && i < 2 {
                continue;
            }
            self.art
                .icon(ui, icon, boxat(x + 4., row + 16., 25., 25.), SUB, 0);
            pair(ui, x + 47., row + 28., w - 221., title, note);
            fill(ui, boxat(x, row + 55., w, 1.), 0, LINE);
            if self.art.btn(
                ui,
                boxat(right - 141., row + 10., 141., 36.),
                "",
                name,
                Secondary,
            ) {
                match i {
                    0 => self.cmd(json!({"cmd":"access"}), ""),
                    1 => {
                        if !self.queue.blocked {
                            self.popup = Some(Dialog::Test)
                        } else {
                            self.navigate(Page::Queue)
                        }
                    }
                    2 => {
                        if self.session.uid.is_empty() {
                            self.navigate(Page::Likes);
                            self.login(false)
                        } else if self.queue.blocked {
                            self.navigate(Page::Queue)
                        } else {
                            self.popup = Some(Dialog::Forget)
                        }
                    }
                    _ => {
                        if open::that(if i == 3 {
                            "https://origin.darlingfxx.art/?catalog=1"
                        } else {
                            "https://github.com/Darlingfxx02/Origin/releases/latest"
                        })
                        .is_err()
                        {
                            self.error("Не удалось открыть браузер.")
                        }
                    }
                }
                return;
            }
            row += 58.;
        }
    }
}
