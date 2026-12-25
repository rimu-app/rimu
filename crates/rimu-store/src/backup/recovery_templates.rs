//! Putting the two tables of templates together when one of them is damaged.
//!
//! A template has a random key that never changes. Its row has it, so has
//! each row of its files, and so does the backup: whichever table is left
//! says which template is meant. A file never goes into another
//! template, from where it might be sent to somebody it is not for.
//!
//! A backup or a database from before these keys tells much less. There a
//! file goes back only where all that is known agrees and nothing else
//! explains it, and every other file is told as lost.

use std::collections::BTreeSet;
use std::path::Path;

use super::data::{LocalData, TemplateData, TemplateFileData};
use super::omissions::{LostFile, LostFiles};
use super::snapshot::{hash_file, tables};
use crate::templates::{file_path, name_key};

#[cfg(test)]
#[path = "recovery_template_tests.rs"]
mod tests;
#[cfg(test)]
#[path = "recovery_rounds_tests.rs"]
mod rounds_tests;

/// Which of the two tables could not be read whole; at least one of them.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Damage {
    /// The list of templates.
    Templates,
    /// The list of their files.
    Files,
    /// Both.
    Both,
}

impl Damage {
    /// Whether some templates may not have been read.
    fn of_templates(self) -> bool {
        match self {
            Damage::Templates | Damage::Both => true,
            Damage::Files => false,
        }
    }

    /// Whether some files may not have been read.
    fn of_files(self) -> bool {
        match self {
            Damage::Files | Damage::Both => true,
            Damage::Templates => false,
        }
    }
}

/// Settle which templates and files there are, before anything is put back.
///
/// Inputs: the data read from the damaged database, that of the backup if
/// there is one; the templates of which only the files were read, and the
/// keys of those the user removed; the tables that could not be read whole
/// and the directory of template files. Files are given to the templates of
/// the first, and the templates to add are left in the second. Returns the
/// files that are lost. Nothing changes when both tables were read whole.
pub(super) fn settle(
    salvaged: &mut LocalData,
    backup: Option<&mut LocalData>,
    (unread, removed): (&[TemplateData], &BTreeSet<String>),
    incomplete: &BTreeSet<String>,
    directory: &Path,
) -> LostFiles {
    let damaged = |table: &super::raw_table::Table| incomplete.contains(table.name);
    let damage = match (damaged(&tables::TEMPLATE), damaged(&tables::TEMPLATE_FILE)) {
        (true, true) => Damage::Both,
        (true, false) => Damage::Templates,
        (false, true) => Damage::Files,
        (false, false) => return LostFiles::default(),
    };
    let mut none = Vec::new();
    let known = backup.map_or(&mut none, |backup| &mut backup.templates);
    let read = &mut salvaged.templates;
    if read.iter().chain(unread).chain(known.iter()).all(|template| !template.key.is_empty()) {
        settle_by_key(read, known, unread, removed, damage)
    } else {
        settle_without_keys(read, known, unread, damage, directory)
    }
}

/// Settle templates that all have their key.
///
/// Inputs: the templates that were read, those of the backup, those of which
/// only the files were read, the keys of the removed ones and what is
/// damaged. One that was read gets the files the backup has for it, if some
/// may not have been read. One that was not is left in the backup, unless it
/// is known to be removed, with the files listed for it. Returns the files
/// of templates that the backup does not have.
fn settle_by_key(
    read: &mut [TemplateData],
    known: &mut Vec<TemplateData>,
    unread: &[TemplateData],
    removed: &BTreeSet<String>,
    damage: Damage,
) -> LostFiles {
    let nobodys = unread.iter().filter(|listed| !known.iter().any(|old| old.key == listed.key));
    let lost = nobodys.flat_map(|listed| listed.files.iter().map(|file| lost("", file))).collect();
    known.retain_mut(|old| {
        if let Some(there) = read.iter_mut().find(|there| there.key == old.key) {
            if damage.of_files() {
                there.files = joined(&old.files, &there.files);
            }
            return false;
        }
        if !damage.of_templates() || removed.contains(&old.key) {
            return false;
        }
        let listed = unread.iter().find(|listed| listed.key == old.key).map_or(&[][..], |listed| &listed.files);
        old.files = if damage.of_files() { joined(&old.files, listed) } else { as_listed(listed, &old.files) };
        true
    });
    lost
}

