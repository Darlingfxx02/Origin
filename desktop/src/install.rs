//! Apply a verified update without elevated privileges. Staging and replacement
//! live on the same volume. A failed launch request restores the previous copy.
use crate::update::Result;
use semver::Version;
use std::{fs, path::Path, process::Command};

const ACCESS: &str = "Нет доступа к папке Origin. Перенесите приложение в свою папку и повторите.";
const FAILURE: &str = "Не удалось установить обновление. Повторите попытку.";
const LAUNCH: &str = "Не удалось запустить обновление. Предыдущая версия восстановлена.";
const RESTORE: &str = "Не удалось вернуть предыдущую версию. Установите Origin из GitHub Releases.";
#[cfg(target_os = "macos")]
const BUSY: &str = "Эта версия уже установлена. Откройте свежую копию Origin.";

#[cfg(target_os = "macos")]
mod mac {
    use super::*;
    use std::{ffi::CString, os::unix::ffi::OsStrExt, path::PathBuf};
    fn app_path() -> Option<PathBuf> {
        let exe = std::env::current_exe().ok()?;
        let bundle = exe.ancestors().nth(3)?;
        if bundle.extension()? != "app" || !exe.ends_with("Contents/MacOS/Origin") {
            return None;
        }
        Some(bundle.to_owned())
    }
    pub fn relocate() -> bool {
        app_path().is_some_and(|p| {
            p.starts_with("/Volumes")
                || p.iter()
                    .any(|c| c == "AppTranslocation" || c == "Downloads")
        })
    }
    fn target() -> Result<PathBuf> {
        if !relocate() {
            return app_path().ok_or(ACCESS);
        }
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
            .ok_or(ACCESS)?;
        let folder = home.join("Applications");
        if folder.is_symlink() {
            return Err(ACCESS);
        }
        fs::create_dir_all(&folder).map_err(|_| ACCESS)?;
        Ok(folder.join("Origin.app"))
    }
    fn field(bundle: &Path, name: &str) -> Result<String> {
        let out = Command::new("/usr/bin/plutil")
            .args(["-extract", name, "raw", "-o", "-"])
            .arg(bundle.join("Contents/Info.plist"))
            .output()
            .map_err(|_| FAILURE)?;
        if !out.status.success() {
            return Err(FAILURE);
        }
        Ok(String::from_utf8_lossy(&out.stdout).trim().to_owned())
    }
    fn validate(bundle: &Path) -> Result<Version> {
        if bundle.is_symlink()
            || !bundle.is_dir()
            || field(bundle, "CFBundleIdentifier")? != "app.origin.spotifyimport"
            || field(bundle, "CFBundleExecutable")? != "Origin"
            || !bundle.join("Contents/MacOS/Origin").is_file()
        {
            return Err(FAILURE);
        }
        let status = Command::new("/usr/bin/codesign")
            .args(["--verify", "--deep", "--strict"])
            .arg(bundle)
            .status()
            .map_err(|_| FAILURE)?;
        if !status.success() {
            return Err("Проверка комплекта приложения macOS не пройдена.");
        }
        Version::parse(&field(bundle, "CFBundleShortVersionString")?).map_err(|_| FAILURE)
    }
    fn requirement(bundle: &Path) -> Result<String> {
        let out = Command::new("/usr/bin/codesign")
            .args(["-d", "-r-"])
            .arg(bundle)
            .output()
            .map_err(|_| FAILURE)?;
        if !out.status.success() {
            return Err(FAILURE);
        }
        String::from_utf8_lossy(&out.stdout)
            .lines()
            .find_map(|s| s.trim_start_matches("# ").strip_prefix("designated => "))
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .ok_or(FAILURE)
    }

