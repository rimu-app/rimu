//! Conversation lists: one row per thread instead of one per message.

use rimu_model::DocId;
use rusqlite::{params, Connection, OptionalExtension};

use crate::db::Store;
use crate::draft_copies::shown_as_local_draft;
use crate::error::Result;
use crate::outgoing_threads::OUTBOX_THREAD;
use crate::query::{hidden_from_threads, in_mailboxes_with, leftover_own_draft, summary_from_row, SUMMARY_COLUMNS};
use crate::sent_marks::with_marks;
use crate::snooze::{snoozed_inbox_copy, NOT_SNOOZED_INBOX_COPY};
use crate::types::{Flags, MailboxId, MailboxRole, MessageSummary, ThreadId};
use crate::withheld::{shown_has_attachments, shown_preview};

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
    /// The snoozed conversations, by their Inbox copies, soonest back first
    /// (the Snoozed smart mailbox).
    Snoozed,
}

/// One row of a conversation list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Conversation {
    /// The newest message of the thread inside the scope; its `flags` are
    /// combined for the thread: seen only if every message in scope is seen,
    /// flagged if any is, and answered or forwarded if the newest message
    /// received is (see `marks_sql`).
    pub newest: MessageSummary,
    /// Mailbox of that newest message's copy, to act on.
    pub mailbox: MailboxId,
    /// Number of messages in the whole thread, in any mailbox: what opening
    /// the conversation shows (its Sent replies and archived messages count
    /// too, not only the ones inside the scope), plus its replies and
    /// forwards still waiting in the outbox.
    pub count: u32,
    /// When the conversation comes back, Unix seconds, while it is snoozed.
    pub snoozed_until: Option<i64>,
    /// When the conversation came back from a snooze, Unix seconds, while
    /// it keeps the returned marker; set only in lists that show Inbox mail
    /// (every scope but [`Scope::Flagged`] and [`Scope::Snoozed`]) and only
    /// for a conversation listed by an Inbox copy.
    pub returned_at: Option<i64>,
}

/// The quick filters of a conversation list. Each one that is on must hold
/// for a conversation to be listed; with none on, every conversation is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct ConversationFilter {
    /// Only conversations with an unread message inside the scope.
    pub unread: bool,
    /// Only conversations with a starred message inside the scope.
    pub starred: bool,
    /// Only conversations with a message inside the scope that carries a
    /// file (inline pictures do not count).
    pub attachments: bool,
}

impl ConversationFilter {
    /// Whether no filter is on.
    ///
    /// Returns `true` when every conversation passes.
    pub fn is_empty(&self) -> bool {
        !(self.unread || self.starred || self.attachments)
    }

    /// The SQL condition over `agg` that also passes some threads as they are.
    ///
    /// Input: the threads listed whether they match or not. Returns the
    /// condition; built from fixed text and numbers only.
    fn condition_keeping(&self, keep: &[ThreadId]) -> String {
        if self.is_empty() || keep.is_empty() {
            return self.condition();
        }
        let ids = keep.iter().map(|thread| thread.0.to_string()).collect::<Vec<_>>().join(",");
        format!("(({}) OR agg.thread_id IN ({ids}))", self.condition())
    }

    /// The SQL condition over `agg` (one row per thread of the scope).
    ///
    /// Returns the condition, `1` when no filter is on; built from fixed
    /// text only.
    fn condition(&self) -> String {
        let mut parts: Vec<&str> = Vec::new();
        if self.unread {
            parts.push("agg.all_seen = 0");
        }
        if self.starred {
            parts.push("agg.any_flagged != 0");
        }
        if self.attachments {
            parts.push("agg.any_attachment != 0");
        }
        if parts.is_empty() {
            "1".to_string()
        } else {
            parts.join(" AND ")
        }
    }
}

/// How the rows of a list are put in order.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Order {
    /// Conversations back from a snooze first (latest back first), then
    /// newest first.
    Newest,
    /// Soonest back from its snooze first (the Snoozed list).
    SoonestBack,
}

