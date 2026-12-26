//! The backup file.
//!
//! ```text
//! "RIMUBKUP"                 8 bytes
//! format version             4 bytes, little-endian
//! one zstd stream of:
//!     header                 one line of JSON (`Header`)
//!     data                   JSON (`LocalData`), `Header::data_bytes` long, and a line end
//!     for each file:         one line of JSON (`Entry::File`), then its bytes
//!     end                    one line of JSON (`Entry::End`): the blake3 hash of
//!                            everything before it in the stream, and how
//!                            many files were left out and why
//! ```
//!
//! The end line tells a whole file from one that was cut off or changed. The
//! version stands outside the stream, so a file of a newer Rimu is told from
//! a damaged one. It is no SQLite file on purpose: a file the user picks
//! comes from anywhere, and a database file reaches far more code than JSON
//! read through fixed limits.
//!
//! A backup is not encrypted. It holds no password, token or private key,
//! but it does hold drafts and unsent mail: it is written for its owner only.

use std::collections::HashMap;
use std::fs::File;
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use super::data::LocalData;
use super::error::BackupError;
use super::omissions::{OmissionReason, OmittedFiles};

/// The first bytes of every backup file.
const MAGIC: &[u8; 8] = b"RIMUBKUP";
/// The format version this build writes.
pub(super) const FORMAT_VERSION: u32 = 1;
/// Step `i` turns the data of format version `i + 1` into that of `i + 2`.
/// Empty while there is one version; an added field needs no step.
pub(super) const STEPS: &[Step] = &[];
/// Changes the JSON of one format version into that of the next.
pub(super) type Step = fn(&mut serde_json::Value);

/// The most bytes one file in a backup may have.
pub(super) const MAX_FILE: u64 = 100 * 1024 * 1024;
/// The most bytes the files of a backup may have together.
pub(super) const MAX_FILES_TOTAL: u64 = 1024 * 1024 * 1024;
/// The most files in a backup.
pub(super) const MAX_FILES: usize = 10_000;
/// The most bytes of the text part.
pub(super) const MAX_DATA: u64 = 64 * 1024 * 1024;
/// The most bytes of a header, file or end line.
const MAX_LINE: u64 = 4 * 1024;
/// The most memory the decompressor may be asked for, as a power of two.
const MAX_WINDOW_LOG: u32 = 27;
/// zstd's default level.
const ZSTD_LEVEL: i32 = 3;

/// The highest row ids in use when the backup was made, so a database made
/// anew does not give them out again (the app remembers some of them).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub(super) struct HighestIds {
    /// The highest account id ever given out.
    pub account: i64,
    /// The highest mailbox id ever given out.
    pub mailbox: i64,
    /// The highest message id.
    pub message: i64,
}

impl HighestIds {
    /// The higher of each id of the two.
    pub(super) fn max(self, other: Self) -> Self {
        HighestIds {
            account: self.account.max(other.account),
            mailbox: self.mailbox.max(other.mailbox),
            message: self.message.max(other.message),
        }
    }
}

/// The first line of a backup.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub(super) struct Header {
    /// When it was made, Unix seconds.
    pub created_at: i64,
    /// The version of Rimu that made it.
    pub app_version: String,
    /// The database's schema version.
    pub schema_version: u32,
    /// The hash of the text part, hex: equal data gives equal hashes.
    pub data_hash: String,
    /// The length of the text part in bytes.
    pub data_bytes: u64,
    /// The highest row ids in use.
    pub ids: HighestIds,
}

/// A line after the text part.
#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Entry {
    /// A file; its bytes follow.
    File {
        /// The blake3 hash of the bytes, hex.
        hash: String,
        /// How many there are.
        size: u64,
    },
    /// Nothing follows.
    End {
        /// The blake3 hash of everything before this line, hex.
        hash: String,
        /// The files the data names that were left out. Known only once all
        /// files were read, so it is here and not in the header.
        #[serde(default, skip_serializing_if = "OmittedFiles::is_none")]
        omitted: OmittedFiles,
    },
}

/// A backup file that was read and checked from end to end.
#[derive(Debug, Clone)]
pub struct Backup {
    /// Where it is.
    path: PathBuf,
    /// Its first line.
    pub(super) header: Header,
    /// What it holds.
    pub(super) data: LocalData,
    /// The files in it: their sizes by hash.
    pub(super) files: HashMap<String, u64>,
    /// How many files were left out when it was made, and why.
    pub(super) omitted: OmittedFiles,
}

