# Сборка Origin

Из корня репозитория установите стабильный Rust через rustup. Зависимости зафиксированы в `desktop/Cargo.lock`. Для входа используйте собственный публичный Client ID приложения Spotify с loopback-адресом возврата `http://127.0.0.1/`. Клиент запрашивает свободный локальный порт во время запуска OAuth. Client Secret не нужен.

## macOS на Apple Silicon

Установите Xcode Command Line Tools и ffmpeg. В терминале выполните

```sh
export VITE_SPOTIFY_CLIENT_ID='ваш публичный Client ID'
bash desktop/build-mac.sh
```

Скрипт собирает библиотеку Swift, выполняет тесты Rust, создаёт 11 синтетических MP3 для проверки очереди, подписывает приложение локально и проверяет подпись. Готовые файлы появятся в `desktop/dist/Origin.app` и `desktop/dist/Origin-Mac.zip`.

Для прогона интерфейса без видимых окон можно задать переменную `ORIGIN_PREVIEW` с абсолютным путём к существующей папке. Тест использует egui_kittest и рендерит снимки через wgpu.

## Windows x64

Для локальной сборки установите Visual Studio Build Tools с C++, Windows SDK, .NET Framework 4.8 и Rust MSVC. Откройте Developer PowerShell для x64 и убедитесь, что команда `rc.exe` доступна.

```powershell
$env:VITE_SPOTIFY_CLIENT_ID = 'ваш публичный Client ID'
rustup target add x86_64-pc-windows-msvc
.\desktop\build-win.ps1
```

Скрипт компилирует системный модуль через csc.exe, встраивает его в Rust-бинарник и создаёт `desktop\dist\Origin-Windows.exe`. При запуске Origin извлекает модуль во временную папку, общается с ним через стандартные потоки и удаляет папку при завершении.

Для релиза 0.4.0 модуль C# собран на Windows, а сам исполняемый файл — через LLVM-MinGW с целью `x86_64-pc-windows-gnullvm`. Для повторения этой сборки скопируйте собранный `OriginKit.exe` в `desktop/generated` на машине сборки. Добавьте `bin` из LLVM-MinGW в PATH и выполните

```sh
rustup target add x86_64-pc-windows-gnullvm
export CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_LINKER=x86_64-w64-mingw32-clang
export CC_x86_64_pc_windows_gnullvm=x86_64-w64-mingw32-clang
export CXX_x86_64_pc_windows_gnullvm=x86_64-w64-mingw32-clang++
export AR_x86_64_pc_windows_gnullvm=llvm-ar
cargo build --manifest-path desktop/Cargo.toml --release --locked --target x86_64-pc-windows-gnullvm
```

## Проверки

`--check-public` при запуске исполняемого файла проверяет системный модуль, загружает метаданные открытого плейлиста Яндекс Музыки и строит пять экранов без открытия окна. Нужна сеть. Код завершения 0 означает успех. Проверка не авторизуется в Spotify, не загружает песни и не меняет лайки.

```sh
desktop/dist/Origin.app/Contents/MacOS/Origin --check-public
```

```powershell
$p = Start-Process .\desktop\dist\Origin-Windows.exe -ArgumentList '--check-public' -Wait -PassThru
$p.ExitCode
```

Снимок `catalog/replacements.json` должен совпадать на сайте и в обеих сборках. Код очереди содержит ревизию и битовую маску выбранных позиций. При изменении порядка записей выпустите новую ревизию и обновите обе сборки.
