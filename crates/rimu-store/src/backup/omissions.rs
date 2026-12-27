//! What a backup leaves out, and what could not be put back because of it.
//!
//! A file of a draft, a template or the outbox may be missing from a backup:
//! it was gone from this Mac or past a limit of the format when the backup
//! was made. The backup says how many files it lacks and why
//! ([`OmittedFiles`]); only the export that made it also gives their names
//! ([`OmittedFile`]). Putting it back then loses the parts that need them
//! ([`LostFile`]): a draft and a template come back without the file, a
//! message of the outbox does not come back at all. A message that is there
//! but not the original of a picture it has smaller is whole: it is sent as
//! it was to be. If a recovery makes a draft of it, that lacks a file.

use std::collections::{BTreeMap, HashMap};

use rusqlite::params;
use serde::{Deserialize, Serialize};

use super::data::LocalData;
use super::hex;
use crate::db::Store;
use crate::drafts::DraftId;
use crate::error::Result;
use crate::types::AccountId;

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
    /// file or of the original of a picture that is sent smaller, the subject (which may be empty) of a message of the outbox.
    pub name: String,
    /// Why it was left out.
    pub reason: OmissionReason,
    /// What it belongs to: the subject (which may be empty) of a draft or
    /// of the message with such a picture, or the name of a template. Empty
    /// for a message of the outbox.
    pub owner: String,
}

impl OmittedFile {
    /// Name the files left out of a backup.
    ///
    /// Inputs: the data the backup was made of, and the files left out, by
    /// hash (hex). Returns them in the order the data names them, one for
    /// each use: two templates may lack the same file, or files of one name.
    pub(super) fn named(data: &LocalData, left_out: &HashMap<String, OmissionReason>) -> Vec<Self> {
        let named = data.named_files().into_iter().filter_map(|file| {
            Some(Self { name: file.name.into(), reason: *left_out.get(file.hash)?, owner: file.owner.into() })
        });
        named.collect()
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
///
/// Known by where it is, not by its file: two accounts may have queued the
/// same bytes, and two drafts may have the same file. It names accounts and
/// drafts by their ids in the store that was restored into, so no address
/// or subject is in it.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum LostFile {
    /// A draft without one of its files.
    DraftAttachment {
        /// The draft, as it was put back, in an account or without one;
        /// `None` when nobody can tell which draft had the file.
        draft: Option<DraftId>,
        /// The file's name.
        filename: String,
        /// The hash of its content, hex.
        file: String,
    },
    /// A message of the outbox. There is nothing of it but its file.
    OutgoingMessage {
        /// The account that queued it.
        account: AccountId,
        /// When it was queued, Unix seconds.
        queued_at: i64,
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

/// What was lost, each with how many times: a draft may have had one file
/// twice, and one message may have been queued twice in a second.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LostFiles(BTreeMap<LostFile, usize>);

impl LostFiles {
    /// Note one more thing that one restore lost.
    pub(super) fn add(&mut self, lost: LostFile) {
        *self.0.entry(lost).or_default() += 1;
    }

    /// Add what another restore into the same store lost.
    ///
    /// Input: its losses. What both lost is the same thing and counts once.
    pub(super) fn join(&mut self, other: &Self) {
        for (lost, times) in &other.0 {
            let known = self.0.entry(lost.clone()).or_default();
            *known = (*known).max(*times);
        }
    }

    /// Whether nothing was lost.
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
}

impl FromIterator<LostFile> for LostFiles {
    /// Collect what one restore lost.
    fn from_iter<I: IntoIterator<Item = LostFile>>(all: I) -> Self {
        let mut lost = Self::default();
        all.into_iter().for_each(|file| lost.add(file));
        lost
    }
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
    pub fn of(lost: &LostFiles) -> Self {
        let mut parts = Self::default();
        for (file, times) in &lost.0 {
            match file {
                LostFile::DraftAttachment { .. } => parts.draft_attachments += times,
                LostFile::OutgoingMessage { .. } => parts.outgoing_messages += times,
                LostFile::TemplateFile { .. } => parts.template_files += times,
            }
        }
        parts
    }

    /// Count what of a backup's data has no file in the backup.
    ///
    /// Inputs: the data and whether the backup has the file with a hash
    /// (hex). Returns the numbers.
    pub(super) fn missing_from(data: &LocalData, has: impl Fn(&str) -> bool) -> Self {
        let outbox = data.accounts.iter().flat_map(|account| &account.outbox);
        let templates = data.templates.iter().flat_map(|template| &template.files);
        Self {
            draft_attachments: data
                .all_drafts()
                .flat_map(|draft| &draft.attachments)
                .filter(|file| !has(&file.file))
                .count(),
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
    /// file the first lacked. Returns the drafts' files that the same draft
    /// has not got now, the messages that the outbox of the same account
    /// does not have (as a restore looks for them, by their bytes), and all
    /// files of templates: a template put back a second time gets another
    /// name.
    pub(super) fn still_lost(&self, lost: LostFiles) -> Result<LostFiles> {
        self.read(|conn| {
            let mut still = BTreeMap::new();
            for (item, times) in lost.0 {
                let found = match &item {
                    LostFile::DraftAttachment { draft, filename, file } => conn.query_row(
                        "SELECT EXISTS (SELECT 1 FROM draft_attachment
                                        WHERE draft_id = ?1 AND content_hash = ?2 AND filename = ?3)
                             OR EXISTS (SELECT 1 FROM left_draft_attachment
                                        WHERE draft_id = ?1 AND content_hash = ?2 AND filename = ?3)",
                        params![draft.map(|draft| draft.0), hex::decode(file), filename],
                        |row| row.get(0),
                    )?,
                    LostFile::OutgoingMessage { account, queued_at: _, file } => conn.query_row(
                        "SELECT EXISTS (SELECT 1 FROM outbox WHERE account_id = ?1 AND content_hash = ?2)",
                        params![account.0, hex::decode(file)],
                        |row| row.get(0),
                    )?,
                    LostFile::TemplateFile { .. } => false,
                };
                if !found {
                    still.insert(item, times);
                }
            }
            Ok(LostFiles(still))
        })
    }
}
