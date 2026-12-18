use egui::*;
use std::collections::HashMap;
pub type C = Color32;
pub const BG: C = C::from_rgb(16, 16, 18);
pub const PANEL: C = C::from_rgb(22, 22, 25);
pub const FG: C = C::from_rgb(244, 244, 246);
pub const SUB: C = C::from_rgb(168, 168, 177);
pub const DIM: C = C::from_rgb(132, 132, 142);
pub const LIME: C = C::from_rgb(228, 255, 36);
pub const INK: C = C::from_rgb(25, 27, 17);
pub const RED: C = C::from_rgb(255, 136, 135);
pub const LINE: C = C::from_rgb(43, 43, 48);
pub fn boxat(x: f32, y: f32, w: f32, h: f32) -> Rect {
    Rect::from_min_size(pos2(x, y), vec2(w, h))
}
pub fn tint(n: u8) -> C {
    C::from_rgba_premultiplied(n, n, n, n)
}
pub fn fill(ui: &Ui, r: Rect, rad: u8, color: C) {
    ui.painter().rect_filled(r, rad, color);
}
pub fn stroke(ui: &Ui, r: Rect, rad: u8, color: C) {
    ui.painter()
        .rect_stroke(r, rad, (1., color), StrokeKind::Inside);
}
pub fn font(sz: f32, b: bool) -> FontId {
    FontId::new(
        sz,
        if b {
            FontFamily::Name("Semi".into())
        } else {
            FontFamily::Proportional
        },
    )
}
pub fn txt(ui: &Ui, x: f32, y: f32, w: f32, s: &str, size: f32, b: bool, color: C) {
    if w <= 0. || s.is_empty() {
        return;
    }
    let mut job = text::LayoutJob::simple_singleline(s.to_owned(), font(size, b), color);
    job.wrap = text::TextWrapping::truncate_at_width(w);
    let g = ui.painter().layout_job(job);
    ui.painter().galley(pos2(x, y - g.size().y / 2.), g, color);
}
pub fn label(ui: &Ui, r: Rect, s: &str, size: f32, b: bool, c: C) {
    ui.painter()
        .text(r.center(), Align2::CENTER_CENTER, s, font(size, b), c);
}
pub fn hit(ui: &Ui, r: Rect, key: impl std::hash::Hash, name: &str) -> Response {
    let resp = ui
        .interact(r, ui.id().with(key), Sense::click())
        .on_hover_cursor(CursorIcon::PointingHand);
    resp.widget_info(|| WidgetInfo::labeled(WidgetType::Button, ui.is_enabled(), name));
    if resp.has_focus() {
        stroke(ui, r.expand(2.), 10, LIME)
    }
    resp
}
pub fn child(ui: &mut Ui, r: Rect, key: impl std::hash::Hash) -> Ui {
    ui.new_child(
        UiBuilder::new()
            .id_salt(key)
            .max_rect(r)
            .layout(Layout::top_down(Align::Min)),
    )
}
pub struct Art(HashMap<String, TextureHandle>, crate::covers::Covers);
#[derive(PartialEq, Clone, Copy)]
pub enum Kind {
    Primary,
    Secondary,
    Flat,
    Danger,
}
pub use Kind::*;
impl Art {
    pub fn new(ctx: &Context, library: &crate::music::Library) -> Self {
        let mut defs = FontDefinitions::default();
        for (name, data) in [
            (
                "latin",
                include_bytes!("../assets/inter-latin-460.ttf").as_slice(),
            ),
            (
                "cyrl",
                include_bytes!("../assets/inter-cyrillic-460.ttf").as_slice(),
            ),
            (
                "bold",
                include_bytes!("../assets/inter-latin-640.ttf").as_slice(),
            ),
            (
                "bold-c",
                include_bytes!("../assets/inter-cyrillic-640.ttf").as_slice(),
            ),
        ] {
            defs.font_data
                .insert(name.into(), FontData::from_static(data).into());
        }
        let base = defs.families[&FontFamily::Proportional].clone();
        for (family, a, b) in [
            (FontFamily::Proportional, "latin", "cyrl"),
            (FontFamily::Name("Semi".into()), "bold", "bold-c"),
        ] {
            defs.families.insert(
                family,
                [a.into(), b.into()]
                    .into_iter()
                    .chain(base.clone())
                    .collect(),
            );
        }
        ctx.set_fonts(defs);
        let mut style = (*ctx.style()).clone();
        style.visuals = Visuals::dark();
        style.visuals.override_text_color = Some(FG);
        style.visuals.selection.bg_fill = C::from_rgb(80, 85, 24);
        style.visuals.selection.stroke = Stroke::new(1.5_f32, LIME);
        style.visuals.widgets.hovered.bg_stroke.color = LIME;
        style.visuals.window_fill = PANEL;
        style.spacing.scroll.floating = true;
        style.animation_time = 0.11;
        ctx.set_style(style);
        let mut map = HashMap::new();
        let files: &[(&str, &[u8])] = include!(concat!(env!("OUT_DIR"), "/art.rs"));
        for &(key, bytes) in files {
            let img = image::load_from_memory(bytes).unwrap().to_rgba8();
            let data = ColorImage::from_rgba_unmultiplied(
                [img.width() as _, img.height() as _],
                img.as_raw(),
            );
            map.insert(
                key.into(),
                ctx.load_texture(key, data, TextureOptions::LINEAR),
            );
        }
        let mut grad = ColorImage::new([2, 2], C::from_rgb(221, 255, 20));
        grad.pixels[2..].fill(C::from_rgb(248, 255, 9));
        map.insert(
            "grad".into(),
            ctx.load_texture("grad", grad, TextureOptions::LINEAR),
        );
        Self(map, crate::covers::Covers::new(library))
    }
    pub fn icon(&self, ui: &Ui, name: &str, r: Rect, c: C, radius: u8) {
        if let Some(h) = self.0.get(name) {
            Image::new((h.id(), r.size()))
                .tint(c)
                .corner_radius(radius)
                .paint_at(ui, r)
        }
    }
    pub fn cover(&self, ui: &Ui, id: &str, r: Rect) {
        let rad = (r.width() * 0.10).clamp(5., 12.) as u8;
        if self.0.contains_key(id) {
            self.icon(ui, id, r, C::WHITE, rad)
        } else if let Some(texture) = self.1.get(ui, id, r) {
            Image::new((texture.id(), r.size()))
                .corner_radius(rad)
                .paint_at(ui, r);
        } else {
            let colors = [
                (82, 64, 100),
                (41, 77, 78),
                (105, 61, 65),
                (56, 65, 101),
                (86, 75, 60),
            ];
            let (a, b, c) = colors[id.bytes().map(usize::from).sum::<usize>() % colors.len()];
            fill(ui, r, rad, C::from_rgb(a, b, c));
            self.icon(ui, "MusicNotes", r.shrink(r.width() * 0.24), tint(197), 0)
        }
        stroke(ui, r, rad, tint(24))
    }
    pub fn btn(&self, ui: &Ui, r: Rect, icon: &str, name: &str, k: Kind) -> bool {
        let resp = hit(ui, r, (name, r.left().to_bits(), r.top().to_bits()), name);
        self.paint_button(ui, r, icon, name, k, &resp);
        resp.clicked()
    }
    pub fn device_button(
        &self,
        ui: &mut Ui,
        r: Rect,
        app: &str,
        running: bool,
        trusted: bool,
    ) -> bool {
        let mut button = child(ui, r, ("read", app));
        if !running {
            button.disable();
        }
        let text = if running && !trusted {
            "Доступ"
        } else {
            "Считать"
        };
        let label = if !trusted && running {
            format!("Разрешить доступ к окнам · {app}")
        } else {
            format!("Считать · {app}")
        };
        let response = hit(&button, r, "action", &label);
        self.paint_button(&button, r, "", text, Secondary, &response);
        if !running {
            response.on_disabled_hover_text(format!("Сначала откройте {app}"));
            return false;
        }
        response.clicked()
    }
    fn paint_button(&self, ui: &Ui, r: Rect, icon: &str, name: &str, k: Kind, resp: &Response) {
        let down = resp.is_pointer_button_down_on();
        let shift = if !down {
            0.
        } else if k == Primary {
            2.
        } else {
            1.
        };
        let face = r.translate(vec2(0., shift));
        let hover = resp.hovered();
        let rad = if r.height() > 36. { 11 } else { 8 };
        if k == Primary {
            fill(ui, r.translate(vec2(0., 3.)), rad, C::from_rgb(141, 150, 8));
            self.icon(ui, "grad", face, C::WHITE, rad);
        } else if k != Flat {
            // One translucent surface. A second offset fill shows through the face.
            let intensity = if down {
                15
            } else if !ui.is_enabled() {
                12
            } else {
                24
            };
            fill(
                ui,
                face,
                rad,
                if k == Danger {
                    C::from_rgba_premultiplied(43, 10, 10, 38)
                } else {
                    tint(intensity)
                },
            );
            stroke(ui, face, rad, tint(if hover { 40 } else { 20 }))
        }
        if hover && !down {
            fill(ui, face, rad, tint(if k == Primary { 50 } else { 15 }))
        }
        let c = match k {
            Primary => INK,
            Danger => RED,
            _ => FG,
        };
        let fs = if r.height() > 36. { 14. } else { 13. };
        let ico = if icon.is_empty() { 0. } else { fs + 5. };
        let g = ui.painter().layout_no_wrap(name.into(), font(fs, true), c);
        let mut x = face.center().x - (g.size().x + if ico > 0. { ico + 8. } else { 0. }) * 0.5;
        if ico > 0. {
            self.icon(
                ui,
                icon,
                boxat(x, face.center().y - ico / 2., ico, ico),
                c,
                0,
            );
            x += ico + 8.;
        }
        ui.painter()
            .galley(pos2(x, face.center().y - g.size().y / 2.), g, c);
    }
    pub fn action(&self, ui: &Ui, r: Rect, icon: &str, name: &str, active: bool) -> bool {
        let resp =
            hit(ui, r, (name, r.left().to_bits(), r.top().to_bits()), name).on_hover_text(name);
        let c = if active {
            LIME
        } else if resp.hovered() {
            FG
        } else {
            SUB
        };
        fill(
            ui,
            r,
            50,
            if active {
                C::from_rgb(56, 60, 29)
            } else if resp.hovered() {
                tint(27)
            } else {
                tint(10)
            },
        );
        self.icon(ui, icon, r.shrink((r.height() - 17.) / 2.), c, 0);
        resp.clicked()
    }
    pub fn check(&self, ui: &Ui, r: Rect, name: &str, on: bool) -> bool {
        let resp = hit(ui, r, (name, r.top().to_bits()), name);
        let b = boxat(r.left(), r.center().y - 9., 18., 18.);
        if on {
            fill(ui, b.translate(vec2(0., 2.)), 5, C::from_rgb(137, 146, 5));
            self.icon(ui, "grad", b, C::WHITE, 5);
            self.icon(ui, "Check", b.shrink(1.), INK, 0)
        } else {
            fill(ui, b, 5, tint(6));
            stroke(ui, b, 5, if resp.hovered() { LIME } else { DIM })
        }
        txt(
            ui,
            r.left() + 27.,
            r.center().y,
            r.width() - 27.,
            name,
            13.,
            false,
            if resp.hovered() { FG } else { SUB },
        );
        resp.clicked()
    }
}
pub fn field(ui: &mut Ui, r: Rect, key: &str, v: &mut String, hint: &str, focus: bool) -> bool {
    let id = ui.id().with(key);
    fill(ui, r, 11, tint(12));
    let response = ui.put(
        r.shrink2(vec2(13., 6.)),
        TextEdit::singleline(v)
            .id(id)
            .frame(false)
            .vertical_align(Align::Center)
            .font(font(14., false))
            .hint_text(RichText::new(hint).color(DIM))
            .desired_width(r.width() - 26.)
            .char_limit(4096),
    );
    if focus {
        response.request_focus()
    }
    stroke(
        ui,
        r,
        11,
        if response.has_focus() { LIME } else { tint(20) },
    );
    response.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter))
}
pub fn rows(
    ui: &mut Ui,
    r: Rect,
    key: impl std::hash::Hash,
    n: usize,
    mut draw: impl FnMut(&mut Ui, usize, Rect),
) {
    if r.height() < 10. {
        return;
    }
    let mut area = child(ui, r, key);
    area.spacing_mut().item_spacing.y = 0.;
    ScrollArea::vertical()
        .auto_shrink([false, false])
        .show_rows(&mut area, 59., n, |ui, range| {
            for i in range {
                let (rr, _) = ui.allocate_exact_size(vec2(r.width() - 10., 59.), Sense::hover());
                if ui.is_rect_visible(rr) {
                    ui.push_id(i, |ui| {
                        if ui.rect_contains_pointer(rr) {
                            fill(ui, rr.shrink2(vec2(0., 2.)), 9, tint(9))
                        }
                        fill(
                            ui,
                            boxat(rr.left() + 6., rr.bottom() - 1., rr.width() - 12., 1.),
                            0,
                            tint(13),
                        );
                        draw(ui, i, rr);
                    });
                }
            }
        });
}
pub fn duration(ms: u32) -> String {
    if ms == 0 {
        "—".into()
    } else {
        format!("{}:{:02}", ms / 60000, ms / 1000 % 60)
    }
}
pub fn pair(ui: &Ui, x: f32, cy: f32, w: f32, title: &str, artist: &str) {
    txt(ui, x, cy - 9.5, w, title, 14., true, FG);
    txt(ui, x, cy + 10., w, artist, 12.5, false, SUB);
}
pub fn wordmark(ui: &Ui, x: f32, y: f32) {
    for (i, h) in [7., 18., 28., 14., 5.].into_iter().enumerate() {
        let x = x + i as f32 * 6.6;
        for (offset, c) in [(1.8, C::from_rgb(138, 148, 5)), (0., LIME)] {
            let a = pos2(x - h * 0.125, y + h * 0.5 + offset);
            let b = pos2(x + h * 0.125, y - h * 0.5 + offset);
            ui.painter().line_segment([a, b], (4.5, c));
            for p in [a, b] {
                ui.painter().circle_filled(p, 2.25, c);
            }
        }
    }
    txt(ui, x + 39., y, 112., "Origin", 25., true, FG)
}
