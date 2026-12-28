//! Mail from blocked senders, handled on arrival before the rules.
//!
//! A message waiting for the rules whose From address is on the blocked
//! list (`rimu_store::BlockedSender`) is marked "don't notify" and its Inbox
//! copy is moved to the account's Junk mailbox through the action queue,
//! with no undo delay, exactly as the rule action "mark as spam" moves it.
//! The rules then leave it out. Without a Junk mailbox the message stays in
//! the Inbox, quiet, and still goes through the rules. The user's own
//! addresses are never blocked, even when the list names one that became the
//! user's later.

use std::collections::HashSet;

use rimu_model::mailbox_key;
use rimu_store::{InboxMessage, Mailbox, MailboxRole, Store};

use crate::actions::role_destination;
use crate::error::Result;
use crate::rules::apply::still_there;

/// What screening the waiting messages for blocked senders left.
#[derive(Debug)]
pub(crate) struct Screened {
    /// The messages the rules are still to look at, in the order given.
    pub(crate) rest: Vec<InboxMessage>,
    /// How many messages were moved to Junk.
    pub(crate) moved: usize,
}

/// Whether a message's sender is on the blocked list.
///
/// Inputs: the message's row and the blocked mailboxes
/// (`rimu_model::mailbox_key`). Only the address counts, never the display name; a message
/// without a From address is never blocked. Returns the answer.
fn is_from_blocked(message: &InboxMessage, blocked: &HashSet<String>) -> bool {
    message.from_email.as_deref().is_some_and(|email| blocked.contains(&mailbox_key(email)))
}

/// Handle the waiting messages that come from blocked senders.
///
/// Inputs: the store, the messages waiting for the rules (Inbox copies),
/// the mailboxes of their account and the current time in Unix seconds.
/// Each message from a blocked sender is marked quiet; with a Junk mailbox
/// its Inbox copy is queued to move there and it stops waiting for the
/// rules (also when its Inbox copy went away meanwhile). Returns the
/// messages left for the rules and how many were moved, or an error when
/// the store fails.
pub(crate) fn screen_blocked(
    store: &Store,
    pending: Vec<InboxMessage>,
    mailboxes: &[Mailbox],
    now: i64,
) -> Result<Screened> {
    let mut blocked: HashSet<String> =
        store.blocked_senders()?.iter().map(|sender| mailbox_key(&sender.email)).collect();
    if !blocked.is_empty() {
        for account in store.accounts()? {
            for own in store.sender_addresses(account.id)? {
                blocked.remove(&mailbox_key(&own.email));
            }
        }
    }
    if blocked.is_empty() {
        return Ok(Screened { rest: pending, moved: 0 });
    }
    let junk = role_destination(mailboxes, MailboxRole::Junk);
    let mut screened = Screened { rest: Vec::with_capacity(pending.len()), moved: 0 };
    for message in pending {
        if !is_from_blocked(&message, &blocked) {
            screened.rest.push(message);
            continue;
        }
        store.set_quiet(message.doc_id)?;
        match junk {
            Some(dest) => {
                if still_there(store.enqueue_move(message.mailbox, message.doc_id, dest, now, 0))?.is_some() {
                    screened.moved += 1;
                }
                store.finish_rules(&[message.doc_id])?;
            }
            None => screened.rest.push(message),
        }
    }
    Ok(screened)
}

#[cfg(test)]
mod tests {
    use rimu_store::{MailboxId, ThreadId};

    use super::*;

    /// An Inbox row from a sender.
    fn from(name: Option<&str>, email: Option<&str>) -> InboxMessage {
        InboxMessage {
            doc_id: 1,
            thread: ThreadId(1),
            mailbox: MailboxId(1),
            from_name: name.map(str::to_string),
            from_email: email.map(str::to_string),
            subject: String::new(),
            has_attachments: false,
            is_unknown: false,
        }
    }

    #[test]
    fn only_the_address_is_compared_ignoring_case() {
        let blocked: HashSet<String> = ["spam@shop.example".to_string()].into();
        assert!(is_from_blocked(&from(None, Some("Spam@Shop.Example")), &blocked));
        assert!(is_from_blocked(&from(Some("Anna"), Some(" spam@shop.example ")), &blocked));
        assert!(!is_from_blocked(&from(Some("spam@shop.example"), Some("anna@example.com")), &blocked));
        assert!(!is_from_blocked(&from(Some("spam@shop.example"), None), &blocked));
        assert!(!is_from_blocked(&from(None, Some("spam@shop.example.org")), &blocked));
    }
}
