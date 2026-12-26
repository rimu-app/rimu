//! Removing an account, and what becomes of the mail that waited to go out.
//!
//! The outbox goes with its account, so whoever removes one is told what was
//! in it: a message that surely was not sent comes back as the draft it was
//! made from, and one that is not coming back, with the reason. Those drafts,
//! and the saved ones that do not go with the account, are kept by the store
//! without an account (`left_drafts.rs` there) until the user gives them one
//! or throws them away.

use rimu_store::{
    Account, AccountId, AuthKind, DraftContent, DraftId, GoingDrafts, ImapSecurity, OutboxId, OutboxState,
    RemovedOutgoing, SignatureOptions, UnsentDraft,
};

use crate::outbox::draft_of_outgoing;
use crate::{Core, Result};

/// What was deleted with an account.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemovedAccount {
    /// How many messages were deleted locally.
    pub messages: usize,
    /// The saved drafts that did not go with it, now without an account.
    pub drafts: Vec<DraftId>,
    /// The messages that were not handed to the server, oldest first, as the
    /// drafts without an account they are now.
    pub unsent: Vec<UnsentDraft>,
    /// The other messages not known to be sent, oldest first.
    pub undelivered: Vec<UndeliveredMessage>,
}

/// A message of a removed account that does not come back as a draft: the
/// server may have it, or it could not be read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UndeliveredMessage {
    /// Its entry in the outbox.
    pub id: OutboxId,
    /// Its subject.
    pub subject: String,
    /// What is known about it, as the outbox says it.
    pub error: String,
}

impl Core {
    /// Remove an account and all mail that belongs only to it, and say what
    /// its outbox held.
    ///
    /// Input: the account. Its saved drafts go with it; otherwise as
    /// [`Core::remove_account_keeping`].
    pub fn remove_account_with_outgoing(&self, account: AccountId) -> Result<RemovedAccount> {
        self.remove_account_keeping(account, None)
    }

    /// Remove an account and all mail that belongs only to it, but not the
    /// drafts the user keeps, and say what its outbox held.
    ///
    /// Inputs: the account and the saved drafts that go with it
    /// ([`rimu_store::Store::drafts_going_with`]; `None` for all). Deletes as
    /// [`Core::remove_account`], and fails as it does. The other drafts, and
    /// what was in the outbox and surely was not sent, are kept without an
    /// account in the same transaction ([`rimu_store::Store::left_drafts`]). The outbox is read in the transaction that deletes it, so no
    /// message queued meanwhile is missed; one the server accepted is not
    /// named, whether its copy was filed in Sent or not. Returns what was
    /// deleted.
    pub fn remove_account_keeping(&self, account: AccountId, going: Option<&GoingDrafts>) -> Result<RemovedAccount> {
        let owner = self.store().account(account)?;
        let mut undelivered = Vec::new();
        let removed = self.store().remove_account_with_outgoing(account, going, &mut |message| {
            match returned(message, &owner) {
                Returned::Sent => None,
                Returned::Unsent(draft) => Some(*draft),
                Returned::Undelivered(error) => {
                    let (id, subject) = (message.item.id, message.item.subject.clone());
                    undelivered.push(UndeliveredMessage { id, subject, error });
                    None
                }
            }
        })?;
        // Its key signs and opens nothing from now on (the app keeps the
        // stored key, for the day the account is added again).
        self.forget_pgp_account(account);
        if let Err(error) = self.remove_deleted_entries() {
            tracing::warn!(%error, "the messages of a removed account are still in the search index");
        }
        Ok(RemovedAccount {
            messages: removed.messages.len(),
            drafts: removed.drafts,
            unsent: removed.unsent,
            undelivered,
        })
    }
}

/// What becomes of a message in the outbox of a removed account.
enum Returned {
    /// The server accepted it.
    Sent,
    /// It was not handed over: the draft it becomes.
    Unsent(Box<DraftContent>),
    /// It does not come back, for this reason.
    Undelivered(String),
}

/// The draft an unsent message becomes when nobody can tell which account it
/// was queued in.
///
/// Input: the message. Returns `None` for one the server has or may have, and
/// for one that cannot be read. The account's signature is not known: one that
/// was put after a quoted original stays as [`draft_of_outgoing`] finds it.
pub(crate) fn unsent_of_unknown_account(message: &RemovedOutgoing) -> Option<DraftContent> {
    let owner = Account {
        id: message.item.account,
        email: message.item.mail_from.clone(),
        display_name: String::new(),
        label: String::new(),
        imap: None,
        imap_security: ImapSecurity::default(),
        smtp: None,
        signature: String::new(),
        signature_options: SignatureOptions::default(),
        auth: AuthKind::default(),
        username: None,
    };
    match returned(message, &owner) {
        Returned::Unsent(draft) => Some(*draft),
        Returned::Sent | Returned::Undelivered(_) => None,
    }
}

/// Decide what becomes of a message in the outbox of a removed account.
///
/// Inputs: the message and its account as it was.
fn returned(message: &RemovedOutgoing, owner: &Account) -> Returned {
    match message.item.state {
        OutboxState::Sent => return Returned::Sent,
        OutboxState::Queued | OutboxState::Sending | OutboxState::Failed => {}
    }
    if let Some(doubt) = message.item.delivery_doubt() {
        return Returned::Undelivered(doubt);
    }
    let Some(raw) = &message.raw else {
        return Returned::Undelivered("Could not read the message".into());
    };
    match draft_of_outgoing(&message.item, raw, &message.files, message.footer.as_deref(), owner) {
        Ok(draft) => Returned::Unsent(Box::new(draft.content)),
        Err(error) => Returned::Undelivered(format!("Could not read the message: {error}")),
    }
}
