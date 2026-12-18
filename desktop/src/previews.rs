use crate::{bridge::Bridge, music::*, state::*};
use egui::vec2;
use egui_kittest::{kittest::Queryable, Harness};
#[test]
fn desktop_flow() {
    let dir = std::env::var("ORIGIN_PREVIEW").ok();
    let builder = Harness::builder().with_size(vec2(1120., 760.));
    let mut h = if dir.is_some() {
        builder.wgpu()
    } else {
        builder
    }
    .build_state(
        |ctx, app: &mut Option<App>| {
            if let Some(app) = app {
                app.draw(ctx)
            } else {
                *app = Some(App::new(ctx, Bridge::offline()));
                ctx.request_repaint()
            }
        },
        None,
    );
    macro_rules! app {
        () => {
            h.state_mut().as_mut().unwrap()
        };
    }
    macro_rules! shot {
        ($name:expr) => {{
            h.run_steps(4);
            if let Some(dir) = &dir {
                h.render()
                    .unwrap()
                    .save(format!("{dir}/{}.png", $name))
                    .unwrap()
            }
        }};
    }
    shot!("catalog");
    let ix = app!().featured[0];
    let name = app!().library.rows[ix].title.clone();
    h.get_by_label(&format!("{name} · В очередь")).click();
    h.run_steps(5);
    assert_eq!(app!().queue.tracks, [ix]);
    h.get_by_label("Очередь").click();
    shot!("queue");
    assert_eq!(app!().page, Page::Queue);
    h.get_by_label("В облако Spotify").click();
    shot!("cloud");
    assert!(matches!(app!().popup, Some(Dialog::Import)));
    assert!(app!().bridge.sent.is_empty());
    h.get_by_label("Отмена").click();
    h.run_steps(4);
    assert!(app!().popup.is_none() && app!().bridge.sent.is_empty());

    let saved = std::mem::take(&mut app!().queue);
    app!().queue.tracks = (0..116).collect();
    app!().queue.processing = (0..10).collect();
    app!().busy = "import".into();
    app!().status = "Готовим файлы для Spotify…".into();
    shot!("processing");
    assert!(!app!().queue.finished() && app!().queue.received.is_empty());
    app!().queue.processing.clear();
    app!().busy.clear();
    app!().status.clear();
    app!().queue.blocked = true;
    app!().queue.retry = (0..9).collect();
    app!().queue.recovered = 10;
    shot!("retry");
    h.get_by_label("Вернуть в очередь").click();
    shot!("retry-confirm");
    assert!(matches!(app!().popup, Some(Dialog::Resolve)));
    h.get_by_label("Отмена").click();
    h.run_steps(4);
    assert!(app!().queue.blocked && app!().bridge.sent.is_empty());
    app!().queue = saved;
    h.run_steps(3);

    h.get_by_label("Лайки Spotify").click();
    shot!("likes");
    assert_eq!(app!().page, Page::Likes);
    h.get_by_label("Из Яндекс Музыки").click();
    app!().trusted = true;
    app!().open_clients = [false, true];
    app!().spotify = "Открыто".into();
    app!().yandex = "Не найдено".into();
    shot!("yandex");
    assert_eq!(app!().page, Page::Transfer);
    h.get_by_label("Считать · Яндекс Музыка").click();
    h.run_steps(4);
    assert!(app!().bridge.sent.is_empty());
    h.get_by_label("Считать · Spotify").hover();
    shot!("device-hover");
    h.get_by_label("Считать · Spotify").click();
    h.run_steps(4);
    assert_eq!(app!().bridge.sent.last().unwrap()["cmd"], "spotify");
    app!().busy.clear();
    app!().status.clear();
    app!().trusted = false;
    shot!("device-access");
    h.get_by_label("Разрешить доступ к окнам · Spotify").click();
    h.run_steps(4);
    assert_eq!(app!().bridge.sent.last().unwrap()["cmd"], "access");
    app!().busy.clear();
    app!().status.clear();
    app!().trusted = true;
    app!().open_clients = [true, true];
    app!().yandex = "Открыто".into();
    h.set_size(vec2(920., 646.));
    {
        let a = app!();
        for &i in &a.featured {
            let t = &a.library.rows[i];
            let s = Song {
                id: t.id.clone(),
                artist: t.artist.clone(),
                title: t.title.clone(),
                album: t.album.clone(),
                ms: t.ms,
            };
            a.transfer.rows.push(a.library.transfer(s, true));
        }
    }
    shot!("transfer");
    h.get_by_label("Считать · Яндекс Музыка").click();
    h.run_steps(4);
    assert_eq!(app!().bridge.sent.last().unwrap()["cmd"], "yandex");
    app!().busy.clear();
    app!().status.clear();
    app!().popup = Some(Dialog::Choose(0));
    shot!("versions");
    app!().popup = None;
    app!().navigate(Page::Settings);
    app!().updates.checked = true;
    shot!("settings");
    app!().updates.mock_release();
    shot!("update");
    h.get_by_label("Доступно обновление Origin").click();
    shot!("confirm-update");
    assert!(matches!(app!().popup, Some(Dialog::Update)));
    h.get_by_label("Отмена").click();
    h.run_steps(4);
    assert!(app!().popup.is_none() && !app!().updates.installing());
    assert_eq!(app!().queue.tracks, [ix]);
    app!().queue.blocked = true;
    h.get_by_label("Установить").click();
    h.run_steps(4);
    assert_eq!(app!().page, Page::Queue);
    assert!(app!().popup.is_none() && !app!().updates.installing());
    app!().queue.blocked = false;
    app!().failed = false;
    app!().updates = Default::default();
    app!().navigate(Page::Catalog);
    shot!("small");
    app!().popup = Some(Dialog::Code);
    shot!("code");
    app!().popup = None;
    app!().query = "CHILL".into();
    shot!("search");
}
#[test]
fn cleanup_requires_explicit_review() {
    let mut q = Queue {
        tracks: vec![0, 1, 2],
        ..Default::default()
    };
    let id = "A".repeat(22);
    q.previous.insert(0, id.clone());
    q.previous.insert(1, "B".repeat(22));
    q.received.extend([0, 2]);
    assert!(q.removal().is_empty());
    q.cleanup = true;
    q.checked.extend([0, 1, 2]);
    assert!(q.removal().is_empty());
    q.skipped.insert(1);
    assert_eq!(q.removal(), [id.clone()]);
    q.blocked = true;
    assert!(q.removal().is_empty());
    q.blocked = false;
    q.removed.insert(id);
    assert!(q.removal().is_empty());
}
#[test]
fn migrate_exact_and_ambiguous() {
    let lib = Library::load();
    let t = &lib.rows[0];
    let s = Song {
        title: t.title.clone(),
        artist: t.artist.clone(),
        id: t.id.clone(),
        ..Default::default()
    };
    let mut row = lib.transfer(s.clone(), true);
    assert_eq!(row.pick, Pick::File);
    let first = Song {
        id: "A".repeat(22),
        ..s.clone()
    };
    let second = Song {
        id: "B".repeat(22),
        ..s
    };
    row.resolve(vec![first.clone(), second], &Default::default(), false);
    assert!(row.review());
    row.resolve(vec![first.clone()], &Default::default(), false);
    assert_eq!(row.selection().unwrap().id, first.id);
    row.choose(&[first.id].into_iter().collect(), false);
    assert!(row.known);
    assert_eq!(row.pick, Pick::Skip);
}

