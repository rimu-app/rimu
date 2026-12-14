//! Folder management: what may be created, renamed or deleted, worked out
//! from the store before anything goes to the server, and the local half of
//! a rename.
//!
//! The sync engine (`rimu_sync::create_mailbox_in`, `rename_mailbox`,
//! `delete_mailbox`) asks for a plan here, sends the command, and comes
//! back to record the result. See "Folder management" in
//! `docs/architecture.md`.

use rimu_store::{
    decode_mailbox_name, delimiter_for, encode_mailbox_name, is_below, subtree_of, Account, AccountId, Mailbox,
    MailboxId, MailboxRenamed,
};

use crate::{Core, CoreError, Result};

/// Gmail's container of its system labels, as people read it.
const GMAIL_CONTAINERS: [&str; 2] = ["[Gmail]", "[Google Mail]"];

/// Why a folder name was refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MailboxNameProblem {
    /// Nothing but spaces.
    Empty,
    /// It has the server's hierarchy delimiter in it, which would make it a
    /// path of several folders.
    ContainsDelimiter(char),
    /// It has a control character (a line break, a tab).
    ControlCharacter,
}

/// Why a folder change was refused. Each reads well after "Rename failed: ",
/// "Delete failed: " or "Create failed: ".
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum FolderRefusal {
    /// The folder (or one below it) is a special folder of the account
    /// (Inbox, Sent, Drafts, Trash, Spam, Archive, All Mail) or one of
    /// Gmail's own; on Gmail, also creating inside a special folder.
    #[error("this is a special folder of the mail service")]
    Protected,
    /// A queued change (a move, a flag, a label) or a message waiting for
    /// its server copy still involves the folder or one below it.
    #[error("this folder has changes that are still being sent")]
    Busy,
    /// The name cannot be used.
    #[error("{}", name_problem_text(*.0))]
    NameInvalid(MailboxNameProblem),
    /// A folder of that name already exists in the same place.
    #[error("a folder with this name already exists here")]
    Exists,
}

/// The words for a refused name.
///
/// Input: the problem. Returns a phrase that reads after "Rename failed: ".
fn name_problem_text(problem: MailboxNameProblem) -> String {
    match problem {
        MailboxNameProblem::Empty => "the name is empty".to_string(),
        MailboxNameProblem::ContainsDelimiter(delimiter) => format!("a folder name cannot contain “{delimiter}”"),
        MailboxNameProblem::ControlCharacter => "the name contains a control character".to_string(),
    }
}

/// A folder to create, as worked out by [`Core::plan_create`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CreatePlan {
    /// The full name to send, in modified UTF-7.
    pub wire_name: String,
    /// The delimiter the name was built with, when the server's is known;
    /// stored with the new row.
    pub delimiter: Option<char>,
}

/// A folder to rename, as worked out by [`Core::plan_rename`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RenamePlan {
    /// The folder as stored now.
    pub mailbox: Mailbox,
    /// Its new full name, in modified UTF-7.
    pub new_wire_name: String,
    /// The delimiter of its hierarchy.
    pub delimiter: char,
}

impl RenamePlan {
    /// Whether the new name is the one it has: nothing to do.
    ///
    /// Returns true when the names are equal.
    pub fn unchanged(&self) -> bool {
        self.new_wire_name == self.mailbox.name
    }
}

/// A folder to delete, as worked out by [`Core::plan_delete`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeletePlan {
    /// The folder, then the stored folders below it in tree order.
    pub subtree: Vec<Mailbox>,
    /// The delimiter of its hierarchy.
    pub delimiter: char,
}

impl DeletePlan {
    /// The folder itself.
    ///
    /// Returns the first row of the subtree.
    pub fn mailbox(&self) -> &Mailbox {
        &self.subtree[0]
    }
}

/// Whether an account is on Gmail, from what the store knows.
///
/// Inputs: the account and its mailboxes. Returns true when its IMAP server
/// is Google's or a mailbox sits in Gmail's `[Gmail]` container.
fn is_gmail(account: &Account, mailboxes: &[Mailbox]) -> bool {
    let host = account.imap.as_ref().map(|(host, _)| host.to_ascii_lowercase()).unwrap_or_default();
    host == "imap.gmail.com"
        || host == "imap.googlemail.com"
        || mailboxes.iter().any(|m| {
            let name = decode_mailbox_name(&m.name);
            GMAIL_CONTAINERS.iter().any(|container| is_below(&name, container, '/'))
        })
}

