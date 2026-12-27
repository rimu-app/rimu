//! Templates: texts the person writes often, kept under a name.
//!
//! A template has a name, a subject (which may be empty) and a text in
//! Markdown. Templates are global, not per account. Names are unique ignoring
//! letter case and surrounding spaces: the stored `name_key` is the trimmed
//! name in Unicode lower case and a unique index on it refuses a second
//! template with the same key. Everything here stays on this device.
//!
//! A template can hold files. Their bytes are copies in the `template-files`
//! directory of the store, one file per random hex `key` (not a content hash,
//! so nothing else that cleans up files can delete one a template needs);
//! the `template_file` rows hold the name, type, size and key in order. A
//! file is written first ([`Store::store_template_file`]), joins a template
//! when the template is saved, and is deleted by
//! [`Store::collect_template_files`] only once no row refers to it.

use std::collections::{BTreeSet, HashMap, HashSet};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime};

use rusqlite::{params, Connection, OptionalExtension, Row, Transaction};

use crate::db::Store;
use crate::error::{Result, StoreError};

/// The most the files of one template may add up to, in bytes.
pub const TEMPLATE_FILES_LIMIT: u64 = 25 * 1024 * 1024;

/// How old a leftover temporary file must be before collecting deletes it.
const STALE_TEMP: Duration = Duration::from_secs(60);

/// A file of a template: what the row says; the bytes are in a file named by
/// `key`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TemplateFile {
    /// The file name shown and attached.
    pub filename: String,
    /// Its media type, such as `application/pdf`.
    pub mime: String,
    /// Its size in bytes.
    pub size: u64,
    /// The random hex id naming its bytes in the template-files directory.
    pub key: String,
}

/// Row id of a template.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct TemplateId(pub i64);

/// A template as stored.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Template {
    /// Its row id.
    pub id: TemplateId,
    /// The name, without surrounding spaces.
    pub name: String,
    /// The subject it puts into a message; may be empty.
    pub subject: String,
    /// The text, as Markdown.
    pub markdown: String,
    /// Its files, in order.
    pub files: Vec<TemplateFile>,
}

/// What [`Store::save_template`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SaveTemplate {
    /// The template was inserted or updated; this is the stored row.
    Saved(Template),
    /// Another template already has this name, ignoring case and
    /// surrounding spaces; nothing was changed.
    NameTaken,
    /// An id was given but no template has it; nothing was changed.
    Missing,
    /// The name is empty after dropping surrounding spaces; nothing was
    /// changed.
    EmptyName,
    /// The files add up to more than [`TEMPLATE_FILES_LIMIT`] bytes; nothing
    /// was changed.
    TooLarge,
    /// A file's key does not name a file on disk (or is not plain hex);
    /// nothing was changed.
    MissingFile,
}

/// The columns [`template_from_row`] reads, in order.
const COLUMNS: &str = "id, name, subject, markdown";

/// Build a [`Template`] from a row of [`COLUMNS`].
///
/// Input: the row. Returns the template, or a storage error.
fn template_from_row(row: &Row<'_>) -> rusqlite::Result<Template> {
    Ok(Template {
        id: TemplateId(row.get(0)?),
        name: row.get(1)?,
        subject: row.get(2)?,
        markdown: row.get(3)?,
        files: Vec::new(),
    })
}

/// Build a [`TemplateFile`] from a row of `filename, mime, size, key`.
///
/// Input: the row. Returns the file, or a storage error.
fn file_from_row(row: &Row<'_>) -> rusqlite::Result<TemplateFile> {
    let size: i64 = row.get(2)?;
    Ok(TemplateFile { filename: row.get(0)?, mime: row.get(1)?, size: size.max(0) as u64, key: row.get(3)? })
}

/// The files of one template in order.
///
/// Inputs: a connection and the template id. Returns its files.
fn files_of(conn: &Connection, id: i64) -> Result<Vec<TemplateFile>> {
    let mut stmt = conn
        .prepare("SELECT filename, mime, size, key FROM template_file WHERE template_id = ?1 ORDER BY position, id")?;
    let rows = stmt.query_map(params![id], file_from_row)?;
    Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
}

