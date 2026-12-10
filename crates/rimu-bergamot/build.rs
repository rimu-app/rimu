//! Builds the Bergamot engine when the `engine` feature is on.
//!
//! The engine's source is in git submodules under `vendor/`: Mozilla's
//! `translations` repository (only its `inference` directory is used) and
//! the six libraries it needs, each pinned to one commit. A build copies
//! their tracked files into `<target>/bergamot/<recipe>-<arch>/src` in the
//! layout the engine expects and applies the patches in `patches/` to that
//! copy, so the submodules stay clean. CMake then builds the engine with the
//! C interface in `native/`, and on macOS the static libraries are merged
//! into one that shows only that interface (see `seal`) before it is linked
//! in. Later builds reuse that directory and only recompile what changed.
//!
//! The engine is built for the machine that builds it; cross-compiling (an
//! Intel build on Apple Silicon, say) is not set up yet.
//!
//! `RIMU_BERGAMOT_SRC` names an already laid out and patched source tree
//! (the directory that holds `inference/`) to use instead.

use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

/// Names the way the sources are laid out and built; change it when a patch
/// or the layout changes, so an old tree is not reused. (A moved submodule
/// pin is noticed by itself.)
const RECIPE: &str = "v2";

/// CMake 4 refuses projects that ask for a CMake older than 3.5, as some of
/// the engine's libraries do, unless this variable allows them. It is set in
/// the environment so the PCRE2 build that the sentence splitter starts as a
/// separate CMake run sees it too.
const POLICY_VARIABLE: &str = "CMAKE_POLICY_VERSION_MINIMUM";
/// The value for [`POLICY_VARIABLE`].
const POLICY_MINIMUM: &str = "3.5";

/// One submodule of `vendor/` and where the engine's build expects it.
struct Source {
    /// Its directory under `vendor/`.
    name: &'static str,
    /// Where it goes, relative to the source root.
    dest: &'static str,
    /// The only directory of it that is wanted (kept under its own name),
    /// for a large repository.
    only: Option<&'static str>,
    /// A patch from `patches/` to apply to the copy.
    patch: Option<&'static str>,
}

/// The engine and the libraries it is built with, in copy order. The commit
/// of each is pinned by this repository's submodule entry.
const SOURCES: &[Source] = &[
    Source { name: "translations", dest: "", only: Some("inference"), patch: Some("translations.patch") },
    Source { name: "ssplit-cpp", dest: "inference/3rd_party/ssplit-cpp", only: None, patch: None },
    Source {
        name: "sentencepiece",
        dest: "inference/marian-fork/src/3rd_party/sentencepiece",
        only: None,
        patch: Some("sentencepiece.patch"),
    },
    Source { name: "intgemm", dest: "inference/marian-fork/src/3rd_party/intgemm", only: None, patch: None },
    Source { name: "ruy", dest: "inference/marian-fork/src/3rd_party/ruy", only: None, patch: None },
    Source {
        name: "cpuinfo",
        dest: "inference/marian-fork/src/3rd_party/ruy/third_party/cpuinfo",
        only: None,
        patch: None,
    },
    Source { name: "simd_utils", dest: "inference/marian-fork/src/3rd_party/simd_utils", only: None, patch: None },
];

/// Runs a command and stops the build with its name when it fails.
///
/// Inputs: the command, ready to run, and what it was doing (for the
/// message). Returns nothing; panics on a failed start or a non-zero exit.
fn run(command: &mut Command, what: &str) {
    let status = command.status().unwrap_or_else(|error| panic!("{what}: could not start {command:?}: {error}"));
    assert!(status.success(), "{what}: {command:?} failed with {status}");
}

/// A `git` command that runs inside `dir`.
fn git(dir: &Path) -> Command {
    let mut command = Command::new("git");
    command.arg("-C").arg(dir);
    command
}

/// The Cargo target directory this build writes to: the ancestor of
/// `OUT_DIR` that holds Cargo's `CACHEDIR.TAG`, or `OUT_DIR` itself.
fn target_dir(out_dir: &Path) -> PathBuf {
    out_dir.ancestors().find(|dir| dir.join("CACHEDIR.TAG").is_file()).unwrap_or(out_dir).to_path_buf()
}

