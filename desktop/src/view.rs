use crate::{music::norm, state::*, theme::*};
use egui::*;
use std::time::Duration;

impl App {
    pub fn draw(&mut self, ctx: &Context) {
        if self.updates.tick() {
            self.close = true;
            ctx.send_viewport_cmd(ViewportCommand::Close);
            return;
        }
        if let Some(percent) = self.updates.progress() {
            if ctx.input(|i| i.viewport().close_requested()) {
                ctx.send_viewport_cmd(ViewportCommand::CancelClose)
            }
            ctx.request_repaint_after(Duration::from_millis(70));
            CentralPanel::default()
                .frame(Frame::NONE.fill(BG))
                .show(ctx, |ui| {
                    let r = ui.max_rect();
                    let mut body = child(ui, r, "updating");
                    body.disable();
                    let sidebar = if r.width() > 1030. { 213. } else { 194. };
                    let pad = if r.width() > 1030. { 34. } else { 24. };
                    self.nav(&mut body, sidebar, r.height());
                    self.settings(
                        &mut body,
                        boxat(
                            sidebar + pad,
                            31.,
                            r.width() - sidebar - pad * 2.,
                            r.height() - 47.,
                        ),
                    );
                });
            self.install_progress(ctx, percent);
            return;
        }
        self.poll();
        // Native::drop bounds shutdown of the Windows helper even if a read never
        // replies. Writes still need their receipts and cleanup before we exit.
        let windows_read = cfg!(windows)
            && matches!(
                self.busy.as_str(),
                "spotify" | "yandex" | "login" | "resume"
            );
        if self.close && (self.idle() || windows_read) {
            ctx.send_viewport_cmd(ViewportCommand::Close);
            return;
        }
        if ctx.input(|i| i.viewport().close_requested()) {
            if !self.idle() || !self.queue.removed.is_empty() {
                ctx.send_viewport_cmd(ViewportCommand::CancelClose);
                if !self.close {
                    self.popup = Some(Dialog::Close);
                }
            }
        } else if self.status.is_empty()
            && ctx.input(|i| {
                i.events
                    .iter()
                    .any(|e| matches!(e, egui::Event::WindowFocused(true)))
            })
        {
            self.refresh_devices()
        }
        ctx.request_repaint_after(Duration::from_millis(if self.idle() { 350 } else { 70 }));
        CentralPanel::default()
            .frame(Frame::NONE.fill(BG))
            .show(ctx, |ui| {
                let r = ui.max_rect();
                let sidebar = if r.width() > 1030. { 213. } else { 194. };
                let pad = if r.width() > 1030. { 34. } else { 24. };
                let x = sidebar + pad;
                let w = r.width() - x - pad;
                let h = r.height();
                let show = !self.status.is_empty() || !self.idle() && self.busy != "detect";
                let mut body = child(ui, r, "body");
                if !self.idle() || self.popup.is_some() {
                    body.disable()
                }
                self.nav(&mut body, sidebar, h);
                let main = boxat(x, 31., w, h - 31. - if show { 72. } else { 16. });
                match self.page {
                    Page::Catalog => self.catalog(&mut body, main),
                    Page::Likes => self.likes(&mut body, main),
                    Page::Queue => self.queue_screen(&mut body, main),
                    Page::Transfer => self.migration(&mut body, main),
                    Page::Settings => self.settings(&mut body, main),
                }
                if show {
                    let bar = boxat(x, h - 61., w, 47.);
                    fill(ui, bar, 12, LINE);
                    let stop = !self.idle();
                    let aux = if self.batch.is_empty() {
                        String::new()
                    } else {
                        format!("{}  ·  ", self.batch)
                    };
                    let text = format!(
                        "{aux}{}",
                        if self.status.is_empty() {
                            "Проверяем…"
                        } else {
                            &self.status
                        }
                    );
                    let c = if self.failed { RED } else { LIME };
                    if stop {
                        ui.put(boxat(x + 13., h - 47., 18., 18.), Spinner::new().color(c));
                    } else {
                        self.art.icon(
                            ui,
                            if self.failed {
                                "WarningCircle"
                            } else {
                                "CheckCircle"
                            },
                            boxat(x + 14., h - 48., 20., 20.),
                            c,
                            0,
                        )
                    }
                    txt(
                        ui,
                        x + 45.,
                        h - 38.,
                        w - if stop { 175. } else { 102. },
                        &text,
                        13.,
                        false,
                        FG,
                    );
                    ui.interact(
                        boxat(x + 40., h - 58., w - 165., 40.),
                        ui.id().with("status"),
                        Sense::hover(),
                    )
                    .on_hover_text(text);
                    if stop {
                        if self.art.btn(
                            ui,
                            boxat(bar.right() - 122., h - 54., 112., 32.),
                            "",
                            if self.stopped {
                                "Остановка…"
                            } else {
                                "Остановить"
                            },
                            Flat,
                        ) {
                            self.stop()
                        }
                    } else if self.art.action(
                        ui,
                        boxat(bar.right() - 38., h - 52., 28., 28.),
                        "X",
                        "Скрыть",
                        false,
                    ) {
                        self.status.clear();
                        self.failed = false;
                        self.batch.clear()
                    }
                }
            });
        if let Some(d) = self.popup {
            self.dialog(ctx, d)
        }
    }
    fn nav(&mut self, ui: &mut Ui, w: f32, h: f32) {
        fill(ui, boxat(0., 0., w, h), 0, PANEL);
        fill(ui, boxat(w - 1., 0., 1., h), 0, tint(10));
        wordmark(ui, 28., 47.);
        for (pos, (p, ico, s)) in [
            (Page::Catalog, "VinylRecord", "Каталог"),
            (Page::Likes, "Heart", "Лайки Spotify"),
            (Page::Transfer, "ArrowsLeftRight", "Из Яндекс Музыки"),
            (Page::Queue, "Queue", "Очередь"),
            (Page::Settings, "Gear", "Настройки"),
        ]
        .into_iter()
        .enumerate()
        {
            let y = if p == Page::Settings {
                h - 66.
            } else {
                104. + pos as f32 * 49.
            };
            let rect = boxat(12., y, w - 24., 43.);
            let resp = hit(ui, rect, p, s);
            if resp.clicked() {
                self.navigate(p)
            }
            let current = p == self.page;
            let c = if current {
                LIME
            } else if resp.hovered() {
                FG
            } else {
                SUB
            };
            if current || resp.hovered() {
                fill(ui, rect, 10, tint(if current { 20 } else { 11 }))
            }
            self.art.icon(
                ui,
                if p == Page::Likes && current {
                    "HeartFill"
                } else {
                    ico
                },
                boxat(25., y + 11., 21., 21.),
                c,
                0,
            );
            txt(
                ui,
                55.,
                y + 21.5,
                w - 70.,
                s,
                if w < 200. { 12.5 } else { 13.6 },
                true,
                c,
            );
            if p == Page::Queue && !self.queue.tracks.is_empty() {
                let b = boxat(w - 56., y + 11., 34., 20.);
                fill(ui, b.translate(vec2(0., 2.)), 7, C::from_rgb(125, 132, 15));
                self.art.icon(ui, "grad", b, C::WHITE, 7);
                label(ui, b, &self.queue.tracks.len().to_string(), 11., true, INK);
            }
        }
        self.update_badge(ui, w, h);
        let y = h - 123.;
        let code = hit(ui, boxat(12., y, w - 24., 43.), "code", "Код с сайта");
        if code.hovered() {
            fill(ui, code.rect, 9, tint(11))
        }
        self.art
            .icon(ui, "ClipboardText", boxat(25., y + 11., 21., 21.), SUB, 0);
        txt(ui, 55., y + 21., w - 80., "Код с сайта", 13.5, true, SUB);
        if code.clicked() {
            self.popup = Some(Dialog::Code)
        }
        fill(ui, boxat(24., h - 74., w - 48., 1.), 0, LINE);
        if !self.session.uid.is_empty() {
            self.art
                .icon(ui, "SpotifyLogo", boxat(25., h - 177., 23., 23.), LIME, 0);
            pair(
                ui,
                56.,
                h - 166.,
                w - 71.,
                &self.session.name,
                "Spotify подключён",
            );
        }
    }
    fn catalog(&mut self, ui: &mut Ui, r: Rect) {
        let x = r.left();
        let w = r.width();
        let y = r.top();
        txt(ui, x, y + 20., w - 188., "Каталог", 30., true, FG);
        if self.art.btn(
            ui,
            boxat(r.right() - 174., y, 174., 40.),
            "SpotifyLogo",
            "Сверить лайки",
            Primary,
        ) {
            self.navigate(Page::Likes)
        }
        let search = boxat(x, y + 64., w, 43.);
        let focus =
            self.popup.is_none() && ui.input(|i| i.modifiers.command && i.key_pressed(Key::F));
        fill(ui, search, 11, tint(12));
        let entry = ui.put(
            search.shrink2(vec2(44., 7.)),
            TextEdit::singleline(&mut self.query)
                .id_salt("catalog-q")
                .frame(false)
                .vertical_align(Align::Center)
                .font(font(14., false))
                .hint_text(RichText::new("Поиск по треку, исполнителю или альбому").color(DIM))
                .desired_width(w - 88.)
                .char_limit(180),
        );
        if focus {
            entry.request_focus()
        }
        stroke(
            ui,
            search,
            11,
            if entry.has_focus() { LIME } else { tint(16) },
        );
        self.art.icon(
            ui,
            "MagnifyingGlass",
            boxat(x + 14., search.center().y - 10., 20., 20.),
            SUB,
            0,
        );
        if !self.query.is_empty()
            && (self.art.action(
                ui,
                boxat(r.right() - 36., search.top() + 8., 27., 27.),
                "X",
                "Сбросить поиск",
                false,
            ) || ui.input(|i| i.key_pressed(Key::Escape)) && entry.has_focus())
        {
            self.query.clear()
        }
        let q = norm(&self.query);
        let mut top = y + 149.;
        let n = self.featured.len();
        let mut cards = Vec::new();
        if q.is_empty() && n >= 5 {
            txt(ui, x, top, w - 96., "Оригинальные версии", 20., true, FG);
            for (dir, offset, icon, desc) in [
                (n - 1, 74., "CaretLeft", "Назад"),
                (1, 32., "CaretRight", "Вперёд"),
            ] {
                if self.art.action(
                    ui,
                    boxat(r.right() - offset, top - 16., 32., 32.),
                    icon,
                    desc,
                    false,
                ) {
                    self.shelf = (self.shelf + dir) % n
                }
            }
            let count = ((w + 15.) / 150.).floor().clamp(5., 9.) as usize;
            let size = ((w - 16. * (count - 1) as f32) / count as f32).min(187.);
            let step = (w - size) / (count - 1) as f32;
            for i in 0..count {
                let ix = self.featured[(self.shelf + i) % n];
                cards.push(ix);
                let track = &self.library.rows[ix];
                let rect = boxat(x + step * i as f32, top + 34., size, size);
                let added = self.queue.tracks.contains(&ix);
                let name = if added {
                    "Убрать из очереди"
                } else {
                    "В очередь"
                };
                let resp = hit(
                    ui,
                    rect,
                    ("card", ix),
                    &format!("{} · {}", track.title, name),
                )
                .on_hover_text(format!("{} — {} · {}", track.artist, track.title, name));
                self.art.cover(ui, &track.id, rect);
                if resp.hovered() {
                    stroke(ui, rect, 12, tint(115))
                }
                let plus = boxat(rect.right() - 40., rect.bottom() - 40., 31., 31.);
                fill(
                    ui,
                    plus,
                    30,
                    if added {
                        LIME
                    } else {
                        C::from_black_alpha(185)
                    },
                );
                stroke(ui, plus, 30, tint(53));
                self.art.icon(
                    ui,
                    if added { "Check" } else { "Plus" },
                    plus.shrink(6.),
                    if added { INK } else { FG },
                    0,
                );
                pair(
                    ui,
                    rect.left(),
                    rect.bottom() + 28.,
                    size,
                    &track.title,
                    &track.artist,
                );
                if resp.clicked() {
                    self.toggle(ix)
                }
            }
            top += size + 117.;
        }
        let mut list = Vec::new();
        if q.is_empty() && !self.artist_sort {
            list.extend(self.featured.iter().copied().filter(|i| !cards.contains(i)))
        }
        let mut rest: Vec<_> = self
            .library
            .rows
            .iter()
            .enumerate()
            .filter(|(i, t)| !list.contains(i) && (q.is_empty() || t.key.contains(&q) || t.id == q))
            .map(|(i, _)| i)
            .collect();
        if self.artist_sort {
            rest.sort_by_cached_key(|&i| self.library.rows[i].artist.to_lowercase())
        }
        list.extend(rest);
        let title = if q.is_empty() {
            "Все треки"
        } else {
            "Результаты"
        };
        txt(ui, x, top, 160., title, 20., true, FG);
        let num = list.len();
        let count = if num >= 1000 {
            format!("{} {:03}", num / 1000, num % 1000)
        } else {
            num.to_string()
        };
        txt(
            ui,
            x + if q.is_empty() { 115. } else { 133. },
            top + 1.,
            86.,
            &count,
            14.,
            false,
            DIM,
        );
        if self.art.btn(
            ui,
            boxat(r.right() - 163., top - 16., 163., 32.),
            "SlidersHorizontal",
            if self.artist_sort {
                "По исполнителю"
            } else {
                "По умолчанию"
            },
            Flat,
        ) {
            self.artist_sort = !self.artist_sort
        }
        if list.is_empty() {
            label(
                ui,
                boxat(x, top + 55., w, 44.),
                "Ничего не нашли. Попробуйте другое название.",
                15.,
                false,
                SUB,
            )
        }
        let line = top + 25.;
        fill(ui, boxat(x, line, w, 1.), 0, LINE);
        rows(
            ui,
            boxat(x, line + 2., w, r.bottom() - line - 2.),
            ("catalog", self.artist_sort, q),
            list.len(),
            |ui, i, rr| {
                let ix = list[i];
                let t = &self.library.rows[ix];
                let cy = rr.center().y;
                txt(ui, x + 5., cy, 35., &(i + 1).to_string(), 12., false, DIM);
                self.art
                    .cover(ui, &t.id, boxat(x + 42., cy - 19., 38., 38.));
                pair(ui, x + 94., cy, w * 0.52 - 105., &t.title, &t.artist);
                txt(
                    ui,
                    x + w * 0.52,
                    cy,
                    w * 0.48 - 150.,
                    &t.album,
                    13.,
                    false,
                    SUB,
                );
                txt(
                    ui,
                    rr.right() - 110.,
                    cy,
                    60.,
                    &duration(t.ms),
                    13.,
                    false,
                    SUB,
                );
                let added = self.queue.tracks.contains(&ix);
                if self.art.action(
                    ui,
                    boxat(rr.right() - 35., cy - 16., 32., 32.),
                    if added { "Check" } else { "Plus" },
                    if added {
                        "Убрать из очереди"
                    } else {
                        "Добавить в очередь"
                    },
                    added,
                ) {
                    self.toggle(ix)
                }
            },
        )
    }
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;
    use crate::bridge::Bridge;
    use serde_json::json;