/// Whether a key is plain hex: 1 to 64 characters of `0-9a-f`, so that it can
/// never name a path.
pub(crate) fn valid_key(key: &str) -> bool {
    !key.is_empty() && key.len() <= 64 && key.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// The path of a template file's bytes.
///
/// Inputs: the template-files directory and a key. Returns the path, or
/// `None` when the key is not plain hex.
pub(crate) fn file_path(dir: &Path, key: &str) -> Option<PathBuf> {
    valid_key(key).then(|| dir.join(key))
}

/// The size on disk of the file a key names, if it exists.
///
/// Inputs: the template-files directory and a key. Returns the size in
/// bytes, or `None` for a malformed key or a missing file.
fn size_on_disk(dir: &Path, key: &str) -> Option<u64> {
    let meta = std::fs::metadata(file_path(dir, key)?).ok()?;
    meta.is_file().then_some(meta.len())
}

/// Insert a template without files, under an id no template had before.
///
/// Inputs: a transaction, its name, which no other may have, its subject and
/// text, and the permanent key it had before, if it had one. That is used
/// unless it is malformed or another template has it; otherwise the template
/// gets a new random one. Returns its id.
pub(crate) fn insert_template(
    tx: &Transaction<'_>,
    name: &str,
    subject: &str,
    markdown: &str,
    key: Option<&str>,
) -> Result<i64> {
    let key = key.filter(|key| valid_key(key)).unwrap_or_default();
    tx.execute(
        "INSERT INTO template (id, name, name_key, subject, markdown, key)
         SELECT 1 + max(coalesce((SELECT max(id) FROM template), 0), coalesce((SELECT max(id) FROM template_removed), 0)),
                ?1, ?2, ?3, ?4,
                CASE WHEN ?5 = '' OR EXISTS (SELECT 1 FROM template WHERE key = ?5)
                     THEN lower(hex(randomblob(16))) ELSE ?5 END",
        params![name, name_key(name), subject, markdown, key],
    )?;
    let id = tx.last_insert_rowid();
    tx.execute("UPDATE template_removed SET key = '' WHERE key = ?1", params![key])?;
    Ok(id)
}

/// Keep in a new database which templates the user removed from the old one.
///
/// Inputs: a transaction and their permanent keys, after every template that
/// is left was put back. Each gets an id that no template has. The next
/// recovery may read the same backup again.
pub(crate) fn keep_removed_keys(tx: &Transaction<'_>, keys: &BTreeSet<String>) -> Result<()> {
    let mut stmt = tx.prepare(
        "INSERT INTO template_removed (id, key)
         SELECT 1 + max(coalesce((SELECT max(id) FROM template), 0), coalesce((SELECT max(id) FROM template_removed), 0)), ?1
         WHERE NOT EXISTS (SELECT 1 FROM template WHERE key = ?1)",
    )?;
    for key in keys.iter().filter(|key| valid_key(key)) {
        stmt.execute([key])?;
    }
    Ok(())
}

/// Insert the file rows of a template, in order, each with the template's
/// permanent key.
///
/// Inputs: a transaction, the template id and the files (sizes already
/// taken from disk).
pub(crate) fn insert_files(tx: &Transaction<'_>, id: i64, files: &[TemplateFile]) -> Result<()> {
    let mut stmt = tx.prepare(
        "INSERT INTO template_file (template_id, position, filename, mime, size, key, template_key)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, (SELECT key FROM template WHERE id = ?1))",
    )?;
    for (position, file) in files.iter().enumerate() {
        stmt.execute(params![id, position as i64, file.filename, file.mime, file.size as i64, file.key])?;
    }
    Ok(())
}

/// Check that every file exists and the sizes fit, and read the sizes.
///
/// Inputs: the template-files directory and the caller's files. Returns the
/// files with their size taken from disk, or the refusal to give:
/// [`SaveTemplate::MissingFile`] or [`SaveTemplate::TooLarge`].
fn checked_files(dir: &Path, files: &[TemplateFile]) -> std::result::Result<Vec<TemplateFile>, SaveTemplate> {
    let mut out = Vec::with_capacity(files.len());
    let mut total: u64 = 0;
    for file in files {
        let Some(size) = size_on_disk(dir, &file.key) else {
            return Err(SaveTemplate::MissingFile);
        };
        total = total.saturating_add(size);
        out.push(TemplateFile { size, ..file.clone() });
    }
    if total > TEMPLATE_FILES_LIMIT {
        return Err(SaveTemplate::TooLarge);
    }
    Ok(out)
}

/// The key two names are compared by: trimmed and lower-cased.
///
/// Input: a name. Returns the name without surrounding whitespace, in
/// Unicode lower case.
pub(crate) fn name_key(name: &str) -> String {
    name.trim().to_lowercase()
}

/// The id of the template with a name key, if there is one.
///
/// Inputs: a transaction and the key. Returns the id of the row holding it.
fn id_with_key(tx: &Transaction<'_>, key: &str) -> Result<Option<i64>> {
    Ok(tx.query_row("SELECT id FROM template WHERE name_key = ?1", params![key], |row| row.get(0)).optional()?)
}

impl Store {
    /// Every template with its files, by name ignoring case, then by id.
    ///
    /// Returns the rows, or a storage error.
    pub fn templates(&self) -> Result<Vec<Template>> {
        self.read(|conn| {
            let mut stmt = conn.prepare(&format!("SELECT {COLUMNS} FROM template ORDER BY name_key, id"))?;
            let rows = stmt.query_map([], template_from_row)?;
            let mut templates = rows.collect::<rusqlite::Result<Vec<_>>>()?;
            let mut stmt = conn.prepare(
                "SELECT filename, mime, size, key, template_id FROM template_file ORDER BY template_id, position, id",
            )?;
            let mut by_template: HashMap<i64, Vec<TemplateFile>> = HashMap::new();
            let mut rows = stmt.query([])?;
            while let Some(row) = rows.next()? {
                by_template.entry(row.get(4)?).or_default().push(file_from_row(row)?);
            }
            for template in &mut templates {
                template.files = by_template.remove(&template.id.0).unwrap_or_default();
            }
            Ok(templates)
        })
    }

    /// Write a file of a template under a new random key.
    ///
    /// Inputs: the file name, its media type and its bytes. The bytes go to
    /// a temporary file that is synced and renamed into the template-files
    /// directory (owner-only on Unix), so a crash never leaves half a file
    /// under a key. No template refers to the file yet; it joins one when
    /// [`Store::save_template`] is given it. Returns the record, with the
    /// key and the size, or an error when the file cannot be written.
    pub fn store_template_file(&self, filename: &str, mime: &str, data: &[u8]) -> Result<TemplateFile> {
        let mut random = [0u8; 16];
        getrandom::fill(&mut random)
            .map_err(|e| StoreError::io(&self.template_files, std::io::Error::other(e.to_string())))?;
        let key: String = random.iter().map(|byte| format!("{byte:02x}")).collect();
        self.write_template_file(&key, data)?;
        Ok(TemplateFile { filename: filename.to_string(), mime: mime.to_string(), size: data.len() as u64, key })
    }

    /// Write a file of a template under the key it had before.
    ///
    /// Inputs: the key, the file name, its media type and its bytes. As
    /// [`Store::store_template_file`]; a file that is there with the same
    /// bytes is used as it is, also by several templates. A key never names
    /// other bytes, so anything else found there is damaged and is replaced:
    /// the caller must be sure that these bytes are the key's. Returns the
    /// record, or `None` with nothing written when the key is malformed or
    /// what is there can be neither read nor replaced.
    pub(crate) fn store_template_file_as(
        &self,
        key: &str,
        filename: &str,
        mime: &str,
        data: &[u8],
    ) -> Result<Option<TemplateFile>> {
        if !valid_key(key) {
            return Ok(None);
        }
        match self.template_file_data(key) {
            Ok(Some(there)) if there == data => {}
            Ok(None | Some(_)) => self.write_template_file(key, data)?,
            Err(_) => {
                if self.write_template_file(key, data).is_err() {
                    return Ok(None);
                }
            }
        }
        let (filename, mime, key) = (filename.to_string(), mime.to_string(), key.to_string());
        Ok(Some(TemplateFile { filename, mime, size: data.len() as u64, key }))
    }

    /// Write bytes under a key, whole or not at all.
    ///
    /// Inputs: a valid key and the bytes. Returns an error when the file
    /// cannot be written.
    fn write_template_file(&self, key: &str, data: &[u8]) -> Result<()> {
        static WRITES: AtomicU64 = AtomicU64::new(0);
        let dir = &self.template_files;
        let path = dir.join(key);
        let tmp = dir.join(format!(".{key}.{}.{}.tmp", std::process::id(), WRITES.fetch_add(1, Ordering::Relaxed)));
        let write = || -> std::io::Result<()> {
            std::fs::create_dir_all(dir)?;
            let mut options = std::fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
            let mut file = options.open(&tmp)?;
            file.write_all(data)?;
            file.sync_all()?;
            std::fs::rename(&tmp, &path)
        };
        write().map_err(|e| {
            let _ = std::fs::remove_file(&tmp);
            StoreError::io(path.clone(), e)
        })
    }

    /// The bytes of a template file.
    ///
    /// Input: a key from [`Store::store_template_file`]. Returns the bytes,
    /// or `None` for a key that is not plain hex or names no file.
    pub fn template_file_data(&self, key: &str) -> Result<Option<Vec<u8>>> {
        let Some(path) = file_path(&self.template_files, key) else {
            return Ok(None);
        };
        match std::fs::read(&path) {
            Ok(data) => Ok(Some(data)),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(StoreError::io(path, e)),
        }
    }

    /// Add a template, or change one.
    ///
    /// Inputs: the template to change (`None` adds a new one), its name
    /// (surrounding spaces are dropped), its subject and its Markdown text,
    /// both stored as given, and its files: the template's file rows become
    /// exactly this list in this order. Each key must name a file written by
    /// [`Store::store_template_file`]; the size is read from that file, not
    /// from the caller's record. Bytes of files that leave the list are not
    /// deleted here (see [`Store::collect_template_files`]). Returns
    /// [`SaveTemplate::Saved`] with the stored row;
    /// [`SaveTemplate::EmptyName`] when the name is empty;
    /// [`SaveTemplate::Missing`] when an id was given that no template has;
    /// [`SaveTemplate::NameTaken`] when another template has the name
    /// ignoring case (a template keeping its own name is not taken);
    /// [`SaveTemplate::MissingFile`] when a key is malformed or has no file;
    /// [`SaveTemplate::TooLarge`] when the sizes add up to more than
    /// [`TEMPLATE_FILES_LIMIT`] (exactly the limit is allowed). A refusal
    /// changes nothing. The files are checked under the write lock that
    /// [`Store::collect_template_files`] also takes.
    pub fn save_template(
        &self,
        id: Option<TemplateId>,
        name: &str,
        subject: &str,
        markdown: &str,
        files: &[TemplateFile],
    ) -> Result<SaveTemplate> {
        let name = name.trim();
        if name.is_empty() {
            return Ok(SaveTemplate::EmptyName);
        }
        let key = name_key(name);
        self.write(|tx| {
            let holder = id_with_key(tx, &key)?;
            if let Some(id) = id {
                let known: bool =
                    tx.query_row("SELECT EXISTS (SELECT 1 FROM template WHERE id = ?1)", params![id.0], |row| {
                        row.get(0)
                    })?;
                if !known {
                    return Ok(SaveTemplate::Missing);
                }
            }
            if holder.is_some_and(|holder| Some(holder) != id.map(|id| id.0)) {
                return Ok(SaveTemplate::NameTaken);
            }
            let files = match checked_files(&self.template_files, files) {
                Ok(files) => files,
                Err(refusal) => return Ok(refusal),
            };
            let id = match id {
                None => insert_template(tx, name, subject, markdown, None)?,
                Some(id) => {
                    tx.execute(
                        "UPDATE template SET name = ?1, name_key = ?2, subject = ?3, markdown = ?4 WHERE id = ?5",
                        params![name, key, subject, markdown, id.0],
                    )?;
                    tx.execute("DELETE FROM template_file WHERE template_id = ?1", params![id.0])?;
                    id.0
                }
            };
            insert_files(tx, id, &files)?;
            Ok(SaveTemplate::Saved(Template {
                id: TemplateId(id),
                name: name.to_string(),
                subject: subject.to_string(),
                markdown: markdown.to_string(),
                files,
            }))
        })
    }

    /// Remove a template.
    ///
    /// Input: the template. Returns the removed row with its files, which
    /// [`Store::restore_template`] puts back, or `None` when there was no
    /// such template. The files' bytes stay on disk until
    /// [`Store::collect_template_files`] runs without their keys in `keep`.
    pub fn remove_template(&self, id: TemplateId) -> Result<Option<Template>> {
        self.write(|tx| {
            let removed = tx
                .query_row(&format!("SELECT {COLUMNS} FROM template WHERE id = ?1"), params![id.0], template_from_row)
                .optional()?;
            let Some(mut removed) = removed else {
                return Ok(None);
            };
            removed.files = files_of(tx, id.0)?;
            tx.execute(
                "INSERT OR REPLACE INTO template_removed (id, key) SELECT id, key FROM template WHERE id = ?1",
                params![id.0],
            )?;
            // The file rows go with the template (ON DELETE CASCADE).
            tx.execute("DELETE FROM template WHERE id = ?1", params![id.0])?;
            Ok(Some(removed))
        })
    }

    /// Put a removed template back with its files (undo of a removal).
    ///
    /// Input: the row [`Store::remove_template`] returned. It comes back
    /// with its id, its permanent key and its files in order. Returns `true` when it was put
    /// back and `false`, changing nothing, when it could not be: its id is in
    /// use again, another template has its name ignoring case, or the bytes
    /// of one of its files are gone.
    pub fn restore_template(&self, removed: &Template) -> Result<bool> {
        let name = removed.name.trim();
        if name.is_empty() {
            return Ok(false);
        }
        self.write(|tx| {
            let files = match checked_files(&self.template_files, &removed.files) {
                Ok(files) => files,
                Err(SaveTemplate::MissingFile | SaveTemplate::TooLarge) => return Ok(false),
                Err(
                    SaveTemplate::Saved(_) | SaveTemplate::NameTaken | SaveTemplate::Missing | SaveTemplate::EmptyName,
                ) => {
                    unreachable!("checked_files only refuses with MissingFile or TooLarge")
                }
            };
            let inserted = tx.execute(
                "INSERT OR IGNORE INTO template (id, name, name_key, subject, markdown, key)
                 VALUES (?1, ?2, ?3, ?4, ?5,
                         coalesce((SELECT key FROM template_removed WHERE id = ?1 AND key != ''), lower(hex(randomblob(16)))))",
                params![removed.id.0, name, name_key(name), removed.subject, removed.markdown],
            )?;
            if inserted == 0 {
                return Ok(false);
            }
            tx.execute("UPDATE template_removed SET key = '' WHERE id = ?1", params![removed.id.0])?;
            insert_files(tx, removed.id.0, &files)?;
            Ok(true)
        })
    }

    /// Delete the template files nothing needs any more.
    ///
    /// Input: `keep`, the keys still wanted although no row refers to them:
    /// those of an open editor and of a removal that can still be undone.
    /// Deletes every file in the template-files directory whose key no
    /// `template_file` row refers to and that is not in `keep`, and any
    /// leftover temporary file older than a minute. Returns how many files
    /// were deleted.
    ///
    /// Guarantees: the listing of rows and the deletions happen under the
    /// store's write lock, the one [`Store::save_template`] and
    /// [`Store::restore_template`] hold while they check files and write
    /// rows. So a file a committed save refers to is never deleted, and a
    /// save or restore never sees a file vanish halfway. A file stored by
    /// [`Store::store_template_file`] but not yet saved is not protected
    /// unless its key is in `keep`; the caller must pass the keys of every
    /// open editor.
    pub fn collect_template_files(&self, keep: &[String]) -> Result<usize> {
        let dir = &self.template_files;
        self.write(|tx| {
            let mut stmt = tx.prepare("SELECT DISTINCT key FROM template_file")?;
            let mut wanted: HashSet<String> = stmt.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
            wanted.extend(keep.iter().cloned());
            let mut deleted = 0;
            for entry in std::fs::read_dir(dir).map_err(|e| StoreError::io(dir, e))? {
                let entry = entry.map_err(|e| StoreError::io(dir, e))?;
                let path = entry.path();
                let Some(name) = entry.file_name().to_str().map(str::to_string) else {
                    continue;
                };
                let removable = if valid_key(&name) {
                    !wanted.contains(&name)
                } else if name.starts_with('.') && name.ends_with(".tmp") {
                    let age = entry
                        .metadata()
                        .and_then(|meta| meta.modified())
                        .ok()
                        .and_then(|modified| SystemTime::now().duration_since(modified).ok());
                    age.is_some_and(|age| age >= STALE_TEMP)
                } else {
                    false
                };
                if removable {
                    match std::fs::remove_file(&path) {
                        Ok(()) => deleted += 1,
                        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                        Err(e) => return Err(StoreError::io(path, e)),
                    }
                }
            }
            Ok(deleted)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An empty store in a fresh directory.
    fn fixture() -> (tempfile::TempDir, Store) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        (dir, store)
    }

    /// Save a new template and return it; fails the test if it was refused.
    fn add(store: &Store, name: &str) -> Template {
        match store.save_template(None, name, "Subject", "Text", &[]).unwrap() {
            SaveTemplate::Saved(template) => template,
            SaveTemplate::NameTaken => panic!("{name:?} refused: name taken"),
            SaveTemplate::Missing => panic!("{name:?} refused: missing"),
            SaveTemplate::EmptyName => panic!("{name:?} refused: empty name"),
            SaveTemplate::TooLarge => panic!("{name:?} refused: too large"),
            SaveTemplate::MissingFile => panic!("{name:?} refused: missing file"),
        }
    }

    /// The names of the templates in list order.
    fn names(store: &Store) -> Vec<String> {
        store.templates().unwrap().into_iter().map(|template| template.name).collect()
    }

    #[test]
    fn templates_are_listed_by_name_ignoring_case() {
        let (_dir, store) = fixture();
        assert!(store.templates().unwrap().is_empty());
        let zed = add(&store, "zed");
        let bravo = add(&store, "  bravo ");
        let alpha = add(&store, "Alpha");
        assert_eq!(bravo.name, "bravo", "surrounding spaces are dropped");
        assert_eq!(store.templates().unwrap(), vec![alpha, bravo, zed]);
    }

    #[test]
    fn a_name_is_unique_ignoring_case_and_surrounding_spaces() {
        let (_dir, store) = fixture();
        add(&store, "Out of office");
        for name in ["out of OFFICE", "  Out of office ", "OUT OF OFFICE"] {
            assert_eq!(store.save_template(None, name, "", "", &[]).unwrap(), SaveTemplate::NameTaken);
        }
        add(&store, "Ünder");
        assert_eq!(store.save_template(None, "ÜNDER", "", "", &[]).unwrap(), SaveTemplate::NameTaken);
        assert_eq!(names(&store), ["Out of office", "Ünder"]);
    }

    #[test]
    fn an_update_may_keep_its_own_name_and_change_its_case() {
        let (_dir, store) = fixture();
        let first = add(&store, "Thanks");
        let saved = store.save_template(Some(first.id), "Thanks", "New subject", "New text", &[]).unwrap();
        assert_eq!(
            saved,
            SaveTemplate::Saved(Template {
                id: first.id,
                name: "Thanks".into(),
                subject: "New subject".into(),
                markdown: "New text".into(),
                files: vec![]
            })
        );
        let SaveTemplate::Saved(recased) = store.save_template(Some(first.id), " THANKS ", "", "x", &[]).unwrap()
        else {
            panic!("refused");
        };
        assert_eq!((recased.name.as_str(), recased.subject.as_str()), ("THANKS", ""));
        assert_eq!(store.templates().unwrap(), vec![recased]);
    }

    #[test]
    fn an_update_to_another_templates_name_is_refused_and_changes_nothing() {
        let (_dir, store) = fixture();
        let first = add(&store, "Thanks");
        let second = add(&store, "Welcome");
        assert_eq!(store.save_template(Some(second.id), "thanks ", "s", "m", &[]).unwrap(), SaveTemplate::NameTaken);
        assert_eq!(store.templates().unwrap(), vec![first, second]);
    }

    #[test]
    fn a_removed_template_comes_back_with_its_id() {
        let (_dir, store) = fixture();
        let first = add(&store, "Thanks");
        add(&store, "Welcome");
        let removed = store.remove_template(first.id).unwrap().unwrap();
        assert_eq!(removed, first);
        assert_eq!(names(&store), ["Welcome"]);
        assert_eq!(store.remove_template(first.id).unwrap(), None);
        assert!(store.restore_template(&removed).unwrap());
        assert_eq!(store.templates().unwrap()[0], first);
        assert!(!store.restore_template(&removed).unwrap(), "already back");
    }

    #[test]
    fn a_removed_template_stays_gone_when_its_name_was_taken_again() {
        let (_dir, store) = fixture();
        let first = add(&store, "Thanks");
        let removed = store.remove_template(first.id).unwrap().unwrap();
        add(&store, "THANKS");
        assert!(!store.restore_template(&removed).unwrap());
        assert_eq!(names(&store), ["THANKS"]);
    }

    #[test]
    fn an_empty_name_is_refused() {
        let (_dir, store) = fixture();
        let first = add(&store, "Thanks");
        assert_eq!(store.save_template(None, "   ", "s", "m", &[]).unwrap(), SaveTemplate::EmptyName);
        assert_eq!(store.save_template(Some(first.id), "", "s", "m", &[]).unwrap(), SaveTemplate::EmptyName);
        assert_eq!(store.templates().unwrap(), vec![first]);
    }

    #[test]
    fn an_unknown_id_is_missing() {
        let (_dir, store) = fixture();
        assert_eq!(store.save_template(Some(TemplateId(999)), "Thanks", "", "", &[]).unwrap(), SaveTemplate::Missing);
        assert!(store.templates().unwrap().is_empty());
    }

    /// Store a file and return its record.
    fn file(store: &Store, name: &str, data: &[u8]) -> TemplateFile {
        store.store_template_file(name, "application/octet-stream", data).unwrap()
    }

    /// Save a new template with files; fails the test if it was refused.
    fn add_with(store: &Store, name: &str, files: &[TemplateFile]) -> Template {
        match store.save_template(None, name, "", "", files).unwrap() {
            SaveTemplate::Saved(template) => template,
            SaveTemplate::NameTaken => panic!("name taken"),
            SaveTemplate::Missing => panic!("missing"),
            SaveTemplate::EmptyName => panic!("empty name"),
            SaveTemplate::TooLarge => panic!("too large"),
            SaveTemplate::MissingFile => panic!("missing file"),
        }
    }

    /// The names of the files in the template-files directory, sorted.
    fn on_disk(dir: &std::path::Path) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(dir.join("template-files"))
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        names
    }

    #[test]
    fn files_are_stored_listed_in_order_and_read_back() {
        let (dir, store) = fixture();
        let a = file(&store, "a.txt", b"alpha");
        let b = file(&store, "b.bin", b"");
        assert_eq!((a.size, b.size), (5, 0));
        assert!(a.key.len() == 32 && a.key.bytes().all(|c| c.is_ascii_hexdigit()));
        assert_ne!(a.key, b.key);
        assert_eq!(on_disk(dir.path()).len(), 2);
        let saved = add_with(&store, "With files", &[b.clone(), a.clone()]);
        assert_eq!(saved.files, vec![b.clone(), a.clone()]);
        let other = add_with(&store, "Without", &[]);
        assert_eq!(store.templates().unwrap(), vec![saved, other]);
        assert_eq!(store.template_file_data(&a.key).unwrap(), Some(b"alpha".to_vec()));
        assert_eq!(store.template_file_data(&b.key).unwrap(), Some(Vec::new()));
        for key in ["", "zz", "../templates", "ABC", "00000000000000000000000000000001"] {
            assert_eq!(store.template_file_data(key).unwrap(), None, "{key:?}");
        }
    }

    #[test]
    fn saving_replaces_the_list_and_takes_the_size_from_disk() {
        let (dir, store) = fixture();
        let a = file(&store, "a", b"1234");
        let b = file(&store, "b", b"12");
        let first = add_with(&store, "T", &[a.clone(), b.clone()]);
        let lying = TemplateFile { size: 999_999_999, filename: "renamed".into(), ..b.clone() };
        let SaveTemplate::Saved(second) = store.save_template(Some(first.id), "T", "", "", &[lying]).unwrap() else {
            panic!("refused");
        };
        assert_eq!(second.files, vec![TemplateFile { filename: "renamed".into(), ..b.clone() }]);
        assert_eq!(store.templates().unwrap(), vec![second.clone()]);
        assert_eq!(on_disk(dir.path()).len(), 2, "dropped bytes are not deleted by a save");
        let SaveTemplate::Saved(third) = store.save_template(Some(first.id), "T", "", "", &[]).unwrap() else {
            panic!("refused");
        };
        assert!(third.files.is_empty() && store.templates().unwrap()[0].files.is_empty());
    }

    #[test]
    fn the_limit_is_allowed_exactly_and_one_byte_more_is_refused() {
        let (_dir, store) = fixture();
        let half = vec![7u8; (TEMPLATE_FILES_LIMIT / 2) as usize];
        let a = file(&store, "a", &half);
        let b = file(&store, "b", &half);
        let exact = add_with(&store, "Exact", &[a.clone(), b.clone()]);
        assert_eq!(exact.files.iter().map(|f| f.size).sum::<u64>(), TEMPLATE_FILES_LIMIT);
        let one = file(&store, "c", b"x");
        assert_eq!(store.save_template(None, "Over", "", "", &[a, b, one]).unwrap(), SaveTemplate::TooLarge);
        assert_eq!(store.templates().unwrap(), vec![exact]);
    }

    #[test]
    fn missing_and_malformed_keys_are_refused_and_change_nothing() {
        let (_dir, store) = fixture();
        let good = file(&store, "a", b"x");
        let first = add_with(&store, "T", std::slice::from_ref(&good));
        for key in ["00000000000000000000000000000001", "../x", "", "a/b", "XYZ", ".."] {
            let bad = TemplateFile { key: key.into(), ..good.clone() };
            assert_eq!(
                store.save_template(None, "New", "", "", &[good.clone(), bad.clone()]).unwrap(),
                SaveTemplate::MissingFile
            );
            assert_eq!(store.save_template(Some(first.id), "T2", "", "", &[bad]).unwrap(), SaveTemplate::MissingFile);
        }
        assert_eq!(store.templates().unwrap(), vec![first]);
    }

    #[test]
    fn a_removed_template_keeps_its_bytes_and_comes_back_with_its_files() {
        let (dir, store) = fixture();
        let a = file(&store, "a", b"alpha");
        let b = file(&store, "b", b"beta");
        let saved = add_with(&store, "T", &[a.clone(), b.clone()]);
        let removed = store.remove_template(saved.id).unwrap().unwrap();
        assert_eq!(removed, saved);
        assert!(store.templates().unwrap().is_empty());
        assert_eq!(on_disk(dir.path()).len(), 2);
        let rows: i64 =
            store.read(|c| Ok(c.query_row("SELECT count(*) FROM template_file", [], |r| r.get(0))?)).unwrap();
        assert_eq!(rows, 0, "the rows went with the template");
        assert!(store.restore_template(&removed).unwrap());
        assert_eq!(store.templates().unwrap(), vec![saved]);
        assert!(!store.restore_template(&removed).unwrap(), "already back");
        assert_eq!(store.templates().unwrap()[0].files, vec![a, b]);
    }

    #[test]
    fn collecting_deletes_only_unreferenced_files_and_honours_keep() {
        let (dir, store) = fixture();
        let used = file(&store, "used", b"1");
        let editing = file(&store, "editing", b"2");
        let stray = file(&store, "stray", b"3");
        let gone = file(&store, "gone", b"4");
        let saved = add_with(&store, "T", std::slice::from_ref(&used));
        let other = add_with(&store, "Gone", std::slice::from_ref(&gone));
        let removed = store.remove_template(other.id).unwrap().unwrap();
        // A stale temporary file goes, a fresh one stays, strangers stay.
        let tmp_old = dir.path().join("template-files/.old.tmp");
        let tmp_new = dir.path().join("template-files/.new.tmp");
        std::fs::write(&tmp_old, b"x").unwrap();
        std::fs::write(&tmp_new, b"x").unwrap();
        let old = SystemTime::now() - Duration::from_secs(120);
        std::fs::File::options().write(true).open(&tmp_old).unwrap().set_modified(old).unwrap();
        std::fs::write(dir.path().join("template-files/notes.txt"), b"x").unwrap();

        let keep = vec![editing.key.clone(), gone.key.clone()];
        assert_eq!(store.collect_template_files(&keep).unwrap(), 2, "the stray file and the old temporary file");
        assert!(store.template_file_data(&stray.key).unwrap().is_none());
        for kept in [&used, &editing, &gone] {
            assert!(store.template_file_data(&kept.key).unwrap().is_some());
        }
        assert!(!tmp_old.exists() && tmp_new.exists());
        assert!(store.restore_template(&removed).unwrap(), "the removal could still be undone");
        assert_eq!(store.templates().unwrap().len(), 2);

        // Without keep, the files of a removed template go and the restore fails.
        let removed = store.remove_template(other.id).unwrap().unwrap();
        assert_eq!(store.collect_template_files(&[]).unwrap(), 2, "the editor's file and the removed one");
        assert!(!store.restore_template(&removed).unwrap());
        assert_eq!(store.templates().unwrap(), vec![saved]);
        assert!(store.template_file_data(&used.key).unwrap().is_some());
    }

    /// The permanent keys: of each template by name, and those its files name.
    fn permanent_keys(store: &Store) -> Vec<(String, String, Vec<String>)> {
        let read = |conn: &Connection| {
            let mut files =
                conn.prepare("SELECT template_key FROM template_file WHERE template_id = ?1 ORDER BY id")?;
            let mut stmt = conn.prepare("SELECT id, name, key FROM template ORDER BY name_key")?;
            let rows = stmt.query_map([], |row| {
                let of_files =
                    files.query_map([row.get::<_, i64>(0)?], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
                Ok((row.get(1)?, row.get(2)?, of_files))
            })?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        };
        store.read(read).unwrap()
    }

    /// A template keeps its permanent key when it is edited and when it is
    /// removed and put back, also when others came and went between, and its
    /// files name it.
    #[test]
    fn a_template_keeps_its_permanent_key() {
        let (_dir, store) = fixture();
        let file = |name: &str| store.store_template_file(name, "text/plain", b"x").unwrap();
        let one = add_with(&store, "One", &[file("a"), file("b")]);
        let key = permanent_keys(&store).remove(0).1;
        assert!(valid_key(&key) && key.len() == 32, "{key}");
        let expected = |name: &str, files: usize| vec![(name.to_string(), key.clone(), vec![key.clone(); files])];
        assert_eq!(permanent_keys(&store), expected("One", 2));

        let saved = store.save_template(Some(one.id), "Other", "New", "New", &[file("c")]).unwrap();
        assert!(matches!(saved, SaveTemplate::Saved(_)));
        assert_eq!(permanent_keys(&store), expected("Other", 1));

        for _ in 0..2 {
            let removed = store.remove_template(one.id).unwrap().unwrap();
            let between = add(&store, "Between");
            assert_ne!(between.id, one.id, "the id is not used again");
            assert_ne!(permanent_keys(&store)[0].1, key);
            store.remove_template(between.id).unwrap();
            assert!(store.restore_template(&removed).unwrap());
            assert_eq!(permanent_keys(&store), expected("Other", 1));
        }
    }
}