/// The commit a submodule is checked out at.
///
/// Input: the submodule's directory. Returns the commit's name; stops the
/// build with what to run when the submodule is not checked out.
fn head(dir: &Path) -> String {
    let checked_out = dir.join(".git").exists();
    assert!(
        checked_out,
        "the engine's source {} is missing: run `git submodule update --init --filter=blob:none`",
        dir.display()
    );
    let output = git(dir).args(["rev-parse", "HEAD"]).output().expect("start git rev-parse");
    assert!(output.status.success(), "git rev-parse failed in {}", dir.display());
    String::from_utf8(output.stdout).expect("a commit name").trim().to_string()
}

/// Copies every submodule's tracked files into `root` in the layout the
/// engine's build expects and patches the copy, so the submodules
/// themselves stay as they were checked out.
///
/// Inputs: the source root and this crate's directory (for `vendor/` and
/// `patches/`). A marker file records the recipe and the commits a finished
/// copy was made from; a tree whose marker says anything else is removed
/// and made again, so a moved pin or an interrupted copy never gets built.
fn assemble(root: &Path, manifest_dir: &Path) {
    let vendor = manifest_dir.join("vendor");
    let mut stamp = String::from(RECIPE);
    for source in SOURCES {
        let dir = vendor.join(source.name);
        stamp.push_str(&format!("\n{} {}", source.name, head(&dir)));
    }
    let marker = root.join(".rimu-assembled");
    if fs::read_to_string(&marker).is_ok_and(|found| found == stamp) {
        return;
    }
    if root.exists() {
        fs::remove_dir_all(root).expect("remove an out-of-date source tree");
    }
    for source in SOURCES {
        let dir = root.join(source.dest);
        fs::create_dir_all(&dir).expect("create a source directory");
        let archive = dir.join(".rimu-source.tar");
        let mut export = git(&vendor.join(source.name));
        export.args(["archive", "--format=tar", "--output"]).arg(&archive).arg("HEAD");
        if let Some(only) = source.only {
            export.arg(only);
        }
        run(&mut export, "git archive");
        run(Command::new("tar").arg("-xf").arg(&archive).arg("-C").arg(&dir), "unpacking a source");
        fs::remove_file(&archive).expect("remove the unpacked archive");
        if let Some(patch) = source.patch {
            // The copy is inside this repository's (ignored) target
            // directory, where `git apply` would take the patch's paths as
            // this repository's and skip them all without an error. The
            // ceiling keeps git from finding this repository.
            let ceiling = root.parent().expect("the source root has a parent");
            run(
                git(&dir)
                    .env("GIT_CEILING_DIRECTORIES", ceiling)
                    .arg("apply")
                    .arg(manifest_dir.join("patches").join(patch)),
                "git apply",
            );
        }
    }
    // Marian's build writes its revision into a header with `git log` and
    // watches `.git/logs/HEAD`, so the copy has to be a repository with one
    // commit. The commit is empty; its message names what was copied.
    run(git(root).args(["init", "--quiet"]), "git init");
    run(
        git(root)
            .args(["-c", "user.name=Rimu build", "-c", "user.email=build@localhost", "-c", "commit.gpgsign=false"])
            .args(["commit", "--quiet", "--allow-empty", "--no-verify", "-m"])
            .arg(&stamp),
        "git commit",
    );
    fs::write(&marker, stamp).expect("write the marker");
}

/// Every static library under `dir`, as (directory, name without `lib` and `.a`).
fn static_libraries(dir: &Path, found: &mut Vec<(PathBuf, String)>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            static_libraries(&path, found);
        } else if let Some(name) = path
            .file_name()
            .and_then(|name| name.to_str())
            .and_then(|name| name.strip_prefix("lib"))
            .and_then(|name| name.strip_suffix(".a"))
        {
            found.push((dir.to_path_buf(), name.to_string()));
        }
    }
}

/// The name of the sealed library (`librimu_bergamot_sealed.a`).
const SEALED: &str = "rimu_bergamot_sealed";
/// The shim's own library, the only one whose functions stay visible.
const SHIM: &str = "rimu_bergamot_shim";

