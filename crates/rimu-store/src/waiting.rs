//! Restored data that waits for its mail.
//!
//! A backup names messages by `Message-ID`. When it is put back into a
//! database that does not have the messages (yet), a snoozed conversation
//! and the message a draft answers or forwards wait here, and are tied when
//! sync stores the message ([`message_stored`], called for every new message
//! row). The tables are empty except after a restore, so an ordinary
//! download pays two lookups in empty tables. See "Backup and recovery" in
//! `docs/architecture.md`.

use rusqlite::{params, OptionalExtension, Transaction};

use crate::db::Store;
use crate::error::Result;
use crate::types::AccountId;

/// `waiting_draft_link.kind` for the message a draft answers.
pub(crate) const REPLY: &str = "reply";
/// `waiting_draft_link.kind` for the message a draft forwards.
pub(crate) const FORWARD: &str = "forward";

/// How long after its time a snooze still waits for its mail: 30 days. The
/// conversation was deleted meanwhile, or its account is not signed in.
const SNOOZE_WAITS: i64 = 30 * 24 * 60 * 60;

/// What became of a restored snooze.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SnoozeTied {
    /// Its conversation is stored and now snoozed.
    Snoozed,
    /// Its conversation is stored and was snoozed already; left as it is.
    AlreadySnoozed,
    /// None of its messages is stored; it waits.
    Waits,
    /// An equal one waits already.
    AlreadyWaits,
}

/// Snooze a conversation known by its messages, now or once one is stored.
///
/// Inputs: the transaction, the account, the `Message-ID`s (at least one),
/// the time it comes back and when it did come back, as in `snooze`, and its
/// permanent key, or nothing for a new one. A conversation that is snoozed
/// keeps its own time. Returns what was done.
pub(crate) fn snooze_messages(
    tx: &Transaction<'_>,
    account: AccountId,
    messages: &[String],
    (until, returned_at): (i64, Option<i64>),
    key: &str,
) -> Result<SnoozeTied> {
    let mut thread_of =
        tx.prepare_cached("SELECT thread_id FROM message WHERE account_id = ?1 AND message_id = ?2 LIMIT 1")?;
    for message in messages {
        let thread: Option<i64> = thread_of.query_row(params![account.0, message], |row| row.get(0)).optional()?;
        if let Some(thread) = thread {
            let snoozed = tx.execute(
                "INSERT OR IGNORE INTO snooze (thread_id, until, returned_at, key) VALUES (?1, ?2, ?3, ?4)",
                params![thread, until, returned_at, key],
            )?;
            return Ok(if snoozed > 0 { SnoozeTied::Snoozed } else { SnoozeTied::AlreadySnoozed });
        }
    }
    let mut waits = tx.prepare_cached(
        "SELECT EXISTS (SELECT 1 FROM waiting_snooze_message w JOIN waiting_snooze s ON s.id = w.snooze_id
                        WHERE w.message_id = ?2 AND s.account_id = ?1)",
    )?;
    for message in messages {
        if waits.query_row(params![account.0, message], |row| row.get(0))? {
            return Ok(SnoozeTied::AlreadyWaits);
        }
    }
    tx.execute(
        "INSERT INTO waiting_snooze (account_id, until, returned_at, key) VALUES (?1, ?2, ?3, ?4)",
        params![account.0, until, returned_at, key],
    )?;
    let id = tx.last_insert_rowid();
    for message in messages {
        tx.execute(
            "INSERT OR IGNORE INTO waiting_snooze_message (message_id, snooze_id) VALUES (?1, ?2)",
            params![message, id],
        )?;
    }
    Ok(SnoozeTied::Waits)
}

/// Note the message a restored draft answers or forwards, and tie it when it
/// is stored.
///
/// Inputs: the transaction, the draft, [`REPLY`] or [`FORWARD`], and the
/// `Message-ID`.
pub(crate) fn link_draft(tx: &Transaction<'_>, draft: i64, kind: &str, message_id: &str) -> Result<()> {
    tx.execute(
        "INSERT OR REPLACE INTO waiting_draft_link (draft_id, kind, message_id) VALUES (?1, ?2, ?3)",
        params![draft, kind, message_id],
    )?;
    tie_draft(tx, draft)
}

