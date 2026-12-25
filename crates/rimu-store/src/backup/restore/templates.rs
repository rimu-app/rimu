//! Putting templates and their files back.

use std::collections::HashMap;

use rusqlite::params;

use super::super::data::{TemplateData, TemplateFileData};
use super::super::error::BackupError;
use super::super::omissions::LostFile;
use super::{message_file, Origin, Restore};
use crate::error::{Result, StoreError};
use crate::templates::{TemplateFile, TEMPLATE_FILES_LIMIT};

/// The most templates named "Name (2)", "Name (3)" and so on that are tried.
const MAX_NAME_TRIES: usize = 1_000;

/// What tells whether two templates are the same.
struct TemplateContent {
    /// The subject.
    subject: String,
    /// The text.
    markdown: String,
    /// The names of its files with their hashes, hex; `None` for a file that
    /// is not there.
    files: Vec<(String, Option<String>)>,
}

impl TemplateContent {
    /// Compare a template of a backup with one of the store.
    ///
    /// Input: the store's. The same are two with the same subject, text and
    /// files; a file the backup lacks says nothing but its name, so the
    /// store may have it or not. Returns the positions of the files that
    /// neither has, or `None` when the templates are different.
    fn same_as(&self, there: &Self) -> Option<Vec<usize>> {
        if (&self.subject, &self.markdown) != (&there.subject, &there.markdown) {
            return None;
        }
        let lacking = |at: &usize| self.files[*at].1.is_none();
        let all_lacking = (0..self.files.len()).filter(lacking);
        let in_place = self.files.len() == there.files.len()
            && self.files.iter().zip(&there.files).all(|((name, hash), (name_there, hash_there))| match hash {
                Some(_) => hash == hash_there,
                None => name == name_there,
            });
        if in_place {
            return Some(all_lacking.filter(|at| there.files[*at].1.is_none()).collect());
        }
        // One put back from such a backup has only the files that were in it.
        let present = |files: &[(String, Option<String>)]| -> Vec<String> {
            files.iter().filter_map(|(_, hash)| hash.clone()).collect()
        };
        (present(&self.files) == present(&there.files)).then(|| all_lacking.collect())
    }
}

/// Where a template of a backup goes.
enum Place {
    /// It is added under this name, which has this key.
    New { name: String, key: String },
    /// It is there; neither it nor the backup has the files at these positions.
    There { lacking: Vec<usize> },
    /// Every name for it is taken.
    NoName,
}

