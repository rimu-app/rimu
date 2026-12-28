//! Turning search state filters (`in:`, `label:`, `is:`, `has:`) into the
//! sets of messages they let through.

use std::cell::OnceCell;
use std::sync::Arc;

use rimu_model::{DocId, DocSet};
use rimu_search::{Flag, GroupSets, ParsedQuery, StateFilter};
use rimu_store::{Flags, MailboxId, MailboxRole, SentMark, Store};

use crate::error::Result;

/// Flags a message is taken to have when a search is asked about it
/// ([`crate::Core::search_among`]), whatever the store says.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AssumedFlags {
    /// The message.
    pub doc: DocId,
    /// Whether it is read; `None` for what the store says.
    pub read: Option<bool>,
    /// Whether it is starred; `None` for what the store says.
    pub starred: Option<bool>,
}

/// What the store lets through of a query.
pub(crate) struct Scope {
    /// The messages allowed by what holds for the whole query; `None` when
    /// that is every message.
    pub allow: Option<DocSet>,
    /// The sets of the filters inside groups.
    pub groups: GroupSets,
}

/// Resolve the state filters of a query against the store.
///
/// Inputs: the store, the parsed query and the flags some messages are taken
/// to have instead of their own. Messages in Trash and Junk are
/// excluded unless the query names a mailbox or asks for all of them; when
/// only a filter inside a group does, they are excluded where that filter is
/// not what lets a message through ([`GroupSets::hidden`]). Messages being
/// deleted for good are never allowed. Returns the sets.
pub(crate) fn resolve(store: &Store, query: &ParsedQuery, assumed: &[AssumedFlags]) -> Result<Scope> {
    let sets = Sets { store, assumed, all: OnceCell::new() };
    let mut allow: Option<DocSet> = None;
    for filter in &query.state_filters {
        if let Some((docs, exclude)) = sets.of(filter)? {
            sets.narrow(&mut allow, &docs, exclude)?;
        }
    }
    let mut groups = GroupSets::default();
    for filter in query.group_states() {
        if groups.states.contains_key(filter) {
            continue;
        }
        if let Some((docs, exclude)) = sets.of(filter)? {
            let mut allowed = None;
            sets.narrow(&mut allowed, &docs, exclude)?;
            groups.states.insert(filter.clone(), Arc::new(allowed.unwrap_or_default()));
        }
    }

    let shows_all = |filter: &StateFilter| filter.names_mailbox() || *filter == StateFilter::AllMailboxes;
    if !query.state_filters.iter().any(shows_all) {
        let mut hidden = store.mailboxes_with_role(MailboxRole::Trash)?;
        hidden.extend(store.mailboxes_with_role(MailboxRole::Junk)?);
        let docs = docs_in(store, &hidden)?;
        if docs.is_empty() {
            // Nothing to hide.
        } else if query.group_states().into_iter().any(shows_all) {
            groups.hidden = Some(Arc::new(docs));
        } else {
            sets.narrow(&mut allow, &docs, true)?;
        }
    }
    let deleted = store.docs_being_deleted()?;
    if !deleted.is_empty() {
        sets.narrow(&mut allow, &deleted, true)?;
    }
    Ok(Scope { allow, groups })
}

/// Reads the sets of one query from the store.
struct Sets<'a> {
    /// The store.
    store: &'a Store,
    /// The flags some messages are taken to have.
    assumed: &'a [AssumedFlags],
    /// Every message, once it was needed.
    all: OnceCell<DocSet>,
}

impl Sets<'_> {
    /// The messages a filter is about.
    ///
    /// Input: the filter. Returns them, and whether the filter excludes them
    /// instead of asking for them; `None` for one that lets everything
    /// through.
    fn of(&self, filter: &StateFilter) -> Result<Option<(DocSet, bool)>> {
        let store = self.store;
        Ok(Some(match filter {
            StateFilter::InMailbox { mailbox, negated } => {
                let mut docs = docs_in(store, &store.mailboxes_matching(mailbox)?)?;
                if MailboxRole::named(mailbox) == Some(MailboxRole::Archive) {
                    docs.union_with(&archived_in_all_mail(store)?);
                }
                (docs, *negated)
            }
            StateFilter::Label { label, negated } => (docs_in(store, &store.mailboxes_labelled(label)?)?, *negated),
            StateFilter::Is { flag, negated } => match flag {
                Flag::Read => (self.flagged(Flags::SEEN, |assumed| assumed.read)?, *negated),
                Flag::Unread => (self.flagged(Flags::SEEN, |assumed| assumed.read)?, !negated),
                Flag::Starred => (self.flagged(Flags::FLAGGED, |assumed| assumed.starred)?, *negated),
                Flag::Answered => (store.marked_docs(SentMark::Answered)?, *negated),
                Flag::Forwarded => (store.marked_docs(SentMark::Forwarded)?, *negated),
                Flag::Snoozed => (store.snoozed_docs()?, *negated),
            },
            StateFilter::HasAttachment { negated } => (store.docs_with_attachments()?, *negated),
            StateFilter::AllMailboxes => return Ok(None),
        }))
    }

    /// The messages with a flag, some of them as they are taken to be.
    ///
    /// Inputs: the flag, and how an assumption speaks of it. Returns the
    /// messages; one the store does not have is never added.
    fn flagged(&self, flag: Flags, assumption: impl Fn(&AssumedFlags) -> Option<bool>) -> Result<DocSet> {
        let mut docs = self.store.flagged_docs(flag)?;
        for assumed in self.assumed {
            match assumption(assumed) {
                Some(true) if self.all()?.contains(assumed.doc) => {
                    docs.insert(assumed.doc);
                }
                Some(false) => {
                    docs.remove(assumed.doc);
                }
                Some(true) | None => {}
            }
        }
        Ok(docs)
    }

    /// Narrow `allow` by one filter.
    ///
    /// Inputs: the running allow-list (`None` means "everything"), the
    /// filter's messages and whether the filter excludes them. Returns
    /// nothing; `allow` is updated in place.
    fn narrow(&self, allow: &mut Option<DocSet>, docs: &DocSet, exclude: bool) -> Result<()> {
        let mut current = match allow.take() {
            Some(set) => set,
            None if exclude => self.all()?.clone(),
            None => {
                *allow = Some(docs.clone());
                return Ok(());
            }
        };
        if exclude {
            current.subtract(docs);
        } else {
            current.intersect_with(docs);
        }
        *allow = Some(current);
        Ok(())
    }

    /// Every message that has a copy, read from the store once.
    fn all(&self) -> Result<&DocSet> {
        match self.all.get() {
            Some(all) => Ok(all),
            None => {
                let all = self.store.all_docs()?;
                Ok(self.all.get_or_init(|| all))
            }
        }
    }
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
