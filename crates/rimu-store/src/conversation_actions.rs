//! User actions on a whole conversation as seen in one mailbox.
//!
//! Each function changes every message of the conversation that has a server
//! copy in the mailbox and queues one ordinary action per message, all in one
//! transaction: either every copy changed and every action is queued, or
//! nothing did. A caller that gets an error therefore has nothing to undo.

use crate::actions::{find_copy, queue_add_label, queue_move, queue_remove_label, queue_set_flags, ActionId};
use crate::conversations::members_in;
use crate::db::Store;
use crate::error::Result;
use crate::types::{Flags, MailboxId, ThreadId};

impl Store {
    /// Move every message of a conversation in a mailbox to another mailbox
    /// now and queue the moves for the server.
    ///
    /// Inputs: the mailbox being viewed, the thread, the destination (same
    /// account), the current time in Unix seconds and the undo window in
    /// seconds. Returns one action id per message moved, oldest message
    /// first (empty when the thread has no message there), or the errors of
    /// [`Store::enqueue_move`], with nothing moved or queued.
    pub fn enqueue_move_thread(
        &self,
        mailbox: MailboxId,
        thread: ThreadId,
        dest: MailboxId,
        now: i64,
        delay: i64,
    ) -> Result<Vec<ActionId>> {
        self.write(|tx| {
            let members = members_in(tx, mailbox, thread)?;
            members.into_iter().map(|doc_id| queue_move(tx, mailbox, doc_id, dest, now + delay)).collect()
        })
    }

    /// Change the flags of every message of a conversation in a mailbox now
    /// and queue the changes for the server.
    ///
    /// Inputs: the mailbox being viewed, the thread, the flags to add and to
    /// remove, the current time in Unix seconds and the undo window in
    /// seconds. Returns the ids of the actions that changed something, or the
    /// errors of [`Store::enqueue_set_flags`], with nothing changed.
    pub fn enqueue_thread_flags(
        &self,
        mailbox: MailboxId,
        thread: ThreadId,
        add: Flags,
        remove: Flags,
        now: i64,
        delay: i64,
    ) -> Result<Vec<ActionId>> {
        self.write(|tx| {
            changed(members_in(tx, mailbox, thread)?.into_iter().map(|doc_id| {
                let copy = find_copy(tx, mailbox, doc_id)?;
                queue_set_flags(tx, &copy, mailbox, doc_id, add, remove, now + delay)
            }))
        })
    }

    /// Give every message of a conversation in a mailbox another label now
    /// and queue the changes for the server.
    ///
    /// Inputs: the mailbox being viewed, the thread, the label's mailbox
    /// (same account), the current time in Unix seconds and the undo window
    /// in seconds. Messages that have the label are skipped. Returns one
    /// action id per message labelled, or the errors of
    /// [`Store::enqueue_add_label`], with nothing changed.
    pub fn enqueue_add_thread_label(
        &self,
        mailbox: MailboxId,
        thread: ThreadId,
        label: MailboxId,
        now: i64,
        delay: i64,
    ) -> Result<Vec<ActionId>> {
        self.write(|tx| {
            let members = members_in(tx, mailbox, thread)?;
            changed(members.into_iter().map(|doc_id| queue_add_label(tx, mailbox, doc_id, label, now + delay)))
        })
    }

    /// Take a label off every message of a conversation now and queue the
    /// changes for the server.
    ///
    /// Inputs: the label's mailbox, the thread, the current time in Unix
    /// seconds and the undo window in seconds. Returns one action id per
    /// message, or the errors of [`Store::enqueue_remove_label`], with
    /// nothing changed.
    pub fn enqueue_remove_thread_label(
        &self,
        label: MailboxId,
        thread: ThreadId,
        now: i64,
        delay: i64,
    ) -> Result<Vec<ActionId>> {
        self.write(|tx| {
            let members = members_in(tx, label, thread)?;
            members.into_iter().map(|doc_id| queue_remove_label(tx, label, doc_id, now + delay)).collect()
        })
    }
}

