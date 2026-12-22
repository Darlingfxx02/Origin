# Сборка Origin

Из корня репозитория установите стабильный Rust через rustup. Зависимости зафиксированы в `desktop/Cargo.lock`. Для входа используйте собственный публичный Client ID приложения Spotify с loopback-адресом возврата `http://127.0.0.1/`. Клиент запрашивает свободный локальный порт во время запуска OAuth. Client Secret не нужен.

## macOS на Apple Silicon

Установите Xcode Command Line Tools, Python 3 с venv и ffmpeg. В терминале выполните

```sh
export VITE_SPOTIFY_CLIENT_ID='ваш публичный Client ID'
bash desktop/build-mac.sh
```

Чтобы закрепить подпись, запишите SHA-1 отпечаток сертификата в локальный файл `desktop/release-signer.sha1` без пробелов. Он имеет приоритет над переменной окружения. Без этого файла для последовательных версий задайте `ORIGIN_SIGN_IDENTITY` с 40-значным отпечатком своего сертификата подписи кода из Связки ключей. Скрипт проверяет сертификат приложения и встроенной библиотеки. Если переменная не задана, используется локальная подпись ad hoc. При смене подписи macOS может повторно запросить «Универсальный доступ». Подробности в [TN3127 от Apple](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).

Скрипт собирает библиотеку Swift, выполняет тесты Rust, создаёт 11 синтетических MP3 для проверки очереди, подписывает приложение локально и проверяет подпись. Установщик `desktop/dist/Origin-Mac.dmg` создаётся с помощью dmgbuild в отдельной среде Python. Файлы `Origin.app` и `Origin-Mac.zip` нужны для тестов и автообновлений. Команда `bash desktop/installer/verify-mac.sh` проверяет размещение значков Finder, ссылку на «Программы», целостность и запуск скопированного приложения. Оформление установщиков можно пересобрать командой `swift desktop/installer/artwork.swift`.

Для прогона интерфейса без видимых окон можно задать переменную `ORIGIN_PREVIEW` с абсолютным путём к существующей папке. Тест использует egui_kittest и рендерит снимки через wgpu.

## Windows x64

Для локальной сборки установите Visual Studio Build Tools с C++, Windows SDK, .NET Framework 4.8, NSIS 3 и Rust MSVC. Откройте Developer PowerShell для x64 и убедитесь, что команды `rc.exe` и `makensis.exe` доступны.

```powershell
$env:VITE_SPOTIFY_CLIENT_ID = 'ваш публичный Client ID'
rustup target add x86_64-pc-windows-msvc
.\desktop\build-win.ps1
```

Скрипт выполняет тесты C# и Rust, компилирует системный модуль через csc.exe, встраивает его в Rust-бинарник и создаёт `desktop\dist\Origin-Windows.exe`. Мастер `desktop\dist\Origin-Setup.exe` использует NSIS Modern UI 2 и устанавливает Origin в папку текущего пользователя. При запуске Origin извлекает модуль во временную папку, общается с ним через стандартные потоки и удаляет папку при завершении.

Чтобы собрать обе программы на Windows через LLVM-MinGW, добавьте его каталог `bin` в PATH. Нужен работающий компоновщик для хостовой версии Rust. В PowerShell с заданным `VITE_SPOTIFY_CLIENT_ID` выполните

```powershell
rustup target add x86_64-pc-windows-gnullvm
$env:CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_LINKER = 'x86_64-w64-mingw32-clang'
$env:CC_x86_64_pc_windows_gnullvm = 'x86_64-w64-mingw32-clang'
$env:CXX_x86_64_pc_windows_gnullvm = 'x86_64-w64-mingw32-clang++'
$env:AR_x86_64_pc_windows_gnullvm = 'llvm-ar'
.\desktop\build-win.ps1 -Target x86_64-pc-windows-gnullvm
```

Для релиза 0.5.8 модуль C# собран на Windows, а сам исполняемый файл — через LLVM-MinGW с целью `x86_64-pc-windows-gnullvm`. Для повторения этой сборки скопируйте собранный `OriginKit.exe` в `desktop/generated` на машине сборки. Добавьте `bin` из LLVM-MinGW в PATH и выполните

```sh
rustup target add x86_64-pc-windows-gnullvm
export CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_LINKER=x86_64-w64-mingw32-clang
export CC_x86_64_pc_windows_gnullvm=x86_64-w64-mingw32-clang
export CXX_x86_64_pc_windows_gnullvm=x86_64-w64-mingw32-clang++
export AR_x86_64_pc_windows_gnullvm=llvm-ar
cargo build --manifest-path desktop/Cargo.toml --release --locked --target x86_64-pc-windows-gnullvm
mkdir -p desktop/dist
cp desktop/target/x86_64-pc-windows-gnullvm/release/Origin.exe desktop/dist/Origin-Windows.exe
makensis -INPUTCHARSET UTF8 -DVERSION=0.5.8 desktop/installer/Origin.nsi
```

