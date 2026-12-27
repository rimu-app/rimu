//! Putting templates and their files back.

use std::collections::HashMap;

use super::super::data::{TemplateData, TemplateFileData};
use super::super::error::BackupError;
use super::super::omissions::LostFile;
use super::super::validate::clean_name;
use super::{message_file, Origin, Restore};
use crate::error::Result;
use crate::templates::{insert_files, insert_template, TemplateFile, TEMPLATE_FILES_LIMIT};

/// The most templates named "Name (2)", "Name (3)" and so on that an import
/// tries.
const MAX_NAME_TRIES: usize = 1_000;

/// What tells whether two templates are the same.
struct TemplateContent {
    /// Its permanent key; may be empty in a backup.
    key: String,
    /// The subject.
    subject: String,
    /// The text.
    markdown: String,
    /// Its files, in order.
    files: Vec<KnownFile>,
}

/// What is known about a file of a template.
struct KnownFile {
    /// Its name, as [`clean_name`] leaves it.
    name: String,
    /// The hash of its bytes, hex, if known: a backup may name it for bytes
    /// it lacks.
    hash: Option<String>,
    /// Whether the bytes are there.
    present: bool,
    /// Its key; may be empty in a backup.
    key: String,
}

impl KnownFile {
    /// Whether this file of a backup can be the one at the same place in a
    /// template of the store.
    ///
    /// Input: the store's. The names have to be the same, and the hashes
    /// where both are known. One the store has no bytes for is the same only
    /// if the backup has none either.
    fn may_be(&self, there: &Self) -> bool {
        self.name == there.name
            && match (&self.hash, &there.hash) {
                (Some(hash), Some(hash_there)) => hash == hash_there,
                (Some(_), None) => !self.present,
                (None, Some(_) | None) => true,
            }
    }

    /// Whether the store has the bytes of this file of a backup for certain.
    ///
    /// Input: the store's file at the same place. Without a hash only the key
    /// tells, which never names other bytes.
    fn is_held_by(&self, there: &Self) -> bool {
        there.present
            && match &self.hash {
                Some(_) => self.hash == there.hash,
                None => !self.key.is_empty() && self.key == there.key,
            }
    }
}

impl TemplateContent {
    /// Compare a template of a backup with one of the store.
    ///
    /// Input: the store's. The same are two with the same subject, text and
    /// files, in order ([`KnownFile::may_be`]), except that the store may have
    /// nothing of a file whose bytes the backup lacks: one put back from
    /// such a backup has only the files that were in it. A file of the store
    /// counts by its name also when its bytes are gone. Returns the positions
    /// of the files that the backup lacks and the store does not have for
    /// certain, as few as possible, or `None` when the templates are
    /// different.
    fn same_as(&self, there: &Self) -> Option<Vec<usize>> {
        if (&self.subject, &self.markdown) != (&there.subject, &there.markdown) {
            return None;
        }
        let (files, stored) = (&self.files, &there.files);
        if stored.len() > files.len() {
            return None;
        }
        // For the files from each position on, against the store's from each
        // position on: how many are lost, if they can be the same.
        let mut losses = vec![vec![None; stored.len() + 1]; files.len() + 1];
        losses[files.len()][stored.len()] = Some(0_usize);
        let held = |at: usize, to: usize| files[at].present || files[at].is_held_by(&stored[to]);
        let paired = |losses: &[Vec<Option<usize>>], at: usize, to: usize| {
            let rest = if files[at].may_be(stored.get(to)?) { losses[at + 1][to + 1]? } else { return None };
            Some(rest + usize::from(!held(at, to)))
        };
        for at in (0..files.len()).rev() {
            for to in 0..=stored.len() {
                let skipped = if files[at].present { None } else { losses[at + 1][to].map(|rest| rest + 1) };
                losses[at][to] = [paired(&losses, at, to), skipped].into_iter().flatten().min();
            }
        }
        losses[0][0]?;
        let (mut lost, mut to) = (Vec::new(), 0);
        for at in 0..files.len() {
            let is_paired = paired(&losses, at, to).is_some_and(|count| Some(count) == losses[at][to]);
            if !is_paired || !held(at, to) {
                lost.push(at);
            }
            to += usize::from(is_paired);
        }
        Some(lost)
    }

