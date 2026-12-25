//! Putting the two tables of templates together when one of them is damaged.
//!
//! The readable one decides what there is. With the list of templates whole,
//! the backup gives them their files back and adds no template. With the
//! list of files whole, the backup gives back those templates whose files
//! are listed, with the files as they are listed. A file goes only where it
//! clearly belongs: into another template it might be sent to somebody it is
//! not for. The others are told as lost.

use std::collections::{BTreeSet, HashSet};
use std::path::Path;

use super::data::{LocalData, TemplateData, TemplateFileData};
use super::omissions::{LostFile, LostFiles};
use super::snapshot::{hash_file, tables};
use crate::templates::{file_path, name_key};

/// Settle which templates and files there are, before anything is put back.
///
/// Inputs: the data read from the damaged database, that of the backup if
/// there is one, the files listed for templates whose own row was not read
/// (a list for each), the tables that could not be read whole and the
/// directory of template files. The templates to put back are left in the
/// first two. Returns the files that are lost. Nothing changes when both
/// tables are damaged, or neither.
pub(super) fn settle(
    salvaged: &mut LocalData,
    backup: Option<&mut LocalData>,
    strays: &[Vec<TemplateFileData>],
    incomplete: &BTreeSet<String>,
    directory: &Path,
) -> LostFiles {
    let damaged = |table: &super::raw_table::Table| incomplete.contains(table.name);
    let known = backup.map(|backup| &mut backup.templates);
    match (damaged(&tables::TEMPLATE), damaged(&tables::TEMPLATE_FILE)) {
        (false, true) => {
            known.map_or_else(LostFiles::default, |known| give_files_back(&mut salvaged.templates, known, directory))
        }
        (true, false) => {
            let mut none = Vec::new();
            give_templates_back(&salvaged.templates, known.unwrap_or(&mut none), strays, directory)
        }
        (true, true) | (false, false) => LostFiles::default(),
    }
}

/// Give the templates that are left the files the backup knows of.
///
/// Inputs: the templates, whose list was read whole; those of the backup,
/// which are taken out, as none is added; and the directory of template
/// files. Returns the files for which no template is clear. The files of a
/// deleted template are not among them; that it was deleted is certain when
/// every template that is left is another one of the backup's.
fn give_files_back(left: &mut [TemplateData], known: &mut Vec<TemplateData>, directory: &Path) -> LostFiles {
    let known = std::mem::take(known);
    let pairs = pair(left, &known, directory);
    for (at, of) in &pairs {
        // In the order of the backup, then those it does not know.
        let mut files = known[*of].files.clone();
        files.extend(left[*at].files.iter().filter(|file| !known[*of].files.iter().any(|old| is_same(old, file))).cloned());
        left[*at].files = files;
    }
    if pairs.len() == left.len() {
        return LostFiles::default();
    }
    let found: HashSet<usize> = pairs.into_iter().map(|(_, of)| of).collect();
    let unclear = known.iter().enumerate().filter(|(of, _)| !found.contains(of)).map(|(_, template)| template);
    unclear.flat_map(|template| template.files.iter().map(|file| lost(&template.name, file))).collect()
}

/// Find the templates that are left in the backup.
///
/// Inputs: the templates, those of the backup and the directory of template
/// files. The same are, in this order: two with a file in common; two of one
/// name, when the text is the same too or a file of the one in the backup is
/// still on this Mac; and the only two with the same text. Returns the
/// positions in both, none twice.
fn pair(left: &[TemplateData], known: &[TemplateData], directory: &Path) -> Vec<(usize, usize)> {
    let share = |a: &TemplateData, b: &TemplateData| a.files.iter().any(|file| b.files.iter().any(|old| is_same(old, file)));
    let same_text = |a: &TemplateData, b: &TemplateData| (&a.subject, &a.markdown) == (&b.subject, &b.markdown);
    let on_disk = |file: &TemplateFileData| file_path(directory, &file.key).is_some_and(|path| path.is_file());
    let same_name = |a: &TemplateData, b: &TemplateData| {
        name_key(&a.name) == name_key(&b.name) && (same_text(a, b) || b.files.iter().any(on_disk))
    };
    let only_text =
        |a: &TemplateData, b: &TemplateData| same_text(a, b) && !(a.subject.trim().is_empty() && a.markdown.trim().is_empty());
    let mut pairs = Vec::new();
    pair_by(left, known, &mut pairs, &share);
    pair_by(left, known, &mut pairs, &same_name);
    pair_by(left, known, &mut pairs, &only_text);
    pairs
}