impl Restore<'_> {
    /// Add the templates. One that is there with the same content is left
    /// alone; one with the name of another gets a number after its name. In
    /// either case the files that are in neither place count as missing.
    pub(super) fn templates(&mut self, templates: &[TemplateData]) -> std::result::Result<(), BackupError> {
        let mut known = self.known_templates()?;
        for template in templates {
            let has = |file: &&TemplateFileData| self.files.contains(&file.file);
            let files: Vec<&TemplateFileData> = template.files.iter().filter(has).collect();
            let named = template.files.iter().map(|file| (file.filename.clone(), has(&file).then(|| file.file.clone())));
            let content = TemplateContent {
                subject: template.subject.clone(),
                markdown: template.markdown.clone(),
                files: named.collect(),
            };
            let lost = |file: &TemplateFileData| LostFile::TemplateFile {
                template: template.name.clone(),
                filename: file.filename.clone(),
            };
            let all_missing = (0..content.files.len()).filter(|at| content.files[*at].1.is_none()).collect();
            let (new, missing): (_, Vec<usize>) = match place(&template.name, &content, &known) {
                Place::New { name, key } => (Some((name, key)), all_missing),
                Place::There { lacking } => (None, lacking),
                Place::NoName => (None, all_missing),
            };
            for file in missing.into_iter().map(|at| &template.files[at]) {
                self.lose(&file.file, lost(file));
            }
            let Some((name, key)) = new else {
                self.report.already_there.templates += 1;
                continue;
            };
            self.tx
                .execute(
                    "INSERT INTO template (name, name_key, subject, markdown) VALUES (?1, ?2, ?3, ?4)",
                    params![name, key, template.subject, template.markdown],
                )
                .map_err(StoreError::from)?;
            let id = self.tx.last_insert_rowid();
            let mut size = 0;
            for (position, file) in files.into_iter().enumerate() {
                let Some(hash) = message_file(&file.file) else { continue };
                let bytes = self.store.blobs.get(&hash)?;
                size += bytes.len() as u64;
                if size > TEMPLATE_FILES_LIMIT {
                    // More than a template may have; no backup of Rimu's does.
                    self.lose(&file.file, lost(file));
                    continue;
                }
                let stored = self.store_file(file, &bytes)?;
                self.tx
                    .execute(
                        "INSERT INTO template_file (template_id, position, filename, mime, size, key)
                         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                        params![id, position as i64, stored.filename, stored.mime, stored.size as i64, stored.key],
                    )
                    .map_err(StoreError::from)?;
            }
            known.insert(key, content);
            self.report.added.templates += 1;
        }
        Ok(())
    }

    /// Write a template's file.
    ///
    /// Inputs: the file as the backup has it, and its bytes. From a backup of
    /// Rimu's own it keeps its key when no template here has that one: the
    /// same backup can then give the file back again, should it go missing
    /// before the next backup. Otherwise it gets a new key. Returns the
    /// record for its row.
    fn store_file(&self, file: &TemplateFileData, bytes: &[u8]) -> Result<TemplateFile> {
        let keeps_key = match self.origin {
            Origin::Own => !self.tx.prepare_cached("SELECT 1 FROM template_file WHERE key = ?1")?.exists([&file.key])?,
            Origin::ChosenFile => false,
        };
        let stored = if keeps_key {
            self.store.store_template_file_as(&file.key, &file.filename, &file.mime, bytes)?
        } else {
            None
        };
        match stored {
            Some(stored) => Ok(stored),
            None => self.store.store_template_file(&file.filename, &file.mime, bytes),
        }
    }

    /// The store's templates by name key.
    fn known_templates(&self) -> Result<HashMap<String, TemplateContent>> {
        let mut stmt = self.tx.prepare("SELECT id, name_key, subject, markdown FROM template")?;
        let rows = stmt
            .query_map([], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?, (row.get(2)?, row.get(3)?))))?
            .collect::<rusqlite::Result<Vec<(i64, String, (String, String))>>>()?;
        let mut keys = self.tx.prepare("SELECT filename, key FROM template_file WHERE template_id = ?1 ORDER BY position, id")?;
        let mut known = HashMap::new();
        for (id, name_key, (subject, markdown)) in rows {
            let files = keys
                .query_map([id], |row| Ok((row.get(0)?, row.get(1)?)))?
                .collect::<rusqlite::Result<Vec<(String, String)>>>()?;
            let path = |key: &str| crate::templates::file_path(&self.store.template_files, key);
            let hash = |key: &str| super::super::snapshot::hash_file(&path(key)?);
            let files = files.into_iter().map(|(name, key)| (name, hash(&key))).collect();
            known.insert(name_key, TemplateContent { subject, markdown, files });
        }
        Ok(known)
    }
}

/// Find a template of a backup in the store, or a name for it that no other
/// has.
///
/// Inputs: its name, its content and the store's templates by name key. It
/// is looked for, and named, under its own name and with "(2)", "(3)" and so
/// on after it. Returns where it goes.
fn place(name: &str, content: &TemplateContent, known: &HashMap<String, TemplateContent>) -> Place {
    for number in 1..=MAX_NAME_TRIES {
        let name = if number == 1 { name.to_string() } else { format!("{name} ({number})") };
        let key = crate::templates::name_key(&name);
        let Some(there) = known.get(&key) else { return Place::New { name, key } };
        if let Some(lacking) = content.same_as(there) {
            return Place::There { lacking };
        }
    }
    Place::NoName
}