/// Whether a folder belongs to the mail service rather than the user.
///
/// Inputs: the folder and its delimiter. Returns true for a folder with a
/// role, Gmail's container and the folders directly in it (its system
/// labels: Important, Starred and the like).
fn is_protected(mailbox: &Mailbox, delimiter: char) -> bool {
    if mailbox.role.is_some() {
        return true;
    }
    let name = decode_mailbox_name(&mailbox.name);
    GMAIL_CONTAINERS.iter().any(|container| {
        name == *container
            || name
                .strip_prefix(container)
                .and_then(|rest| rest.strip_prefix(delimiter))
                .is_some_and(|leaf| !leaf.contains(delimiter))
    })
}

/// Check a folder name as typed and write it for the server.
///
/// Inputs: the name (surrounding spaces are dropped) and the delimiter of
/// the hierarchy it goes into. Returns the name in modified UTF-7, or the
/// problem.
fn checked_leaf(name: &str, delimiter: char) -> std::result::Result<String, MailboxNameProblem> {
    let name = name.trim();
    if name.is_empty() {
        return Err(MailboxNameProblem::Empty);
    }
    if name.chars().any(char::is_control) {
        return Err(MailboxNameProblem::ControlCharacter);
    }
    if name.contains(delimiter) {
        return Err(MailboxNameProblem::ContainsDelimiter(delimiter));
    }
    Ok(encode_mailbox_name(name))
}

/// Whether a full name is taken: a stored folder has it, or a stored folder
/// lies below it (a container the server lists as not selectable).
///
/// Inputs: the account's mailboxes, the name in modified UTF-7, the
/// delimiter and a folder to leave out (the one being renamed). Returns true
/// when taken.
fn name_taken(mailboxes: &[Mailbox], wire_name: &str, delimiter: char, except: Option<MailboxId>) -> bool {
    mailboxes
        .iter()
        .filter(|m| Some(m.id) != except)
        .any(|m| m.name == wire_name || is_below(&m.name, wire_name, delimiter))
}

/// A mailbox of an account.
///
/// Inputs: the account's mailboxes, the account and the id. Returns the row,
/// or `NotFound` when the id is not one of the account's.
fn mailbox_of(mailboxes: &[Mailbox], account: AccountId, id: MailboxId) -> Result<Mailbox> {
    mailboxes
        .iter()
        .find(|m| m.id == id && m.account == account)
        .cloned()
        .ok_or(CoreError::Store(rimu_store::StoreError::NotFound("mailbox")))
}

impl Core {
    /// Work out a new folder's full name, refusing what cannot be created.
    ///
    /// Inputs: the account, the folder to create it in (`None` for the top
    /// level) and its name as typed. Looks at the store only. The name is
    /// refused when empty, with a control character or with the
    /// hierarchy's delimiter in it (`/` while the server's is unknown), and
    /// when a stored folder of the account has the full name already
    /// (compared exactly). On Gmail a folder cannot go inside a special
    /// folder. Returns the plan, or [`CoreError::Folder`] (`NotFound` for a
    /// parent that is not the account's).
    pub fn plan_create(&self, account: AccountId, parent: Option<MailboxId>, name: &str) -> Result<CreatePlan> {
        let row = self.store().account(account)?;
        let mailboxes = self.store().mailboxes(account)?;
        let parent = parent.map(|id| mailbox_of(&mailboxes, account, id)).transpose()?;
        let known = match &parent {
            Some(parent) => parent.delimiter.or_else(|| self.store().account_delimiter(account).ok().flatten()),
            None => self.store().account_delimiter(account)?,
        };
        let delimiter = match &parent {
            Some(parent) => delimiter_for(parent, &mailboxes),
            None => known.unwrap_or(rimu_store::FALLBACK_DELIMITER),
        };
        let leaf = checked_leaf(name, delimiter).map_err(FolderRefusal::NameInvalid)?;
        if let Some(parent) = &parent {
            if is_gmail(&row, &mailboxes) && is_protected(parent, delimiter) {
                return Err(FolderRefusal::Protected.into());
            }
        }
        let wire_name = match &parent {
            Some(parent) => format!("{}{delimiter}{leaf}", parent.name),
            None => leaf,
        };
        if name_taken(&mailboxes, &wire_name, delimiter, None) {
            return Err(FolderRefusal::Exists.into());
        }
        Ok(CreatePlan { wire_name, delimiter: known })
    }

