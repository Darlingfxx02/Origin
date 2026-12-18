//! Stable releases only. Trust a pinned signing key, never redirect metadata or an
//! executable URL supplied by the network. All IO runs off the egui thread.
use crate::install;
use base64::{engine::general_purpose::STANDARD, Engine};
use reqwest::{blocking::Client, redirect};
use ring::{digest, signature};
use semver::Version;
use serde::Deserialize;
use std::{
    collections::BTreeMap,
    io::Read,
    sync::{
        atomic::{AtomicBool, AtomicU8, Ordering},
        mpsc, Arc,
    },
    time::{Duration, Instant},
};

const REPO: &str = "https://github.com/Darlingfxx02/Origin/releases";
const PUBLIC_KEY: &str = include_str!("../update-key.pub");
pub const CURRENT: &str = env!("CARGO_PKG_VERSION");
#[cfg(target_os = "macos")]
pub const ASSET: &str = "Origin-Mac.zip";
#[cfg(windows)]
pub const ASSET: &str = "Origin-Windows.exe";
const CHECK_INTERVAL: Duration = Duration::from_secs(6 * 3600);
const RETRY: Duration = Duration::from_secs(15 * 60);
const NETWORK: &str = "Не удалось связаться с GitHub. Проверьте подключение и повторите.";
const INVALID: &str = "Не удалось проверить подпись выпуска. Установка отменена.";
const DAMAGED: &str = "Файл обновления не прошёл проверку. Повторите загрузку.";
const CANCELLED: &str = "Обновление отложено.";
pub type Result<T> = std::result::Result<T, &'static str>;

#[derive(Deserialize)]
struct Envelope {
    payload: String,
    signature: String,
}
#[derive(Deserialize)]
struct Descriptor {
    product: String,
    version: String,
    assets: BTreeMap<String, Artifact>,
}
#[derive(Deserialize, Clone, Debug)]
struct Artifact {
    size: usize,
    sha256: String,
}
#[derive(Clone, Debug)]
pub struct Release {
    pub version: Version,
    artifact: Artifact,
}
impl Release {
    pub fn size_mb(&self) -> f64 {
        self.artifact.size as f64 / 1048576.
    }
    fn check_bytes(&self, bytes: &[u8]) -> Result<()> {
        if bytes.len() != self.artifact.size {
            return Err(DAMAGED);
        }
        let hash = digest::digest(&digest::SHA256, bytes);
        let actual: String = hash.as_ref().iter().map(|b| format!("{b:02x}")).collect();
        if self.artifact.sha256 != actual {
            return Err(DAMAGED);
        }
        Ok(())
    }
    fn parse(raw: &[u8], public_key: &str) -> Result<Self> {
        if raw.len() > 16 * 1024 {
            return Err(INVALID);
        }
        let env: Envelope = serde_json::from_slice(raw).map_err(|_| INVALID)?;
        let decode = |s: &str| STANDARD.decode(s).map_err(|_| INVALID);
        let data = decode(&env.payload)?;
        let sig = decode(&env.signature)?;
        signature::UnparsedPublicKey::new(&signature::ED25519, decode(public_key.trim())?)
            .verify(&data, &sig)
            .map_err(|_| INVALID)?;
        let mut d: Descriptor = serde_json::from_slice(&data).map_err(|_| INVALID)?;
        let version = Version::parse(&d.version).map_err(|_| INVALID)?;
        if d.product != "app.origin.spotifyimport"
            || !version.pre.is_empty()
            || !version.build.is_empty()
        {
            return Err(INVALID);
        }
        let artifact = d
            .assets
            .remove(ASSET)
            .ok_or("Сборка для этой системы пока недоступна.")?;
        if !(1..=128 * 1024 * 1024).contains(&artifact.size)
            || artifact.sha256.len() != 64
            || !artifact.sha256.bytes().all(|b| b.is_ascii_hexdigit())
        {
            return Err(INVALID);
        }
        Ok(Self { version, artifact })
    }
    fn newer(&self, installed: &str) -> bool {
        Version::parse(installed).is_ok_and(|v| self.version > v)
    }
}
fn client() -> Result<Client> {
    Client::builder()
        .https_only(true)
        .connect_timeout(Duration::from_secs(10))
        .user_agent(concat!("Origin-Desktop/", env!("CARGO_PKG_VERSION")))
        .redirect(redirect::Policy::custom(|attempt| {
            if attempt.previous().len() >= 6
                || !matches!(
                    attempt.url().host_str(),
                    Some(
                        "github.com"
                            | "release-assets.githubusercontent.com"
                            | "objects.githubusercontent.com"
                            | "github-releases.githubusercontent.com"
                    )
                )
            {
                return attempt.stop();
            }
            attempt.follow()
        }))
        .build()
        .map_err(|_| NETWORK)
}
fn latest() -> Result<Release> {
    let url = format!("{REPO}/latest/download/Origin-update.json");
    let r = client()?
        .get(url)
        .header("Cache-Control", "no-cache")
        .timeout(Duration::from_secs(22))
        .send()
        .map_err(|_| NETWORK)?;
    if !r.status().is_success() {
        return Err(NETWORK);
    }
    let mut raw = Vec::new();
    r.take(16385).read_to_end(&mut raw).map_err(|_| NETWORK)?;
    Release::parse(&raw, PUBLIC_KEY)
}

