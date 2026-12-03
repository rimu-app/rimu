//! Build script: on macOS, link clang's compiler-rt so ONNX Runtime's CoreML
//! code can resolve `___isPlatformVersionAtLeast` in release builds.

use std::process::Command;

/// Link `libclang_rt.osx.a` into dependents when building for macOS.
fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return;
    }
    let out = Command::new("clang").arg("--print-file-name=libclang_rt.osx.a").output();
    if let Ok(o) = out {
        let path = String::from_utf8_lossy(&o.stdout).trim().to_string();
        let path = std::path::Path::new(&path);
        if o.status.success() && path.is_absolute() && path.exists() {
            // `rustc-link-lib` (unlike `rustc-link-arg`) propagates to every
            // binary that depends on this crate.
            if let Some(dir) = path.parent() {
                println!("cargo:rustc-link-search=native={}", dir.display());
                println!("cargo:rustc-link-lib=static=clang_rt.osx");
            }
        }
    }
}