/// What the files of a backup may have at most.
struct Limits {
    /// Bytes of one file.
    file: u64,
    /// Bytes of all files together.
    total: u64,
    /// The number of files.
    count: usize,
}

/// The limits every reader checks.
const LIMITS: Limits = Limits { file: MAX_FILE, total: MAX_FILES_TOTAL, count: MAX_FILES };

/// Write a backup.
///
/// Inputs: where to, the header (its hash and length of the text part are
/// filled in here), the data, the hashes of the files to put in, in order,
/// and what reads one. A file that cannot be read, or whose bytes do not
/// have the hash, is left out: the data still names it, and
/// [`Backup::missing_files`] counts it. So is one past the limits a reader
/// checks. The last line says how many were left out and why. Returns which
/// were, by hash, or the first write error.
pub(super) fn write(
    out: &mut dyn Write,
    header: &Header,
    data: &[u8],
    files: &[String],
    read: &dyn Fn(&str) -> Option<Vec<u8>>,
) -> std::io::Result<HashMap<String, OmissionReason>> {
    write_within(&LIMITS, out, header, data, files, read)
}

/// [`write`] with other limits, for the tests.
///
/// Inputs: the limits, and as [`write`]. Returns the same.
fn write_within(
    limits: &Limits,
    out: &mut dyn Write,
    header: &Header,
    data: &[u8],
    files: &[String],
    read: &dyn Fn(&str) -> Option<Vec<u8>>,
) -> std::io::Result<HashMap<String, OmissionReason>> {
    out.write_all(MAGIC)?;
    out.write_all(&FORMAT_VERSION.to_le_bytes())?;
    let mut stream = HashingWriter { inner: zstd::Encoder::new(out, ZSTD_LEVEL)?, hash: blake3::Hasher::new() };
    let header =
        Header { data_hash: blake3::hash(data).to_hex().to_string(), data_bytes: data.len() as u64, ..header.clone() };
    write_line(&mut stream, &header)?;
    stream.write_all(data)?;
    stream.write_all(b"\n")?;
    let mut total = 0u64;
    let mut count = 0usize;
    let mut omitted = OmittedFiles::default();
    let mut left_out = HashMap::new();
    let mut leave_out = |hash: &String, reason| {
        omitted.add(reason);
        left_out.insert(hash.clone(), reason);
    };
    for hash in files {
        if count >= limits.count {
            leave_out(hash, OmissionReason::OverCount);
            continue;
        }
        let Some(bytes) = read(hash).filter(|bytes| blake3::hash(bytes).to_hex().as_str() == hash) else {
            leave_out(hash, OmissionReason::Unreadable);
            continue;
        };
        let size = bytes.len() as u64;
        if size > limits.file {
            leave_out(hash, OmissionReason::TooLarge);
            continue;
        }
        if total + size > limits.total {
            leave_out(hash, OmissionReason::OverTotal);
            continue;
        }
        total += size;
        count += 1;
        write_line(&mut stream, &Entry::File { hash: hash.clone(), size })?;
        stream.write_all(&bytes)?;
    }
    let hash = stream.hash.finalize().to_hex().to_string();
    write_line(&mut stream, &Entry::End { hash, omitted })?;
    stream.inner.finish()?.flush()?;
    Ok(left_out)
}

/// Write a value as one line of JSON.
fn write_line(out: &mut dyn Write, value: &impl Serialize) -> std::io::Result<()> {
    let mut line = serde_json::to_vec(value)?;
    line.push(b'\n');
    out.write_all(&line)
}

/// A writer that hashes what goes through it.
struct HashingWriter<W: Write> {
    /// Where the bytes go.
    inner: W,
    /// The hash of the bytes so far.
    hash: blake3::Hasher,
}

impl<W: Write> Write for HashingWriter<W> {
    /// Pass bytes on and hash those that were taken.
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        let taken = self.inner.write(bytes)?;
        self.hash.update(&bytes[..taken]);
        Ok(taken)
    }

    /// Flush the writer behind this one.
    fn flush(&mut self) -> std::io::Result<()> {
        self.inner.flush()
    }
}

