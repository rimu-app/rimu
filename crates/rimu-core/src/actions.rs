//! User actions on mail: flags, moves and Gmail labels, applied locally and queued for the server.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use rimu_model::DocId;
use rimu_store::{ActionId, Flags, Mailbox, MailboxId, MailboxRole, ThreadId};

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
        let dest = role_destination(&self.store().mailboxes(account)?, role);
        self.move_to(mailbox, doc_id, dest.ok_or(CoreError::NoSuchRole(role.as_str()))?, undo_window)
    }

    /// Move every message of a conversation that sits in a mailbox to the
    /// mailbox with a special role: archive or delete the whole conversation.
    ///
    /// Inputs: the mailbox being viewed, the thread, the role and the undo
    /// window. Returns one action id per message moved (empty if the thread
    /// has no message there), all undoable with [`Core::undo`]. On an error
    /// no message was moved.
    pub fn move_thread_to_role(
        &self,
        mailbox: MailboxId,
        thread: ThreadId,
        role: MailboxRole,
        undo_window: Duration,
    ) -> Result<Vec<ActionId>> {
        if self.store().thread_members_in(mailbox, thread)?.is_empty() {
            return Ok(Vec::new());
        }
        let account = self.store().mailbox(mailbox)?.account;
        let dest = role_destination(&self.store().mailboxes(account)?, role);
        let dest = dest.ok_or(CoreError::NoSuchRole(role.as_str()))?;
        Ok(self.store().enqueue_move_thread(mailbox, thread, dest, unix_now(), undo_window.as_secs() as i64)?)
    }

    /// Move every message of a conversation that sits in a mailbox to
    /// another mailbox of the same account (the "Move" picker).
    ///
    /// Inputs: the mailbox being viewed, the thread, the destination and the
    /// undo window. Moving to the mailbox the messages are already in does
    /// nothing. Returns one action id per message moved, all undoable with
    /// [`Core::undo`], or an error, with no message moved, when the two
    /// mailboxes belong to different accounts or the store fails.
    pub fn move_thread_to(
        &self,
        mailbox: MailboxId,
        thread: ThreadId,
        dest: MailboxId,
        undo_window: Duration,
    ) -> Result<Vec<ActionId>> {
        if mailbox == dest {
            return Ok(Vec::new());
        }
        if self.store().mailbox(mailbox)?.account != self.store().mailbox(dest)?.account {
            return Err(CoreError::DifferentAccounts);
        }
        Ok(self.store().enqueue_move_thread(mailbox, thread, dest, unix_now(), undo_window.as_secs() as i64)?)
    }

    /// The labels of a conversation (Gmail): the mailboxes without a special
    /// role that hold any of its messages.
    ///
    /// Input: the thread. A label added a moment ago counts before the server
    /// knows. Returns the mailbox ids, lowest first.
    pub fn thread_labels(&self, thread: ThreadId) -> Result<Vec<MailboxId>> {
        Ok(self.store().thread_labels(thread)?)
    }

    /// Give every message of a conversation that sits in a mailbox another
    /// label (Gmail); the messages stay where they are.
    ///
    /// Inputs: the mailbox being viewed, the thread, the label's mailbox and
    /// the undo window. Messages that already carry the label are skipped.
    /// Returns one action id per message labelled, all undoable with
    /// [`Core::undo`], or an error, with no message labelled, when the two
    /// mailboxes belong to different accounts or the store fails.
    pub fn add_thread_label(
        &self,
        mailbox: MailboxId,
        thread: ThreadId,
        label: MailboxId,
        undo_window: Duration,
    ) -> Result<Vec<ActionId>> {
        if mailbox == label {
            return Ok(Vec::new());
        }
        if self.store().mailbox(mailbox)?.account != self.store().mailbox(label)?.account {
            return Err(CoreError::DifferentAccounts);
        }
        Ok(self.store().enqueue_add_thread_label(mailbox, thread, label, unix_now(), undo_window.as_secs() as i64)?)
    }

    /// Take a label off every message of a conversation (Gmail); the
    /// messages keep their other labels.
    ///
    /// Inputs: the thread, the label's mailbox and the undo window. A label
    /// the server has not confirmed yet is left alone (undo the labelling
    /// instead). Returns one action id per message, all undoable with
    /// [`Core::undo`]. On an error every message keeps the label.
    pub fn remove_thread_label(
        &self,
        thread: ThreadId,
        label: MailboxId,
        undo_window: Duration,
    ) -> Result<Vec<ActionId>> {
        Ok(self.store().enqueue_remove_thread_label(label, thread, unix_now(), undo_window.as_secs() as i64)?)
    }

    /// Add and remove flags on every message of a conversation in a mailbox.
    ///
    /// Inputs: the mailbox being viewed, the thread, the flags to add and to
    /// remove and the undo window. Returns the ids of the actions that
    /// changed something. On an error no message was changed.
    pub fn set_thread_flags(
        &self,
        mailbox: MailboxId,
        thread: ThreadId,
        add: Flags,
        remove: Flags,
        undo_window: Duration,
    ) -> Result<Vec<ActionId>> {
        let delay = undo_window.as_secs() as i64;
        Ok(self.store().enqueue_thread_flags(mailbox, thread, add, remove, unix_now(), delay)?)
    }

    /// Undo an action.
    ///
    /// Input: the action id. An action still waiting in the queue is simply
    /// taken back. One being sent, or already applied, is undone by queueing
    /// its opposite (unstar, mark unread again, move back), which shows
    /// locally at once. Returns true when it was undone either way, false
    /// when that is no longer possible (undone before, older than a day, or
    /// a move whose new location has not been synced yet).
    pub fn undo(&self, action: ActionId) -> Result<bool> {
        self.undo_all(&[action])
    }

    /// Undo several actions as one, such as those of a whole conversation.
    ///
    /// Input: the action ids in the order they were made. Each is undone as
    /// by [`Core::undo`], all in one transaction. One for which that is no
    /// longer possible does not keep the others from it. Returns true only
    /// if every one was undone, or an error with none of them undone.
    pub fn undo_all(&self, actions: &[ActionId]) -> Result<bool> {
        Ok(self.store().undo_actions(actions, unix_now())?)
    }
}

/// The mailbox a move "to a role" goes to.
///
/// Inputs: the mailboxes of one account and the role. Returns the mailbox
/// with that role; for [`MailboxRole::Archive`] on an account without an
/// archive folder (Gmail), All Mail. `None` when the account has neither.
pub(crate) fn role_destination(boxes: &[Mailbox], role: MailboxRole) -> Option<MailboxId> {
    let with_role = |wanted: MailboxRole| boxes.iter().find(|m| m.role == Some(wanted)).map(|m| m.id);
    match role {
        MailboxRole::Archive => with_role(MailboxRole::Archive).or_else(|| with_role(MailboxRole::All)),
        MailboxRole::Inbox
        | MailboxRole::Sent
        | MailboxRole::Drafts
        | MailboxRole::Trash
        | MailboxRole::Junk
        | MailboxRole::All => with_role(role),
    }
}

/// The current time as Unix seconds.
///
/// Returns zero if the system clock is set before 1970.
pub(crate) fn unix_now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}
