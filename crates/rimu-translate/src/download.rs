//! Downloading a pinned model, resumably and verified, and keeping it on disk.
//!
//! A model lives in `<dir>/<key>/` (`<dir>/ru-en/`): its unpacked files under
//! the names the catalog gives them, and `rimu-verified`, written last, which
//! lists the SHA-256 of each. While a file is on its way it is
//! `downloads/<name>.gz.part` (continued with HTTP `Range` after a break) and
//! then `downloads/<name>.tmp` (unpacked). A file moves into place only after
//! the gzip matched its size and hash and the unpacked bytes matched theirs,
//! so the engine never opens anything the catalog does not vouch for.
//!
//! The network sits behind [`Fetch`], one GET per call. Redirects are
//! refused: the pinned addresses answer directly.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use flate2::read::GzDecoder;
use sha2::{Digest, Sha256};

use crate::catalog::{Catalog, CatalogFile, CatalogModel, FileRole};

/// Tries per file; each continues from the bytes already on disk.
const ATTEMPTS: usize = 3;
/// Progress is reported after at least this many new bytes.
const PROGRESS_STEP: u64 = 256 * 1024;
/// Name of the record of a complete, checked model.
const VERIFIED_MARKER: &str = "rimu-verified";
/// Folder of files still being downloaded, inside a model's folder.
const DOWNLOADS_DIR: &str = "downloads";

/// Receives the body of a successful GET.
pub trait FetchSink {
    /// Called once before the first chunk of a 200 or 206 reply.
    ///
    /// Input: whether the reply continues from the requested offset (206)
    /// or starts at the first byte (200). Returns an error to stop.
    fn begin(&mut self, resumed: bool) -> io::Result<()>;

    /// Called for each chunk of the body, in order.
    ///
    /// Input: the bytes. Returns an error to stop the transfer.
    fn write(&mut self, chunk: &[u8]) -> io::Result<()>;
}

/// Fetches one URL.
pub trait Fetch: Send + Sync {
    /// GET a URL. An implementation may follow redirects it has checked; a
    /// redirect status it returns ends the download as an error.
    ///
    /// Inputs: the absolute URL, the byte to start from (sent as `Range`
    /// when above zero) and the sink for a 200 or 206 body. Returns the
    /// status code, or a description of what failed (including an error the
    /// sink returned).
    fn fetch(&self, url: &str, offset: u64, sink: &mut dyn FetchSink) -> Result<u16, String>;
}

/// Why a model download stopped.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum DownloadError {
    /// The caller asked to stop; what was downloaded is kept.
    #[error("the download was stopped")]
    Cancelled,
    /// The request failed or ended early, after every retry.
    #[error("{0}")]
    Network(String),
    /// The server answered a file with a status that is not a success.
    #[error("the server answered {status} for {file}")]
    Status {
        /// Name of the file.
        file: String,
        /// The status code.
        status: u16,
    },
    /// A complete file did not have the expected content; it was removed.
    #[error("{file} arrived damaged")]
    Corrupt {
        /// Name of the file.
        file: String,
    },
    /// A file could not be written, read or moved.
    #[error("could not store the model: {0}")]
    Storage(String),
}

/// Bytes downloaded so far, out of the whole download.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DownloadProgress {
    /// Bytes fetched: complete files and the part in progress.
    pub done: u64,
    /// Bytes of every file to fetch (their gzip sizes).
    pub total: u64,
}

/// Turns an I/O error into [`DownloadError::Storage`].
fn storage(error: io::Error) -> DownloadError {
    DownloadError::Storage(error.to_string())
}

/// The folder of a model inside the models directory.
pub fn model_dir(dir: &Path, model: &CatalogModel) -> PathBuf {
    dir.join(model.key())
}

/// Where a file of a model is once installed.
pub fn installed_path(dir: &Path, model: &CatalogModel, role: FileRole) -> Option<PathBuf> {
    model.files.get(&role).map(|file| model_dir(dir, model).join(file.name()))
}

/// The text of the record that vouches for a model: one line per file,
/// `<sha256>  <name>`, in role order.
fn marker_text(model: &CatalogModel) -> String {
    model.files.values().map(|file| format!("{}  {}\n", file.sha256, file.name())).collect()
}

