//! Which drafts of a backup a recovery takes, and which files it gives back.
//!
//! The list of drafts and that of their files are two tables, and either can
//! be damaged alone. A draft has a permanent key, in an account and without
//! one, in the database and in the backup: it says whether a draft of the
//! backup is still there, whatever was written in it since. Where the drafts
//! could be read, one that is not there was thrown away or sent, and stays away
//! with its files. Which files a draft has is also in its own row, so a draft
//! that was read has its files, and a backup only gives their bytes.
//!
//! A database that was damaged before there were such lists tells less. A
//! file of the backup goes back only into the same draft, by its key or
//! `Message-ID`, and if nothing was saved in it since. Any other is told as
//! lost: a file must not end up in a draft that did not have it, from where it
//! might be sent.

use std::collections::{BTreeSet, HashSet};

use super::data::{AttachmentData, DraftData, LocalData};
use super::omissions::{LostFile, LostFiles};
use super::restore::message_file;
use super::snapshot::tables;
use crate::blobs::BlobStore;

/// Where a draft is.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Home {
    /// In the account with this address ([`rimu_model::mailbox_key`]).
    Account(String),
    /// In no account.
    Nowhere,
}

/// Which of the drafts that were read one of the backup is, by its place.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Found {
    /// This one, by its key or `Message-ID`.
    Itself(usize),
    /// One of those with the same text in the same place, where nothing else
    /// tells them apart.
    Alike(usize),
}

/// A draft with where it is.
type Placed<D> = (Home, D);

/// Settle which drafts and files there are, before anything is put back.
///
/// Inputs: the data read from the damaged database, that of the backup with
/// the time it was made (Unix seconds), the tables that could not be read
/// whole and the message files. Files are given to the drafts of the first,
/// and only the drafts to add are left in the second. Returns the files of
/// which nobody can tell whose they are now.
pub(super) fn settle(
    salvaged: &mut LocalData,
    (backup, made_at): (&mut LocalData, i64),
    incomplete: &BTreeSet<String>,
    messages: &BlobStore,
) -> LostFiles {
    let missing = |table: &super::raw_table::Table| incomplete.contains(table.name);
    let is_unsure = |(home, draft): &Placed<&mut DraftData>| {
        !draft.has_file_list
            && match home {
                Home::Account(_) => missing(&tables::DRAFT_ATTACHMENT),
                Home::Nowhere => missing(&tables::LEFT_DRAFT_ATTACHMENT),
            }
    };
    let accounts: HashSet<String> = salvaged.accounts.iter().map(|one| rimu_model::mailbox_key(&one.email)).collect();
    let may_be_unread = |home: &Home| match home {
        Home::Account(address) if accounts.contains(address) => missing(&tables::DRAFT),
        Home::Account(_) => missing(&tables::ACCOUNT),
        Home::Nowhere => missing(&tables::LEFT_DRAFT),
    };
    let old = take_drafts(backup);
    let mut read = placed_drafts(salvaged);
    let pairs = pair(&old, &read);
    let known: HashSet<usize> = pairs
        .iter()
        .filter_map(|found| match found {
            Some(Found::Itself(at)) => Some(*at),
            Some(Found::Alike(_)) | None => None,
        })
        .collect();
    let mut lost = LostFiles::default();
    for (old, found) in old.into_iter().zip(pairs) {
        let (at, is_itself) = match found {
            Some(Found::Itself(at)) => (at, true),
            Some(Found::Alike(at)) => (at, false),
            None if may_be_unread(&old.0) => {
                put_draft(backup, &old.0, old.1);
                continue;
            }
            None => {
                // It was thrown away, unless it is one that was rewritten or moved.
                let may_be = |(at, there): (usize, &Placed<&mut DraftData>)| {
                    !known.contains(&at) && is_unsure(there) && !is_told(&old, there)
                };
                if read.iter().enumerate().any(may_be) {
                    old.1.attachments.iter().for_each(|file| lost.add(nobodys(file)));
                }
                continue;
            }
        };
        if !is_unsure(&read[at]) {
            continue;
        }
        let (draft, there) = (&old.1, &mut *read[at].1);
        // Times are in whole seconds: one that is not before the backup's may
        // be of a later save as well.
        let is_untouched = is_itself
            && draft.updated_at == there.updated_at
            && draft.updated_at < made_at
            && is_same_text(draft, there);
        let mut left = std::mem::take(&mut there.attachments);
        for file in &draft.attachments {
            if let Some(at) = left.iter().position(|one| is_same_file(one, file)) {
                there.attachments.push(left.remove(at));
            } else if is_untouched && message_file(&file.file).is_some_and(|hash| messages.holds(&hash)) {
                there.attachments.push(file.clone());
            } else {
                lost.add(nobodys(file));
            }
        }
        there.attachments.append(&mut left);
    }
    lost
}