## Проверки

Для проверки чтения окна на Windows откройте «Любимые треки» в Spotify или «Мне нравится» в Яндекс Музыке. В разделе «Из Яндекс Музыки» нажмите «Считать» рядом с нужным приложением. В Яндекс Музыке 5.132 прокручивайте список вручную. Проверьте, что при возврате к уже считанным строкам счётчик не растёт. Нажмите «Остановить», повторите чтение и закройте Origin с подтверждением. При отсутствии новых строк чтение на Windows завершается после 18 проходов без прокрутки или трёх проходов с автопрокруткой.

`--check-public` при запуске исполняемого файла проверяет системный модуль, загружает метаданные открытого плейлиста Яндекс Музыки и строит пять экранов без открытия окна. Нужна сеть. Код завершения 0 означает успех. Проверка не авторизуется в Spotify, не загружает песни и не меняет лайки.

```sh
desktop/dist/Origin.app/Contents/MacOS/Origin --check-public
```

```powershell
$p = Start-Process .\desktop\dist\Origin-Windows.exe -ArgumentList '--check-public' -Wait -PassThru
$p.ExitCode
```

Проверить неполный импорт, счётчик Spotify, восстановление и разбиение очереди на Mac можно без учётной записи и реальной отправки.

```sh
swiftc -swift-version 5 macOS/Queue.swift macOS/Spotify.swift tests/MacQueue.swift -o desktop/generated/check-queue
desktop/generated/check-queue
swiftc -swift-version 5 macOS/{Queue,Spotify,SpotifyAuth,Library,Origin,Transfer,LocalMusic}.swift tests/MacPipeline.swift -o desktop/generated/check-pipeline
ORIGIN_TEST_FULL_CATALOG=1 desktop/generated/check-pipeline
```

Снимок `catalog/replacements.json` должен совпадать на сайте и в обеих сборках. Код очереди содержит ревизию и битовую маску выбранных позиций. При изменении порядка записей выпустите новую ревизию и обновите обе сборки.


## Публикация обновлений

Для сборки приложения достаточно открытого ключа `desktop/update-key.pub`. Origin проверяет подпись Ed25519 над исходными байтами поля `payload` после декодирования Base64. Внутри указаны идентификатор приложения, стабильная версия, размер и SHA-256 каждого файла. URL собирается в приложении по тегу `vX.Y.Z` и имени файла для платформы.

Перед выпуском обновите версию в `desktop/Cargo.toml`, `desktop/Cargo.lock` и `macOS/Info.plist`. Подготовьте обе сборки одной версии в `desktop/dist`. На Mac издателя выполните

```sh
(cd desktop/dist && shasum -a 256 Origin-Mac.dmg Origin-Setup.exe Origin-Mac.zip Origin-Windows.exe > SHA256SUMS)
swift desktop/platform/sign-release.swift 0.5.8 desktop/dist
```

Для следующего выпуска подставьте его версию. Скрипт использует закрытый ключ из Связки ключей macOS. При смене ключа ранее установленные клиенты не смогут проверить выпуск. Для независимого форка смените адрес репозитория в `update.rs` и создайте отдельную пару ключей в своей среде с помощью `--init` до первой сборки форка.

Опубликуйте `Origin-Mac.dmg`, `Origin-Setup.exe`, `Origin-update.json`, `Origin-Mac.zip`, `Origin-Windows.exe` и `SHA256SUMS` вместе в стабильном релизе GitHub с пометкой Latest. После публикации запустите исполняемый файл с аргументом `--check-update`. Он проверит подпись и скачает файл для текущей системы в память для проверки контрольной суммы. Приложение на диске останется без изменений. Код выхода 0 означает успех.

## Иконки

Файлы для сборки уже находятся в репозитории. Для изменения оформления используйте `desktop/icons/build.cjs`. Запустите скрипт на macOS с Node.js 22 или новее и доступным через `require` пакетом `sharp` версии 0.35.6.

```sh
node desktop/icons/build.cjs
```

- **macOS.** Из рисунка на холсте 1024 × 1024 скрипт собирает десять растровых вариантов и упаковывает их через `iconutil` в `macOS/Origin.icns`. Форма и подсветка выполнены в самом рисунке. При старте eframe получает пустой `IconData`, чтобы сохранить иконку из комплекта приложения. [Руководство Apple](https://developer.apple.com/design/human-interface-guidelines/app-icons).
- **Windows.** Для Проводника формируется `windows/Origin.ico` с 15 размерами от 16 до 256 пикселей. До 32 пикселей включительно используется упрощённый рисунок. Заголовок окна и панель задач используют `desktop/icons/Origin-Windows.png` из того же источника. [Размеры иконок Windows](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-construction).
- **Яндекс Музыка.** Фирменный SVG для тёмного фона преобразуется в прозрачный PNG без перекрашивания. Ресурс используется в разделах переноса и настроек.