#[derive(Default)]
pub struct Progress {
    percent: AtomicU8,
    cancelled: AtomicBool,
}
impl Progress {
    fn check(&self) -> Result<()> {
        if self.cancelled.load(Ordering::Acquire) {
            Err(CANCELLED)
        } else {
            Ok(())
        }
    }
}
fn download(release: &Release, progress: &Progress) -> Result<Vec<u8>> {
    let url = format!("{REPO}/download/v{}/{}", release.version, ASSET);
    let mut response = client()?
        .get(url)
        .timeout(Duration::from_secs(150))
        .send()
        .map_err(|_| NETWORK)?;
    if !response.status().is_success() {
        return Err(NETWORK);
    }
    let size = release.artifact.size;
    if response
        .content_length()
        .is_some_and(|len| len != size as u64)
    {
        return Err(DAMAGED);
    }
    let mut data = Vec::with_capacity(size);
    let mut chunk = [0; 65536];
    loop {
        progress.check()?;
        let n = response.read(&mut chunk).map_err(|_| NETWORK)?;
        if n == 0 {
            break;
        }
        if data.len() + n > size {
            return Err(DAMAGED);
        }
        data.extend_from_slice(&chunk[..n]);
        progress
            .percent
            .store((data.len() * 99 / size) as u8, Ordering::Relaxed);
    }
    release.check_bytes(&data)?;
    progress.check()?;
    Ok(data)
}
fn upgrade(release: &Release, progress: &Progress) -> Result<()> {
    if !release.newer(CURRENT) {
        return Err("Установлена актуальная версия.");
    }
    let data = download(release, progress)?;
    progress.percent.store(100, Ordering::Release);
    progress.check()?;
    install::replace(&data, &release.version)
}
pub fn diagnose() -> Result<()> {
    let release = latest()?;
    println!(
        "Origin {CURRENT}, release {}, {ASSET}, newer={}",
        release.version,
        release.newer(CURRENT)
    );
    download(&release, &Progress::default())?;
    println!("Ed25519 + SHA-256 OK");
    Ok(())
}
enum Outcome {
    Checked(Release),
    Installed,
}
#[derive(Default)]
pub struct Updater {
    enabled: bool,
    next: Option<Instant>,
    pending: Option<mpsc::Receiver<Result<Outcome>>>,
    pub available: Option<Release>,
    installing: Option<Arc<Progress>>,
    pub error: Option<&'static str>,
    pub checked: bool,
}
impl Updater {
    pub fn enable(&mut self) {
        self.enabled = true;
        self.check();
    }
    pub fn checking(&self) -> bool {
        self.pending.is_some() && self.installing.is_none()
    }
    pub fn installing(&self) -> bool {
        self.installing.is_some()
    }
    pub fn progress(&self) -> Option<u8> {
        self.installing
            .as_ref()
            .map(|p| p.percent.load(Ordering::Acquire))
    }
    pub fn cancel(&self) {
        if let Some(p) = &self.installing {
            if p.percent.load(Ordering::Acquire) < 100 {
                p.cancelled.store(true, Ordering::Release)
            }
        }
    }
    fn run(&mut self, f: impl FnOnce() -> Result<Outcome> + Send + 'static) {
        let (tx, rx) = mpsc::channel();
        self.pending = Some(rx);
        self.error = None;
        std::thread::spawn(move || {
            let _ = tx.send(f());
        });
    }
    pub fn check(&mut self) {
        if self.pending.is_none() {
            self.run(|| latest().map(Outcome::Checked))
        }
    }
    pub fn install(&mut self) {
        if self.pending.is_some() {
            return;
        }
        let Some(release) = self.available.clone() else {
            return;
        };
        let p = Arc::new(Progress::default());
        self.installing = Some(p.clone());
        self.run(move || upgrade(&release, &p).map(|_| Outcome::Installed));
    }
    // Only the UI thread can request a restart.
    pub fn tick(&mut self) -> bool {
        if let Some(rx) = &self.pending {
            let result = match rx.try_recv() {
                Ok(v) => v,
                Err(mpsc::TryRecvError::Empty) => return false,
                Err(_) => Err("Проверка обновлений прервана. Повторите попытку."),
            };
            self.pending = None;
            self.installing = None;
            self.next = Some(
                Instant::now()
                    + if result.is_err() {
                        RETRY
                    } else {
                        CHECK_INTERVAL
                    },
            );
            match result {
                Ok(Outcome::Checked(release)) => {
                    self.checked = true;
                    self.available = release.newer(CURRENT).then_some(release);
                }
                Ok(Outcome::Installed) => return true,
                Err(CANCELLED) => {}
                Err(e) => self.error = Some(e),
            }
        }
        if self.enabled && self.next.is_some_and(|i| Instant::now() >= i) {
            self.check()
        }
        false
    }
    #[cfg(test)]
    pub fn mock_release(&mut self) {
        self.available = Some(Release {
            version: Version::new(0, 5, 1),
            artifact: Artifact {
                size: 12823455,
                sha256: String::new(),
            },
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ring::signature::{Ed25519KeyPair, KeyPair};
    use serde_json::json;
    fn fixture(version: &str, name: &str) -> (Vec<u8>, String) {
        let key = Ed25519KeyPair::generate_pkcs8(&ring::rand::SystemRandom::new()).unwrap();
        let k = Ed25519KeyPair::from_pkcs8(key.as_ref()).unwrap();
        let payload=json!({"product":"app.origin.spotifyimport","version":version,"assets":{
            (name):{"size":3,"sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}
        }}).to_string();
        let signature = k.sign(payload.as_bytes());
        let signed =
            json!({"payload":STANDARD.encode(&payload),"signature":STANDARD.encode(signature)})
                .to_string()
                .into_bytes();
        (signed, STANDARD.encode(k.public_key()))
    }
    #[test]
    fn stable_only_and_no_downgrades() {
        let (raw, key) = fixture("0.10.0", ASSET);
        let release = Release::parse(&raw, &key).unwrap();
        assert!(release.newer("0.9.9"));
        assert!(!release.newer("0.10.0"));
        assert!(!release.newer("1.0.0"));
        for v in ["0.9.0-beta.1", "1.2.3+unstable", "v0.5", "../test"] {
            let (raw, key) = fixture(v, ASSET);
            assert!(Release::parse(&raw, &key).is_err());
        }
    }
    #[test]
    fn refuse_forged_incomplete_and_wrong_files() {
        let (raw, key) = fixture("0.6.1", ASSET);
        let valid = Release::parse(&raw, &key).unwrap();
        assert!(Release::parse(&raw, PUBLIC_KEY).is_err());
        let mut tampered: serde_json::Value = serde_json::from_slice(&raw).unwrap();
        tampered["payload"] = json!(STANDARD.encode("substitute"));
        assert!(Release::parse(&serde_json::to_vec(&tampered).unwrap(), &key).is_err());
        assert_eq!(valid.check_bytes(b"abc"), Ok(()));
        assert_eq!(valid.check_bytes(b"ab"), Err(DAMAGED));
        assert_eq!(valid.check_bytes(b"abd"), Err(DAMAGED));
        let (raw, key) = fixture("0.6.1", "Other.exe");
        assert!(Release::parse(&raw, &key).is_err());
    }
    #[test]
    fn periodic_checks_and_errors_never_install() {
        let mut updates = Updater::default();
        let (raw, key) = fixture("100.0.0", ASSET);
        let (tx, rx) = mpsc::channel();
        updates.pending = Some(rx);
        tx.send(Ok(Outcome::Checked(Release::parse(&raw, &key).unwrap())))
            .unwrap();
        assert!(!updates.tick());
        assert!(updates.available.is_some());
        assert!(updates.next.unwrap().duration_since(Instant::now()) > Duration::from_secs(21590));
        assert!(!updates.installing());
        let (tx, rx) = mpsc::channel();
        updates.pending = Some(rx);
        tx.send(Err(NETWORK)).unwrap();
        assert!(!updates.tick());
        assert!(updates.available.is_some());
        assert_eq!(updates.error, Some(NETWORK));
        assert!(!updates.installing());
        assert!(updates.next.unwrap().duration_since(Instant::now()) <= RETRY);
    }
    #[test]
    #[ignore = "explicit verification of signed release artifacts"]
    fn packaged_signature() {
        let root = std::path::PathBuf::from(std::env::var_os("ORIGIN_TEST_BUNDLES").unwrap());
        let doc = std::fs::read(root.join("Origin-update.json")).unwrap();
        let release = Release::parse(&doc, PUBLIC_KEY).unwrap();
        assert_eq!(release.version.to_string(), CURRENT);
        assert!(release.newer("0.4.0"));
        assert!(!release.newer(CURRENT));
        release
            .check_bytes(&std::fs::read(root.join(ASSET)).unwrap())
            .unwrap();
    }
}