/// Forget the link a restored draft had when the user made it a draft of the
/// other kind: a forward of a reply, or a reply of a forward.
///
/// Inputs: the transaction, the draft and whether its window says that it
/// is a forward. A draft that was restored with both links keeps them. The reply
/// it was tied to goes as well: a save without one does not say that it is
/// no reply any more ([`tie_draft`]), a forward does.
pub(crate) fn drop_replaced_link(tx: &Transaction<'_>, draft: i64, is_forward: bool) -> Result<()> {
    let (old, new) = if is_forward { (REPLY, FORWARD) } else { (FORWARD, REPLY) };
    let replaced: Option<String> = tx
        .prepare_cached(
            "DELETE FROM waiting_draft_link WHERE draft_id = ?1 AND kind = ?2
               AND NOT EXISTS (SELECT 1 FROM waiting_draft_link o WHERE o.draft_id = ?1 AND o.kind = ?3)
               AND (?3 = 'forward' OR (SELECT in_reply_to FROM draft WHERE id = ?1) IS NOT NULL)
             RETURNING message_id",
        )?
        .query_row(params![draft, old, new], |row| row.get(0))
        .optional()?;
    if let Some(message_id) = replaced.filter(|_| is_forward) {
        tx.execute(
            "UPDATE draft SET in_reply_to = NULL WHERE id = ?1 AND in_reply_to IN
                 (SELECT m.id FROM message m WHERE m.account_id = draft.account_id AND m.message_id = ?2)",
            params![draft, message_id],
        )?;
    }
    Ok(())
}

/// Tie a draft to the stored messages its waiting links name, where it is
/// not tied to one.
///
/// Inputs: the transaction and the draft. Called when a message is stored
/// and after a draft is saved: a window opened before the message was there
/// saves the draft without the link.
pub(crate) fn tie_draft(tx: &Transaction<'_>, draft: i64) -> Result<()> {
    for (column, kind) in [("in_reply_to", REPLY), ("forward_of", FORWARD)] {
        tx.prepare_cached(&format!(
            "UPDATE draft SET {column} =
                 (SELECT m.id FROM waiting_draft_link w JOIN message m
                      ON m.account_id = draft.account_id AND m.message_id = w.message_id
                  WHERE w.draft_id = draft.id AND w.kind = ?2 ORDER BY m.id LIMIT 1)
             WHERE id = ?1 AND {column} IS NULL
               AND EXISTS (SELECT 1 FROM waiting_draft_link WHERE draft_id = ?1 AND kind = ?2)"
        ))?
        .execute(params![draft, kind])?;
    }
    Ok(())
}

/// Tie what waits for a message to it.
///
/// Inputs: the transaction that stores the message as a new row, its
/// account, its `Message-ID` and its thread. A conversation snoozed
/// meanwhile keeps its own time.
pub(crate) fn message_stored(tx: &Transaction<'_>, account: AccountId, message_id: &str, thread: i64) -> Result<()> {
    let snooze: Option<(i64, i64, Option<i64>, String)> = tx
        .prepare_cached(
            "SELECT s.id, s.until, s.returned_at, s.key
             FROM waiting_snooze_message w JOIN waiting_snooze s ON s.id = w.snooze_id
             WHERE w.message_id = ?2 AND s.account_id = ?1",
        )?
        .query_row(params![account.0, message_id], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)))
        .optional()?;
    if let Some((id, until, returned_at, key)) = snooze {
        tx.execute(
            "INSERT OR IGNORE INTO snooze (thread_id, until, returned_at, key) VALUES (?1, ?2, ?3, ?4)",
            params![thread, until, returned_at, key],
        )?;
        tx.execute("DELETE FROM waiting_snooze WHERE id = ?1", [id])?;
    }
    let drafts = tx
        .prepare_cached(
            "SELECT DISTINCT w.draft_id FROM waiting_draft_link w JOIN draft d ON d.id = w.draft_id
             WHERE w.message_id = ?2 AND d.account_id = ?1",
        )?
        .query_map(params![account.0, message_id], |row| row.get(0))?
        .collect::<rusqlite::Result<Vec<i64>>>()?;
    for draft in drafts {
        tie_draft(tx, draft)?;
    }
    Ok(())
}