    /// Work out a folder's new full name, refusing what cannot be renamed.
    ///
    /// Inputs: the account, the folder and its new name as typed (the
    /// folder stays where it is). Looks at the store only. Refused: a
    /// special folder or one with a special folder below it
    /// ([`FolderRefusal::Protected`]); a folder that local work still waits
    /// on, or with such a folder below it ([`FolderRefusal::Busy`]); a name
    /// [`Core::plan_create`] would refuse, or one a sibling has. Returns the
    /// plan ([`RenamePlan::unchanged`] when the name is the same).
    pub fn plan_rename(&self, account: AccountId, mailbox: MailboxId, name: &str) -> Result<RenamePlan> {
        let mailboxes = self.store().mailboxes(account)?;
        let row = mailbox_of(&mailboxes, account, mailbox)?;
        let delimiter = delimiter_for(&row, &mailboxes);
        let subtree = subtree_of(&row, &mailboxes);
        if subtree.iter().any(|m| is_protected(m, delimiter)) {
            return Err(FolderRefusal::Protected.into());
        }
        let leaf = checked_leaf(name, delimiter).map_err(FolderRefusal::NameInvalid)?;
        let new_wire_name = match row.name.rsplit_once(delimiter) {
            Some((parent, _)) => format!("{parent}{delimiter}{leaf}"),
            None => leaf,
        };
        let plan = RenamePlan { mailbox: row, new_wire_name, delimiter };
        if plan.unchanged() {
            return Ok(plan);
        }
        let ids: Vec<MailboxId> = subtree.iter().map(|m| m.id).collect();
        if self.store().mailboxes_have_local_work(&ids)? {
            return Err(FolderRefusal::Busy.into());
        }
        if name_taken(&mailboxes, &plan.new_wire_name, delimiter, Some(mailbox)) {
            return Err(FolderRefusal::Exists.into());
        }
        Ok(plan)
    }

    /// Work out what deleting a folder takes, refusing what cannot be deleted.
    ///
    /// Inputs: the account and the folder. Looks at the store only. Refused
    /// as [`Core::plan_rename`] refuses a special or busy folder. Returns
    /// the folder with the stored folders below it.
    pub fn plan_delete(&self, account: AccountId, mailbox: MailboxId) -> Result<DeletePlan> {
        let mailboxes = self.store().mailboxes(account)?;
        let row = mailbox_of(&mailboxes, account, mailbox)?;
        let delimiter = delimiter_for(&row, &mailboxes);
        let subtree = subtree_of(&row, &mailboxes);
        if subtree.iter().any(|m| is_protected(m, delimiter)) {
            return Err(FolderRefusal::Protected.into());
        }
        let ids: Vec<MailboxId> = subtree.iter().map(|m| m.id).collect();
        if self.store().mailboxes_have_local_work(&ids)? {
            return Err(FolderRefusal::Busy.into());
        }
        Ok(DeletePlan { subtree, delimiter })
    }

    /// Record a rename the server carried out.
    ///
    /// Input: the plan the rename was sent with. Renames the folder and the
    /// stored folders below it, and rewrites every saved search whose `in:`
    /// or `folder:` term names the folder or one below it (by its full
    /// name as people read it, or as the server lists it; letter case
    /// ignored) to the new name, in one transaction
    /// ([`rimu_store::Store::rename_mailbox_tree`]). Returns what changed.
    pub fn record_rename(&self, plan: &RenamePlan) -> Result<MailboxRenamed> {
        let old_wire = plan.mailbox.name.clone();
        let old_read = decode_mailbox_name(&old_wire);
        let new_read = decode_mailbox_name(&plan.new_wire_name);
        let delimiter = plan.delimiter;
        let rename = |value: &str| -> Option<String> {
            [(&old_read, false), (&old_wire, true)].into_iter().find_map(|(old, wire)| {
                let rest = strip_prefix_ignoring_case(value, old)?;
                if rest.is_empty() {
                    return Some(new_read.clone());
                }
                let below = rest.strip_prefix(delimiter)?;
                let below = if wire { decode_mailbox_name(below) } else { below.to_string() };
                Some(format!("{new_read}{delimiter}{below}"))
            })
        };
        let rewrite = |query: &str| rimu_search::rewrite_mailbox_terms(query, &rename);
        Ok(self.store().rename_mailbox_tree(plan.mailbox.id, &old_wire, &plan.new_wire_name, &rewrite)?)
    }
}