/// The decompressed stream of a backup, read through limits.
struct Stream {
    /// The decompressor.
    inner: BufReader<zstd::Decoder<'static, BufReader<File>>>,
    /// The hash of the bytes read so far.
    hash: blake3::Hasher,
}

impl Stream {
    /// Read a line of at most [`MAX_LINE`] bytes.
    ///
    /// Returns the value it holds and the hash of everything before it, or
    /// [`BackupError::Damaged`].
    fn line<T: serde::de::DeserializeOwned>(&mut self) -> Result<(T, String), BackupError> {
        let before = self.hash.finalize().to_hex().to_string();
        let mut line = Vec::new();
        (&mut self.inner).take(MAX_LINE).read_until(b'\n', &mut line).map_err(unreadable)?;
        if line.last() != Some(&b'\n') {
            return Err(BackupError::Damaged("it ends too early".into()));
        }
        self.hash.update(&line);
        let value = serde_json::from_slice(&line).map_err(|e| BackupError::Damaged(e.to_string()))?;
        Ok((value, before))
    }

    /// Hand the next bytes to a writer. Inputs: how many, and the writer.
    fn copy(&mut self, count: u64, out: &mut dyn Write) -> Result<(), BackupError> {
        let mut both = HashingWriter { inner: out, hash: std::mem::take(&mut self.hash) };
        let copied = std::io::copy(&mut (&mut self.inner).take(count), &mut both);
        self.hash = both.hash;
        if copied.map_err(unreadable)? != count {
            return Err(BackupError::Damaged("it ends too early".into()));
        }
        Ok(())
    }
}

/// The error for a stream that cannot be read on.
fn unreadable(error: std::io::Error) -> BackupError {
    BackupError::Damaged(error.to_string())
}

/// Open a backup file.
///
/// Input: its path. Returns its format version and the stream behind it, or
/// why it is none this build reads.
fn open(path: &Path) -> Result<(u32, Stream), BackupError> {
    // Not a pipe or a device, which could keep the reader waiting for ever.
    let kind = std::fs::metadata(path).map_err(|e| BackupError::io(path, e))?;
    if !kind.is_file() {
        return Err(BackupError::NotABackup);
    }
    let mut file = BufReader::new(File::open(path).map_err(|e| BackupError::io(path, e))?);
    let mut start = [0u8; 12];
    file.read_exact(&mut start).map_err(|_| BackupError::NotABackup)?;
    let (magic, version) = start.split_at(MAGIC.len());
    let version = u32::from_le_bytes(version.try_into().expect("four bytes"));
    if magic != MAGIC || version == 0 {
        return Err(BackupError::NotABackup);
    }
    if version > FORMAT_VERSION {
        return Err(BackupError::TooNew { found: version, supported: FORMAT_VERSION });
    }
    let mut decoder = zstd::Decoder::with_buffer(file).map_err(unreadable)?;
    decoder.window_log_max(MAX_WINDOW_LOG).map_err(unreadable)?;
    Ok((version, Stream { inner: BufReader::new(decoder), hash: blake3::Hasher::new() }))
}

/// Read the text part. Inputs: the format version and its bytes. Returns the
/// data as this build has it.
///
/// `steps` are the changes from each version to the next ([`STEPS`]). Every
/// `Message-ID` is as the store keeps it now, whichever version wrote it.
fn parse(version: u32, bytes: &[u8], steps: &[Step]) -> Result<LocalData, BackupError> {
    let broken = |e: serde_json::Error| BackupError::Damaged(e.to_string());
    let mut value: serde_json::Value = serde_json::from_slice(bytes).map_err(broken)?;
    for step in steps.iter().skip(version as usize - 1) {
        step(&mut value);
    }
    let mut data: LocalData = serde_json::from_value(value).map_err(broken)?;
    data.keep_message_ids();
    Ok(data)
}

/// Takes one file of a backup: its hash (hex) and its bytes.
pub(super) type TakeFile<'a> = dyn FnMut(&str, Vec<u8>) -> Result<(), BackupError> + 'a;