/// Forget the snoozes that wait for messages of a conversation: something was
/// decided about it since they were restored.
///
/// Inputs: the transaction and the thread. The messages need not be stored: one
/// that is and mentions them says that they belong to it. Without this,
/// the snooze would come back with the first of them.
pub(crate) fn forget_snoozes_of(tx: &Transaction<'_>, thread: i64) -> Result<()> {
    tx.prepare_cached(
        "DELETE FROM waiting_snooze WHERE id IN (
             SELECT s.id FROM waiting_snooze_message w
                 CROSS JOIN waiting_snooze s ON s.id = w.snooze_id
                 CROSS JOIN thread_ref r ON r.account_id = s.account_id AND r.ref = w.message_id
             WHERE r.thread_id = ?1)",
    )?
    .execute([thread])?;
    Ok(())
}

/// The id for a message row about to be inserted.
///
/// Input: the transaction. Returns `None` (SQLite's own choice, one above
/// the highest id) except in a database made anew after damage that holds no
/// higher id yet: there the first id above those of the old database.
pub(crate) fn first_message_id(tx: &Transaction<'_>) -> Result<Option<i64>> {
    Ok(tx
        .prepare_cached(
            "SELECT id + 1 FROM message_id_floor
             WHERE one = 1 AND id >= coalesce((SELECT max(id) FROM message), 0)",
        )?
        .query_row([], |row| row.get(0))
        .optional()?)
}

impl Store {
    /// The `Message-ID` a restored draft answers.
    ///
    /// Input: the draft. Returns the id, whether that message is stored yet
    /// or not; `None` for a draft that was not restored or answers nothing.
    /// A reply sent before its mail is back is still sent as a reply.
    pub fn restored_reply_target(&self, draft: crate::DraftId) -> Result<Option<String>> {
        self.read(|conn| {
            Ok(conn
                .query_row(
                    "SELECT message_id FROM waiting_draft_link WHERE draft_id = ?1 AND kind = ?2",
                    params![draft.0, REPLY],
                    |row| row.get(0),
                )
                .optional()?)
        })
    }

    /// Forget snoozes that waited long enough for mail that did not come.
    ///
    /// Input: the current time, Unix seconds. One goes 30 days after the
    /// time its conversation was to come back. Returns how many went.
    pub fn drop_stale_waiting_snoozes(&self, now: i64) -> Result<usize> {
        self.write(|tx| Ok(tx.execute("DELETE FROM waiting_snooze WHERE until < ?1", [now - SNOOZE_WAITS])?))
    }
}

#[cfg(test)]
mod tests {
    use rimu_model::ParsedMessage;

    use super::*;
    use crate::{DraftContent, Flags, Location, MailboxId, MailboxRole, ThreadId};

    /// Store a message with an id. Returns its row id and its thread.
    fn receive(store: &Store, mailbox: MailboxId, uid: u32, id: &str) -> (u64, ThreadId) {
        let parsed = ParsedMessage { message_id: id.into(), ..ParsedMessage::default() };
        let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
        let doc = store.ingest(&location, id.as_bytes(), &parsed).unwrap().doc_id;
        let thread = store
            .read(|conn| Ok(conn.query_row("SELECT thread_id FROM message WHERE id = ?1", [doc as i64], |r| r.get(0))?))
            .unwrap();
        (doc, ThreadId(thread))
    }

    /// A store with an account and its Inbox.
    fn store(dir: &std::path::Path) -> (Store, AccountId, MailboxId) {
        let store = Store::open(dir).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        (store, account, inbox)
    }

    /// A new draft of an account that answers nothing.
    fn content(account: AccountId) -> DraftContent {
        DraftContent {
            account,
            from: None,
            to: Vec::new(),
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "s".into(),
            markdown: "m".into(),
            in_reply_to: None,
            quoted: None,
            attachments: Vec::new(),
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        }
    }

