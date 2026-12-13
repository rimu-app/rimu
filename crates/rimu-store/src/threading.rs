//! Assigning messages to conversations.
//!
//! A simplified JWZ: every Message-ID a message mentions (its own, its
//! `References` and its `In-Reply-To`) maps to one thread. A new message joins
//! the thread of any id it mentions; if it mentions ids of several threads
//! (a reply that arrives before the message linking two branches), those
//! threads are merged into the oldest (a snooze of a merged thread goes
//! along, see `snooze::follow_thread_merge`).

use rimu_model::ParsedMessage;
use rusqlite::{params, Transaction};

use crate::error::Result;
use crate::snooze::follow_thread_merge;
use crate::types::{AccountId, ThreadId};

/// Find or create the thread for `parsed` and record its ids.
///
/// Inputs: the open write transaction, the owning account and the parsed
/// message. Returns the thread the message belongs to.
pub(crate) fn assign_thread(tx: &Transaction<'_>, account: AccountId, parsed: &ParsedMessage) -> Result<ThreadId> {
    let mut refs: Vec<&str> = Vec::with_capacity(1 + parsed.references.len() + parsed.in_reply_to.len());
    refs.push(&parsed.message_id);
    refs.extend(parsed.references.iter().map(String::as_str));
    refs.extend(parsed.in_reply_to.iter().map(String::as_str));
    refs.sort_unstable();
    refs.dedup();

    let mut found: Vec<i64> = Vec::new();
    {
        let mut lookup = tx.prepare_cached("SELECT thread_id FROM thread_ref WHERE account_id = ?1 AND ref = ?2")?;
        for r in &refs {
            let mut rows = lookup.query(params![account.0, r])?;
            if let Some(row) = rows.next()? {
                found.push(row.get(0)?);
            }
        }
    }
    found.sort_unstable();
    found.dedup();

    let thread = match found.split_first() {
        Some((&oldest, others)) => {
            for &other in others {
                tx.execute("UPDATE message SET thread_id = ?1 WHERE thread_id = ?2", params![oldest, other])?;
                tx.execute("UPDATE thread_ref SET thread_id = ?1 WHERE thread_id = ?2", params![oldest, other])?;
                follow_thread_merge(tx, oldest, other)?;
                tx.execute("DELETE FROM thread WHERE id = ?1", [other])?;
            }
            oldest
        }
        None => {
            tx.execute("INSERT INTO thread (account_id) VALUES (?1)", [account.0])?;
            tx.last_insert_rowid()
        }
    };

    let mut insert = tx.prepare_cached(
        "INSERT INTO thread_ref (account_id, ref, thread_id) VALUES (?1, ?2, ?3)
         ON CONFLICT (account_id, ref) DO UPDATE SET thread_id = excluded.thread_id",
    )?;
    for r in &refs {
        insert.execute(params![account.0, r, thread])?;
    }
    Ok(ThreadId(thread))
}