/// What a conversation list is built from, worked out from a [`Scope`] or
/// made by the store itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Listing {
    /// The SQL condition over `mm` (copy) and `b` (mailbox), built only from
    /// numbers and role names, never from user text.
    pub(crate) condition: String,
    /// Whether the list shows Inbox mail as the Inbox does: conversations
    /// back from a snooze carry their marker and come first.
    pub(crate) inbox_view: bool,
    /// The order of the rows.
    pub(crate) order: Order,
}

impl Listing {
    /// The listing of conversations that just came back from a snooze.
    ///
    /// Input: the condition picking their Inbox copies. Returns a listing
    /// shown as the Inbox shows them.
    pub(crate) fn returned(condition: String) -> Self {
        Self { condition, inbox_view: true, order: Order::Newest }
    }
}

impl Scope<'_> {
    /// The SQL condition over `mm` (copy) and `b` (mailbox) for this scope,
    /// before snoozed conversations are taken out.
    ///
    /// Built only from numbers and role names, never from user text.
    fn base_condition(&self) -> String {
        match self {
            Scope::Mailbox(id) => format!("mm.mailbox_id = {}", id.0),
            Scope::Mailboxes([]) => "0".to_string(),
            Scope::Mailboxes(ids) => {
                let list = ids.iter().map(|id| id.0.to_string()).collect::<Vec<_>>().join(",");
                format!("mm.mailbox_id IN ({list})")
            }
            Scope::Roles(roles) => in_mailboxes_with(roles),
            Scope::Flagged(flags) => {
                format!("mm.flags & {0} = {0} AND (b.role IS NULL OR b.role NOT IN ('trash', 'junk'))", flags.0)
            }
            Scope::Snoozed => snoozed_inbox_copy(),
        }
    }

    /// What a list of this scope is built from. Mailbox and role lists
    /// leave out the Inbox copies of snoozed conversations (their copies
    /// elsewhere stay); Starred shows them, and so does the Snoozed list,
    /// which is made of nothing else.
    ///
    /// Returns the listing.
    pub(crate) fn listing(&self) -> Listing {
        let base = self.base_condition();
        match self {
            Scope::Mailbox(_) | Scope::Mailboxes(_) | Scope::Roles(_) => Listing {
                condition: format!("({base}) AND {NOT_SNOOZED_INBOX_COPY}"),
                inbox_view: true,
                order: Order::Newest,
            },
            Scope::Flagged(_) => Listing { condition: base, inbox_view: false, order: Order::Newest },
            Scope::Snoozed => Listing { condition: base, inbox_view: false, order: Order::SoonestBack },
        }
    }
}