/// Merge the shim and everything it needs into one library that exports
/// only the shim's `rimu_bergamot_*` functions, and return its directory.
///
/// The engine carries its own copies of libraries that the rest of the app
/// also links in other versions (SentencePiece's protobuf-lite next to the
/// protobuf inside ONNX Runtime). Linked as plain static libraries the two
/// copies' symbols merge and one side calls the other's code, which crashes.
/// A relocatable link with an export list makes every other symbol local,
/// so the engine's copies cannot be seen from outside it.
fn seal(work: &Path, libraries: &[(PathBuf, String)]) -> PathBuf {
    let dir = work.join("sealed");
    fs::create_dir_all(&dir).expect("create the sealed library's directory");
    let exports = dir.join("exports.txt");
    fs::write(&exports, "_rimu_bergamot_*\n").expect("write the export list");
    let object = dir.join(format!("{SEALED}.o"));
    let mut link = Command::new("c++");
    link.args(["-r", "-nostdlib", "-o"]).arg(&object).arg(format!("-Wl,-exported_symbols_list,{}", exports.display()));
    for (library_dir, name) in libraries {
        let path = library_dir.join(format!("lib{name}.a"));
        if name == SHIM {
            link.arg(format!("-Wl,-force_load,{}", path.display()));
        } else {
            link.arg(path);
        }
    }
    run(&mut link, "sealing the Bergamot engine");
    let archive = dir.join(format!("lib{SEALED}.a"));
    // `ar` adds to an archive that exists, so start from none.
    match fs::remove_file(&archive) {
        Ok(()) => {}
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => panic!("removing the old sealed library: {error}"),
    }
    run(Command::new("ar").arg("rcs").arg(&archive).arg(&object), "archiving the sealed Bergamot engine");
    dir
}

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=native");
    println!("cargo:rerun-if-changed=patches");
    // A submodule's entry in the superproject changes when its pin moves.
    println!("cargo:rerun-if-changed=../../.gitmodules");
    println!("cargo:rerun-if-changed=vendor");
    println!("cargo:rerun-if-env-changed=RIMU_BERGAMOT_SRC");
    if env::var_os("CARGO_FEATURE_ENGINE").is_none() {
        return;
    }
    let manifest_dir = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));
    let out_dir = PathBuf::from(env::var_os("OUT_DIR").expect("OUT_DIR"));
    let arch = env::var("CARGO_CFG_TARGET_ARCH").expect("CARGO_CFG_TARGET_ARCH");
    let os = env::var("CARGO_CFG_TARGET_OS").expect("CARGO_CFG_TARGET_OS");
    let work = target_dir(&out_dir).join("bergamot").join(format!("{RECIPE}-{arch}"));
    let source_root = match env::var_os("RIMU_BERGAMOT_SRC") {
        Some(given) => PathBuf::from(given),
        None => {
            let root = work.join("src");
            assemble(&root, &manifest_dir);
            root
        }
    };
    let build_dir = work.join("build");
    let mut configure = Command::new("cmake");
    configure
        .arg("-S")
        .arg(manifest_dir.join("native"))
        .arg("-B")
        .arg(&build_dir)
        .arg(format!("-DBERGAMOT_SOURCE_DIR={}", source_root.join("inference").display()))
        .env(POLICY_VARIABLE, POLICY_MINIMUM);
    run(&mut configure, "configuring the Bergamot engine");
    let jobs = std::thread::available_parallelism().map_or(4, usize::from);
    run(
        Command::new("cmake")
            .env(POLICY_VARIABLE, POLICY_MINIMUM)
            .arg("--build")
            .arg(&build_dir)
            .args(["--target", "rimu_bergamot_shim", "--parallel"])
            .arg(jobs.to_string()),
        "building the Bergamot engine",
    );
    let mut libraries = Vec::new();
    static_libraries(&build_dir, &mut libraries);
    libraries.sort();
    libraries.dedup_by(|a, b| a.1 == b.1);
    if os == "macos" {
        let sealed = seal(&work, &libraries);
        println!("cargo:rustc-link-search=native={}", sealed.display());
        println!("cargo:rustc-link-lib=static={SEALED}");
    } else {
        for (dir, name) in &libraries {
            println!("cargo:rustc-link-search=native={}", dir.display());
            println!("cargo:rustc-link-lib=static={name}");
        }
    }
    if os == "macos" {
        println!("cargo:rustc-link-lib=framework=Accelerate");
        println!("cargo:rustc-link-lib=dylib=c++");
    } else {
        println!("cargo:rustc-link-lib=dylib=stdc++");
    }
}