/// Add the pairs one sign tells for certain.
///
/// Inputs: both lists, the pairs found so far and the sign. Two are a pair
/// when neither has the sign in common with any other that is not paired yet.
fn pair_by(
    left: &[TemplateData],
    known: &[TemplateData],
    pairs: &mut Vec<(usize, usize)>,
    sign: &dyn Fn(&TemplateData, &TemplateData) -> bool,
) {
    let taken: HashSet<usize> = pairs.iter().map(|(at, _)| *at).collect();
    let found: HashSet<usize> = pairs.iter().map(|(_, of)| *of).collect();
    let mut matches = Vec::new();
    for (at, template) in left.iter().enumerate().filter(|(at, _)| !taken.contains(at)) {
        let same = known.iter().enumerate().filter(|(of, old)| !found.contains(of) && sign(template, old));
        matches.extend(same.map(|(of, _)| (at, of)));
    }
    let only = |(at, of): &(usize, usize)| {
        matches.iter().filter(|(other_at, other_of)| other_at == at || other_of == of).count() == 1
    };
    pairs.extend(matches.iter().filter(|pair| only(pair)));
}

/// Leave in the backup the templates to add, each with the files it has.
///
/// Inputs: the templates that could be read, those of the backup, the
/// files listed for templates that could not be read, and the directory of
/// template files. One of the backup's is
/// added when such a list is clearly its own, and gets that list. One that
/// never had a file is left in: nothing tells whether it was deleted. The
/// others are taken out, as they are there under what was read, or were
/// deleted. Returns the files of lists that are nobody's.
fn give_templates_back(
    read: &[TemplateData],
    known: &mut Vec<TemplateData>,
    strays: &[Vec<TemplateFileData>],
    directory: &Path,
) -> LostFiles {
    let (with_files, mut add): (Vec<_>, Vec<_>) =
        std::mem::take(known).into_iter().partition(|template| !template.files.is_empty());
    let there: HashSet<usize> = pair(read, &with_files, directory).into_iter().map(|(_, of)| of).collect();
    let share = |list: &[TemplateFileData], old: &TemplateData| {
        list.iter().any(|file| old.files.iter().any(|known| is_same(known, file)))
    };
    let candidates: Vec<TemplateData> =
        with_files.into_iter().enumerate().filter(|(of, _)| !there.contains(of)).map(|(_, old)| old).collect();
    let unread: Vec<TemplateData> =
        strays.iter().map(|files| TemplateData { files: files.clone(), ..TemplateData::default() }).collect();
    let mut pairs = Vec::new();
    let same_files = |a: &TemplateData, b: &TemplateData| {
        a.files.len() == b.files.len() && a.files.iter().zip(&b.files).all(|(a, b)| is_same(a, b))
    };
    // Several may have the same files. As many lists as templates: all of
    // them are there, and it does not matter which list is whose.
    for (at, list) in unread.iter().enumerate() {
        let alike = |all: &[TemplateData]| -> Vec<usize> {
            all.iter().enumerate().filter(|(_, one)| same_files(one, list)).map(|(position, _)| position).collect()
        };
        let (lists, olds) = (alike(&unread), alike(&candidates));
        if lists.len() == olds.len() {
            pairs.extend(lists.into_iter().zip(olds).filter(|(position, _)| *position == at));
        }
    }
    pair_by(&unread, &candidates, &mut pairs, &|unread, old| share(&unread.files, old));
    let mut nobodys = LostFiles::default();
    for (at, list) in strays.iter().enumerate() {
        let Some((_, of)) = pairs.iter().find(|(stray, _)| *stray == at) else {
            list.iter().for_each(|file| nobodys.add(lost("", file)));
            continue;
        };
        let old = &candidates[*of];
        let files = list.iter().map(|file| {
            // The backup may know what the bytes of a file were that is gone or
            // damaged here.
            let known = old.files.iter().find(|known| is_same(known, file) && !known.is_missing());
            TemplateFileData { file: known.unwrap_or(file).file.clone(), ..file.clone() }
        });
        add.push(TemplateData { files: files.collect(), ..old.clone() });
    }
    *known = add;
    nobodys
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