impl Backup {
    /// Read a backup file and check all of it.
    ///
    /// Input: its path. No file's bytes are kept; `Backup::for_each_file`
    /// reads them again. Returns the backup, or why it cannot be used: no
    /// backup at all, one of a newer Rimu, damaged, or past the limits.
    pub fn read(path: &Path) -> Result<Self, BackupError> {
        let (version, mut stream) = open(path)?;
        let (header, _): (Header, String) = stream.line()?;
        if header.data_bytes > MAX_DATA {
            return Err(BackupError::TooLarge);
        }
        let mut data = Vec::new();
        stream.copy(header.data_bytes, &mut data)?;
        stream.copy(1, &mut std::io::sink())?;
        if blake3::hash(&data).to_hex().as_str() != header.data_hash {
            return Err(BackupError::Damaged("its data was changed".into()));
        }
        let mut files = HashMap::new();
        let mut total = 0u64;
        let omitted = loop {
            let (entry, before) = stream.line()?;
            match entry {
                Entry::File { hash, size } => {
                    total = total.saturating_add(size);
                    if size > MAX_FILE || total > MAX_FILES_TOTAL || files.len() >= MAX_FILES {
                        return Err(BackupError::TooLarge);
                    }
                    let mut found = blake3::Hasher::new();
                    stream.copy(size, &mut found)?;
                    if found.finalize().to_hex().as_str() != hash {
                        return Err(BackupError::Damaged("a file in it was changed".into()));
                    }
                    files.insert(hash, size);
                }
                Entry::End { hash, omitted } if hash == before => break omitted,
                Entry::End { .. } => return Err(BackupError::Damaged("its end does not fit".into())),
            }
        };
        Ok(Self { path: path.to_path_buf(), header, data: parse(version, &data, STEPS)?, files, omitted })
    }

    /// Hand every file in the backup to `take`, one at a time.
    ///
    /// Input: what takes a file: its hash (hex) and its bytes, which have
    /// that hash. Returns the first error, also when the backup changed since
    /// it was read.
    pub(super) fn for_each_file(
        &self,
        take: &mut TakeFile<'_>,
    ) -> Result<(), BackupError> {
        if self.files.is_empty() {
            return Ok(());
        }
        let changed = || BackupError::Damaged("it changed while it was read".into());
        let (_, mut stream) = open(&self.path)?;
        let (header, _): (Header, String) = stream.line()?;
        if header != self.header {
            return Err(changed());
        }
        stream.copy(header.data_bytes + 1, &mut std::io::sink())?;
        loop {
            match stream.line()?.0 {
                Entry::File { hash, size } => {
                    if self.files.get(&hash) != Some(&size) {
                        return Err(changed());
                    }
                    let mut bytes = Vec::with_capacity(size as usize);
                    stream.copy(size, &mut bytes)?;
                    if blake3::hash(&bytes).to_hex().as_str() != hash {
                        return Err(changed());
                    }
                    take(&hash, bytes)?;
                }
                Entry::End { .. } => return Ok(()),
            }
        }
    }

    /// How many files the data names that are not in the backup: they were
    /// missing or too large when it was made.
    ///
    /// Returns the number.
    pub(super) fn missing_files(&self) -> usize {
        self.data.file_hashes().iter().filter(|hash| !self.files.contains_key(**hash)).count()
    }

    /// When the backup was made, Unix seconds.
    pub fn created_at(&self) -> i64 {
        self.header.created_at
    }

    /// What the backup holds, for a change before it is put back.
    ///
    /// Returns the data; the core cleans quoted originals of a file the user
    /// chose here.
    pub fn data_mut(&mut self) -> &mut LocalData {
        &mut self.data
    }

    /// What the backup holds.
    pub fn data(&self) -> &LocalData {
        &self.data
    }
}

