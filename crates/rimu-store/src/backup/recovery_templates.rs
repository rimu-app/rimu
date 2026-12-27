//! Putting the two tables of templates together when one of them is damaged.
//!
//! A template has a random key that never changes. Its row has it, so has
//! each row of its files, and so does the backup: whichever table is left
//! says which template is meant. A template's own row lists its files too, so
//! one that was read has its files, and a backup only gives their bytes. A
//! file never goes into another template, or into one it was taken out of,
//! from where it might be sent to somebody it is not for.
//!
//! A database that was damaged before there were such lists tells less. Its
//! row does not say when a template was saved, so nobody can tell whether it
//! still had the files of the backup: they are told as lost. The same goes
//! without the list of templates in a backup or a database from before the
//! keys, but for a template with exactly the files that are left.

use std::collections::BTreeSet;
use std::path::Path;

use super::data::{LocalData, TemplateData, TemplateFileData};
use super::omissions::{LostFile, LostFiles};
use super::snapshot::{hash_file, tables};
use crate::templates::{file_path, name_key};

#[cfg(test)]
#[path = "recovery_rounds_tests.rs"]
mod rounds_tests;
#[cfg(test)]
#[path = "recovery_template_tests.rs"]
mod tests;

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
/// keys of those the user removed; and the tables that could not be read
/// whole. The templates to add are left in the second, with their files.
/// Returns the files that are lost. Nothing changes when both tables were
/// read whole.
pub(super) fn settle(
    salvaged: &LocalData,
    backup: Option<&mut LocalData>,
    (unread, removed): (&[TemplateData], &BTreeSet<String>),
    incomplete: &BTreeSet<String>,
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
    let read = &salvaged.templates;
    if read.iter().chain(unread).chain(known.iter()).all(|template| !template.key.is_empty()) {
        settle_by_key(read, known, unread, removed, damage)
    } else {
        settle_without_keys(read, known, unread, damage)
    }
}

/// Settle templates that all have their key.
///
/// Inputs: the templates that were read, those of the backup, those of which
/// only the files were read, the keys of the removed ones and what is
/// damaged. One that was read stays as it is. One that was not is left in the
/// backup, unless it is known to be removed, with the files listed for it.
/// Returns the files of templates that the backup does not have, and those of
/// the backup that a template may still have had ([`unsure`]).
fn settle_by_key(
    read: &[TemplateData],
    known: &mut Vec<TemplateData>,
    unread: &[TemplateData],
    removed: &BTreeSet<String>,
    damage: Damage,
) -> LostFiles {
    let nobodys = unread.iter().filter(|listed| !known.iter().any(|old| old.key == listed.key));
    let mut nobodys: LostFiles = nobodys.flat_map(|listed| listed.files.iter().map(|file| lost("", file))).collect();
    known.retain_mut(|old| {
        if let Some(there) = read.iter().find(|there| there.key == old.key) {
            unsure(there, old, damage).for_each(|file| nobodys.add(lost(&there.name, file)));
            return false;
        }
        if !damage.of_templates() || removed.contains(&old.key) {
            return false;
        }
        let listed = unread.iter().find(|listed| listed.key == old.key).map_or(&[][..], |listed| &listed.files);
        old.files = if damage.of_files() { joined(&old.files, listed) } else { as_listed(listed, &old.files) };
        true
    });
    nobodys
}

/// The files of a template in the backup of which nobody knows whether it
/// still had them.
///
/// Inputs: the template as it was read, the same one of the backup and what is
/// damaged. Returns those that were not read, or none where the template lists
/// its files or all of them were read.
fn unsure<'a>(
    there: &'a TemplateData,
    old: &'a TemplateData,
    damage: Damage,
) -> impl Iterator<Item = &'a TemplateFileData> {
    let is_unsure = damage.of_files() && !there.has_file_list;
    old.files.iter().filter(move |file| is_unsure && !has(there, file))
}

/// Settle templates of which some have no key.
///
/// Inputs: the templates that were read, those of the backup, those of which
/// only the files were read and what is damaged. Two are the same when name,
/// subject and text agree. Then:
///
/// - a template that was read stays as it is;
/// - one that was not read comes back, for nobody knows whether it was
///   removed. With the list of files whole it has those listed for a template
///   with exactly its files, if they tell it from every other, and otherwise
///   none.
///
/// Returns the files that are nobody's, and those of the backup that a
/// template may still have had ([`unsure`]). The files of a template that is known
/// to be removed are not among them: each one that is left is another one.
fn settle_without_keys(
    read: &[TemplateData],
    known: &mut Vec<TemplateData>,
    unread: &[TemplateData],
    damage: Damage,
) -> LostFiles {
    let all = known.clone();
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
    // One that lists its files has none that it does not list.
    let all_found = read.iter().all(|there| there.has_file_list || all.iter().any(|old| same(there, old)));
    let mut nobodys = LostFiles::default();
    known.retain_mut(|old| {
        let Some(there) = read.iter().find(|there| same(there, old)) else {
            if !damage.of_templates() && !all_found {
                old.files.iter().for_each(|file| nobodys.add(lost(&old.name, file)));
            }
            return damage.of_templates();
        };
        unsure(there, old, damage).for_each(|file| nobodys.add(lost(&old.name, file)));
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
pub(super) fn lost(template: &str, file: &TemplateFileData) -> LostFile {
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
