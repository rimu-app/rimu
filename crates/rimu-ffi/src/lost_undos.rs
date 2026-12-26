//! Accepted undos that had to be given up, for the app to tell: see
//! [`rimu_store::Store::take_lost_undos`].

use rimu_store::{decode_mailbox_name, AccountId, LostUndoKind, Store};

use crate::Result;

/// What an undo that was given up was to do.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum LostUndoAction {
    /// Move the message back.
    MoveBack,
    /// Take a label off that had been added.
    RemoveLabel,
    /// Give a label back that had been taken off.
    AddLabel,
}

impl From<LostUndoKind> for LostUndoAction {
    /// Carry a stored kind across the bridge.
    ///
    /// Input: the store's kind. Returns the same one.
    fn from(kind: LostUndoKind) -> Self {
        match kind {
            LostUndoKind::MoveBack => Self::MoveBack,
            LostUndoKind::RemoveLabel => Self::RemoveLabel,
            LostUndoKind::AddLabel => Self::AddLabel,
        }
    }
}

/// An undo the user saw done that did not happen on the server, for one message.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LostUndoInfo {
    /// The message.
    pub message_id: u64,
    /// Its subject.
    pub subject: String,
    /// What was to happen to it.
    pub action: LostUndoAction,
    /// The mailbox the message is in now; `None` for a label, and for a
    /// message that is in none.
    pub found_in: Option<i64>,
    /// The mailbox it was to go back to, or the label's; `None` when that was
    /// deleted.
    pub target: Option<i64>,
    /// The target's name, readable, with its path.
    pub target_name: String,
}

/// Take an account's given-up undos that can be told now.
///
/// Inputs: the store and the account. Returns each once: call it when nothing
/// can fail any more on the way to the app.
pub(crate) fn take(store: &Store, account: AccountId) -> Result<Vec<LostUndoInfo>> {
    let lost = store.take_lost_undos(account)?;
    Ok(lost
        .into_iter()
        .map(|undo| LostUndoInfo {
            message_id: undo.message,
            subject: undo.subject,
            action: undo.kind.into(),
            found_in: undo.found_in.map(|mailbox| mailbox.0),
            target: undo.target.map(|mailbox| mailbox.0),
            target_name: decode_mailbox_name(&undo.target_name),
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{MailboxRole, Rimu};
    use rimu_model::ParsedMessage;
    use rimu_store::{Flags, Location, MailboxId, SyncCursor};

    /// An open core with an account without servers: a delivery with nothing
    /// due needs no network, and a sync round ends in an error.
    struct Fixture {
        /// The data directory.
        _dir: tempfile::TempDir,
        /// The core.
        rimu: std::sync::Arc<Rimu>,
        /// The account.
        account: AccountId,
    }

    impl Fixture {
        /// Open an empty core and add the account.
        fn new() -> Self {
            let dir = tempfile::tempdir().unwrap();
            let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
            let account = rimu.core.store().add_account("me@example.com", "Me").unwrap();
            Self { _dir: dir, rimu, account }
        }

        /// Add a mailbox that was read to its end.
        ///
        /// Inputs: its name on the server and its role. Returns its id.
        fn mailbox(&self, name: &str, role: Option<MailboxRole>) -> MailboxId {
            let store = self.rimu.core.store();
            let mailbox = store.upsert_mailbox(self.account, name, role).unwrap();
            let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(100), highestmodseq: None };
            store.set_sync_cursor(mailbox, cursor).unwrap();
            store.mailbox_was_read(mailbox, store.start_reading().unwrap(), Some(1)).unwrap();
            mailbox
        }

        /// Store a message with a subject in a mailbox. Returns its id.
        fn message(&self, mailbox: MailboxId, subject: &str) -> u64 {
            let at = Location { mailbox, uid: 5, flags: Flags::default(), modseq: None };
            let parsed = ParsedMessage { message_id: "a@x".into(), subject: subject.into(), ..Default::default() };
            self.rimu.core.store().ingest(&at, b"raw", &parsed).unwrap();
            1
        }

        /// What a delivery pass tells.
        fn delivered(&self) -> Vec<LostUndoInfo> {
            self.rimu.deliver(self.account.0, "secret".into()).unwrap().lost_undos
        }
    }

    /// A move back that the server refuses is told by the delivery pass after
    /// it, once, with readable names. A round that fails does not use it up.
    #[test]
    fn a_lost_undo_reaches_the_app_once_also_after_a_failed_round() {
        let f = Fixture::new();
        let from = f.mailbox("&BCEERwQ1BEIEMA-/2026", None);
        let archive = f.mailbox("Archive", Some(MailboxRole::Archive));
        let message = f.message(from, "Hello");
        let store = f.rimu.core.store();
        let archived = store.enqueue_move(from, message, archive, 0, 0).unwrap();
        store.complete_copied_action(archived, 1, 8).unwrap();
        store.reject_action(store.reverse_action(archived, 0).unwrap().unwrap()).unwrap();

        assert!(f.rimu.sync(f.account.0, "secret".into()).is_err(), "the account has no server");
        let told = LostUndoInfo {
            message_id: message,
            subject: "Hello".into(),
            action: LostUndoAction::MoveBack,
            found_in: Some(archive.0),
            target: Some(from.0),
            target_name: "Счета/2026".into(),
        };
        assert_eq!(f.delivered(), [told]);
        assert_eq!(f.delivered(), []);
    }

    /// Every kind has its own counterpart in the app.
    #[test]
    fn every_kind_crosses_the_bridge() {
        let actions = LostUndoKind::ALL.map(LostUndoAction::from);
        assert_eq!(actions, [LostUndoAction::MoveBack, LostUndoAction::RemoveLabel, LostUndoAction::AddLabel]);
    }
}
