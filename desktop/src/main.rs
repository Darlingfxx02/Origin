#![cfg_attr(target_os = "windows", windows_subsystem = "windows")]
mod audio;
mod bridge;
mod covers;
mod dialogs;
mod install;
mod music;
#[cfg(all(test, target_os = "macos"))]
mod previews;
mod screens;
mod state;
mod theme;
mod update;
mod update_view;
mod view;
fn main() -> eframe::Result<()> {
    if std::env::args_os()
        .nth(1)
        .is_some_and(|arg| arg == "--check-update")
    {
        if let Err(e) = update::diagnose() {
            eprintln!("{e}");
            std::process::exit(1)
        }
        return Ok(());
    }
    if std::env::args_os()
        .nth(1)
        .is_some_and(|arg| arg == "--prepare-import")
    {
        if let Err(e) = audio::prepare() {
            eprintln!("{e}");
            std::process::exit(1);
        }
        return Ok(());
    }
    let mut pipe = bridge::Bridge::new();
    if std::env::args().nth(1).as_deref() == Some("--check-public") {
        if let Err(e) = pipe.check(false).and_then(|_| pipe.check(true)) {
            eprintln!("{e}");
            std::process::exit(1)
        }
        // Layout check for packaged builds. Never open a window or start a login here.
        let ctx = egui::Context::default();
        let mut app = state::App::new(&ctx, pipe);
        let mut vertices = 0;
        for page in [
            state::Page::Catalog,
            state::Page::Likes,
            state::Page::Transfer,
            state::Page::Queue,
            state::Page::Settings,
        ] {
            app.page = page;
            let input = egui::RawInput {
                screen_rect: Some(egui::Rect::from_min_size(
                    egui::Pos2::ZERO,
                    egui::vec2(1120., 760.),
                )),
                ..Default::default()
            };
            let frame = ctx.run(input, |ctx| app.draw(ctx));
            let shapes = ctx.tessellate(frame.shapes, frame.pixels_per_point);
            assert!(!shapes.is_empty());
            for shape in shapes {
                if let egui::epaint::Primitive::Mesh(mesh) = shape.primitive {
                    vertices += mesh.vertices.len()
                }
            }
        }
        println!(
            "self-check {} records, 5 views, {vertices} vertices",
            app.library.rows.len()
        );
        return Ok(());
    }
    // An explicit empty icon tells eframe to preserve the app bundle's Dock icon.
    // Leaving this unset makes eframe install its own PNG on the first frame.
    #[cfg(target_os = "macos")]
    let icon = egui::IconData::default();
    #[cfg(windows)]
    let icon =
        eframe::icon_data::from_png_bytes(include_bytes!("../icons/Origin-Windows.png")).unwrap();
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([1120., 760.])
            .with_min_inner_size([920., 646.])
            .with_icon(icon),
        ..Default::default()
    };
    eframe::run_native(
        "Origin",
        options,
        Box::new(move |cc| {
            let mut app = state::App::new(&cc.egui_ctx, pipe);
            app.cmd(serde_json::json!({"cmd":"detect"}), "");
            app.updates.enable();
            Ok(Box::new(app))
        }),
    )
}
impl eframe::App for state::App {
    fn update(&mut self, ctx: &egui::Context, _: &mut eframe::Frame) {
        self.draw(ctx)
    }
}
