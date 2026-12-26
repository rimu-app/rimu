//! Which drafts of a backup a recovery takes, and which files it gives back.
//!
//! The list of drafts and that of their files are two tables, and either can
//! be damaged alone. A draft has a permanent key, in an account and without
//! one, in the database and in the backup: it says whether a draft of the
//! backup is still there, whatever was written in it since. Where the drafts
//! could be read, one that is not there was thrown away or sent, and stays away
//! with its files.
//!
//! A backup or a database from before these keys tells less. A saved draft
//! is known by its `Message-ID` then. One without an account has nothing but
//! what is written in it and when, and two drafts may be equal in that: its
//! files go back only where something besides the text says that they are its
//! own, and are told as lost otherwise. A file must not end up in a draft
//! it did not belong to, from where it might be sent.

use std::collections::{BTreeSet, HashMap, HashSet};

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

/// What says that a draft of the backup is one that was read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Proof {
    /// Its key or `Message-ID`, and nothing was written since the backup.
    Unchanged,
    /// Its key or `Message-ID`; it was saved again since.
    SavedAgain,
    /// The same text, saved at the same time. There is no key.
    SameTime,
    /// The same text, which no other draft has. There is no key.
    SameText,
    /// The same text, which others have too: it is one of them.
    Unclear,
}

/// What becomes of a file that the backup has and that was not read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Fate {
    /// It goes back into its draft.
    Back,
    /// The user took it out of the draft.
    TakenOut,
    /// Nobody can tell whether it was still in the draft.
    Lost,
}

/// A draft with where it is.
type Placed<D> = (Home, D);

/// Settle which drafts and files there are, before anything is put back.
///
/// Inputs: the data read from the damaged database and that of the backup,
/// the tables that could not be read whole and the message files. Files are
/// given to the drafts of the first, and only the drafts to add are left in
/// the second. Returns the files of which nobody can tell whose they are now.
pub(super) fn settle(
    salvaged: &mut LocalData,
    backup: &mut LocalData,
    incomplete: &BTreeSet<String>,
    messages: &BlobStore,
) -> LostFiles {
    let missing = |table: &super::raw_table::Table| incomplete.contains(table.name);
    let files_missing = |home: &Home| match home {
        Home::Account(_) => missing(&tables::DRAFT_ATTACHMENT),
        Home::Nowhere => missing(&tables::LEFT_DRAFT_ATTACHMENT),
    };
    let accounts: HashSet<String> = salvaged.accounts.iter().map(|one| rimu_model::mailbox_key(&one.email)).collect();
    let may_be_unread = |home: &Home| match home {
        Home::Account(address) if accounts.contains(address) => missing(&tables::DRAFT),
        Home::Account(_) => missing(&tables::ACCOUNT),
        Home::Nowhere => missing(&tables::LEFT_DRAFT),
    };
    let (used_now, used_then) = (uses(salvaged), uses(backup));
    let old = take_drafts(backup);
    let mut read = placed_drafts(salvaged);
    let pairs = pair(&old, &read);
    let paired: HashSet<usize> = pairs.iter().flatten().map(|(at, _)| *at).collect();
    let mut lost = LostFiles::default();
    for ((home, draft), found) in old.into_iter().zip(pairs) {
        let Some((at, proof)) = found else {
            if may_be_unread(&home) {
                put_draft(backup, &home, draft);
            } else if files_missing(&home) {
                // It was thrown away, unless it is one that was rewritten.
                let old = (home, draft);
                let may_be = |(at, there): (usize, &Placed<&mut DraftData>)| {
                    !paired.contains(&at) && there.0 == old.0 && !is_told(&old, there)
                };
                if read.iter().enumerate().any(may_be) {
                    old.1.attachments.iter().for_each(|file| lost.add(nobodys(file)));
                }
            }
            continue;
        };
        let (home, there) = &mut read[at];
        if !files_missing(home) {
            continue;
        }
        let mut left = there.attachments.clone();
        let mut files = Vec::with_capacity(draft.attachments.len());
        for file in &draft.attachments {
            if let Some(at) = left.iter().position(|one| is_same_file(one, file)) {
                files.push(left.remove(at));
                continue;
            }
            let is_here = message_file(&file.file).is_some_and(|hash| messages.holds(&hash));
            let has_now = usize::from(there.attachments.iter().any(|one| one.file == file.file));
            let is_shared = used_then.get(&file.file).is_some_and(|times| *times > 1)
                || used_now.get(&file.file).is_some_and(|times| *times > has_now);
            match fate(proof, file, (&draft, there), is_here, is_shared) {
                Fate::Back => files.push(file.clone()),
                Fate::TakenOut => {}
                Fate::Lost => lost.add(nobodys(file)),
            }
        }
        files.append(&mut left);
        there.attachments = files;
    }
    lost
}