    #[test]
    fn a_snooze_waits_for_its_mail_and_is_tied_once() {
        let dir = tempfile::tempdir().unwrap();
        let (store, account, inbox) = store(dir.path());
        let ids = ["a@x".to_string(), "b@x".to_string()];
        let snooze = |until| store.write(|tx| snooze_messages(tx, account, &ids, (until, None), "")).unwrap();
        assert_eq!(snooze(500), SnoozeTied::Waits);
        let key = |table: &str| -> String {
            store.read(|conn| Ok(conn.query_row(&format!("SELECT key FROM {table}"), [], |r| r.get(0))?)).unwrap()
        };
        let waiting = key("waiting_snooze");
        assert_eq!(waiting.len(), 32);
        assert_eq!(snooze(600), SnoozeTied::AlreadyWaits);
        let (_, other) = receive(&store, inbox, 1, "c@x");
        assert_eq!(store.snooze_state(other).unwrap(), (None, None));
        let (_, thread) = receive(&store, inbox, 2, "b@x");
        assert_eq!(store.snooze_state(thread).unwrap(), (Some(500), None));
        assert_eq!(key("snooze"), waiting, "it is the same snooze");
        assert_eq!(snooze(700), SnoozeTied::AlreadySnoozed);
        assert_eq!(store.snooze_state(thread).unwrap(), (Some(500), None), "the time it has stays");
        // The user ends it: the older message arriving later must not bring it back.
        store.unsnooze_thread(thread).unwrap();
        let (_, late) = receive(&store, inbox, 3, "a@x");
        assert_eq!(store.snooze_state(late).unwrap(), (None, None));
    }

    #[test]
    fn a_snooze_whose_mail_never_comes_is_forgotten() {
        let dir = tempfile::tempdir().unwrap();
        let (store, account, _) = store(dir.path());
        store.write(|tx| snooze_messages(tx, account, &["a@x".to_string()], (1_000, None), "")).unwrap();
        assert_eq!(store.drop_stale_waiting_snoozes(1_000 + SNOOZE_WAITS).unwrap(), 0);
        assert_eq!(store.drop_stale_waiting_snoozes(1_001 + SNOOZE_WAITS).unwrap(), 1);
    }

    /// A restored draft finds the message it answers when that is stored,
    /// also when a window that was open since before saves it once more.
    #[test]
    fn a_draft_is_tied_to_the_message_it_answers() {
        let dir = tempfile::tempdir().unwrap();
        let (store, account, inbox) = store(dir.path());
        let content = content(account);
        let draft = store.save_draft(None, &content, 1).unwrap();
        assert_eq!(store.restored_reply_target(draft).unwrap(), None);
        store.write(|tx| link_draft(tx, draft.0, REPLY, "a@x")).unwrap();
        assert_eq!(store.restored_reply_target(draft).unwrap().as_deref(), Some("a@x"));
        assert_eq!(store.draft(draft).unwrap().in_reply_to, None);
        let (message, _) = receive(&store, inbox, 1, "a@x");
        assert_eq!(store.draft(draft).unwrap().in_reply_to, Some(message));
        store.save_draft(Some(draft), &content, 2).unwrap();
        assert_eq!(store.draft(draft).unwrap().in_reply_to, Some(message));
    }

    /// Mail of a conversation comes before the message a restored snooze waits
    /// for. What the user does with the conversation until then counts, and not
    /// the snooze, which would hide it again.
    #[test]
    fn a_snooze_that_waits_does_not_undo_what_the_user_did_since() {
        /// What the user does; gets the store, the conversation, the message
        /// that is there and its mailbox.
        type Act = fn(&Store, ThreadId, u64, MailboxId);
        let snooze: Act = |store, thread, _, _| assert!(store.snooze_thread(thread, 900).unwrap());
        let unsnooze: Act = |store, thread, _, _| {
            assert!(store.snooze_thread(thread, 900).unwrap());
            assert_eq!(store.unsnooze_thread(thread).unwrap(), Some(900));
        };
        let open: Act = |store, thread, _, _| {
            assert!(store.snooze_thread(thread, 900).unwrap());
            assert_eq!(store.return_due_snoozes(950).unwrap().len(), 1);
            assert!(store.clear_returned(thread).unwrap());
        };
        let archive: Act = |store, _, message, inbox| {
            let account = store.accounts().unwrap()[0].id;
            let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
            store.enqueue_move(inbox, message, archive, 0, 0).unwrap();
        };
        // Neither ends a snooze.
        let nothing: Act = |store, thread, _, _| {
            assert_eq!(store.unsnooze_thread(thread).unwrap(), None);
            assert!(!store.clear_returned(thread).unwrap());
        };
        let cases: [(&str, Act, Option<i64>); 5] = [
            ("nothing", nothing, Some(500)),
            ("snoozed", snooze, Some(900)),
            ("unsnoozed", unsnooze, None),
            ("opened", open, None),
            ("archived", archive, None),
        ];
        for (name, act, until) in cases {
            let dir = tempfile::tempdir().unwrap();
            let (store, account, inbox) = store(dir.path());
            let other = store.add_account("other@example.com", "Other").unwrap();
            let ids = ["a@x".to_string(), "b@x".to_string()];
            for account in [account, other] {
                store.write(|tx| snooze_messages(tx, account, &ids, (500, None), "")).unwrap();
            }
            store.write(|tx| snooze_messages(tx, account, &["d@x".to_string()], (600, None), "")).unwrap();
            let reply =
                ParsedMessage { message_id: "c@x".into(), references: vec!["a@x".into()], ..Default::default() };
            let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
            let reply = store.ingest(&location, b"c@x", &reply).unwrap();
            act(&store, reply.thread, reply.doc_id, inbox);
            let (_, thread) = receive(&store, inbox, 2, "a@x");
            assert_eq!(thread, reply.thread);
            assert_eq!(store.snooze_state(thread).unwrap(), (until, None), "{name}");
            let sql = "SELECT count(*) FROM waiting_snooze WHERE account_id = ?1 AND until = 500";
            let left = |account: AccountId| -> i64 {
                store.read(|conn| Ok(conn.query_row(sql, [account.0], |row| row.get(0))?)).unwrap()
            };
            assert_eq!((left(account), left(other)), (0, 1), "{name}: that of the other account stays");
            let (_, thread) = receive(&store, inbox, 3, "d@x");
            assert_eq!(store.snooze_state(thread).unwrap(), (Some(600), None), "{name}: another conversation");
        }
    }

