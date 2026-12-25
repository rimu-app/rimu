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

/// A template's content: subject, text and the hashes of its files.
type TemplateContent = (String, String, Vec<String>);

impl Restore<'_> {
    /// Add the templates. One that is there with the same content is left
    /// alone; one with the name of another gets a number after its name.
    pub(super) fn templates(&mut self, templates: &[TemplateData]) -> std::result::Result<(), BackupError> {
        // By name, with the content: subject, text and the files' hashes.
        let mut known = self.known_templates()?;
        for template in templates {
            let (files, missing): (Vec<&TemplateFileData>, Vec<&TemplateFileData>) =
                template.files.iter().partition(|file| self.files.contains(&file.file));
            let lost = |file: &TemplateFileData| LostFile::TemplateFile {
                template: template.name.clone(),
                filename: file.filename.clone(),
            };
            let hashes = files.iter().map(|file| file.file.clone()).collect();
            let content = (template.subject.clone(), template.markdown.clone(), hashes);
            let Some((name, key)) = free_name(&template.name, &content, &known) else {
                self.report.already_there.templates += 1;
                continue;
            };
            missing.into_iter().for_each(|file| self.lose(&file.file, lost(file)));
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

    /// The store's templates by name key: subject, text and file hashes.
    fn known_templates(&self) -> Result<HashMap<String, TemplateContent>> {
        let mut stmt = self.tx.prepare("SELECT id, name_key, subject, markdown FROM template")?;
        let rows = stmt
            .query_map([], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?, (row.get(2)?, row.get(3)?))))?
            .collect::<rusqlite::Result<Vec<(i64, String, (String, String))>>>()?;
        let mut keys = self.tx.prepare("SELECT key FROM template_file WHERE template_id = ?1 ORDER BY position, id")?;
        let mut known = HashMap::new();
        for (id, name_key, (subject, markdown)) in rows {
            let keys = keys.query_map([id], |row| row.get(0))?.collect::<rusqlite::Result<Vec<String>>>()?;
            let path = |key: &String| crate::templates::file_path(&self.store.template_files, key);
            let files = keys.iter().filter_map(|key| super::super::snapshot::hash_file(&path(key)?)).collect();
            known.insert(name_key, (subject, markdown, files));
        }
        Ok(known)
    }
}

/// A name for a template that no other has.
///
/// Inputs: its name, its content and the templates by name key. Returns the
/// name and its key: its own, or with "(2)", "(3)" after it. `None` when the
/// template is there under one of these names, or all of them are taken.
fn free_name(
    name: &str,
    content: &TemplateContent,
    known: &HashMap<String, TemplateContent>,
) -> Option<(String, String)> {
    for number in 1..=MAX_NAME_TRIES {
        let name = if number == 1 { name.to_string() } else { format!("{name} ({number})") };
        let key = crate::templates::name_key(&name);
        match known.get(&key) {
            None => return Some((name, key)),
            Some(other) if other == content => return None,
            Some(_) => {}
        }
    }
    None
}