/// Decide about a file that the backup has and that was not read.
///
/// Inputs: how the draft is known, the file, the draft as it was in the
/// backup and as it is now, whether the file's bytes are still on this Mac
/// (they go with the last draft that has the file) and whether something else
/// has the same bytes, so that they say nothing.
fn fate(
    proof: Proof,
    file: &AttachmentData,
    (old, now): (&DraftData, &DraftData),
    is_here: bool,
    is_shared: bool,
) -> Fate {
    let is_shown = |draft: &DraftData| file.inline_cid.as_ref().is_some_and(|cid| draft.markdown.contains(&**cid));
    let is_back = match proof {
        Proof::Unchanged => true,
        Proof::SavedAgain if is_shown(old) && !is_shown(now) => return Fate::TakenOut,
        Proof::SavedAgain | Proof::SameText => is_here && !is_shared,
        Proof::SameTime => is_here,
        Proof::Unclear => false,
    };
    if is_back {
        Fate::Back
    } else {
        Fate::Lost
    }
}

/// Find the drafts of a backup among those that were read.
///
/// Inputs: both lists, each in the order of the database. Returns for each of
/// the first where it is in the second and what says so; no two are the same.
fn pair(old: &[Placed<DraftData>], read: &[Placed<&mut DraftData>]) -> Vec<Option<(usize, Proof)>> {
    let mut pairs: Vec<Option<(usize, Proof)>> = vec![None; old.len()];
    let mut free: Vec<usize> = (0..read.len()).collect();
    let is_same_time = |a: &DraftData, b: &DraftData| a.updated_at == b.updated_at;
    for (draft, found) in old.iter().zip(&mut pairs) {
        let is_it = |at: &usize| is_told(draft, &read[*at]) && has_same_id(&draft.1, read[*at].1);
        let Some(place) = free.iter().position(is_it) else { continue };
        let at = free.remove(place);
        let is_unchanged = is_same_text(&draft.1, read[at].1) && is_same_time(&draft.1, read[at].1);
        *found = Some((at, if is_unchanged { Proof::Unchanged } else { Proof::SavedAgain }));
    }
    for first in 0..old.len() {
        if pairs[first].is_some() {
            continue;
        }
        let text = &old[first].1;
        let mut alike: Vec<usize> =
            (first..old.len()).filter(|at| pairs[*at].is_none() && is_same_text(text, &old[*at].1)).collect();
        let is_open = |at: &usize| is_same_text(text, read[*at].1) && !alike.iter().any(|one| is_told(&old[*one], &read[*at]));
        let mut there: Vec<usize> = free.iter().copied().filter(is_open).collect();
        let times: BTreeSet<i64> = alike.iter().map(|at| old[*at].1.updated_at).collect();
        for time in times {
            // As many as there were: none of them was touched, and each list
            // is in the order they were made.
            let then: Vec<usize> = alike.iter().copied().filter(|at| old[*at].1.updated_at == time).collect();
            let now: Vec<usize> = there.iter().copied().filter(|at| read[*at].1.updated_at == time).collect();
            if then.len() == now.len() {
                alike.retain(|at| !then.contains(at));
                there.retain(|at| !now.contains(at));
                then.into_iter().zip(now).for_each(|(at, one)| pairs[at] = Some((one, Proof::SameTime)));
            }
        }
        let proof = if alike.len() == 1 && there.len() == 1 { Proof::SameText } else { Proof::Unclear };
        alike.into_iter().zip(there).for_each(|(at, one)| pairs[at] = Some((one, proof)));
        let taken: HashSet<usize> = pairs.iter().flatten().map(|(at, _)| *at).collect();
        free.retain(|at| !taken.contains(at));
    }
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

/// How many drafts and unsent messages have each message file, by its hash.
fn uses(data: &LocalData) -> HashMap<String, usize> {
    let mut uses = HashMap::new();
    let mut add = |files: HashSet<&String>| files.into_iter().for_each(|file| *uses.entry(file.clone()).or_default() += 1);
    data.all_drafts().for_each(|draft| add(draft.attachments.iter().map(|file| &file.file).collect()));
    for message in data.accounts.iter().flat_map(|account| &account.outbox) {
        add(message.files.iter().filter_map(|file| file.file.as_ref()).chain([&message.file]).collect());
    }
    uses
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
