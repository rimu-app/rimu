//! What a backup leaves out, and what could not be put back because of it.
//!
//! A file of a draft, a template or the outbox may be missing from a backup:
//! it was gone from this Mac or past a limit of the format when the backup
//! was made. The backup says how many files it lacks and why
//! ([`OmittedFiles`]); only the export that made it also gives their names
//! ([`OmittedFile`]). Putting it back then loses the parts that need them
//! ([`LostFile`]): a draft and a template come back without the file, a
//! message of the outbox does not come back at all.

use std::collections::{BTreeSet, HashMap};

use rusqlite::params;
use serde::{Deserialize, Serialize};

use super::data::LocalData;
use super::hex;
use crate::db::Store;
use crate::error::Result;

/// How many files were left out of a backup, by reason.
///
/// All zero in a backup of a version that did not note the reasons, although
/// files may be missing from it.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct OmittedFiles {
    /// Larger than one file in a backup may be.
    pub too_large: u32,
    /// Did not fit in what the files may have together.
    pub over_total: u32,
    /// More files than a backup may have.
    pub over_count: u32,
    /// Gone from this Mac, or its content could not be read or was changed.
    pub unreadable: u32,
}

/// Why a file was left out of a backup.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum OmissionReason {
    /// Larger than one file in a backup may be.
    TooLarge,
    /// Did not fit in what the files may have together.
    OverTotal,
    /// More files than a backup may have.
    OverCount,
    /// Gone from this Mac, or its content could not be read or was changed.
    Unreadable,
}

/// A file left out of the backup just made.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OmittedFile {
    /// What the user knows it by: the filename of a draft's or template's
    /// file, the subject (which may be empty) of a message of the outbox.
    pub name: String,
    /// Why it was left out.
    pub reason: OmissionReason,
}

impl OmittedFile {
    /// Name the files left out of a backup.
    ///
    /// Inputs: the data the backup was made of, and the files left out, by
    /// hash (hex). Returns them in the order the data names them, each once.
    pub(super) fn named(data: &LocalData, left_out: &HashMap<String, OmissionReason>) -> Vec<Self> {
        let files = data.named_files().into_iter();
        files.filter_map(|(hash, name)| Some(Self { name: name.into(), reason: *left_out.get(hash)? })).collect()
    }
}

impl OmittedFiles {
    /// Count a file.
    ///
    /// Input: why it was left out.
    pub(super) fn add(&mut self, reason: OmissionReason) {
        match reason {
            OmissionReason::TooLarge => self.too_large += 1,
            OmissionReason::OverTotal => self.over_total += 1,
            OmissionReason::OverCount => self.over_count += 1,
            OmissionReason::Unreadable => self.unreadable += 1,
        }
    }

    /// Whether no file was left out for a known reason.
    pub(super) fn is_none(&self) -> bool {
        *self == Self::default()
    }
}

/// Something that is not put back, or not whole, for want of its file.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum LostFile {
    /// A draft without one of its files.
    DraftAttachment {
        /// The draft's `Message-ID`, or its subject when it has none.
        draft: String,
        /// The file's name.
        filename: String,
        /// The hash of its content, hex.
        file: String,
    },
    /// A message of the outbox. There is nothing of it but its file.
    OutgoingMessage {
        /// The hash of the raw message, hex.
        file: String,
    },
    /// A template without one of its files.
    TemplateFile {
        /// The template's name.
        template: String,
        /// The file's name.
        filename: String,
    },
}

/// How many things are not whole for want of their file.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct LostParts {
    /// Files of drafts; the drafts are there without them.
    pub draft_attachments: usize,
    /// Messages of the outbox, which are gone altogether.
    pub outgoing_messages: usize,
    /// Files of templates; the templates are there without them.
    pub template_files: usize,
}

impl LostParts {
    /// Count what was lost, by kind.
    ///
    /// Input: the lost files. Returns the numbers.
    pub fn of(lost: &BTreeSet<LostFile>) -> Self {
        let mut parts = Self::default();
        for file in lost {
            match file {
                LostFile::DraftAttachment { .. } => parts.draft_attachments += 1,
                LostFile::OutgoingMessage { .. } => parts.outgoing_messages += 1,
                LostFile::TemplateFile { .. } => parts.template_files += 1,
            }
        }
        parts
    }

    /// Count what of a backup's data has no file in the backup.
    ///
    /// Inputs: the data and whether the backup has the file with a hash
    /// (hex). Returns the numbers.
    pub(super) fn missing_from(data: &LocalData, has: impl Fn(&str) -> bool) -> Self {
        let drafts = data.accounts.iter().flat_map(|account| &account.drafts);
        let outbox = data.accounts.iter().flat_map(|account| &account.outbox);
        let templates = data.templates.iter().flat_map(|template| &template.files);
        Self {
            draft_attachments: drafts.flat_map(|draft| &draft.attachments).filter(|file| !has(&file.file)).count(),
            outgoing_messages: outbox.filter(|message| !has(&message.file)).count(),
            template_files: templates.filter(|file| !has(&file.file)).count(),
        }
    }
}

impl Store {
    /// What of the files lost by several restores is still missing.
    ///
    /// Input: what each of them lost, together. A recovery puts in the data
    /// of the damaged database and then that of a backup, which may have a
    /// file the first lacked. Returns the drafts' files and messages of the
    /// outbox that no row names now, and all files of templates: a template
    /// put back a second time gets another name.
    pub(super) fn still_lost(&self, lost: BTreeSet<LostFile>) -> Result<BTreeSet<LostFile>> {
        self.read(|conn| {
            let mut still = BTreeSet::new();
            for item in lost {
                let found = match &item {
                    LostFile::DraftAttachment { draft, filename, file } => conn.query_row(
                        "SELECT EXISTS (SELECT 1 FROM draft_attachment a JOIN draft d ON d.id = a.draft_id
                                        WHERE a.content_hash = ?1 AND a.filename = ?2
                                          AND (d.message_id = ?3 OR d.subject = ?3))",
                        params![hex::decode(file), filename, draft],
                        |row| row.get(0),
                    )?,
                    LostFile::OutgoingMessage { file } => conn.query_row(
                        "SELECT EXISTS (SELECT 1 FROM outbox WHERE content_hash = ?1)",
                        [hex::decode(file)],
                        |row| row.get(0),
                    )?,
                    LostFile::TemplateFile { .. } => false,
                };
                if !found {
                    still.insert(item);
                }
            }
            Ok(still)
        })
    }
}