#[test]
fn incomplete_batch_cannot_remove_likes_or_automatically_resend() {
    let mut q = Queue {
        tracks: (0..11).collect(),
        cleanup: true,
        ..Default::default()
    };
    q.skipped.extend(0..9);
    q.unconfirmed.insert(9);
    q.previous.insert(9, "X".repeat(22));
    q.checked.insert(9);
    assert_eq!(q.pending().collect::<Vec<_>>(), vec![10]);
    q.received.insert(10);
    assert!(q.finished());
    assert!(q.removal().is_empty());
    assert!(q.pending().next().is_none());
}
#[test]
#[ignore = "check CDN artwork only when requested"]
fn remote_queue_art() {
    let dir = std::env::var("ORIGIN_TEST_ART").unwrap();
    let mut h = Harness::builder()
        .with_size(vec2(1120., 760.))
        .wgpu()
        .build_state(
            |ctx, app: &mut Option<App>| {
                if let Some(app) = app {
                    app.draw(ctx)
                } else {
                    let mut a = App::new(ctx, Bridge::offline());
                    a.page = Page::Queue;
                    a.queue.tracks = a
                        .library
                        .rows
                        .iter()
                        .enumerate()
                        .filter(|(_, r)| !r.cover.is_empty())
                        .skip(140)
                        .take(11)
                        .map(|(i, _)| i)
                        .collect();
                    a.queue
                        .skipped
                        .extend(a.queue.tracks.iter().take(9).copied());
                    a.queue.unconfirmed.insert(a.queue.tracks[9]);
                    a.queue.received.insert(a.queue.tracks[10]);
                    *app = Some(a);
                    ctx.request_repaint()
                }
            },
            None,
        );
    for _ in 0..50 {
        h.run_steps(1);
        std::thread::sleep(std::time::Duration::from_millis(70))
    }
    h.render()
        .unwrap()
        .save(format!("{dir}/remote.png"))
        .unwrap();
}
