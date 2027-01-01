//! The drafts that have no account, since theirs was removed.

use std::collections::HashSet;
use std::sync::{Mutex, MutexGuard};

use rimu_store::DraftId;

use crate::types::{DraftInfo, LeftDraft};
use crate::{draft_content, unix_now, Result, Rimu};

/// The saved drafts that are opened while accounts are being removed. The
/// user has them in an editor then, and no list made before names them.
#[derive(Default)]
pub(crate) struct OpenedDrafts(Mutex<Opened>);

/// What [`OpenedDrafts`] holds.
#[derive(Default)]
pub(crate) struct Opened {
    /// How many removals are under way; nothing is noted without one.
    removals: usize,
    /// The drafts opened since the first of them began.
    drafts: HashSet<DraftId>,
}

impl Opened {
    /// Whether a draft was opened. Input: the draft.
    pub(crate) fn has(&self, draft: DraftId) -> bool {
        self.drafts.contains(&draft)
    }
}

/// A removal for which opened drafts are noted, until it is dropped.
pub(crate) struct Noting<'a>(&'a OpenedDrafts);

impl OpenedDrafts {
    /// Lock what is held, also after a panic elsewhere. Returns the guard.
    fn lock(&self) -> MutexGuard<'_, Opened> {
        self.0.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Note every draft opened until the result is dropped.
    pub(crate) fn note_from_now(&self) -> Noting<'_> {
        self.lock().removals += 1;
        Noting(self)
    }

    /// A draft is about to be opened. Input: the draft. Waits while an
    /// account is being deleted, so its draft is read before that or not at all.
    pub(crate) fn note(&self, draft: DraftId) {
        let mut opened = self.lock();
        if opened.removals > 0 {
            opened.drafts.insert(draft);
        }
    }
}

impl Noting<'_> {
    /// The drafts opened so far. No other is opened while the result is held.
    pub(crate) fn opened(&self) -> MutexGuard<'_, Opened> {
        self.0.lock()
    }
}

impl Drop for Noting<'_> {
    fn drop(&mut self) {
        let mut opened = self.0.lock();
        opened.removals -= 1;
        if opened.removals == 0 {
            opened.drafts.clear();
        }
    }
}

#[uniffi::export]
impl Rimu {
    /// The drafts without an account, in the order they were made: what the
    /// user wrote in an account that was removed ([`Rimu::remove_account`])
    /// and has not given another one yet.
    ///
    /// Each stays here until [`Rimu::save_draft`] saves it in an account,
    /// [`Rimu::send`] or [`Rimu::send_scheduled`] queues it, or
    /// [`Rimu::delete_draft`] throws it away, called with its id: it leaves
    /// in the same step, so it is never in two places or in none.
    pub fn left_drafts(&self) -> Result<Vec<LeftDraft>> {
        let drafts = self.core.store().left_drafts()?.into_iter().map(|draft| LeftDraft {
            draft_id: draft.id.0,
            draft: self.stored_answering_info(draft.content, draft.forward_of),
        });
        Ok(drafts.collect())
    }