/// The statement for one window of a conversation list, described at
/// [`Store::list_conversations_filtered`].
///
/// Inputs: the listing, the filters and the conversations listed whether
/// they match or not. The statement's parameters are the limit and the
/// offset. Returns the SQL, built from fixed text and numbers only.
pub(crate) fn window_sql(listing: &Listing, filter: ConversationFilter, keep: &[ThreadId]) -> String {
    let condition = &listing.condition;
    let keep = filter.condition_keeping(keep);
    let returned = if listing.inbox_view { "CASE WHEN agg.in_inbox THEN z.returned_at END" } else { "NULL" };
    let order = match listing.order {
        Order::Newest => format!(
            "({returned}) IS NULL, ({returned}) DESC,
             max(agg.newest, coalesce(og.sent_at, 0), coalesce(st.sent_at, 0)) DESC, agg.thread_id DESC"
        ),
        Order::SoonestBack => "z.until, agg.thread_id".to_string(),
    };
    format!(
        "WITH scope AS (
             SELECT mm.message_id, mm.mailbox_id, mm.flags, m.thread_id, coalesce(m.date, 0) AS date,
                    b.role IS 'inbox' AS in_inbox, {has_attachments} AS has_attachments
             FROM mailbox_message mm
             JOIN mailbox b ON b.id = mm.mailbox_id
             JOIN message m ON m.id = mm.message_id
             WHERE ({condition})
               -- The server copies of drafts edited here are shown as local drafts instead.
               AND NOT {local_draft}
               -- Nor is the All Mail copy a sent draft leaves behind for a while.
               AND NOT {leftover}),
         agg AS (
             SELECT thread_id, min(flags & {seen}) AS all_seen,
                    max(flags & {flagged}) AS any_flagged, max(date) AS newest, max(in_inbox) AS in_inbox,
                    max(has_attachments) AS any_attachment
             FROM scope GROUP BY thread_id),
         waiting AS (
             SELECT o.id, o.queued_at, o.preview, {OUTBOX_THREAD} AS thread_id
             FROM outbox o WHERE o.state IN ('queued', 'sending', 'failed') AND o.thread_anchor IS NOT NULL),
         outgoing AS (
             SELECT thread_id, count(*) AS n, max(queued_at) AS sent_at FROM waiting
             WHERE thread_id IS NOT NULL GROUP BY thread_id),
         -- Mail the user sent in these threads (it lives in a Sent mailbox).
         sent AS (
             SELECT t.thread_id, max(coalesce(t.date, 0)) AS sent_at
             FROM message t
             JOIN mailbox_message tm ON tm.message_id = t.id
             JOIN mailbox tb ON tb.id = tm.mailbox_id AND tb.role = 'sent'
             WHERE t.thread_id IN (SELECT thread_id FROM agg)
             GROUP BY t.thread_id)
         SELECT {SUMMARY_COLUMNS}, agg.all_seen | agg.any_flagged, s.mailbox_id,
                coalesce(og.n, 0),
                og.sent_at,
                (SELECT w.preview FROM waiting w WHERE w.thread_id = agg.thread_id
                 ORDER BY w.queued_at DESC, w.id DESC LIMIT 1),
                st.sent_at,
                CASE WHEN z.returned_at IS NULL THEN z.until END,
                {returned}
         FROM agg
         LEFT JOIN outgoing og ON og.thread_id = agg.thread_id
         LEFT JOIN sent st ON st.thread_id = agg.thread_id
         LEFT JOIN snooze z ON z.thread_id = agg.thread_id
         JOIN scope s ON s.thread_id = agg.thread_id AND s.date = agg.newest
         JOIN message m ON m.id = s.message_id
         WHERE {keep}
         GROUP BY agg.thread_id
         ORDER BY {order}
         LIMIT ?1 OFFSET ?2",
        has_attachments = shown_has_attachments!("m"),
        seen = Flags::SEEN.0,
        flagged = Flags::FLAGGED.0,
        local_draft = shown_as_local_draft("m", "b"),
        leftover = leftover_own_draft("m"),
    )
}

/// The statement that counts the stored messages of a conversation as it
/// opens from a list.
///
/// Input: the listing. The statement's parameter is the thread. Returns the
/// SQL, built from fixed text and numbers only.
pub(crate) fn size_sql(listing: &Listing) -> String {
    let condition = &listing.condition;
    format!(
        "SELECT count(*) FROM message t WHERE t.thread_id = ?1
           AND (NOT ({hidden})
                OR EXISTS (SELECT 1 FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
                           WHERE mm.message_id = t.id AND ({condition})
                             AND b.role IN ('trash', 'junk', 'drafts')))",
        hidden = hidden_from_threads("t"),
    )
}

/// The statement that reads the answered and forwarded marks a listed
/// conversation shows: those of the newest message in the scope the user
/// received.
///
/// The mark answers "did I deal with this?", so a new message in an
/// answered conversation shows none until it is answered too. The user's own
/// mail is passed over, or a reply listed next to its original (Gmail's All
/// Mail) would hide the mark it caused: that is a message with a copy in a
/// Sent mailbox and none in an Inbox. A scope with nothing received (Sent)
/// shows the marks of its newest message.
///
/// Input: the listing. The statement's parameter is the thread. Returns the
/// SQL, built from fixed text and numbers only.
pub(crate) fn marks_sql(listing: &Listing) -> String {
    let condition = &listing.condition;
    format!(
        "SELECT {marks} FROM message m
         WHERE m.thread_id = ?1
           AND EXISTS (SELECT 1 FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
                       WHERE mm.message_id = m.id AND ({condition}) AND NOT {local_draft})
           AND NOT {leftover}
         ORDER BY (EXISTS (SELECT 1 FROM mailbox_message sm JOIN mailbox sb ON sb.id = sm.mailbox_id
                           WHERE sm.message_id = m.id AND sb.role = 'sent')
                   AND NOT EXISTS (SELECT 1 FROM mailbox_message im JOIN mailbox ib ON ib.id = im.mailbox_id
                                   WHERE im.message_id = m.id AND ib.role = 'inbox')),
                  coalesce(m.date, 0) DESC, m.id DESC
         LIMIT 1",
        marks = with_marks("0"),
        local_draft = shown_as_local_draft("m", "b"),
        leftover = leftover_own_draft("m"),
    )
}