/// Find the drafts of a backup among those that were read.
///
/// Inputs: both lists, each in the order of the database. Returns for each of
/// the first which of the second it is, if any; no two are the same.
fn pair(old: &[Placed<DraftData>], read: &[Placed<&mut DraftData>]) -> Vec<Option<Found>> {
    type IsIt = fn(&Placed<DraftData>, &Placed<&mut DraftData>) -> bool;
    let is_itself: IsIt = |a, b| is_told(a, b) && has_same_id(&a.1, b.1);
    let is_alike: IsIt = |a, b| !is_told(a, b) && a.0 == b.0 && is_same_text(&a.1, b.1);
    let is_equal: IsIt = |a, b| {
        let (files, others) = (&a.1.attachments, &b.1.attachments);
        files.len() == others.len() && files.iter().zip(others).all(|(one, other)| is_same_file(one, other))
    };
    let mut pairs: Vec<Option<Found>> = vec![None; old.len()];
    let mut free: Vec<usize> = (0..read.len()).collect();
    let mut find = |is_it: &dyn Fn(&Placed<DraftData>, &Placed<&mut DraftData>) -> bool, how: fn(usize) -> Found| {
        for (draft, found) in old.iter().zip(&mut pairs).filter(|(_, found)| found.is_none()) {
            if let Some(place) = free.iter().position(|at| is_it(draft, &read[*at])) {
                *found = Some(how(free.remove(place)));
            }
        }
    };
    find(&is_itself, Found::Itself);
    find(&|a, b| is_alike(a, b) && is_equal(a, b), Found::Alike);
    find(&is_alike, Found::Alike);
    pairs
}

/// Whether it can be told for certain that two drafts are the same or not:
/// both have a key, or both a `Message-ID` in one account.
fn is_told(a: &Placed<DraftData>, b: &Placed<&mut DraftData>) -> bool {
    let (one, other): (&DraftData, &DraftData) = (&a.1, b.1);
    let have_ids = one.message_id.is_some() && other.message_id.is_some();
    (!one.key.is_empty() && !other.key.is_empty()) || (have_ids && a.0 == b.0)
}

/// Whether two drafts of which it can be told ([`is_told`]) are the same.
fn has_same_id(a: &DraftData, b: &DraftData) -> bool {
    if a.key.is_empty() || b.key.is_empty() {
        a.message_id == b.message_id
    } else {
        a.key == b.key
    }
}

/// Whether the same is written in two drafts, their files aside.
fn is_same_text(a: &DraftData, b: &DraftData) -> bool {
    (&a.to, &a.cc, &a.bcc, &a.subject, &a.markdown) == (&b.to, &b.cc, &b.bcc, &b.subject, &b.markdown)
        && (&a.quoted_html, &a.quoted_text) == (&b.quoted_html, &b.quoted_text)
}

/// Whether two records are of one file at one place in the text. A draft may
/// have several that are the same.
fn is_same_file(a: &AttachmentData, b: &AttachmentData) -> bool {
    (&a.file, &a.filename, &a.inline_cid) == (&b.file, &b.filename, &b.inline_cid)
}

/// The loss of a file of a draft, which one nobody can tell.
fn nobodys(file: &AttachmentData) -> LostFile {
    LostFile::DraftAttachment { draft: None, filename: file.filename.clone(), file: file.file.clone() }
}

/// The drafts of the data with where they are, to change them.
fn placed_drafts(data: &mut LocalData) -> Vec<Placed<&mut DraftData>> {
    let mut drafts = Vec::new();
    for account in &mut data.accounts {
        let home = Home::Account(rimu_model::mailbox_key(&account.email));
        drafts.extend(account.drafts.iter_mut().map(|draft| (home.clone(), draft)));
    }
    drafts.extend(data.left_drafts.iter_mut().map(|draft| (Home::Nowhere, draft)));
    drafts
}

/// Take all drafts out of the data. Returns them with where they were.
fn take_drafts(data: &mut LocalData) -> Vec<Placed<DraftData>> {
    let mut drafts = Vec::new();
    for account in &mut data.accounts {
        let home = Home::Account(rimu_model::mailbox_key(&account.email));
        drafts.extend(std::mem::take(&mut account.drafts).into_iter().map(|draft| (home.clone(), draft)));
    }
    drafts.extend(std::mem::take(&mut data.left_drafts).into_iter().map(|draft| (Home::Nowhere, draft)));
    drafts
}

/// Put a draft back to where [`take_drafts`] took it from.
fn put_draft(data: &mut LocalData, home: &Home, draft: DraftData) {
    match home {
        Home::Account(address) => {
            let account = data.accounts.iter_mut().find(|account| rimu_model::mailbox_key(&account.email) == *address);
            if let Some(account) = account {
                account.drafts.push(draft);
            }
        }
        Home::Nowhere => data.left_drafts.push(draft),
    }
}
