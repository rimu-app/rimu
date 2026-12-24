//! Turning search state filters (`in:`, `is:`) into an allow-list.

use rimu_model::DocSet;
use rimu_search::{Flag, StateFilter};
use rimu_store::{Flags, MailboxId, MailboxRole, Store};

use crate::error::Result;

/// Resolve the state filters of a query against the store.
///
/// Inputs: the store and the filters from the parsed query. Unless the query
/// names a mailbox or asks for all of them, messages in Trash and Junk are
/// excluded. Messages being deleted for good are never allowed. Returns
/// `None` when every message is allowed, otherwise the set of allowed
/// message ids.
pub(crate) fn allow_list(store: &Store, filters: &[StateFilter]) -> Result<Option<DocSet>> {
    let mut allow: Option<DocSet> = None;
    let mut names_mailbox = false;
    let mut all_mailboxes = false;

    for filter in filters {
        match filter {
            StateFilter::InMailbox { mailbox, negated } => {
                let mut docs = docs_in(store, &store.mailboxes_matching(mailbox)?)?;
                if MailboxRole::named(mailbox) == Some(MailboxRole::Archive) {
                    docs.union_with(&archived_in_all_mail(store)?);
                }
                names_mailbox |= !negated;
                apply(store, &mut allow, &docs, *negated)?;
            }
            StateFilter::Is { flag, negated } => {
                let (docs, inverted) = match flag {
                    Flag::Read => (store.flagged_docs(Flags::SEEN)?, false),
                    Flag::Unread => (store.flagged_docs(Flags::SEEN)?, true),
                    Flag::Starred => (store.flagged_docs(Flags::FLAGGED)?, false),
                };
                apply(store, &mut allow, &docs, negated ^ inverted)?;
            }
            StateFilter::AllMailboxes => all_mailboxes = true,
        }
    }

    if !names_mailbox && !all_mailboxes {
        let mut hidden = store.mailboxes_with_role(MailboxRole::Trash)?;
        hidden.extend(store.mailboxes_with_role(MailboxRole::Junk)?);
        let docs = docs_in(store, &hidden)?;
        if !docs.is_empty() {
            apply(store, &mut allow, &docs, true)?;
        }
    }
    let deleted = store.docs_being_deleted()?;
    if !deleted.is_empty() {
        apply(store, &mut allow, &deleted, true)?;
    }
    Ok(allow)
}

/// The archived messages of the accounts that have no archive folder but
/// Gmail's All Mail, where archiving means leaving the inbox.
///
/// Input: the store. Returns the messages in those accounts' All Mail that
/// are not also in their inbox.
fn archived_in_all_mail(store: &Store) -> Result<DocSet> {
    let mut archived = DocSet::new();
    for account in store.accounts()? {
        let mailboxes = store.mailboxes(account.id)?;
        let with_role = |role: MailboxRole| -> Vec<MailboxId> {
            mailboxes.iter().filter(|m| m.role == Some(role)).map(|m| m.id).collect()
        };
        if !with_role(MailboxRole::Archive).is_empty() {
            continue;
        }
        let mut docs = docs_in(store, &with_role(MailboxRole::All))?;
        docs.subtract(&docs_in(store, &with_role(MailboxRole::Inbox))?);
        archived.union_with(&docs);
    }
    Ok(archived)
}

/// Union of the messages in the given mailboxes.
///
/// Inputs: the store and mailbox ids. Returns the set of message ids.
fn docs_in(store: &Store, mailboxes: &[MailboxId]) -> Result<DocSet> {
    let mut docs = DocSet::new();
    for mailbox in mailboxes {
        docs.union_with(&store.mailbox_docs(*mailbox)?);
    }
    Ok(docs)
}

/// Narrow `allow` by one filter.
///
/// Inputs: the store, the running allow-list (`None` means "everything"), the
/// filter's document set and whether the filter excludes that set. Returns
/// nothing; `allow` is updated in place.
fn apply(store: &Store, allow: &mut Option<DocSet>, docs: &DocSet, exclude: bool) -> Result<()> {
    let current = match allow.take() {
        Some(set) => set,
        None if exclude => store.all_docs()?,
        None => {
            *allow = Some(docs.clone());
            return Ok(());
        }
    };
    let mut current = current;
    if exclude {
        current.subtract(docs);
    } else {
        current.intersect_with(docs);
    }
    *allow = Some(current);
    Ok(())
}
