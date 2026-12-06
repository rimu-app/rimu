//! Which files make up the embedding model, where they come from and where
//! they are kept.
//!
//! The model is multilingual-e5-small from the Hugging Face Hub, pinned to
//! one commit: every address names that commit, so the bytes behind it never
//! change, and every file has a known size and BLAKE3 hash.
//!
//! On disk the files sit in the layout `hf-hub` (the library `fastembed`
//! loads through) reads without touching the network:
//!
//! ```text
//! <cache>/models--intfloat--multilingual-e5-small/
//!     refs/main                      the commit hash, as text
//!     snapshots/<commit>/<file>      the files
//!     downloads/<file>.part          files still being downloaded
//!     rimu-verified                  which files matched their hashes
//! ```
//!
//! `rimu-verified` is written by the download once every file of the pinned
//! commit matched its BLAKE3 hash. It names the commit and, for each file,
//! the size and modification time it had then. A file whose size or time
//! no longer matches is hashed again before it is trusted, so the 487 MB
//! are hashed once rather than on every start. The record guards against a
//! damaged or swapped file, not against someone who can write to the cache
//! and also set the file times back.

use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

/// Name of the record, in the repository folder, of the files that matched
/// their hashes.
const VERIFIED_MARKER: &str = "rimu-verified";

/// One file of a model.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ModelFile {
    /// Path inside the repository, with `/` separators.
    pub path: &'static str,
    /// Size in bytes.
    pub size: u64,
    /// BLAKE3 hash of the content, lowercase hex.
    pub blake3: &'static str,
}

/// A model pinned to one commit of its repository.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ModelSpec {
    /// Folder of the repository inside the cache directory.
    pub repo_dir: &'static str,
    /// The pinned commit.
    pub revision: &'static str,
    /// Address the file paths are appended to; ends with `/`.
    pub base_url: &'static str,
    /// The files the embedder needs.
    pub files: &'static [ModelFile],
}

/// multilingual-e5-small as `fastembed` loads it: the ONNX model and its
/// tokenizer files, 487 MB in all.
pub const E5_SMALL: ModelSpec = ModelSpec {
    repo_dir: "models--intfloat--multilingual-e5-small",
    revision: "614241f622f53c4eeff9890bdc4f31cfecc418b3",
    base_url: "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/",
    files: &[
        ModelFile {
            path: "config.json",
            size: 655,
            blake3: "008002d237332c95ffe7c26426ce14366bba14b85a7980f9c84992eb2c756242",
        },
        ModelFile {
            path: "special_tokens_map.json",
            size: 167,
            blake3: "4a6a3167a6d5c00ed54ae4f7665d487f904befa92585caebbf5c38ac4a38a97e",
        },
        ModelFile {
            path: "tokenizer_config.json",
            size: 443,
            blake3: "40d09ef112877a6ecbd965aa3ce7439187cae2f710d5060e716a91ed6ebc9262",
        },
        ModelFile {
            path: "tokenizer.json",
            size: 17_082_730,
            blake3: "8e30c0bbbb7ebc0f4b46034ecfcb413f69e2b1c3aef9dfbb421c607f2355bad2",
        },
        ModelFile {
            path: "onnx/model.onnx",
            size: 470_268_510,
            blake3: "853979ca817e3426bf70a1a2d290292010c9391025adb138eec3b8c26e8c7ba6",
        },
    ],
};

impl ModelSpec {
    /// Size of all files together.
    ///
    /// Returns the number of bytes a full download fetches.
    pub fn total_size(&self) -> u64 {
        self.files.iter().map(|file| file.size).sum()
    }

    /// Address of one file.
    ///
    /// Input: the file. Returns its absolute URL at the pinned commit.
    pub fn url(&self, file: &ModelFile) -> String {
        format!("{}{}", self.base_url, file.path)
    }

    /// Folder of the repository.
    ///
    /// Input: the cache directory. Returns `<cache>/<repo_dir>`.
    pub fn repo_path(&self, cache_dir: &Path) -> PathBuf {
        cache_dir.join(self.repo_dir)
    }

    /// File that names the commit the cache holds.
    ///
    /// Input: the cache directory. Returns `<repo>/refs/main`.
    pub fn ref_path(&self, cache_dir: &Path) -> PathBuf {
        self.repo_path(cache_dir).join("refs").join("main")
    }

    /// Where a file of the pinned commit is kept once complete.
    ///
    /// Inputs: the cache directory and the file. Returns
    /// `<repo>/snapshots/<revision>/<path>`.
    pub fn file_path(&self, cache_dir: &Path, file: &ModelFile) -> PathBuf {
        let mut path = self.repo_path(cache_dir).join("snapshots").join(self.revision);
        path.extend(file.path.split('/'));
        path
    }

    /// Where a file is kept while it downloads.
    ///
    /// Inputs: the cache directory and the file. Returns
    /// `<repo>/downloads/<path with _ for />.part`.
    pub fn part_path(&self, cache_dir: &Path, file: &ModelFile) -> PathBuf {
        self.repo_path(cache_dir).join("downloads").join(format!("{}.part", file.path.replace('/', "_")))
    }