/// Whether a model is on disk, complete and checked.
///
/// Inputs: the models directory and the model. True when the record of a
/// checked download names exactly this model's hashes and every file has
/// its expected size. The files are not hashed again here.
pub fn is_installed(dir: &Path, model: &CatalogModel) -> bool {
    let folder = model_dir(dir, model);
    let vouched = fs::read_to_string(folder.join(VERIFIED_MARKER)).is_ok_and(|text| text == marker_text(model));
    vouched
        && model.files.values().all(|file| {
            fs::metadata(folder.join(file.name())).is_ok_and(|meta| meta.is_file() && meta.len() == file.size)
        })
}

/// The installed models of a catalog, in key order.
pub fn installed<'a>(dir: &Path, catalog: &'a Catalog) -> Vec<&'a CatalogModel> {
    catalog.models.values().filter(|model| is_installed(dir, model)).collect()
}

/// Removes a model and anything half-downloaded of it.
///
/// Inputs: the models directory and the model. Returns `Ok(())` also when
/// nothing was there.
pub fn remove(dir: &Path, model: &CatalogModel) -> io::Result<()> {
    match fs::remove_dir_all(model_dir(dir, model)) {
        Err(error) if error.kind() != io::ErrorKind::NotFound => Err(error),
        Ok(()) | Err(_) => Ok(()),
    }
}

/// SHA-256 of a file, lowercase hex.
fn sha256_of(path: &Path) -> io::Result<String> {
    let mut hasher = Sha256::new();
    let mut file = File::open(path)?;
    let mut buffer = vec![0u8; 1 << 16];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    Ok(hex(&hasher.finalize()))
}

/// Lowercase hex of bytes.
fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

/// Writes a reply's body to the part file and reports progress.
struct PartSink<'a> {
    /// The part file's path.
    path: &'a Path,
    /// The open file, once the reply began.
    file: Option<File>,
    /// Bytes of this file on disk.
    have: u64,
    /// The most this file may be (its gzip size).
    limit: u64,
    /// Bytes of earlier files, for progress.
    before: u64,
    /// Bytes of the whole download.
    total: u64,
    /// `have` at the last progress report.
    reported: u64,
    /// Stops the transfer when set.
    cancel: &'a AtomicBool,
    /// Told the progress.
    progress: &'a mut dyn FnMut(DownloadProgress),
}

impl FetchSink for PartSink<'_> {
    fn begin(&mut self, resumed: bool) -> io::Result<()> {
        let mut options = OpenOptions::new();
        options.create(true);
        if resumed {
            options.append(true);
        } else {
            options.write(true).truncate(true);
            self.have = 0;
        }
        self.file = Some(options.open(self.path)?);
        Ok(())
    }

    fn write(&mut self, chunk: &[u8]) -> io::Result<()> {
        if self.cancel.load(Ordering::Relaxed) {
            return Err(io::Error::new(io::ErrorKind::Interrupted, "stopped"));
        }
        if self.have + chunk.len() as u64 > self.limit {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "the file is longer than expected"));
        }
        let file = self.file.as_mut().ok_or_else(|| io::Error::other("write before begin"))?;
        file.write_all(chunk)?;
        self.have += chunk.len() as u64;
        if self.have - self.reported >= PROGRESS_STEP || self.have == self.limit {
            self.reported = self.have;
            (self.progress)(DownloadProgress { done: self.before + self.have, total: self.total });
        }
        Ok(())
    }
}

/// Fetches one gzip file into its part file, continuing what is there.
///
/// Inputs: the address, the catalog's record, the part file, the bytes of
/// earlier files and of the whole download (for progress), the fetcher,
/// the stop flag and the progress callback. Returns `Ok(())` once the part
/// file has the expected size.
fn fetch_part(
    url: &str,
    file: &CatalogFile,
    part: &Path,
    (before, total): (u64, u64),
    fetch: &dyn Fetch,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(DownloadProgress),
) -> Result<(), DownloadError> {
    let mut last_error = String::from("the download did not finish");
    for _ in 0..ATTEMPTS {
        if cancel.load(Ordering::Relaxed) {
            return Err(DownloadError::Cancelled);
        }
        let mut have = fs::metadata(part).map_or(0, |meta| meta.len());
        if have > file.gz_size {
            fs::remove_file(part).map_err(storage)?;
            have = 0;
        }
        if have == file.gz_size {
            return Ok(());
        }
        let mut sink = PartSink {
            path: part,
            file: None,
            have,
            limit: file.gz_size,
            before,
            total,
            reported: have,
            cancel,
            progress,
        };
        let outcome = fetch.fetch(url, have, &mut sink);
        drop(sink);
        if cancel.load(Ordering::Relaxed) {
            return Err(DownloadError::Cancelled);
        }
        match outcome {
            Ok(200 | 206) => {}
            // The range starts past the end: the part is no good, start over.
            Ok(416) => {
                let _ = fs::remove_file(part);
            }
            Ok(status) => return Err(DownloadError::Status { file: file.name().to_string(), status }),
            Err(error) => last_error = error,
        }
    }
    if fs::metadata(part).is_ok_and(|meta| meta.len() == file.gz_size) {
        return Ok(());
    }
    Err(DownloadError::Network(last_error))
}