/// The ids of the actions that changed something.
///
/// Input: what queueing each message's action gave. Returns the ids in
/// order, or the first error.
fn changed(actions: impl Iterator<Item = Result<Option<ActionId>>>) -> Result<Vec<ActionId>> {
    actions.filter_map(Result::transpose).collect()
}

#[cfg(test)]
mod tests {
    use rimu_model::ParsedMessage;

    use super::*;
    use crate::types::{Location, MailboxRole};

    /// A store with one conversation of two messages in the Inbox.
    struct Fixture {
        /// Holds the store's files.
        _dir: tempfile::TempDir,
        /// The store.
        store: Store,
        /// The mailbox with both messages.
        inbox: MailboxId,
        /// An empty mailbox of the same account.
        archive: MailboxId,
        /// The conversation.
        thread: ThreadId,
    }

    impl Fixture {
        /// Build the store. Returns the fixture.
        fn new() -> Self {
            let dir = tempfile::tempdir().unwrap();
            let store = Store::open(dir.path()).unwrap();
            let account = store.add_account("me@example.com", "Me").unwrap();
            let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
            let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
            let first = ParsedMessage { message_id: "a@x".into(), date: Some(100), ..Default::default() };
            let second = ParsedMessage {
                message_id: "b@x".into(),
                in_reply_to: vec!["a@x".into()],
                date: Some(200),
                ..Default::default()
            };
            let at = |uid| Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None };
            let thread = store.ingest(&at(1), b"first", &first).unwrap().thread;
            assert_eq!(store.ingest(&at(2), b"second", &second).unwrap().thread, thread);
            Self { _dir: dir, store, inbox, archive, thread }
        }

        /// Let the action table refuse a second queued action, or take that back.
        ///
        /// Input: whether it refuses.
        fn refuse_a_second_action(&self, refuse: bool) {
            let sql = if refuse {
                "CREATE TRIGGER refuse_second BEFORE INSERT ON action WHEN EXISTS (SELECT 1 FROM action)
                 BEGIN SELECT RAISE(ABORT, 'refused'); END"
            } else {
                "DROP TRIGGER refuse_second"
            };
            self.store.write(|tx| Ok(tx.execute_batch(sql)?)).unwrap();
        }