/// Settle templates of which some have no key.
///
/// Inputs: the templates that were read, those of the backup, those of which
/// only the files were read, what is damaged and the directory of template
/// files. Two are the same when name, subject and text agree. Then:
///
/// - a template that was read gets the files of the same one of the backup if
///   every one of them is still on this Mac, no other template of the backup
///   has it, and none is listed that the backup does not have;
/// - one that was not read comes back, for nobody knows whether it was
///   removed. With the list of files whole it has those listed for a template
///   with exactly its files, if they tell it from every other, and otherwise
///   none.
///
/// Returns the files that are nobody's. The files of a template that is known
/// to be removed are not among them: each one that is left is another one.
fn settle_without_keys(
    read: &mut [TemplateData],
    known: &mut Vec<TemplateData>,
    unread: &[TemplateData],
    damage: Damage,
    directory: &Path,
) -> LostFiles {
    let all = known.clone();
    let owners = |file: &TemplateFileData| all.iter().filter(|old| has(old, file)).count();
    let told = |file: &TemplateFileData| {
        let mut named = all.iter().filter(|old| has(old, file));
        match (named.next(), named.next()) {
            (Some(only), None) => lost(&only.name, file),
            (None, _) | (Some(_), Some(_)) => lost("", file),
        }
    };
    let same = |a: &TemplateData, b: &TemplateData| {
        (name_key(&a.name), &a.subject, &a.markdown) == (name_key(&b.name), &b.subject, &b.markdown)
    };
    let all_found = read.iter().all(|there| all.iter().any(|old| same(there, old)));
    let mut nobodys = LostFiles::default();
    known.retain_mut(|old| {
        let Some(there) = read.iter_mut().find(|there| same(there, old)) else {
            if !damage.of_templates() && !all_found {
                old.files.iter().for_each(|file| nobodys.add(lost(&old.name, file)));
            }
            return damage.of_templates();
        };
        if damage.of_files() {
            let is_here = |file: &TemplateFileData| owners(file) == 1 && hash_on_disk(directory, file).is_some();
            if old.files.iter().all(is_here) && there.files.iter().all(|file| has(old, file)) {
                there.files = joined(&old.files, &there.files);
            } else {
                let absent = old.files.iter().filter(|file| !has(there, file));
                absent.for_each(|file| nobodys.add(lost(&old.name, file)));
            }
        }
        false
    });
    if damage.of_files() {
        // Those of the backup come back as they were in it.
        let files = unread.iter().flat_map(|listed| &listed.files);
        files.filter(|file| !known.iter().any(|old| has(old, file))).for_each(|file| nobodys.add(told(file)));
        return nobodys;
    }
    let mut left: Vec<&TemplateData> = unread.iter().collect();
    for old in known.iter_mut() {
        let files = std::mem::take(&mut old.files);
        // Several may have the same files. If there are as many lists as
        // templates, all of them are there, and any list is as good.
        let related = |template: &&TemplateData| files.iter().any(|file| has(template, file));
        let of_backup: Vec<&TemplateData> = all.iter().filter(related).collect();
        let listed: Vec<&TemplateData> = unread.iter().filter(related).collect();
        let alike = |template: &&TemplateData| same_files(&template.files, &files);
        if of_backup.len() != listed.len() || !of_backup.iter().all(alike) || !listed.iter().all(alike) {
            continue;
        }
        if let Some(at) = left.iter().position(alike) {
            old.files = as_listed(&left.remove(at).files, &files);
        }
    }
    left.iter().flat_map(|listed| &listed.files).for_each(|file| nobodys.add(told(file)));
    nobodys
}

/// The files of a template of which some may not have been read.
///
/// Inputs: those the backup has and those that were read. Returns the first,
/// then those of the second that the backup does not know.
fn joined(old: &[TemplateFileData], read: &[TemplateFileData]) -> Vec<TemplateFileData> {
    let new = read.iter().filter(|file| !old.iter().any(|known| is_same(known, file)));
    old.iter().chain(new).cloned().collect()
}

/// The files of a template that were all read.
///
/// Inputs: these and those the backup has. Returns the first. The backup may
/// know what the bytes of a file were that is gone or damaged here.
fn as_listed(read: &[TemplateFileData], old: &[TemplateFileData]) -> Vec<TemplateFileData> {
    let files = read.iter().map(|file| {
        let known = old.iter().find(|known| is_same(known, file) && !known.is_missing());
        TemplateFileData { file: known.unwrap_or(file).file.clone(), ..file.clone() }
    });
    files.collect()
}

/// Whether a template has a file.
fn has(template: &TemplateData, file: &TemplateFileData) -> bool {
    template.files.iter().any(|one| is_same(one, file))
}

/// Whether two lists have the same files in the same order.
fn same_files(a: &[TemplateFileData], b: &[TemplateFileData]) -> bool {
    a.len() == b.len() && a.iter().zip(b).all(|(a, b)| is_same(a, b))
}

/// Whether two records are of one file: by the key, which never names other
/// bytes, or where one has none, by the hash.
fn is_same(a: &TemplateFileData, b: &TemplateFileData) -> bool {
    if a.key.is_empty() || b.key.is_empty() {
        !a.is_missing() && a.file == b.file
    } else {
        a.key == b.key
    }
}

/// The loss of a file of a template.
fn lost(template: &str, file: &TemplateFileData) -> LostFile {
    LostFile::TemplateFile { template: template.to_string(), filename: file.filename.clone() }
}

/// Whether a file of the directory of template files has the bytes a record
/// names.
///
/// Inputs: the directory and the record. Returns their hash (hex), also when
/// the record does not know it, or `None` when the file is gone, cannot be
/// read or has other bytes.
pub(super) fn hash_on_disk(directory: &Path, file: &TemplateFileData) -> Option<String> {
    let hash = hash_file(&file_path(directory, &file.key)?)?;
    (file.is_missing() || file.file == hash).then_some(hash)
}
