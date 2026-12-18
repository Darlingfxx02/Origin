use std::{env, fs, path::PathBuf, process::Command};

fn main() {
    let dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let out = PathBuf::from(env::var("OUT_DIR").unwrap());
    let mut art = String::new();
    for folder in ["assets", "../catalog/landing/covers"] {
        println!("cargo:rerun-if-changed={folder}");
        let mut files: Vec<_> = fs::read_dir(dir.join(folder))
            .unwrap()
            .map(|f| f.unwrap().path())
            .collect();
        files.sort();
        for p in files {
            if matches!(p.extension().and_then(|e| e.to_str()), Some("jpg" | "png")) {
                let key = p.file_stem().unwrap().to_str().unwrap();
                art.push_str(&format!("({key:?},include_bytes!({p:?}).as_slice()),\n"));
            }
        }
    }
    fs::write(out.join("art.rs"), format!("&[{art}]")).unwrap();
    if env::var("CARGO_CFG_TARGET_OS").unwrap() == "macos" {
        println!("cargo:rerun-if-changed=generated/libOriginKit.dylib");
        println!(
            "cargo:rustc-link-search=native={}",
            dir.join("generated").display()
        );
        println!("cargo:rustc-link-lib=dylib=OriginKit");
        println!("cargo:rustc-link-arg=-Wl,-rpath,@executable_path/../Frameworks");
        println!("cargo:rustc-link-arg=-Wl,-rpath,@executable_path");
    } else {
        println!("cargo:rerun-if-changed=../windows/Origin.ico");
        fs::write(
            out.join("origin.rc"),
            format!("1 ICON {:?}\n", dir.join("../windows/Origin.ico")),
        )
        .unwrap();
        if env::var("CARGO_CFG_TARGET_ENV").unwrap() == "msvc" {
            let resource = out.join("origin.res");
            assert!(Command::new("rc.exe")
                .arg("/nologo")
                .arg("/fo")
                .arg(&resource)
                .arg(out.join("origin.rc"))
                .status()
                .unwrap()
                .success());
            println!("cargo:rustc-link-arg={}", resource.display());
            return;
        }
        assert!(Command::new("x86_64-w64-mingw32-windres")
            .arg(out.join("origin.rc"))
            .arg("-O")
            .arg("coff")
            .arg("-o")
            .arg(out.join("origin.o"))
            .status()
            .unwrap()
            .success());
        println!("cargo:rustc-link-arg={}", out.join("origin.o").display());
    }
}