    /// Whether the model can be loaded from the cache without the network.
    ///
    /// Input: the cache directory. Returns true when `refs/main` names a
    /// commit and every file exists under that commit's snapshot; for the
    /// pinned commit each file must also have its exact size. Hashes are not
    /// checked here (see [`ModelSpec::is_verified`]). A cache filled by an
    /// older build (another commit, complete) counts as ready: its files
    /// came from the same repository over HTTPS, and refusing it would make
    /// those users download 487 MB again. Its content cannot be checked,
    /// since only the pinned commit's hashes are known.
    pub fn is_ready(&self, cache_dir: &Path) -> bool {
        let Ok(commit) = std::fs::read_to_string(self.ref_path(cache_dir)) else { return false };
        let commit = commit.trim();
        if commit.is_empty() || commit.contains(['/', '\\']) || commit.starts_with('.') {
            return false;
        }
        let snapshot = self.repo_path(cache_dir).join("snapshots").join(commit);
        self.files.iter().all(|file| {
            let mut path = snapshot.clone();
            path.extend(file.path.split('/'));
            match std::fs::metadata(&path) {
                Ok(meta) => meta.is_file() && (commit != self.revision || meta.len() == file.size),
                Err(_) => false,
            }
        })
    }

    /// Where the record of checked files is kept.
    ///
    /// Input: the cache directory. Returns `<repo>/rimu-verified`.
    pub fn marker_path(&self, cache_dir: &Path) -> PathBuf {
        self.repo_path(cache_dir).join(VERIFIED_MARKER)
    }

    /// Whether the pinned commit is in the cache and every file of it is
    /// known to have matched its hash.
    ///
    /// Input: the cache directory. Returns true when `refs/main` names the
    /// pinned commit and the record of checked files vouches for every file
    /// as it is now (same size and modification time as when it was hashed).
    /// Reads only metadata, so it is cheap; a cache of another commit, or
    /// one never checked, is not verified.
    pub fn is_verified(&self, cache_dir: &Path) -> bool {
        let Ok(commit) = std::fs::read_to_string(self.ref_path(cache_dir)) else { return false };
        commit.trim() == self.revision && self.files.iter().all(|file| self.marker_vouches(cache_dir, file))
    }

    /// Whether the record of checked files vouches for one file as it is now.
    ///
    /// Inputs: the cache directory and the file. Returns true when the record
    /// names the pinned commit and lists the file with the size and
    /// modification time it has now, and that size is the pinned one.
    pub(crate) fn marker_vouches(&self, cache_dir: &Path, file: &ModelFile) -> bool {
        let Ok(record) = std::fs::read_to_string(self.marker_path(cache_dir)) else { return false };
        let mut lines = record.lines();
        if lines.next() != Some(self.revision) {
            return false;
        }
        let Some(now) = file_stamp(&self.file_path(cache_dir, file)) else { return false };
        if !now.starts_with(&format!("{}\t", file.size)) {
            return false;
        }
        lines.any(|line| line.split_once('\t') == Some((file.path, now.as_str())))
    }

    /// Record that every file of the pinned commit matched its hash.
    ///
    /// Input: the cache directory. Call only after each file was hashed (or
    /// was vouched for by the previous record). Writes the commit and each
    /// file's size and modification time to a temporary file and renames it
    /// over the record. Returns the I/O error if a file cannot be read or the
    /// record cannot be written.
    pub(crate) fn write_marker(&self, cache_dir: &Path) -> std::io::Result<()> {
        let mut record = format!("{}\n", self.revision);
        for file in self.files {
            let path = self.file_path(cache_dir, file);
            let stamp = file_stamp(&path)
                .ok_or_else(|| std::io::Error::other(format!("cannot read the time of {}", path.display())))?;
            record.push_str(&format!("{}\t{stamp}\n", file.path));
        }
        let marker = self.marker_path(cache_dir);
        let temporary = marker.with_extension("tmp");
        std::fs::write(&temporary, record)?;
        std::fs::rename(&temporary, &marker)
    }
}

