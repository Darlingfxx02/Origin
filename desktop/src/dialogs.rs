use crate::{music::Pick, state::*, theme::*};
use egui::*;
impl App {
    pub fn dialog(&mut self, ctx: &Context, d: Dialog) {
        use Dialog::*;
        let n = self.prepared.len();
        let session = !self.queue.removed.is_empty();
        let loss = if session {
            " Возможность вернуть снятые лайки из этой очереди пропадёт."
        } else {
            ""
        };
        let (heading,body,verb)=match d{
        Update=>{
            let Some(release)=&self.updates.available else {self.popup=None;return};
            let dest=if crate::install::relocate(){" Новая версия появится в папке «Программы» вашего пользователя."}else{""};
            let current=if !self.queue.tracks.is_empty()||!self.transfer.rows.is_empty()||!self.session.uid.is_empty(){" При перезапуске очередь и результаты сверки будут сброшены."}else{""};
            ("Обновить Origin",format!("Версия {} · {:.1} МБ. Origin скачает обновление с GitHub, проверит файл и перезапустится.{dest}{current}",release.version,release.size_mb()),"Установить")
        },
        Code=>("Код с сайта","Выберите треки в веб-каталоге и скопируйте код очереди.".into(),"Проверить"),
        Queue=>("Собрать очередь",format!("Треков в новой очереди — {n}. {}Загрузка начнётся только после подтверждения в очереди.",if self.queue.tracks.is_empty(){""}else{"Она заменит текущий список. "}),"Собрать"),
        Import if cfg!(windows)=>("Установить треки",format!("Файлов — {}. Origin скачает их в папку «Музыка / Origin» и проверит каждый файл. Выберите только записи, на которые у вас есть права.",self.queue.tracks.len()),"Установить"),
        Import|Cloud=>{
            let count = self.queue.pending().count();
            let local = if cfg!(windows) && !self.queue.installed {" Копии останутся в папке «Музыка / Origin»."} else {""};
            ("В облако Spotify",format!("Треков — {count}. Проверьте аккаунт в Spotify. Origin отправит партии до 10 файлов. Для M4A и AAC подготовит копии в MP3. Не закрывайте окно выбора.{local} Загружайте только записи, на которые у вас есть права."),"Импортировать")
        },
        Save=>("Добавить в любимые",format!("Новых лайков в Spotify — {}. Подтвердите доступ в браузере. Треки из каталога Origin импортируются отдельно.",self.transfer.pending(&self.session.saved).len()),"Добавить"),
        Remove=>("Снять старые лайки",format!("Вы отметили {} треков. Убедитесь, что оригиналы доступны в Spotify. Вернуть лайки можно до очистки очереди или закрытия Origin.",self.queue.removal().len()),"Снять лайки"),
        Restore=>("Вернуть лайки",format!("Снова добавить треки в «Любимые треки» Spotify? Выбрано {}.",self.queue.removed.len()),"Вернуть"),
        Clear=>("Очистить очередь",format!("Скачанные файлы и медиатека сохранятся.{loss}"),"Очистить"),
        Resolve if !self.queue.retry.is_empty()=>("Вернуть треки в очередь",format!("С ошибкой импорта — {}. Origin вернёт их в очередь и пропустит подтверждённые треки. Проверьте список перед повторным нажатием «В облако Spotify».",self.queue.retry.len()),"Вернуть"),
        Resolve if self.queue.recovered>0=>("Сохранить совпадения",format!("В Spotify найдено треков — {}. Origin пропустит их. В очереди останутся неподтверждённые треки и следующие партии. Проверьте, что их ещё нет в Spotify. Отправка начнётся только после повторного нажатия «В облако Spotify».",self.queue.recovered),"Сохранить"),
        Resolve=>("Завершить проверку","После сверки с «Добавленными файлами» соберите очередь из недостающих треков. Повторной отправки сейчас не будет.".into(),"Проверил"),
        Test=>("Проверить импорт","Откройте «Добавленные файлы» в Spotify. Origin управляет окном и отменит обе пробные партии до отправки.".into(),"Начать"),
        Reset=>("Очистить список","Результаты сверки и выбранные версии будут сброшены. Обе медиатеки сохранятся.".into(),"Очистить"),
        Forget=>("Выйти из Spotify",format!("Origin забудет аккаунт, результаты сверки и текущую очередь.{loss}"),"Выйти"),
        Close=>("Закрыть Origin",format!("Текущая операция остановится. Результаты сверки и очередь не сохранятся.{loss}"),"Закрыть"),
        Choose(_)=>("Выберите версию","Сравните исполнителя, альбом и длительность.".into(),"Готово")
    };
        let mut submit = false;
        let mut cancel = false;
        let modal = Modal::new(Id::new("confirm"))
            .frame(
                Frame::NONE
                    .corner_radius(18)
                    .inner_margin(26)
                    .stroke((1., tint(30)))
                    .fill(PANEL),
            )
            .show(ctx, |ui| {
                ui.set_width(435.);
                let (r, _) = ui.allocate_exact_size(vec2(435., 38.), Sense::hover());
                txt(ui, r.left(), r.center().y, 395., heading, 22., true, FG);
                cancel = self.art.action(
                    ui,
                    boxat(r.right() - 31., r.top() + 2., 31., 31.),
                    "X",
                    "Закрыть окно",
                    false,
                );
                ui.add_space(12.);
                ui.label(RichText::new(body).font(font(15., false)).color(SUB));
                ui.add_space(18.);
                if d == Code {
                    let (r, _) = ui.allocate_exact_size(vec2(435., 44.), Sense::hover());
                    submit = field(ui, r, "queue-code", &mut self.code, "Origin1.…", false);
                    ui.add_space(10.);
                }
                if let Choose(i) = d {
                    let row = &mut self.transfer.rows[i];
                    let mut list = vec![(
                        Pick::Skip,
                        "Пропустить".to_string(),
                        format!(
                            "Яндекс Музыка · {} — {} · {}",
                            row.song.artist,
                            row.song.title,
                            duration(row.song.ms)
                        ),
                    )];
                    if let Some(ix) = row.file {
                        let t = &self.library.rows[ix];
                        list.push((
                            Pick::File,
                            format!("Origin · {} — {}", t.artist, t.title),
                            format!("{} · {}", t.album, duration(t.ms)),
                        ));
                    }
                    for (j, t) in row.options.iter().enumerate() {
                        list.push((
                            Pick::Spotify(j),
                            format!("Spotify · {} — {}", t.artist, t.title),
                            format!(
                                "{} · {}{}",
                                t.album,
                                duration(t.ms),
                                if self.session.saved.contains(&t.id) {
                                    " · Уже в лайках"
                                } else {
                                    ""
                                }
                            ),
                        ));
                    }
                    let (r, _) = ui.allocate_exact_size(
                        vec2(435., (list.len() as f32 * 59.).min(280.)),
                        Sense::hover(),
                    );
                    rows(ui, r, ("options", i), list.len(), |ui, j, b| {
                        let (p, a, s) = &list[j];
                        if hit(ui, b, ("opt", j), a).clicked() {
                            row.pick = *p;
                            self.popup = None
                        }
                        pair(ui, b.left() + 5., b.center().y, 375., a, s);
                        if row.pick == *p {
                            self.art.icon(
                                ui,
                                "CheckCircle",
                                boxat(b.right() - 26., b.center().y - 11., 22., 22.),
                                LIME,
                                0,
                            )
                        }
                    });
                    return;
                }
                let (bar, _) = ui.allocate_exact_size(vec2(435., 50.), Sense::hover());
                cancel |= self.art.btn(
                    ui,
                    boxat(bar.right() - 277., bar.top() + 4., 111., 40.),
                    "",
                    "Отмена",
                    Flat,
                );
                submit |= self.art.btn(
                    ui,
                    boxat(bar.right() - 158., bar.top() + 4., 158., 40.),
                    "",
                    verb,
                    if matches!(d, Remove | Forget | Reset | Clear) {
                        Danger
                    } else {
                        Primary
                    },
                );
            });
        if cancel || modal.should_close() {
            self.popup = None
        } else if submit {
            self.execute(d)
        }
    }
}