    /// The user made a forward of a restored reply, or the other way round: the
    /// draft keeps what it is now, also when it is saved again and when the
    /// message it was tied to is stored only then.
    #[test]
    fn a_draft_that_became_a_forward_or_a_reply_does_not_get_its_old_link_back() {
        for (kind, other) in [(REPLY, FORWARD), (FORWARD, REPLY)] {
            for is_stored in [true, false] {
                let case = format!("{kind} to {other}, stored: {is_stored}");
                let dir = tempfile::tempdir().unwrap();
                let (store, account, inbox) = store(dir.path());
                let (chosen, _) = receive(&store, inbox, 1, "chosen@x");
                let was = is_stored.then(|| receive(&store, inbox, 2, "a@x").0);
                // Saves the draft as a window does.
                let save = |draft, reply, forward| {
                    let content = DraftContent { in_reply_to: reply, ..content(account) };
                    let draft = store.save_draft(draft, &content, 1).unwrap();
                    store.set_draft_forward_of(draft, forward).unwrap();
                    draft
                };
                let links = |draft| {
                    let content = store.draft(draft).unwrap();
                    let sql = "SELECT forward_of FROM draft WHERE id = ?1";
                    let forward: Option<i64> =
                        store.read(|conn| Ok(conn.query_row(sql, [draft.0], |row| row.get(0))?)).unwrap();
                    (content.in_reply_to, forward.map(|id| id as u64))
                };
                let of = |kind: &str, message| if kind == REPLY { (message, None) } else { (None, message) };
                let draft = save(None, None, None);
                store.write(|tx| link_draft(tx, draft.0, kind, "a@x")).unwrap();
                assert_eq!(links(draft), of(kind, was), "{case}");
                let (reply, forward) = of(other, Some(chosen));
                for _ in 0..2 {
                    save(Some(draft), reply, forward);
                    assert_eq!(links(draft), (reply, forward), "{case}");
                }
                if !is_stored {
                    receive(&store, inbox, 2, "a@x");
                }
                assert_eq!(links(draft), (reply, forward), "{case}");
                assert_eq!(store.restored_reply_target(draft).unwrap(), None, "{case}");
            }
        }
    }

    /// The first message of a new database gets an id above those of the
    /// old one, and the next ones follow it.
    #[test]
    fn message_ids_start_above_the_floor() {
        let dir = tempfile::tempdir().unwrap();
        let (store, _, inbox) = store(dir.path());
        store.write(|tx| Ok(tx.execute("INSERT INTO message_id_floor (one, id) VALUES (1, 900)", [])?)).unwrap();
        assert_eq!(receive(&store, inbox, 1, "a@x").0, 901);
        assert_eq!(receive(&store, inbox, 2, "b@x").0, 902);
    }
}
