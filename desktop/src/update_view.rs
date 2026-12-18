use crate::{
    state::{App, Dialog, Page},
    theme::*,
    update::CURRENT,
};
use egui::*;

impl App {
    pub fn update_badge(&mut self, ui: &Ui, w: f32, h: f32) {
        let Some(release) = &self.updates.available else {
            return;
        };
        let b = boxat(12., h - 273., w - 24., 61.);
        let resp = hit(ui, b, "update-ready", "Доступно обновление Origin");
        fill(
            ui,
            b,
            12,
            if resp.hovered() {
                C::from_rgb(55, 58, 29)
            } else {
                C::from_rgb(39, 42, 26)
            },
        );
        stroke(ui, b, 12, C::from_rgb(69, 73, 36));
        let x = b.left() + 12.;
        self.art.icon(
            ui,
            "DownloadSimple",
            boxat(x, b.center().y - 10., 20., 20.),
            LIME,
            0,
        );
        txt(
            ui,
            x + 30.,
            b.center().y - 9.,
            b.width() - 50.,
            "Обновить Origin",
            13.,
            true,
            LIME,
        );
        txt(
            ui,
            x + 30.,
            b.center().y + 10.,
            b.width() - 50.,
            &format!("Версия {}", release.version),
            12.,
            false,
            SUB,
        );
        if resp.clicked() {
            if self.updates.error.is_some() || self.updates.checking() {
                self.navigate(Page::Settings);
            } else {
                self.offer_upgrade()
            }
        }
    }
    fn offer_upgrade(&mut self) {
        if !self.idle()
            || self.updates.installing()
            || self.updates.checking()
            || self.updates.available.is_none()
        {
            return;
        }
        if self.queue.blocked || !self.queue.removed.is_empty() {
            self.navigate(Page::Queue);
            self.error(
                "Завершите проверку очереди или восстановите снятые лайки перед обновлением.",
            );
            return;
        }
        self.popup = Some(Dialog::Update)
    }
    pub fn update_card(&mut self, ui: &mut Ui, r: Rect) {
        fill(ui, r, 14, PANEL);
        stroke(ui, r, 14, LINE);
        let x = r.left();
        let cy = r.center().y;
        let found = self.updates.available.as_ref();
        let err = self.updates.error;
        let checking = self.updates.checking();
        let title = if let Some(update) = found {
            format!("Доступна версия {}", update.version)
        } else {
            format!("Origin {CURRENT}")
        };
        let txt2 = if checking {
            "Проверяем GitHub Releases…".into()
        } else if let Some(reason) = err {
            reason.to_owned()
        } else if let Some(release) = found {
            format!("Установлена {}   ·   {:.1} МБ", CURRENT, release.size_mb())
        } else if self.updates.checked {
            "У вас последняя версия".into()
        } else {
            "Проверка обновлений при запуске".into()
        };
        let ink = if err.is_some() {
            RED
        } else if found.is_some() {
            LIME
        } else {
            FG
        };
        self.art.icon(
            ui,
            if err.is_some() {
                "WarningCircle"
            } else if found.is_some() {
                "DownloadSimple"
            } else {
                "ArrowClockwise"
            },
            boxat(x + 21., cy - 13., 26., 26.),
            ink,
            0,
        );
        txt(
            ui,
            x + 62.,
            cy - 10.,
            r.width() - 265.,
            &title,
            15.,
            true,
            ink,
        );
        txt(
            ui,
            x + 62.,
            cy + 11.,
            r.width() - 265.,
            &txt2,
            13.,
            false,
            if err.is_some() { RED } else { SUB },
        );
        if err.is_some() {
            ui.interact(
                boxat(x + 58., cy - 22., r.width() - 262., 44.),
                ui.id().with("update-info"),
                Sense::hover(),
            )
            .on_hover_text(txt2);
        }
        let button = boxat(r.right() - 190., cy - 18., 174., 36.);
        if checking {
            ui.put(
                Rect::from_center_size(button.center(), Vec2::splat(22.)),
                Spinner::new().color(LIME),
            );
        } else if found.is_some() && err.is_none() {
            if self
                .art
                .btn(ui, button, "DownloadSimple", "Установить", Primary)
            {
                self.offer_upgrade()
            }
        } else if self.art.btn(ui, button, "", "Проверить версию", Secondary) {
            self.updates.check()
        }
    }
    pub fn install_progress(&self, ctx: &Context, percent: u8) {
        Modal::new(Id::new("update-progress"))
            .frame(
                Frame::NONE
                    .corner_radius(18)
                    .inner_margin(26)
                    .stroke((1., tint(30)))
                    .fill(PANEL),
            )
            .show(ctx, |ui| {
                ui.set_width(410.);
                let (r, _) = ui.allocate_exact_size(vec2(410., 39.), Sense::hover());
                txt(
                    ui,
                    r.left(),
                    r.center().y,
                    350.,
                    if percent < 100 {
                        "Загружаем обновление"
                    } else {
                        "Устанавливаем Origin"
                    },
                    20.,
                    true,
                    FG,
                );
                txt(
                    ui,
                    r.right() - 51.,
                    r.center().y,
                    51.,
                    &format!("{percent}%"),
                    14.,
                    true,
                    LIME,
                );
                ui.add_space(13.);
                ui.add(
                    ProgressBar::new(percent as f32 / 100.)
                        .fill(LIME)
                        .desired_height(6.),
                );
                ui.add_space(16.);
                if percent < 100 {
                    let (r, _) = ui.allocate_exact_size(vec2(410., 40.), Sense::hover());
                    if self.art.btn(
                        ui,
                        boxat(r.right() - 120., r.top(), 120., 34.),
                        "",
                        "Отменить",
                        Secondary,
                    ) {
                        self.updates.cancel()
                    }
                } else {
                    ui.label(
                        RichText::new("Файл проверен. Приложение перезапустится.")
                            .color(SUB)
                            .font(font(14., false)),
                    );
                }
            });
    }
}