        /// The copies as (mailbox, uid, flags) and the number of queued actions.
        fn state(&self) -> (Vec<(i64, i64, u32)>, i64) {
            self.store
                .read(|conn| {
                    let mut stmt =
                        conn.prepare("SELECT mailbox_id, uid, flags FROM mailbox_message ORDER BY message_id, uid")?;
                    let copies = stmt
                        .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
                        .collect::<rusqlite::Result<Vec<_>>>()?;
                    Ok((copies, conn.query_row("SELECT count(*) FROM action", [], |row| row.get(0))?))
                })
                .unwrap()
        }
    }

    /// Each action on the whole conversation, by name.
    type Act = fn(&Fixture) -> Result<Vec<ActionId>>;

    /// The actions that start from the conversation in the Inbox.
    const ACTS: [(&str, Act); 4] = [
        ("move", |f| f.store.enqueue_move_thread(f.inbox, f.thread, f.archive, 0, 5)),
        ("flags", |f| f.store.enqueue_thread_flags(f.inbox, f.thread, Flags::SEEN, Flags::default(), 0, 5)),
        ("add label", |f| f.store.enqueue_add_thread_label(f.inbox, f.thread, f.archive, 0, 5)),
        ("remove label", |f| f.store.enqueue_remove_thread_label(f.inbox, f.thread, 0, 5)),
    ];

    /// A failure on the second message takes the first one's change back
    /// too; without it both change, and undoing both restores everything.
    #[test]
    fn an_action_on_a_conversation_happens_whole_or_not_at_all() {
        for (name, act) in ACTS {
            let f = Fixture::new();
            let before = f.state();
            f.refuse_a_second_action(true);
            assert!(act(&f).is_err(), "{name}");
            assert_eq!(f.state(), before, "{name}: nothing changed, nothing queued");

            f.refuse_a_second_action(false);
            let actions = act(&f).unwrap();
            assert_eq!(actions.len(), 2, "{name}");
            assert_ne!(f.state().0, before.0, "{name}");
            for action in actions.into_iter().rev() {
                assert!(f.store.undo_action(action).unwrap(), "{name}");
            }
            assert_eq!(f.state(), before, "{name}: undone");
        }
    }

    /// Let the action table refuse to lose an action, or take that back.
    ///
    /// Inputs: the fixture, and the action to hold or `None`.
    fn hold(f: &Fixture, action: Option<ActionId>) {
        let sql = match action {
            Some(ActionId(id)) => format!(
                "CREATE TRIGGER hold BEFORE DELETE ON action WHEN OLD.id = {id}
                 BEGIN SELECT RAISE(ABORT, 'refused'); END"
            ),
            None => "DROP TRIGGER hold".into(),
        };
        f.store.write(|tx| Ok(tx.execute_batch(&sql)?)).unwrap();
    }

    /// A failure on the second undo leaves the first one's action as it was
    /// too; the next try undoes both, and one after that nothing.
    #[test]
    fn a_conversation_is_undone_whole_or_not_at_all() {
        for (name, act) in ACTS {
            let f = Fixture::new();
            let before = f.state();
            let actions = act(&f).unwrap();
            let after = f.state();
            hold(&f, Some(actions[0]));
            assert!(f.store.undo_actions(&actions, 0).is_err(), "{name}");
            assert_eq!(f.state(), after, "{name}: nothing undone");

            hold(&f, None);
            assert!(f.store.undo_actions(&actions, 0).unwrap(), "{name}");
            assert_eq!(f.state(), before, "{name}: undone");
            assert!(!f.store.undo_actions(&actions, 0).unwrap(), "{name}: only once");
            assert_eq!(f.state(), before, "{name}");
        }
    }

    /// Of a moved conversation the server has one message already, or is
    /// being sent it: that one is moved back behind it, the queued one is
    /// taken back, and a failure of either undoes neither.
    #[test]
    fn a_conversation_that_partly_reached_the_server_is_undone_whole() {
        for sent in [false, true] {
            let f = Fixture::new();
            let inbox = f.inbox.0;
            let actions = f.store.enqueue_move_thread(f.inbox, f.thread, f.archive, 0, 5).unwrap();
            assert!(f.store.claim_action(actions[0]).unwrap());
            if sent {
                f.store.complete_action(actions[0], Some(9)).unwrap();
            }
            let after = f.state();
            f.refuse_a_second_action(true);
            hold(&f, Some(actions[1]));
            assert!(f.store.undo_actions(&actions, 0).is_err(), "sent: {sent}");
            hold(&f, None);
            assert_eq!(f.state(), after, "sent: {sent}");
            // Now the queued one can go, and the opposite is refused.
            assert!(f.store.undo_actions(&actions, 0).is_err(), "sent: {sent}");
            assert_eq!(f.state(), after, "sent: {sent}");

            f.refuse_a_second_action(false);
            assert!(f.store.undo_actions(&actions, 0).unwrap(), "sent: {sent}");
            let (copies, queued) = f.state();
            assert!(copies.iter().all(|(mailbox, ..)| *mailbox == inbox), "sent: {sent}: {copies:?}");
            // The opposite, behind the claimed action while that is there.
            assert_eq!((copies.len(), queued), (2, if sent { 1 } else { 2 }), "sent: {sent}");
        }
    }

    /// A message that can no longer be put back does not hold up the other.
    #[test]
    fn what_can_no_longer_be_undone_does_not_stop_the_rest() {
        let f = Fixture::new();
        let actions = f.store.enqueue_move_thread(f.inbox, f.thread, f.archive, 0, 5).unwrap();
        // Applied, and the server did not say where the copy is.
        f.store.complete_action(actions[1], None).unwrap();
        assert!(!f.store.undo_actions(&actions, 0).unwrap());
        assert_eq!(f.state().0, [(f.inbox.0, 1, 0)]);
    }
}
