//! Conversation lists: one row per thread instead of one per message.

use rusqlite::params;

use crate::db::Store;
use crate::error::Result;
use crate::outgoing_threads::OUTBOX_THREAD;
use crate::query::{summary_from_row, SUMMARY_COLUMNS};
use crate::types::{Flags, MailboxId, MailboxRole, MessageSummary};

/// Which messages a conversation list is built from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Scope<'a> {
    /// One mailbox.
    Mailbox(MailboxId),
    /// Several mailboxes together (a parent label standing for the labels
    /// under it). No mailboxes means no rows.
    Mailboxes(&'a [MailboxId]),
    /// Every mailbox with one of these roles, across accounts.
    Roles(&'a [MailboxRole]),
    /// Every message carrying all of these flags, outside Trash and Junk.
    Flagged(Flags),
}

/// One row of a conversation list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Conversation {
    /// The newest message of the thread inside the scope; its `flags` are
    /// combined for the thread: seen only if every message in scope is seen,
    /// flagged if any is.
    pub newest: MessageSummary,
    /// Mailbox of that newest message's copy, to act on.
    pub mailbox: MailboxId,
    /// Number of messages in the whole thread, in any mailbox: what opening
    /// the conversation shows (its Sent replies and archived messages count
    /// too, not only the ones inside the scope), plus its replies and
    /// forwards still waiting in the outbox.
    pub count: u32,
}

impl Scope<'_> {
    /// The SQL condition over `mm` (copy) and `b` (mailbox) for this scope.
    ///
    /// Built only from numbers and role names, never from user text.
    fn condition(&self) -> String {
        match self {
            Scope::Mailbox(id) => format!("mm.mailbox_id = {}", id.0),
            Scope::Mailboxes([]) => "0".to_string(),
            Scope::Mailboxes(ids) => {
                let list = ids.iter().map(|id| id.0.to_string()).collect::<Vec<_>>().join(",");
                format!("mm.mailbox_id IN ({list})")
            }
            Scope::Roles(roles) => {
                let list = roles.iter().map(|r| format!("'{}'", r.as_str())).collect::<Vec<_>>().join(",");
                format!("b.role IN ({list})")
            }
            Scope::Flagged(flags) => {
                format!("mm.flags & {0} = {0} AND (b.role IS NULL OR b.role NOT IN ('trash', 'junk'))", flags.0)
            }
        }
    }
}

impl Store {
    /// The messages of a thread that have a server-confirmed copy in a mailbox.
    ///
    /// Inputs: the mailbox and the thread. Returns the message ids, oldest
    /// first; these are the messages a thread-level action in that mailbox
    /// applies to.
    pub fn thread_members_in(
        &self,
        mailbox: MailboxId,
        thread: crate::types::ThreadId,
    ) -> Result<Vec<shide_model::DocId>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT DISTINCT m.id FROM mailbox_message mm JOIN message m ON m.id = mm.message_id
                 WHERE mm.mailbox_id = ?1 AND m.thread_id = ?2 AND mm.uid > 0
                 ORDER BY m.date, m.id",
            )?;
            let rows = stmt
                .query_map(params![mailbox.0, thread.0], |row| row.get::<_, i64>(0).map(|id| id as shide_model::DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// One window of a conversation list, newest conversation first.
    ///
    /// Inputs: the scope, the number of conversations to skip and the number
    /// to return. Messages of one thread inside the scope collapse into one
    /// row showing the newest. A reply or forward waiting in the outbox
    /// (queued or failed) counts as the newest message of its conversation:
    /// the row sorts by the time it was sent and shows that time and its
    /// text, and its count includes it; read state is unchanged. Returns the rows.
    pub fn list_conversations(&self, scope: Scope<'_>, offset: usize, limit: usize) -> Result<Vec<Conversation>> {
        let condition = scope.condition();
        self.read(|conn| {
            let sql = format!(
                "WITH scope AS (
                     SELECT mm.message_id, mm.mailbox_id, mm.flags, m.thread_id, coalesce(m.date, 0) AS date
                     FROM mailbox_message mm
                     JOIN mailbox b ON b.id = mm.mailbox_id
                     JOIN message m ON m.id = mm.message_id
                     WHERE ({condition})
                       -- The server copies of drafts edited here are shown as local drafts instead.
                       AND m.message_id NOT IN (SELECT message_id FROM draft WHERE message_id IS NOT NULL)
                       AND m.message_id NOT IN (SELECT message_id FROM draft_tombstone)),
                 agg AS (
                     SELECT thread_id, min(flags & {seen}) AS all_seen,
                            max(flags & {flagged}) AS any_flagged, max(date) AS newest
                     FROM scope GROUP BY thread_id),
                 waiting AS (
                     SELECT o.id, o.queued_at, o.preview, {OUTBOX_THREAD} AS thread_id
                     FROM outbox o WHERE o.state IN ('queued', 'failed') AND o.thread_anchor IS NOT NULL),
                 outgoing AS (
                     SELECT thread_id, count(*) AS n, max(queued_at) AS sent_at FROM waiting
                     WHERE thread_id IS NOT NULL GROUP BY thread_id)
                 SELECT {SUMMARY_COLUMNS}, agg.all_seen | agg.any_flagged, s.mailbox_id,
                        (SELECT count(*) FROM message t WHERE t.thread_id = agg.thread_id) + coalesce(og.n, 0),
                        og.sent_at,
                        (SELECT w.preview FROM waiting w WHERE w.thread_id = agg.thread_id
                         ORDER BY w.queued_at DESC, w.id DESC LIMIT 1)
                 FROM agg
                 LEFT JOIN outgoing og ON og.thread_id = agg.thread_id
                 JOIN scope s ON s.thread_id = agg.thread_id AND s.date = agg.newest
                 JOIN message m ON m.id = s.message_id
                 GROUP BY agg.thread_id
                 ORDER BY max(agg.newest, coalesce(og.sent_at, 0)) DESC, agg.thread_id DESC
                 LIMIT ?1 OFFSET ?2",
                seen = Flags::SEEN.0,
                flagged = Flags::FLAGGED.0,
            );
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt
                .query_map(params![limit as i64, offset as i64], |row| {
                    let mut newest = summary_from_row(row)?;
                    let sent_at: Option<i64> = row.get(11)?;
                    let sent_text: Option<String> = row.get(12)?;
                    if let (Some(at), Some(text)) = (sent_at, sent_text) {
                        if at > 0 && at >= newest.date.unwrap_or(0) {
                            newest.date = Some(at);
                            newest.preview = text;
                        }
                    }
                    Ok(Conversation { newest, mailbox: MailboxId(row.get(9)?), count: row.get(10)? })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }
}