/// Size and modification time of a file, as the record of checked files
/// keeps them.
///
/// Input: the path. Returns `<size>\t<seconds>.<nanoseconds>` since the Unix
/// epoch, or `None` when the path is not a readable file or has no time.
fn file_stamp(path: &Path) -> Option<String> {
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() {
        return None;
    }
    let time = meta.modified().ok()?.duration_since(UNIX_EPOCH).ok()?;
    Some(format!("{}\t{}.{:09}", meta.len(), time.as_secs(), time.subsec_nanos()))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The pinned model is 487 MB and its addresses name the pinned commit.
    #[test]
    fn e5_small_is_pinned() {
        assert_eq!(E5_SMALL.total_size(), 487_352_505);
        assert!(E5_SMALL.base_url.starts_with("https://"));
        assert!(E5_SMALL.base_url.ends_with(&format!("/resolve/{}/", E5_SMALL.revision)));
        let model = E5_SMALL.files.last().unwrap();
        assert_eq!(
            E5_SMALL.url(model),
            "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/model.onnx"
        );
        for file in E5_SMALL.files {
            assert_eq!(file.blake3.len(), 64);
        }
    }

    /// Paths follow the hf-hub cache layout.
    #[test]
    fn paths_follow_the_cache_layout() {
        let cache = Path::new("/c");
        let model = E5_SMALL.files.last().unwrap();
        assert_eq!(E5_SMALL.ref_path(cache), Path::new("/c/models--intfloat--multilingual-e5-small/refs/main"));
        assert_eq!(
            E5_SMALL.file_path(cache, model),
            Path::new("/c/models--intfloat--multilingual-e5-small/snapshots/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/model.onnx")
        );
        assert_eq!(
            E5_SMALL.part_path(cache, model),
            Path::new("/c/models--intfloat--multilingual-e5-small/downloads/onnx_model.onnx.part")
        );
    }

    /// Ready needs the ref and every file; the pinned commit also needs exact sizes.
    #[test]
    fn ready_needs_ref_and_every_file() {
        const SPEC: ModelSpec = ModelSpec {
            repo_dir: "models--t",
            revision: "abc",
            base_url: "https://example.org/r/abc/",
            files: &[
                ModelFile { path: "a.json", size: 3, blake3: "" },
                ModelFile { path: "onnx/m.onnx", size: 5, blake3: "" },
            ],
        };
        let dir = tempfile::tempdir().unwrap();
        let cache = dir.path();
        assert!(!SPEC.is_ready(cache), "empty cache");

        for file in SPEC.files {
            let path = SPEC.file_path(cache, file);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(&path, vec![b'x'; file.size as usize]).unwrap();
        }
        assert!(!SPEC.is_ready(cache), "no ref yet");

        std::fs::create_dir_all(SPEC.ref_path(cache).parent().unwrap()).unwrap();
        std::fs::write(SPEC.ref_path(cache), "abc").unwrap();
        assert!(SPEC.is_ready(cache));

        std::fs::write(SPEC.file_path(cache, &SPEC.files[1]), b"xx").unwrap();
        assert!(!SPEC.is_ready(cache), "a short file of the pinned commit");

        // Another complete commit, as an older build left it, is ready too.
        let old = SPEC.repo_path(cache).join("snapshots").join("old");
        std::fs::create_dir_all(old.join("onnx")).unwrap();
        std::fs::write(old.join("a.json"), b"1").unwrap();
        std::fs::write(old.join("onnx").join("m.onnx"), b"1").unwrap();
        std::fs::write(SPEC.ref_path(cache), "old\n").unwrap();
        assert!(SPEC.is_ready(cache));

        std::fs::write(SPEC.ref_path(cache), "../abc").unwrap();
        assert!(!SPEC.is_ready(cache), "a ref that is not a commit name");
    }

    /// Verified needs the pinned commit in `refs/main` and a record that
    /// lists every file with its current size and time.
    #[test]
    fn verified_needs_the_pinned_ref_and_a_matching_record() {
        const SPEC: ModelSpec = ModelSpec {
            repo_dir: "models--t",
            revision: "abc",
            base_url: "https://example.org/r/abc/",
            files: &[
                ModelFile { path: "a.json", size: 3, blake3: "" },
                ModelFile { path: "onnx/m.onnx", size: 5, blake3: "" },
            ],
        };
        let dir = tempfile::tempdir().unwrap();
        let cache = dir.path();
        for file in SPEC.files {
            let path = SPEC.file_path(cache, file);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(&path, vec![b'x'; file.size as usize]).unwrap();
        }
        std::fs::create_dir_all(SPEC.ref_path(cache).parent().unwrap()).unwrap();
        std::fs::write(SPEC.ref_path(cache), "abc").unwrap();
        assert!(SPEC.is_ready(cache));
        assert!(!SPEC.is_verified(cache), "no record yet");

        SPEC.write_marker(cache).unwrap();
        assert!(SPEC.is_verified(cache));

        std::fs::write(SPEC.ref_path(cache), "old").unwrap();
        assert!(!SPEC.is_verified(cache), "refs/main names another commit");
        std::fs::write(SPEC.ref_path(cache), "abc").unwrap();

        let record = std::fs::read_to_string(SPEC.marker_path(cache)).unwrap();
        std::fs::write(SPEC.marker_path(cache), record.replacen("abc", "xyz", 1)).unwrap();
        assert!(!SPEC.is_verified(cache), "a record of another commit");
        std::fs::write(SPEC.marker_path(cache), &record).unwrap();
        assert!(SPEC.is_verified(cache));

        std::fs::write(SPEC.file_path(cache, &SPEC.files[1]), b"xxxxxx").unwrap();
        assert!(!SPEC.is_verified(cache), "a file of another size");
    }
}