/// The hash of the text part of a backup, without reading the rest.
///
/// Input: the path of a file Rimu wrote itself. Returns the hash, or `None`
/// for a file that cannot be read.
pub(super) fn data_hash(path: &Path) -> Option<String> {
    let (header, _): (Header, String) = open(path).ok()?.1.line().ok()?;
    Some(header.data_hash)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::backup::data::{AccountData, SettingData, TemplateData, TemplateFileData};
    use crate::backup::omissions::LostParts;

    /// Data with one account and a template with one file.
    fn sample(file: &str) -> LocalData {
        LocalData {
            accounts: vec![AccountData { email: "me@example.com".into(), ..Default::default() }],
            templates: vec![TemplateData {
                name: "Offer".into(),
                files: vec![TemplateFileData {
                    filename: "a.txt".into(),
                    mime: "text/plain".into(),
                    file: file.into(),
                    key: String::new(),
                }],
                ..Default::default()
            }],
            ..Default::default()
        }
    }

    /// Write [`sample`] with its file to a new file. Returns its path and the data.
    fn written(dir: &Path) -> (PathBuf, LocalData) {
        let hash = blake3::hash(b"file bytes").to_hex().to_string();
        let data = sample(&hash);
        let path = dir.join("a.rimubackup");
        let mut file = File::create(&path).unwrap();
        let header = Header { created_at: 7, app_version: "1".into(), schema_version: 3, ..Default::default() };
        let json = serde_json::to_vec(&data).unwrap();
        write(&mut file, &header, &json, &[hash], &|_| Some(b"file bytes".to_vec())).unwrap();
        (path, data)
    }

    /// A file with the given stream, as a stranger might make one.
    fn forged(dir: &Path, version: u32, stream: &[u8]) -> PathBuf {
        let path = dir.join("forged");
        let mut bytes = MAGIC.to_vec();
        bytes.extend(version.to_le_bytes());
        bytes.extend(zstd::encode_all(stream, 1).unwrap());
        std::fs::write(&path, bytes).unwrap();
        path
    }

    #[test]
    fn a_backup_is_read_back_with_its_files() {
        let dir = tempfile::tempdir().unwrap();
        let (path, data) = written(dir.path());
        let backup = Backup::read(&path).unwrap();
        assert_eq!(backup.data, data);
        assert_eq!((backup.header.created_at, backup.missing_files()), (7, 0));
        assert_eq!(data_hash(&path).unwrap(), backup.header.data_hash);
        let mut files = Vec::new();
        backup
            .for_each_file(&mut |_, bytes| {
                files.push(bytes);
                Ok(())
            })
            .unwrap();
        assert_eq!(files, [b"file bytes".to_vec()]);
    }

    /// Cut off anywhere, or with any byte changed, a file is refused.
    #[test]
    fn a_file_that_was_cut_or_changed_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let whole = std::fs::read(written(dir.path()).0).unwrap();
        let path = dir.path().join("broken");
        for length in 0..whole.len() {
            std::fs::write(&path, &whole[..length]).unwrap();
            assert!(Backup::read(&path).is_err(), "cut to {length} bytes");
        }
        for at in 0..whole.len() {
            let mut bytes = whole.clone();
            bytes[at] ^= 0x55;
            std::fs::write(&path, &bytes).unwrap();
            match Backup::read(&path) {
                Err(_) => {}
                // A bit of zstd's frame header that changes nothing it holds.
                Ok(backup) => assert_eq!(backup.data, sample(&blake3::hash(b"file bytes").to_hex()), "byte {at}"),
            }
        }
    }

    #[test]
    fn other_files_newer_backups_and_sizes_past_the_limits_are_told_apart() {
        let dir = tempfile::tempdir().unwrap();
        let other = dir.path().join("other");
        std::fs::write(&other, b"SQLite format 3\0 and more").unwrap();
        assert!(matches!(Backup::read(&other), Err(BackupError::NotABackup)));
        assert!(matches!(Backup::read(dir.path()), Err(BackupError::NotABackup)));
        assert!(matches!(
            Backup::read(&forged(dir.path(), FORMAT_VERSION + 1, b"")),
            Err(BackupError::TooNew { found, .. }) if found == FORMAT_VERSION + 1
        ));
        let huge = format!("{{\"data_bytes\":{}}}\n", MAX_DATA + 1);
        assert!(matches!(Backup::read(&forged(dir.path(), 1, huge.as_bytes())), Err(BackupError::TooLarge)));
        let hash = blake3::hash(b"{}").to_hex();
        let file = format!(
            "{{\"data_bytes\":2,\"data_hash\":\"{hash}\"}}\n{{}}\n{{\"file\":{{\"hash\":\"00\",\"size\":{}}}}}\n",
            MAX_FILE + 1
        );
        assert!(matches!(Backup::read(&forged(dir.path(), 1, file.as_bytes())), Err(BackupError::TooLarge)));
        // A line without an end is not read without a limit.
        let endless = vec![b' '; 10 * MAX_LINE as usize];
        assert!(matches!(Backup::read(&forged(dir.path(), 1, &endless)), Err(BackupError::Damaged(_))));
    }

    /// The data of an older format goes through every step after it.
    #[test]
    fn older_data_is_brought_up_to_date_step_by_step() {
        let steps: [Step; 2] = [
            |value| value["settings"] = serde_json::json!([{ "name": value["old"], "value": "" }]),
            |value| value["settings"][0]["value"] = "2".into(),
        ];
        let setting = |name: &str, value: &str| vec![SettingData { name: name.into(), value: value.into() }];
        assert_eq!(parse(1, br#"{"old":"x"}"#, &steps).unwrap().settings, setting("x", "2"));
        let second = br#"{"settings":[{"name":"y","value":"1"}]}"#;
        assert_eq!(parse(2, second, &steps).unwrap().settings, setting("y", "2"));
        assert_eq!(parse(3, second, &steps).unwrap().settings, setting("y", "1"));
        assert_eq!(STEPS.len() as u32 + 1, FORMAT_VERSION, "a new version comes with the step to it");
    }

    /// Every reason for leaving a file out is counted on its own, and the
    /// files that fit are there.
    #[test]
    fn files_past_the_limits_are_left_out_and_counted_by_reason() {
        let dir = tempfile::tempdir().unwrap();
        let contents: [&[u8]; 6] = [b"gone", b"12345", b"123456", b"1234", b"123", b"12"];
        let hashes = contents.map(|bytes| blake3::hash(bytes).to_hex().to_string());
        let mut data = sample(&hashes[0]);
        let file = data.templates[0].files[0].clone();
        data.templates[0].files =
            hashes.iter().map(|hash| TemplateFileData { file: hash.clone(), ..file.clone() }).collect();
        let read = |hash: &str| {
            let at = hashes.iter().position(|known| known == hash).unwrap();
            (at > 0).then(|| contents[at].to_vec())
        };
        // "12345" fits, "123456" is too large, "1234" is past the total,
        // "123" fits and "12" is one file too many.
        let limits = Limits { file: 5, total: 8, count: 2 };
        let path = dir.path().join("limited");
        let json = serde_json::to_vec(&data).unwrap();
        let mut out = File::create(&path).unwrap();
        let left_out = write_within(&limits, &mut out, &Header::default(), &json, &hashes, &read).unwrap();
        let reasons = [0, 2, 3, 5].map(|at| left_out[&hashes[at]]);
        use OmissionReason::{OverCount, OverTotal, TooLarge, Unreadable};
        assert_eq!((left_out.len(), reasons), (4, [Unreadable, TooLarge, OverTotal, OverCount]));
        let backup = Backup::read(&path).unwrap();
        assert_eq!(backup.omitted, OmittedFiles { too_large: 1, over_total: 1, over_count: 1, unreadable: 1 });
        assert_eq!((backup.files.len(), backup.missing_files()), (2, 4));
        let summary = backup.summary().unwrap();
        assert_eq!((summary.omitted, summary.missing_files), (backup.omitted, 4));
        assert_eq!(summary.without, LostParts { template_files: 4, ..LostParts::default() });
    }

    /// The last line of an earlier version, and one with a field to come.
    #[test]
    fn a_last_line_with_other_fields_is_read() {
        for (line, unreadable) in [
            (r#"{"end":{"hash":"x"}}"#, 0),
            (r#"{"end":{"hash":"x","omitted":{"unreadable":2,"later":1},"later":1}}"#, 2),
        ] {
            match serde_json::from_str(line).unwrap() {
                Entry::End { hash, omitted } => assert_eq!((hash.as_str(), omitted.unreadable), ("x", unreadable)),
                other @ Entry::File { .. } => panic!("{other:?}"),
            }
        }
    }

    /// Nothing is read into a file that a reader would refuse.
    #[test]
    fn a_file_that_is_gone_or_changed_is_left_out_and_counted() {
        let dir = tempfile::tempdir().unwrap();
        let hash = blake3::hash(b"file bytes").to_hex().to_string();
        let data = serde_json::to_vec(&sample(&hash)).unwrap();
        for read in [|_: &str| None, |_: &str| Some(b"other bytes".to_vec())] {
            let path = dir.path().join("b");
            let mut file = File::create(&path).unwrap();
            write(&mut file, &Header::default(), &data, std::slice::from_ref(&hash), &read).unwrap();
            let backup = Backup::read(&path).unwrap();
            assert_eq!(backup.missing_files(), 1);
            assert_eq!(backup.omitted, OmittedFiles { unreadable: 1, ..OmittedFiles::default() });
        }
    }
}