/// Unpacks a checked gzip file and checks the result.
///
/// Inputs: the gzip file, where to write, and the catalog's record. Returns
/// `Ok(true)` when the unpacked bytes have the expected size and hash,
/// `Ok(false)` when they do not (the output is removed).
fn unpack(part: &Path, out: &Path, file: &CatalogFile) -> io::Result<bool> {
    let mut decoder = GzDecoder::new(File::open(part)?).take(file.size + 1);
    let mut output = File::create(out)?;
    let mut hasher = Sha256::new();
    let mut size = 0u64;
    let mut buffer = vec![0u8; 1 << 16];
    loop {
        let read = match decoder.read(&mut buffer) {
            Ok(read) => read,
            Err(_) => {
                drop(output);
                fs::remove_file(out)?;
                return Ok(false);
            }
        };
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
        output.write_all(&buffer[..read])?;
        size += read as u64;
    }
    output.sync_all()?;
    drop(output);
    if size == file.size && hex(&hasher.finalize()) == file.sha256 {
        return Ok(true);
    }
    fs::remove_file(out)?;
    Ok(false)
}

/// Downloads a model into the models directory.
///
/// Inputs: the catalog (for the address), the model, the models directory,
/// the fetcher, a flag that stops the download when set, and a callback
/// given the progress (first with what is already on disk, then about every
/// 256 KB, last with `done == total`). Returns `Ok(())` once the model
/// [is installed](is_installed), also when it already was (nothing is
/// fetched then); otherwise why it stopped. Stopping keeps partial files,
/// so the next call continues.
pub fn download(
    catalog: &Catalog,
    model: &CatalogModel,
    dir: &Path,
    fetch: &dyn Fetch,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(DownloadProgress),
) -> Result<(), DownloadError> {
    let total = model.download_size();
    if is_installed(dir, model) {
        progress(DownloadProgress { done: total, total });
        return Ok(());
    }
    let folder = model_dir(dir, model);
    let downloads = folder.join(DOWNLOADS_DIR);
    fs::create_dir_all(&downloads).map_err(storage)?;
    // A record left from another version of the model no longer holds.
    let _ = fs::remove_file(folder.join(VERIFIED_MARKER));
    let mut before = 0u64;
    progress(DownloadProgress { done: 0, total });
    for file in model.files.values() {
        let name = file.name();
        let target = folder.join(name);
        let kept = fs::metadata(&target).is_ok_and(|meta| meta.len() == file.size)
            && sha256_of(&target).is_ok_and(|hash| hash == file.sha256);
        if !kept {
            let part = downloads.join(format!("{name}.gz.part"));
            fetch_part(&catalog.url(file), file, &part, (before, total), fetch, cancel, progress)?;
            if sha256_of(&part).map_err(storage)? != file.gz_sha256 {
                fs::remove_file(&part).map_err(storage)?;
                return Err(DownloadError::Corrupt { file: name.to_string() });
            }
            let unpacked = downloads.join(format!("{name}.tmp"));
            let good = unpack(&part, &unpacked, file).map_err(storage)?;
            fs::remove_file(&part).map_err(storage)?;
            if !good {
                return Err(DownloadError::Corrupt { file: name.to_string() });
            }
            fs::rename(&unpacked, &target).map_err(storage)?;
        }
        before += file.gz_size;
        progress(DownloadProgress { done: before, total });
    }
    let _ = fs::remove_dir(&downloads);
    fs::write(folder.join(VERIFIED_MARKER), marker_text(model)).map_err(storage)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::collections::{BTreeMap, HashMap};
    use std::sync::Mutex;

    use flate2::write::GzEncoder;
    use flate2::Compression;

    use super::*;

    /// Gzips bytes.
    fn gz(bytes: &[u8]) -> Vec<u8> {
        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(bytes).unwrap();
        encoder.finish().unwrap()
    }

    /// SHA-256 of bytes, hex.
    fn sha(bytes: &[u8]) -> String {
        hex(&Sha256::digest(bytes))
    }

    /// A catalog with one model whose three files hold the given contents,
    /// and the gzip bodies by URL.
    fn fixture(contents: [&[u8]; 3]) -> (Catalog, HashMap<String, Vec<u8>>) {
        let roles =
            [(FileRole::Model, "model.bin"), (FileRole::LexicalShortlist, "lex.bin"), (FileRole::Vocab, "vocab.spm")];
        let mut files = BTreeMap::new();
        let mut bodies = HashMap::new();
        for ((role, name), content) in roles.into_iter().zip(contents) {
            let packed = gz(content);
            let path = format!("models/xx-en/{name}.gz");
            bodies.insert(format!("https://h.example/{path}"), packed.clone());
            files.insert(
                role,
                CatalogFile {
                    path,
                    gz_size: packed.len() as u64,
                    gz_sha256: sha(&packed),
                    size: content.len() as u64,
                    sha256: sha(content),
                },
            );
        }
        let model = CatalogModel { from: "xx".into(), to: "en".into(), architecture: "tiny".into(), files };
        let catalog = Catalog {
            base_url: "https://h.example".into(),
            mirror_url: None,
            models: BTreeMap::from([("xx-en".to_string(), model)]),
        };
        (catalog, bodies)
    }

    /// Serves bodies by URL; can break off after some bytes, once per URL.
    struct Server {
        bodies: HashMap<String, Vec<u8>>,
        /// Bytes after which the first request of each URL fails.
        break_after: Option<usize>,
        /// The (url, offset) of every request.
        requests: Mutex<Vec<(String, u64)>>,
        /// Set while serving, to stop the download.
        stop: Option<&'static AtomicBool>,
    }

    impl Server {
        fn new(bodies: HashMap<String, Vec<u8>>) -> Self {
            Self { bodies, break_after: None, requests: Mutex::new(Vec::new()), stop: None }
        }
    }

    impl Fetch for Server {
        fn fetch(&self, url: &str, offset: u64, sink: &mut dyn FetchSink) -> Result<u16, String> {
            let first = {
                let mut requests = self.requests.lock().unwrap();
                let first = !requests.iter().any(|(seen, _)| seen == url);
                requests.push((url.to_string(), offset));
                first
            };
            let Some(body) = self.bodies.get(url) else {
                return Ok(404);
            };
            if offset as usize > body.len() {
                return Ok(416);
            }
            sink.begin(offset > 0).map_err(|e| e.to_string())?;
            let rest = &body[offset as usize..];
            let cut = match self.break_after {
                Some(limit) if first => limit.min(rest.len()),
                _ => rest.len(),
            };
            for chunk in rest[..cut].chunks(5) {
                sink.write(chunk).map_err(|e| e.to_string())?;
                if let Some(stop) = self.stop {
                    stop.store(true, Ordering::Relaxed);
                }
            }
            if cut < rest.len() {
                return Err("connection reset".to_string());
            }
            Ok(if offset > 0 { 206 } else { 200 })
        }
    }

    const CONTENTS: [&[u8]; 3] = [b"the model bytes, long enough to break in two", b"shortlist", b"vocabulary"];

    #[test]
    fn downloads_unpacks_and_records_a_model() {
        let (catalog, bodies) = fixture(CONTENTS);
        let model = &catalog.models["xx-en"];
        let dir = tempfile::tempdir().unwrap();
        let server = Server::new(bodies);
        let mut seen = Vec::new();
        assert!(!is_installed(dir.path(), model));
        download(&catalog, model, dir.path(), &server, &AtomicBool::new(false), &mut |p| seen.push(p)).unwrap();
        assert!(is_installed(dir.path(), model));
        assert_eq!(installed(dir.path(), &catalog).len(), 1);
        let path = installed_path(dir.path(), model, FileRole::Model).unwrap();
        assert_eq!(fs::read(path).unwrap(), CONTENTS[0]);
        assert!(!model_dir(dir.path(), model).join(DOWNLOADS_DIR).exists());
        let total = model.download_size();
        assert_eq!(seen.first(), Some(&DownloadProgress { done: 0, total }));
        assert_eq!(seen.last(), Some(&DownloadProgress { done: total, total }));
        assert!(seen.windows(2).all(|pair| pair[0].done <= pair[1].done));
        // Installed already: nothing is fetched.
        let requests = server.requests.lock().unwrap().len();
        download(&catalog, model, dir.path(), &server, &AtomicBool::new(false), &mut |_| {}).unwrap();
        assert_eq!(server.requests.lock().unwrap().len(), requests);
        remove(dir.path(), model).unwrap();
        assert!(!is_installed(dir.path(), model));
        remove(dir.path(), model).unwrap();
    }

    #[test]
    fn a_broken_transfer_continues_from_the_bytes_on_disk() {
        let (catalog, bodies) = fixture(CONTENTS);
        let model = &catalog.models["xx-en"];
        let dir = tempfile::tempdir().unwrap();
        let mut server = Server::new(bodies);
        server.break_after = Some(10);
        download(&catalog, model, dir.path(), &server, &AtomicBool::new(false), &mut |_| {}).unwrap();
        assert!(is_installed(dir.path(), model));
        let requests = server.requests.lock().unwrap();
        assert!(requests.iter().any(|(url, offset)| url.ends_with("model.bin.gz") && *offset == 10));
    }

    #[test]
    fn stopping_keeps_the_part_and_the_next_call_finishes() {
        let (catalog, bodies) = fixture(CONTENTS);
        let model = &catalog.models["xx-en"];
        let dir = tempfile::tempdir().unwrap();
        let stop: &'static AtomicBool = Box::leak(Box::new(AtomicBool::new(false)));
        let mut server = Server::new(bodies);
        server.stop = Some(stop);
        let stopped = download(&catalog, model, dir.path(), &server, stop, &mut |_| {});
        assert_eq!(stopped, Err(DownloadError::Cancelled));
        assert!(!is_installed(dir.path(), model));
        server.stop = None;
        download(&catalog, model, dir.path(), &server, &AtomicBool::new(false), &mut |_| {}).unwrap();
        assert!(is_installed(dir.path(), model));
    }

    #[test]
    fn a_file_with_other_content_is_refused_and_removed() {
        let (catalog, mut bodies) = fixture(CONTENTS);
        let model = &catalog.models["xx-en"];
        let url = catalog.url(&model.files[&FileRole::Model]);
        // Same length, other bytes: the gzip hash does not match.
        let mut swapped = bodies[&url].clone();
        let last = swapped.len() - 9;
        swapped[last] ^= 0xff;
        bodies.insert(url, swapped);
        let dir = tempfile::tempdir().unwrap();
        let result = download(&catalog, model, dir.path(), &Server::new(bodies), &AtomicBool::new(false), &mut |_| {});
        assert_eq!(result, Err(DownloadError::Corrupt { file: "model.bin".to_string() }));
        assert!(!is_installed(dir.path(), model));
        assert!(!installed_path(dir.path(), model, FileRole::Model).unwrap().exists());
        assert!(!model_dir(dir.path(), model).join(DOWNLOADS_DIR).join("model.bin.gz.part").exists());
    }

    #[test]
    fn a_gzip_that_unpacks_to_other_bytes_is_refused() {
        let (mut catalog, bodies) = fixture(CONTENTS);
        let model = catalog.models.get_mut("xx-en").unwrap();
        model.files.get_mut(&FileRole::Vocab).unwrap().sha256 = sha(b"something else");
        let model = &catalog.models["xx-en"];
        let dir = tempfile::tempdir().unwrap();
        let result = download(&catalog, model, dir.path(), &Server::new(bodies), &AtomicBool::new(false), &mut |_| {});
        assert_eq!(result, Err(DownloadError::Corrupt { file: "vocab.spm".to_string() }));
        assert!(!is_installed(dir.path(), model));
    }

    #[test]
    fn an_error_status_or_a_redirect_stops_the_download() {
        let (catalog, mut bodies) = fixture(CONTENTS);
        let model = &catalog.models["xx-en"];
        bodies.remove(&catalog.url(&model.files[&FileRole::LexicalShortlist]));
        let dir = tempfile::tempdir().unwrap();
        let result = download(&catalog, model, dir.path(), &Server::new(bodies), &AtomicBool::new(false), &mut |_| {});
        assert_eq!(result, Err(DownloadError::Status { file: "lex.bin".to_string(), status: 404 }));
    }

    #[test]
    fn a_changed_file_on_disk_means_not_installed() {
        let (catalog, bodies) = fixture(CONTENTS);
        let model = &catalog.models["xx-en"];
        let dir = tempfile::tempdir().unwrap();
        download(&catalog, model, dir.path(), &Server::new(bodies), &AtomicBool::new(false), &mut |_| {}).unwrap();
        fs::write(installed_path(dir.path(), model, FileRole::Vocab).unwrap(), b"short").unwrap();
        assert!(!is_installed(dir.path(), model));
    }
}