/// `value` without a leading `prefix`, letter case ignored.
///
/// Inputs: the text and the prefix. Returns the rest, or `None` when the
/// text does not start with the prefix.
fn strip_prefix_ignoring_case<'a>(value: &'a str, prefix: &str) -> Option<&'a str> {
    let end = value.char_indices().map(|(at, _)| at).chain([value.len()]).nth(prefix.chars().count())?;
    (value[..end].to_lowercase() == prefix.to_lowercase()).then(|| &value[end..])
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A stored mailbox of account 1.
    fn row(id: i64, name: &str, role: Option<rimu_store::MailboxRole>) -> Mailbox {
        Mailbox {
            id: MailboxId(id),
            account: AccountId(1),
            name: name.into(),
            role,
            uidvalidity: None,
            uidnext: None,
            highestmodseq: None,
            delimiter: Some('/'),
        }
    }

    #[test]
    fn names_are_checked_and_encoded() {
        assert_eq!(checked_leaf("  Счета ", '/'), Ok("&BCEERwQ1BEIEMA-".to_string()));
        assert_eq!(checked_leaf("R&D", '.'), Ok("R&-D".to_string()));
        assert_eq!(checked_leaf("  ", '/'), Err(MailboxNameProblem::Empty));
        assert_eq!(checked_leaf("a/b", '/'), Err(MailboxNameProblem::ContainsDelimiter('/')));
        assert_eq!(checked_leaf("a.b", '/'), Ok("a.b".to_string()), "only the server's delimiter counts");
        assert_eq!(checked_leaf("a.b", '.'), Err(MailboxNameProblem::ContainsDelimiter('.')));
        assert_eq!(checked_leaf("a\tb", '/'), Err(MailboxNameProblem::ControlCharacter));
        assert_eq!(checked_leaf("a\nb", '/'), Err(MailboxNameProblem::ControlCharacter));
    }

    #[test]
    fn special_folders_and_gmails_own_labels_are_protected() {
        use rimu_store::MailboxRole;
        for role in MailboxRole::ALL {
            assert!(is_protected(&row(1, "Anything", Some(role)), '/'), "{role:?}");
        }
        assert!(is_protected(&row(1, "[Gmail]", None), '/'));
        assert!(is_protected(&row(1, "[Gmail]/Important", None), '/'));
        assert!(is_protected(&row(1, "[Google Mail]/Starred", None), '/'));
        assert!(!is_protected(&row(1, "[Gmail]/Mine/Deeper", None), '/'));
        assert!(!is_protected(&row(1, "Work", None), '/'));
        assert!(!is_protected(&row(1, "Gmail/Important", None), '/'));
    }

    #[test]
    fn a_name_is_taken_by_a_folder_or_by_folders_below_it() {
        let boxes = [row(1, "A", None), row(2, "B/c", None)];
        assert!(name_taken(&boxes, "A", '/', None));
        assert!(!name_taken(&boxes, "A", '/', Some(MailboxId(1))));
        assert!(name_taken(&boxes, "B", '/', None), "a container the server does not list as selectable");
        assert!(!name_taken(&boxes, "a", '/', None), "exact comparison");
    }

    #[test]
    fn a_prefix_is_found_whatever_its_case() {
        assert_eq!(strip_prefix_ignoring_case("projects/2026", "Projects"), Some("/2026"));
        assert_eq!(strip_prefix_ignoring_case("СЧЕТА", "Счета"), Some(""));
        assert_eq!(strip_prefix_ignoring_case("Pro", "Projects"), None);
        assert_eq!(strip_prefix_ignoring_case("Other", "Projects"), None);
    }
}