/// The messages of a thread that have a server-confirmed copy in a mailbox,
/// for [`Store::thread_members_in`] and the actions on whole conversations.
///
/// Inputs: the connection (or transaction), the mailbox and the thread.
/// Returns the message ids, oldest first.
pub(crate) fn members_in(conn: &Connection, mailbox: MailboxId, thread: ThreadId) -> Result<Vec<DocId>> {
    let mut stmt = conn.prepare_cached(
        "SELECT DISTINCT m.id FROM mailbox_message mm JOIN message m ON m.id = mm.message_id
         WHERE mm.mailbox_id = ?1 AND m.thread_id = ?2 AND mm.uid > 0
         ORDER BY m.date, m.id",
    )?;
    let rows = stmt
        .query_map(params![mailbox.0, thread.0], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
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
    ) -> Result<Vec<rimu_model::DocId>> {
        self.read(|conn| members_in(conn, mailbox, thread))
    }

    /// The mailboxes without a special role that hold a copy of any message
    /// of a thread: on Gmail, the conversation's labels.
    ///
    /// Input: the thread. Copies still waiting for the server (a label added
    /// a moment ago) count, so the answer follows the user's actions at once.
    /// Returns the mailbox ids, lowest first.
    pub fn thread_labels(&self, thread: crate::types::ThreadId) -> Result<Vec<MailboxId>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT DISTINCT b.id FROM mailbox_message mm
                 JOIN message m ON m.id = mm.message_id JOIN mailbox b ON b.id = mm.mailbox_id
                 WHERE m.thread_id = ?1 AND b.role IS NULL ORDER BY b.id",
            )?;
            let rows = stmt
                .query_map([thread.0], |row| row.get::<_, i64>(0).map(MailboxId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// One window of a conversation list, newest conversation first.
    ///
    /// Inputs: the scope, the number of conversations to skip and the number
    /// to return. Messages of one thread inside the scope collapse into one
    /// row showing the newest. The user's own mail in the conversation also
    /// counts when it is newer than everything in the scope: a reply or
    /// forward waiting in the outbox (queued or failed), and delivered mail
    /// in a Sent mailbox. The row then sorts by the time that mail was sent
    /// and shows that time and its text, so answering keeps a conversation
    /// on top; the row's message, mailbox and read state stay those of the
    /// newest message in the scope, and the count includes a waiting one.
    /// The count is the conversation as it opens from this list: thrown-away
    /// messages and drafts outside the scope are not counted (see
    /// [`Store::thread_messages`]).
    /// Returns the rows.
    ///
    /// Snoozed conversations are left out of lists of Inbox mail (see
    /// `Scope::listing`), and in those lists a conversation back from a
    /// snooze comes first, latest back first. [`Scope::Snoozed`] lists the
    /// snoozed conversations soonest back first.
    pub fn list_conversations(&self, scope: Scope<'_>, offset: usize, limit: usize) -> Result<Vec<Conversation>> {
        self.list_filtered(&scope.listing(), ConversationFilter::default(), &[], offset, limit)
    }

    /// One window of a conversation list under quick filters; otherwise as
    /// [`Store::list_conversations`].
    ///
    /// Inputs: the scope, the filters, conversations to list whether they
    /// match or not, the number of listed conversations to skip and the
    /// number to return. A conversation is listed when, for every filter
    /// that is on, one of its messages inside the scope matches; its row is
    /// the same as without filters. The `keep` conversations are listed too
    /// while they are inside the scope, in their usual place: the ones the
    /// user opened under these filters, so reading a message does not take
    /// its row away.
    /// Returns the rows.
    pub fn list_conversations_filtered(
        &self,
        scope: Scope<'_>,
        filter: ConversationFilter,
        keep: &[ThreadId],
        offset: usize,
        limit: usize,
    ) -> Result<Vec<Conversation>> {
        self.list_filtered(&scope.listing(), filter, keep, offset, limit)
    }

    /// One window of a conversation list built from a [`Listing`], with no
    /// quick filters.
    ///
    /// Inputs: the listing, the number of conversations to skip and the
    /// number to return. Returns the rows.
    pub(crate) fn list_with(&self, listing: &Listing, offset: usize, limit: usize) -> Result<Vec<Conversation>> {
        self.list_filtered(listing, ConversationFilter::default(), &[], offset, limit)
    }

    /// One window of a conversation list built from a [`Listing`], under
    /// quick filters.
    ///
    /// Inputs: the listing, the filters, the conversations listed whether
    /// they match or not, the number of listed conversations to skip and
    /// the number to return. Returns the rows.
    fn list_filtered(
        &self,
        listing: &Listing,
        filter: ConversationFilter,
        keep: &[ThreadId],
        offset: usize,
        limit: usize,
    ) -> Result<Vec<Conversation>> {
        self.read(|conn| {
            // The size of a conversation as it opens from this list: counted
            // only for the rows returned, not for every thread of the scope.
            let mut size = conn.prepare_cached(&size_sql(listing))?;
            let mut marks = conn.prepare_cached(&marks_sql(listing))?;
            let mut stmt = conn.prepare_cached(&window_sql(listing, filter, keep))?;
            // The text of the newest delivered mail of a thread; looked up only
            // for the rows returned, and only when that mail is the newest.
            let mut sent_text = conn.prepare_cached(concat!(
                "SELECT ",
                shown_preview!("t"),
                " FROM message t
                 JOIN mailbox_message tm ON tm.message_id = t.id
                 JOIN mailbox tb ON tb.id = tm.mailbox_id AND tb.role = 'sent'
                 WHERE t.thread_id = ?1
                 ORDER BY coalesce(t.date, 0) DESC, t.id DESC LIMIT 1"
            ))?;
            let found = stmt
                .query_map(params![limit as i64, offset as i64], |row| {
                    let newest = summary_from_row(row)?;
                    let waiting: (Option<i64>, Option<String>) = (row.get(11)?, row.get(12)?);
                    let delivered_at: Option<i64> = row.get(13)?;
                    Ok((
                        Conversation {
                            newest,
                            mailbox: MailboxId(row.get(9)?),
                            count: row.get(10)?,
                            snoozed_until: row.get(14)?,
                            returned_at: row.get(15)?,
                        },
                        waiting,
                        delivered_at,
                    ))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            let mut rows = Vec::with_capacity(found.len());
            for (mut conversation, waiting, delivered_at) in found {
                let stored: u32 = size.query_row([conversation.newest.thread.0], |row| row.get(0))?;
                conversation.count += stored;
                let marked: Option<u32> =
                    marks.query_row([conversation.newest.thread.0], |row| row.get(0)).optional()?;
                conversation.newest.flags = conversation.newest.flags.with(Flags(marked.unwrap_or(0)));
                // The user's own newer mail in the thread takes over the row's
                // time and text: delivered mail first, then mail still waiting
                // (which wins a tie).
                let newest = &mut conversation.newest;
                if let Some(at) = delivered_at.filter(|at| *at > 0 && *at >= newest.date.unwrap_or(0)) {
                    let text: Option<String> = sent_text.query_row([newest.thread.0], |row| row.get(0)).optional()?;
                    if let Some(text) = text {
                        newest.date = Some(at);
                        newest.preview = text;
                    }
                }
                if let (Some(at), Some(text)) = waiting {
                    if at > 0 && at >= newest.date.unwrap_or(0) {
                        newest.date = Some(at);
                        newest.preview = text;
                    }
                }
                rows.push(conversation);
            }
            Ok(rows)
        })
    }
}
