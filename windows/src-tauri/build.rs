use std::path::{Path, PathBuf};
use std::{env, fs};

fn main() {
    stage_engine();
    tauri_build::build()
}

/// Copies the release engine to `binaries/videro-engine-<target>`, the name `bundle.externalBin` installs beside the app.
fn stage_engine() {
    let target = env::var("TARGET").unwrap();
    let suffix = if target.contains("windows") { ".exe" } else { "" };
    let manifest = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let built = manifest.join(format!("../engine/.build/release/videro-engine{suffix}"));
    let staged = manifest.join(format!("binaries/videro-engine-{target}{suffix}"));
    println!("cargo:rerun-if-changed={}", built.display());
    if !built.is_file() {
        panic!("videro-engine isn't built at {}: run `swift build -c release --package-path windows/engine` first", built.display());
    }
    if !is_current(&built, &staged) {
        fs::create_dir_all(staged.parent().unwrap()).unwrap();
        fs::copy(&built, &staged).unwrap();
    }
}

/// Skipping an up-to-date copy keeps the staged file's time stable, so Cargo doesn't rerun this script on every build.
fn is_current(built: &Path, staged: &Path) -> bool {
    let (Ok(built), Ok(staged)) = (fs::metadata(built), fs::metadata(staged)) else { return false };
    built.len() == staged.len() && matches!((built.modified(), staged.modified()), (Ok(b), Ok(s)) if s >= b)
}