    fn preserve_identity(installed: &Path, next: &Path) -> Result<()> {
        let old = requirement(installed)?;
        // Ad-hoc builds before 0.5.6 have only a per-build hash to replace.
        if old.starts_with("cdhash ") {
            return Ok(());
        }
        if old != requirement(next)?
            || !Command::new("/usr/bin/codesign")
                .args(["--verify", "--strict"])
                .arg(format!("-R={old}"))
                .arg(next)
                .status()
                .is_ok_and(|s| s.success())
        {
            return Err("Подпись обновления Origin изменилась. Установленная версия сохранена.");
        }
        Ok(())
    }
    #[test]
    #[ignore = "requires a certificate-signed previous.app"]
    fn packaged_rejects_lost_identity() {
        let fixtures = std::env::var_os("ORIGIN_TEST_BUNDLES").unwrap();
        let current = Path::new(&fixtures).join("previous.app");
        let tmp = tempfile::tempdir().unwrap();
        let copy = tmp.path().join("Origin.app");
        assert!(Command::new("/usr/bin/ditto")
            .arg(&current)
            .arg(&copy)
            .status()
            .unwrap()
            .success());
        preserve_identity(&current, &copy).unwrap();
        assert!(Command::new("/usr/bin/codesign")
            .args(["--force", "--sign", "-", "--timestamp=none"])
            .arg(&copy)
            .status()
            .unwrap()
            .success());
        validate(&copy).unwrap();
        assert!(preserve_identity(&current, &copy).is_err());
    }
    // renamex_np(RENAME_SWAP) exchanges two names atomically on macOS.
    fn swap(a: &Path, b: &Path) -> Result<()> {
        extern "C" {
            fn renamex_np(
                a: *const std::ffi::c_char,
                b: *const std::ffi::c_char,
                flags: u32,
            ) -> i32;
        }
        let a = CString::new(a.as_os_str().as_bytes()).map_err(|_| ACCESS)?;
        let b = CString::new(b.as_os_str().as_bytes()).map_err(|_| ACCESS)?;
        if unsafe { renamex_np(a.as_ptr(), b.as_ptr(), 2) } != 0 {
            return Err(ACCESS);
        }
        Ok(())
    }
    pub(super) fn apply(
        data: &[u8],
        version: &Version,
        to: &Path,
        launch: impl FnOnce(&Path) -> bool,
    ) -> Result<()> {
        let folder = to.parent().ok_or(ACCESS)?;
        let stage = tempfile::Builder::new()
            .prefix(".Origin-update-")
            .tempdir_in(folder)
            .map_err(|_| ACCESS)?;
        let archive = stage.path().join("Origin-Mac.zip");
        fs::write(&archive, data).map_err(|_| ACCESS)?;
        let unpack = Command::new("/usr/bin/ditto")
            .args(["-x", "-k"])
            .arg(&archive)
            .arg(stage.path())
            .status()
            .map_err(|_| FAILURE)?;
        let new = stage.path().join("Origin.app");
        if !unpack.success() || validate(&new)? != *version {
            return Err(FAILURE);
        }
        if to.is_symlink() {
            return Err(ACCESS);
        }
        let existing = to.try_exists().map_err(|_| ACCESS)?;
        if existing {
            if validate(to)? >= *version {
                return Err(BUSY);
            }
            preserve_identity(to, &new)?;
            swap(&new, to)?;
        } else {
            fs::rename(&new, to).map_err(|_| ACCESS)?;
        }
        if launch(to) {
            return Ok(());
        }
        let rollback = if existing {
            swap(&new, to)
        } else {
            fs::rename(to, &new).map_err(|_| RESTORE)
        };
        if rollback.is_err() {
            let _ = stage.keep();
            return Err(RESTORE);
        }
        Err(LAUNCH)
    }
    pub fn replace(data: &[u8], version: &Version) -> Result<()> {
        apply(data, version, &target()?, |path| {
            Command::new("/usr/bin/open")
                .arg("-n")
                .arg(path)
                .status()
                .is_ok_and(|s| s.success())
        })
    }
}
#[cfg(target_os = "macos")]
pub use mac::{relocate, replace};