    /// The positions of the files whose bytes are not there.
    fn lacking(&self) -> Vec<usize> {
        (0..self.files.len()).filter(|at| !self.files[*at].present).collect()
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
    /// Add the templates. One that is there already is left alone; one with
    /// the name of another gets a number after its name. In either case the
    /// files that are in neither place count as missing. In a recovery only the
    /// permanent key says that a template is there: the user may have several
    /// that are equal. For a file the user chose the content does ([`place`]).
    pub(super) fn templates(&mut self, templates: &[TemplateData]) -> std::result::Result<(), BackupError> {
        let mut known = self.known_templates()?;
        for template in templates {
            let has = |file: &&TemplateFileData| self.files.contains(&file.file);
            let files: Vec<&TemplateFileData> = template.files.iter().filter(has).collect();
            let named = template.files.iter().map(|file| KnownFile {
                name: clean_name(&file.filename),
                hash: (!file.is_missing()).then(|| file.file.clone()),
                present: has(&file),
                key: file.key.clone(),
            });
            let mut content = TemplateContent {
                key: template.key.clone(),
                subject: template.subject.clone(),
                markdown: template.markdown.clone(),
                files: named.collect(),
            };
            let lost = |file: &TemplateFileData| LostFile::TemplateFile {
                template: template.name.clone(),
                filename: file.filename.clone(),
            };
            let all_missing = content.lacking();
            let (new, missing): (_, Vec<usize>) = match self.place(&template.name, &content, &known) {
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
            // One from somewhere else is a template of its own.
            let permanent = match self.origin {
                Origin::Own => Some(template.key.as_str()),
                Origin::ChosenFile => None,
            };
            let id = insert_template(self.tx, &name, &template.subject, &template.markdown, permanent)?;
            let mut size = 0;
            let mut stored = Vec::new();
            for file in files {
                let Some(hash) = message_file(&file.file) else { continue };
                let bytes = self.store.blobs.get(&hash)?;
                size += bytes.len() as u64;
                if size > TEMPLATE_FILES_LIMIT {
                    // More than a template may have; no backup of Rimu's does.
                    self.lose(&file.file, lost(file));
                    continue;
                }
                stored.push(self.store_file(file, &bytes)?);
            }
            insert_files(self.tx, id, &stored)?;
            // Only these files are in the store now.
            content.files.retain(|file| file.present);
            known.insert(key, content);
            self.report.added.templates += 1;
        }
        Ok(())
    }

    /// Find out where a template goes, by where the backup is from.
    ///
    /// Inputs: its name, its content and the store's templates by name key.
    fn place(&self, name: &str, content: &TemplateContent, known: &HashMap<String, TemplateContent>) -> Place {
        match self.origin {
            Origin::Own => match known.values().find(|there| !content.key.is_empty() && there.key == content.key) {
                Some(there) => Place::There { lacking: content.same_as(there).unwrap_or_else(|| content.lacking()) },
                None => free_name(name, known, usize::MAX),
            },
            Origin::ChosenFile => place(name, content, known),
        }
    }

    /// Write a template's file.
    ///
    /// Inputs: the file as the backup has it, and its bytes. From a backup of
    /// Rimu's own it keeps its key, also when other templates have the same
    /// one: the same backup can then give the file back to each of them
    /// again, should it go missing before the next backup. Otherwise it gets a
    /// new key. Returns the record for its row.
    fn store_file(&self, file: &TemplateFileData, bytes: &[u8]) -> Result<TemplateFile> {
        let stored = match self.origin {
            Origin::Own => self.store.store_template_file_as(&file.key, &file.filename, &file.mime, bytes)?,
            Origin::ChosenFile => None,
        };
        match stored {
            Some(stored) => Ok(stored),
            None => self.store.store_template_file(&file.filename, &file.mime, bytes),
        }
    }

    /// The store's templates by name key.
    fn known_templates(&self) -> Result<HashMap<String, TemplateContent>> {
        let mut stmt = self.tx.prepare("SELECT id, name_key, subject, markdown, key FROM template")?;
        let rows = stmt
            .query_map([], |row| {
                Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?, [row.get(2)?, row.get(3)?, row.get(4)?]))
            })?
            .collect::<rusqlite::Result<Vec<(i64, String, [String; 3])>>>()?;
        let mut keys =
            self.tx.prepare("SELECT filename, key FROM template_file WHERE template_id = ?1 ORDER BY position, id")?;
        let mut known = HashMap::new();
        for (id, name_key, [subject, markdown, key]) in rows {
            let files = keys
                .query_map([id], |row| Ok((row.get(0)?, row.get(1)?)))?
                .collect::<rusqlite::Result<Vec<(String, String)>>>()?;
            let path = |key: &str| crate::templates::file_path(&self.store.template_files, key);
            let hash = |key: &str| super::super::snapshot::hash_file(&path(key)?);
            let files = files.into_iter().map(|(name, key)| {
                let hash = hash(&key);
                KnownFile { name: clean_name(&name), present: hash.is_some(), hash, key }
            });
            let files = files.collect();
            known.insert(name_key, TemplateContent { key, subject, markdown, files });
        }
        Ok(known)
    }
}

/// Find a template of an import in the store, or a name for it that no other
/// has.
///
/// Inputs: its name, its content and the store's templates by name key. It
/// is looked for, and named, under its own name and with "(2)", "(3)" and so
/// on after it. Of several that it can be, it is the first with all files, or
/// else the first of those that lack the fewest. Returns where it goes.
fn place(name: &str, content: &TemplateContent, known: &HashMap<String, TemplateContent>) -> Place {
    let mut found: Option<Vec<usize>> = None;
    for (_, key) in numbered(name).take(MAX_NAME_TRIES) {
        let Some(lacking) = known.get(&key).and_then(|there| content.same_as(there)) else { continue };
        if lacking.is_empty() {
            return Place::There { lacking };
        }
        if found.as_ref().is_none_or(|best| lacking.len() < best.len()) {
            found = Some(lacking);
        }
    }
    match found {
        Some(lacking) => Place::There { lacking },
        None => free_name(name, known, MAX_NAME_TRIES),
    }
}

/// The first of the names a template may get that no other has.
///
/// Inputs: its own name, the store's templates by name key and how many names
/// to try. Returns the place under that name.
fn free_name(name: &str, known: &HashMap<String, TemplateContent>, tries: usize) -> Place {
    match numbered(name).take(tries).find(|(_, key)| !known.contains_key(key)) {
        Some((name, key)) => Place::New { name, key },
        None => Place::NoName,
    }
}

/// The names a template may get, each with its name key: its own, then with
/// "(2)", "(3)" and so on after it. Input: its own.
fn numbered(name: &str) -> impl Iterator<Item = (String, String)> + '_ {
    (1_usize..).map(move |number| {
        let name = if number == 1 { name.to_string() } else { format!("{name} ({number})") };
        let key = crate::templates::name_key(&name);
        (name, key)
    })
}
