use serde_json::{json, Value};
use std::sync::mpsc::{self, Receiver, Sender};
use std::time::Duration;

#[cfg(target_os = "macos")]
mod platform {
    use super::*;
    use std::{
        ffi::{c_char, CStr, CString},
        sync::OnceLock,
    };
    static CHANNEL: OnceLock<Sender<Value>> = OnceLock::new();
    extern "C" {
        fn origin_start(callback: extern "C" fn(*const c_char));
        fn origin_send(line: *const c_char);
    }
    extern "C" fn receive(ptr: *const c_char) {
        if ptr.is_null() {
            return;
        }
        // Swift owns this string for the duration of the callback.
        let line = unsafe { CStr::from_ptr(ptr) };
        if let (Ok(event), Some(tx)) = (serde_json::from_slice(line.to_bytes()), CHANNEL.get()) {
            let _ = tx.send(event);
        }
    }
    pub struct Native;
    impl Native {
        pub fn new(tx: Sender<Value>) -> Result<Self, String> {
            CHANNEL.set(tx).map_err(|_| "Origin уже запущен")?;
            unsafe { origin_start(receive) }
            Ok(Self)
        }
        pub fn send(&mut self, data: &str) -> Result<(), String> {
            let c = CString::new(data).map_err(|_| "Недопустимый ввод")?;
            unsafe { origin_send(c.as_ptr()) }
            Ok(())
        }
    }
}
#[cfg(windows)]
mod platform {
    use super::*;
    use std::{
        fs,
        io::{self, BufRead, BufReader, Write},
        os::windows::process::CommandExt,
        path::PathBuf,
        process::{Child, Command, Stdio},
        time::SystemTime,
    };
    const KIT: &[u8] = include_bytes!("../generated/OriginKit.exe");
    pub struct Native {
        child: Child,
        dir: PathBuf,
    }
    impl Native {
        pub fn new(tx: Sender<Value>) -> Result<Self, String> {
            let stamp = SystemTime::now()
                .duration_since(SystemTime::UNIX_EPOCH)
                .unwrap_or_default()
                .as_nanos();
            let dir = std::env::temp_dir().join(format!("Origin-{}-{stamp}", std::process::id()));
            fs::create_dir(&dir).map_err(|_| "Недоступна временная папка")?;
            let exe = dir.join("OriginKit.exe");
            let spawn = || -> io::Result<Child> {
                let mut file = fs::OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .open(&exe)?;
                file.write_all(KIT)?;
                drop(file);
                Command::new(&exe)
                    .current_dir(&dir)
                    .env("ORIGIN_FILTER", std::env::current_exe()?)
                    .stdin(Stdio::piped())
                    .stdout(Stdio::piped())
                    .stderr(Stdio::null())
                    .creation_flags(0x08000000)
                    .spawn()
            };
            let mut child = spawn().map_err(|_| {
                let _ = fs::remove_dir_all(&dir);
                "Проверьте доступность .NET Framework 4.8"
            })?;
            let output = child.stdout.take().unwrap();
            std::thread::spawn(move || {
                for line in BufReader::new(output).lines().map_while(Result::ok) {
                    if let Ok(v) = serde_json::from_str(line.trim_start_matches('\u{feff}')) {
                        if tx.send(v).is_err() {
                            return;
                        }
                    }
                }
                let _=tx.send(json!({"kind":"error","text":"Служба Origin остановилась. Перезапустите приложение."}));
                let _ = tx.send(json!({"kind":"done"}));
            });
            Ok(Self { child, dir })
        }
        pub fn send(&mut self, data: &str) -> Result<(), String> {
            writeln!(self.child.stdin.as_mut().unwrap(), "{data}")
                .map_err(|_| "Перезапустите Origin.".into())
        }
    }
    impl Drop for Native {
        fn drop(&mut self) {
            drop(self.child.stdin.take());
            for _ in 0..60 {
                if matches!(self.child.try_wait(), Ok(Some(_))) {
                    break;
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            let _ = self.child.kill();
            let _ = self.child.wait();
            let _ = fs::remove_dir_all(&self.dir);
        }
    }
}

pub struct Bridge {
    pub rx: Receiver<Value>,
    native: Option<platform::Native>,
    #[cfg(test)]
    pub sent: Vec<Value>,
}
impl Bridge {
    pub fn new() -> Self {
        let (tx, rx) = mpsc::channel();
        let native = platform::Native::new(tx.clone())
            .map_err(|e| tx.send(json!({"kind":"error","text":e})))
            .ok();
        Self {
            native,
            rx,
            #[cfg(test)]
            sent: vec![],
        }
    }
    #[cfg(test)]
    pub fn offline() -> Self {
        Self {
            native: None,
            sent: vec![],
            rx: mpsc::channel().1,
        }
    }
    pub fn connected(&self) -> bool {
        self.native.is_some()
    }
    pub fn send(&mut self, data: Value) -> Result<(), String> {
        #[cfg(test)]
        if self.native.is_none() {
            self.sent.push(data);
            return Ok(());
        }
        self.native
            .as_mut()
            .ok_or("Модуль платформы недоступен")?
            .send(&data.to_string())
    }
    pub fn check(&mut self, public: bool) -> Result<(), String> {
        self.send(if public{json!({"cmd":"playlist","link":"https://music.yandex.ru/playlists/ba032dfe-1c28-c3da-ab53-66372a02c47a"})}else{json!({"cmd":"detect"})})?;
        let mut ok = false;
        for _ in 0..1300 {
            #[cfg(target_os = "macos")]
            unsafe {
                #[link(name = "CoreFoundation", kind = "framework")]
                extern "C" {
                    static kCFRunLoopDefaultMode: *const std::ffi::c_void;
                    fn CFRunLoopRunInMode(
                        mode: *const std::ffi::c_void,
                        secs: f64,
                        until: u8,
                    ) -> i32;
                }
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, 0);
            }
            match self.rx.recv_timeout(Duration::from_millis(20)) {
                Ok(v) => match v["kind"].as_str().unwrap_or_default() {
                    "error" => return Err(v["text"].to_string()),
                    "source" => {
                        let n = v["songs"].as_array().map(Vec::len).unwrap_or(0);
                        println!("public metadata {n}");
                        ok = public && n > 0
                    }
                    "devices" => {
                        ok = !public
                            && v["spotify"].is_string()
                            && v["yandex"].is_string()
                            && v["yandexOpen"].is_boolean()
                            && v["spotifyOpen"].is_boolean()
                    }
                    "done" => break,
                    _ => {}
                },
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
                _ => {}
            }
        }
        if ok {
            Ok(())
        } else {
            Err("Нет ответа от системного модуля".into())
        }
    }
}