#[cfg(windows)]
pub fn relocate() -> bool {
    false
}
#[cfg(windows)]
pub fn replace(data: &[u8], version: &Version) -> Result<()> {
    let exe = std::env::current_exe().map_err(|_| ACCESS)?;
    windows_apply(data, |path| Command::new(path).spawn().is_ok())?;
    // Keep Settings → Installed apps in sync. A portable copy has no installer entry.
    use winreg::{enums::*, RegKey};
    if let Ok(key) = RegKey::predef(HKEY_CURRENT_USER).open_subkey_with_flags(
        r"Software\Microsoft\Windows\CurrentVersion\Uninstall\app.origin.spotifyimport",
        KEY_QUERY_VALUE | KEY_SET_VALUE | KEY_WOW64_64KEY,
    ) {
        if let Ok(location) = key.get_value::<String, _>("InstallLocation") {
            if Path::new(&location).join("Origin.exe") == exe {
                let _ = key.set_value("DisplayVersion", &version.to_string());
            }
        }
    }
    Ok(())
}
#[cfg(windows)]
fn windows_apply(data: &[u8], launch: impl FnOnce(&Path) -> bool) -> Result<()> {
    let exe = std::env::current_exe().map_err(|_| ACCESS)?;
    if exe.is_symlink()
        || !exe.is_file()
        || exe
            .extension()
            .is_none_or(|e| !e.eq_ignore_ascii_case("exe"))
    {
        return Err(ACCESS);
    }
    let temp = tempfile::Builder::new()
        .prefix("Origin-update-")
        .tempdir_in(exe.parent().ok_or(ACCESS)?)
        .map_err(|_| ACCESS)?;
    let next = temp.path().join("Origin.exe");
    let prior = temp.path().join("previous.exe");
    fs::write(&next, data).map_err(|_| ACCESS)?;
    fs::copy(&exe, &prior).map_err(|_| ACCESS)?;
    let applied = self_replace::self_replace(&next).is_ok();
    let valid = applied && fs::read(&exe).is_ok_and(|v| v == data);
    if valid && launch(&exe) {
        return Ok(());
    }
    // An error may happen before or after self-replace moves the running executable.
    if !applied && exe.is_file() && fs::read(&exe).ok() == fs::read(&prior).ok() {
        return Err(ACCESS);
    }
    if fs::rename(&prior, &exe).is_err() {
        let _ = temp.keep();
        return Err(RESTORE);
    }
    Err(if valid { LAUNCH } else { FAILURE })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    #[ignore = "explicit test on a temporary copy of a packaged app"]
    fn packaged_swap_and_rollback() {
        // This fixture never launches the UI, never operates on an installed copy.
        let fixtures = std::env::var_os("ORIGIN_TEST_BUNDLES").unwrap();
        let base = Path::new(&fixtures);
        let release = fs::read(base.join(crate::update::ASSET)).unwrap();
        #[cfg(target_os = "macos")]
        {
            let tmp = tempfile::tempdir().unwrap();
            let target = tmp.path().join("Origin.app");
            let previous = base.join("previous.app");
            assert!(Command::new("/usr/bin/ditto")
                .arg(&previous)
                .arg(&target)
                .status()
                .unwrap()
                .success());
            let version = Version::parse(crate::update::CURRENT).unwrap();
            let binary = "Contents/MacOS/Origin";
            let prior = fs::read(target.join(binary)).unwrap();
            assert_eq!(
                mac::apply(&release, &version, &target, |_| false),
                Err(LAUNCH)
            );
            assert_eq!(fs::read(target.join(binary)).unwrap(), prior);
            mac::apply(&release, &version, &target, |p| p.join(binary).is_file()).unwrap();
            assert_ne!(fs::read(target.join(binary)).unwrap(), prior);
            assert_eq!(mac::apply(&release, &version, &target, |_| true), Err(BUSY));
        }
        #[cfg(windows)]
        {
            let test = std::env::current_exe().unwrap();
            assert_eq!(
                test.parent().unwrap().canonicalize().unwrap(),
                base.canonicalize().unwrap()
            );
            assert!(test.ends_with("origin-fixture.exe"));
            let reject = std::env::var_os("ORIGIN_TEST_ROLLBACK").is_some();
            let before = fs::read(&test).unwrap();
            let result = windows_apply(&release, |_| !reject);
            assert_eq!(result, if reject { Err(LAUNCH) } else { Ok(()) });
            assert_eq!(
                fs::read(test).unwrap(),
                if reject { before } else { release }
            );
        }
    }
}
