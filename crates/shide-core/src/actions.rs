//! User actions on mail: flags and moves, applied locally and queued for the server.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use shide_model::DocId;
use shide_store::{ActionId, Flags, MailboxId, MailboxRole};

use crate::error::{CoreError, Result};
use crate::Core;

/// How long an action waits before it is sent, so it can still be undone.
pub const DEFAULT_UNDO_WINDOW: Duration = Duration::from_secs(5);

impl Core {
    /// Add and remove flags on a message, e.g. mark it read or star it.
    ///
    /// Inputs: the mailbox the user is looking at, the message, the flags to
    /// add and to remove, and how long the change stays undoable before it is
    /// sent. The list updates at once. Returns the action id for
    /// [`Core::undo`], or `None` when nothing changed.
    pub fn set_flags(
        &self,
        mailbox: MailboxId,
        doc_id: DocId,
        add: Flags,
        remove: Flags,
        undo_window: Duration,
    ) -> Result<Option<ActionId>> {
        Ok(self.store().enqueue_set_flags(mailbox, doc_id, add, remove, unix_now(), undo_window.as_secs() as i64)?)
    }

    /// Move a message to another mailbox of the same account.
    ///
    /// Inputs: the mailbox the message is in, the message, the destination
    /// and the undo window. Returns the action id for [`Core::undo`].
    pub fn move_to(
        &self,
        mailbox: MailboxId,
        doc_id: DocId,
        dest: MailboxId,
        undo_window: Duration,
    ) -> Result<ActionId> {
        Ok(self.store().enqueue_move(mailbox, doc_id, dest, unix_now(), undo_window.as_secs() as i64)?)
    }

    /// Move a message to the mailbox with a special role: archive it, delete
    /// it (to Trash) or mark it as spam.
    ///
    /// Inputs: the mailbox the message is in, the message, the role and the
    /// undo window. On Gmail, which has no archive folder, archiving moves to
    /// All Mail. Returns the action id, or [`CoreError::NoSuchRole`] when the
    /// account has no such mailbox.
    pub fn move_to_role(
        &self,
        mailbox: MailboxId,
        doc_id: DocId,
        role: MailboxRole,
        undo_window: Duration,
    ) -> Result<ActionId> {
        let account = self.store().mailbox(mailbox)?.account;
        let boxes = self.store().mailboxes(account)?;
        let with_role = |wanted: MailboxRole| boxes.iter().find(|m| m.role == Some(wanted)).map(|m| m.id);
        let dest = match role {
            MailboxRole::Archive => with_role(MailboxRole::Archive).or_else(|| with_role(MailboxRole::All)),
            MailboxRole::Inbox
            | MailboxRole::Sent
            | MailboxRole::Drafts
            | MailboxRole::Trash
            | MailboxRole::Junk
            | MailboxRole::All => with_role(role),
        };
        self.move_to(mailbox, doc_id, dest.ok_or(CoreError::NoSuchRole(role.as_str()))?, undo_window)
    }

    /// Undo an action that has not been sent to the server yet.
    ///
    /// Input: the action id. Returns true when the action was undone, false
    /// when it was already sent (or undone) and can no longer be taken back
    /// this way.
    pub fn undo(&self, action: ActionId) -> Result<bool> {
        Ok(self.store().undo_action(action)?)
    }
}

/// The current time as Unix seconds.
///
/// Returns zero if the system clock is set before 1970.
pub(crate) fn unix_now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}