    /// Store what is written in a draft that has no account.
    ///
    /// Inputs: its id ([`Rimu::left_drafts`]; `None` for one that is stored
    /// nowhere) and the draft, whose account and sender are not kept.
    /// Returns its id. Fails with `NotFound` when that draft has left.
    pub fn keep_left_draft(&self, draft_id: Option<i64>, draft: DraftInfo) -> Result<i64> {
        let forward_of = draft.forward_of;
        let content = draft_content(draft);
        Ok(self.core.store().keep_left_draft(draft_id.map(DraftId), &content, forward_of, unix_now())?.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::DraftFile;

    /// A draft with a file, for an account.
    fn draft(account_id: i64, markdown: &str) -> DraftInfo {
        DraftInfo {
            account_id,
            from_address: None,
            to: vec!["bob@example.com".into()],
            cc: Vec::new(),
            bcc: vec!["hidden@example.com".into()],
            subject: "Plans".into(),
            markdown: markdown.into(),
            in_reply_to: None,
            forward_of: None,
            attachments: vec![DraftFile {
                filename: "plan.txt".into(),
                mime: "text/plain".into(),
                data: markdown.as_bytes().to_vec(),
                inline_cid: None,
                reduce_file_size: false,
                original: None,
            }],
            quoted: None,
            adds_signature: None,
            expected_sender: None,
            answers_encrypted: false,
            encrypt: false,
            may_hold_original: false,
        }
    }

    /// A draft opened while its account's removal waits stays, one opened
    /// before does not, and nothing is noted once no removal runs.
    #[test]
    fn a_draft_opened_during_the_removal_stays() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let gone = rimu.core.store().add_account("gone@example.com", "Gone").unwrap().0;
        let before = rimu.save_draft(None, draft(gone, "before")).unwrap();
        let during = rimu.save_draft(None, draft(gone, "during")).unwrap();
        rimu.load_draft(before).unwrap();
        // A sync round of the account, which the removal waits for.
        let round = rimu.work.begin(gone).unwrap();
        let removed = std::thread::scope(|scope| {
            let removal = scope.spawn(|| rimu.remove_account(gone, Vec::new(), Vec::new()));
            while !rimu.work.is_removing(gone) {
                std::thread::yield_now();
            }
            rimu.load_draft(during).unwrap();
            drop(round);
            removal.join().unwrap().unwrap()
        });
        assert_eq!(removed.drafts, [during]);
        assert!(rimu.load_draft(during).is_err());
        assert!(rimu.opened.lock().drafts.is_empty());
    }

    /// Removing an account keeps the drafts named and the message that was
    /// not sent, over a restart; each leaves with the call that saves,
    /// queues or deletes it, and one named for deletion goes.
    #[test]
    fn drafts_without_an_account_last_until_they_are_taken() {
        let dir = tempfile::tempdir().unwrap();
        let open = || Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let rimu = open();
        let gone = rimu.core.store().add_account("gone@example.com", "Gone").unwrap().0;
        let other = rimu.core.store().add_account("other@example.com", "Other").unwrap().0;
        let kept = rimu.save_draft(None, draft(gone, "kept")).unwrap();
        let deleted = rimu.save_draft(None, draft(gone, "deleted")).unwrap();
        rimu.save_draft(None, draft(gone, "not open")).unwrap();
        rimu.send(draft(gone, "queued"), None, 30).unwrap();
        let removed = rimu.remove_account(gone, vec![kept], vec![deleted]).unwrap();
        assert_eq!(removed.drafts, [kept]);
        assert_eq!(removed.unsent.len(), 1);
        let queued = removed.unsent[0].draft_id;
        drop(rimu);

        let rimu = open();
        let left = rimu.left_drafts().unwrap();
        assert_eq!(left.iter().map(|d| d.draft_id).collect::<Vec<_>>(), [kept, queued]);
        assert_eq!(left[0].draft, draft(0, "kept"));
        assert_eq!(left[1].draft.bcc, ["hidden@example.com"]);
        assert_eq!(left[1].draft.attachments, draft(0, "queued").attachments);
        assert!(rimu.drafts().unwrap().is_empty());

        assert_eq!(rimu.keep_left_draft(Some(kept), draft(gone, "kept, and more")).unwrap(), kept);
        assert!(rimu.save_draft(Some(kept), draft(gone, "lost?")).is_err());
        assert_eq!(rimu.left_drafts().unwrap()[0].draft, draft(0, "kept, and more"));
        let saved = rimu.save_draft(Some(kept), draft(other, "kept, and more")).unwrap();
        assert_eq!(rimu.drafts().unwrap().iter().map(|d| d.id).collect::<Vec<_>>(), [saved]);
        rimu.send(draft(other, "queued"), Some(queued), 30).unwrap();
        assert!(rimu.left_drafts().unwrap().is_empty());
        assert!(rimu.keep_left_draft(Some(queued), draft(other, "again")).is_err());

        let id = rimu.keep_left_draft(None, draft(gone, "new")).unwrap();
        assert!(rimu.delete_draft(id).unwrap());
        assert!(rimu.left_drafts().unwrap().is_empty());
    }
}