    #[test]
    fn confirmed_close_does_not_wait_for_stuck_reads_but_waits_for_writes() {
        for cmd in ["spotify", "yandex", "login", "resume", "remove"] {
            let ctx = Context::default();
            let mut app = App::new(&ctx, Bridge::offline());
            app.cmd(json!({"cmd":cmd}), "");
            let mut input = RawInput::default();
            input
                .viewports
                .get_mut(&ViewportId::ROOT)
                .unwrap()
                .events
                .push(ViewportEvent::Close);
            let frame = ctx.run(input.clone(), |ctx| app.draw(ctx));
            assert!(frame.viewport_output[&ViewportId::ROOT]
                .commands
                .contains(&ViewportCommand::CancelClose));
            assert!(app.popup == Some(Dialog::Close));
            assert!(!app.stopped);

            app.execute(Dialog::Close);
            let frame = ctx.run(RawInput::default(), |ctx| app.draw(ctx));
            assert_eq!(app.bridge.sent.last().unwrap()["cmd"], "cancel");
            assert_eq!(
                frame.viewport_output[&ViewportId::ROOT]
                    .commands
                    .contains(&ViewportCommand::Close),
                cmd != "remove",
                "{cmd}"
            );
            if cmd == "remove" {
                let frame = ctx.run(input, |ctx| app.draw(ctx));
                assert!(frame.viewport_output[&ViewportId::ROOT]
                    .commands
                    .contains(&ViewportCommand::CancelClose));
            }
        }
    }

    #[test]
    fn stopping_spotify_once_keeps_the_count_after_cancellation() {
        let mut app = App::new(&Context::default(), Bridge::offline());
        let (tx, rx) = std::sync::mpsc::channel();
        app.bridge.rx = rx;
        app.read("spotify");
        tx.send(json!({"kind":"spotify","songs":[{"title":"Test","artist":"Artist"}]}))
            .unwrap();
        app.poll();
        app.stop();
        app.stop();
        assert_eq!(&app.bridge.sent[1..], &[json!({"cmd":"cancel"})]);
        tx.send(json!({"kind":"error","text":"Остановлено"}))
            .unwrap();
        tx.send(json!({"kind":"done"})).unwrap();
        app.poll();
        assert!(app.idle() && !app.failed);
        assert_eq!(app.transfer.window.len(), 1);
        assert!(app.status.contains("Spotify · 1"));
    }
}
