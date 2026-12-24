//! Folder management: what may be created, renamed or deleted, worked out
//! from the store before anything goes to the server, and the local half of
//! a rename.
//!
//! The sync engine (`rimu_sync::create_mailbox_in`, `rename_mailbox`,
//! `delete_mailbox`) asks for a plan here, sends the command, and comes
//! back to record the result. See "Folder management" in
//! `docs/architecture.md`.

use rimu_search::{rewrite_label_terms, rewrite_mailbox_terms};
use rimu_store::{
    decode_mailbox_name, delimiter_for, encode_mailbox_name, is_below, label_spelling, subtree_of, Account, AccountId,
    Mailbox, MailboxId, MailboxRenamed,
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
/// Inputs: the account and its mailboxes. Returns true when its folders are
/// labels by its sign-in or IMAP host ([`Account::uses_labels`], the
/// predicate the app's label wording uses too) or a mailbox sits in Gmail's
/// `[Gmail]` container.
fn is_gmail(account: &Account, mailboxes: &[Mailbox]) -> bool {
    account.uses_labels()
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

/// How two folder names are compared for "already exists".
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum NameComparison {
    /// The names as the server lists them, exactly: IMAP folder names are
    /// case-sensitive on most servers.
    Exact,
    /// The names as people read them (decoded from modified UTF-7), Unicode
    /// lowercased: Gmail label names ignore letter case.
    IgnoringCase,
}

impl NameComparison {
    /// The comparison for an account.
    ///
    /// Input: whether the account is on Gmail ([`is_gmail`]). Returns
    /// [`NameComparison::IgnoringCase`] for Gmail, else
    /// [`NameComparison::Exact`].
    fn for_account(gmail: bool) -> Self {
        if gmail {
            NameComparison::IgnoringCase
        } else {
            NameComparison::Exact
        }
    }

    /// A full name in the form this comparison compares.
    ///
    /// Input: the name in modified UTF-7. Returns it unchanged for
    /// [`NameComparison::Exact`], decoded and lowercased for
    /// [`NameComparison::IgnoringCase`]. The delimiter is ASCII and kept by
    /// both, so the result still splits at it.
    fn key(self, wire_name: &str) -> String {
        match self {
            NameComparison::Exact => wire_name.to_string(),
            NameComparison::IgnoringCase => decode_mailbox_name(wire_name).to_lowercase(),
        }
    }
}

/// Whether a full name is taken: it is the Inbox's (`INBOX` in any letter
/// case at the top level, on every account, since IMAP reads that name
/// without case), a stored folder has it, or a stored folder lies below it
/// (a container the server lists as not selectable).
///
/// Inputs: the account's mailboxes, the name in modified UTF-7, the
/// delimiter, the folders to leave out (the one being renamed and those
/// below it, which move with it) and how names are compared. Returns true
/// when taken.
fn name_taken(
    mailboxes: &[Mailbox],
    wire_name: &str,
    delimiter: char,
    except: &[MailboxId],
    comparison: NameComparison,
) -> bool {
    if wire_name.eq_ignore_ascii_case("INBOX") {
        return true;
    }
    let wanted = comparison.key(wire_name);
    mailboxes.iter().filter(|m| !except.contains(&m.id)).any(|m| {
        let name = comparison.key(&m.name);
        name == wanted || is_below(&name, &wanted, delimiter)
    })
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
    /// (compared exactly, except on Gmail, whose labels ignore letter
    /// case) or it is `INBOX` in any case at the top level. On Gmail a
    /// folder cannot go inside a special folder. Returns the plan, or [`CoreError::Folder`] (`NotFound` for a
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
        let gmail = is_gmail(&row, &mailboxes);
        if let Some(parent) = &parent {
            if gmail && is_protected(parent, delimiter) {
                return Err(FolderRefusal::Protected.into());
            }
        }
        let wire_name = match &parent {
            Some(parent) => format!("{}{delimiter}{leaf}", parent.name),
            None => leaf,
        };
        if name_taken(&mailboxes, &wire_name, delimiter, &[], NameComparison::for_account(gmail)) {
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
    /// [`Core::plan_create`] would refuse, or one a sibling has (compared
    /// as there). A new name that differs from the folder's own only in
    /// letter case is not taken by the folder or the folders below it, also
    /// on Gmail: the server decides, and its refusal reads as
    /// [`FolderRefusal::Exists`]. Returns the plan
    /// ([`RenamePlan::unchanged`] when the name is the same).
    pub fn plan_rename(&self, account: AccountId, mailbox: MailboxId, name: &str) -> Result<RenamePlan> {
        let account_row = self.store().account(account)?;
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
        let comparison = NameComparison::for_account(is_gmail(&account_row, &mailboxes));
        if name_taken(&mailboxes, &plan.new_wire_name, delimiter, &ids, comparison) {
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
    /// ignored), or whose `label:` term does ([`renamed_label`]), to the new
    /// name, in one transaction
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
        let rename_label = |label: &str| renamed_label(label, &old_read, &new_read, delimiter);
        let rewrite = |query: &str| {
            let folders = rewrite_mailbox_terms(query, &rename);
            rewrite_label_terms(folders.as_deref().unwrap_or(query), &rename_label).or(folders)
        };
        Ok(self.store().rename_mailbox_tree(plan.mailbox.id, &old_wire, &plan.new_wire_name, &rewrite)?)
    }
}

/// What a `label:` that names a renamed folder, or one below it, says now.
///
/// Inputs: the label as typed, the folder's full name before and after, as
/// people read them, and the delimiter in them. The label can be written in
/// any way [`label_spelling`] knows. Returns the new full name, with `/`
/// between folders, and what the label had below it, or `None` when the
/// label is another one.
fn renamed_label(label: &str, old: &str, new: &str, delimiter: char) -> Option<String> {
    let end = label.char_indices().map(|(at, _)| at).chain([label.len()]).nth(old.chars().count())?;
    let (name, below) = label.split_at(end);
    let is_it = label_spelling(name, Some(delimiter)) == label_spelling(old, Some(delimiter));
    let is_whole = below.is_empty() || below.starts_with(['/', delimiter]);
    (is_it && is_whole).then(|| format!("{}{below}", new.replace(delimiter, "/")))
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

    /// A label follows its folder's new name, however it is written.
    #[test]
    fn a_label_is_renamed_with_its_folder() {
        let renamed = |label: &str| renamed_label(label, "Work.Old Plans", "Jobs.2026", '.');
        for (label, expected) in [
            ("Work/Old Plans", Some("Jobs/2026")),
            ("work/old-plans", Some("Jobs/2026")),
            ("work.old-plans/june", Some("Jobs/2026/june")),
            ("work/old-plansandmore", None),
            ("old-plans", None),
            ("work", None),
            ("", None),
        ] {
            assert_eq!(renamed(label).as_deref(), expected, "{label}");
        }
    }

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
        for comparison in [NameComparison::Exact, NameComparison::IgnoringCase] {
            assert!(name_taken(&boxes, "A", '/', &[], comparison), "{comparison:?}");
            assert!(!name_taken(&boxes, "A", '/', &[MailboxId(1)], comparison), "{comparison:?}");
            assert!(name_taken(&boxes, "B", '/', &[], comparison), "a container: {comparison:?}");
            assert!(!name_taken(&boxes, "B", '/', &[MailboxId(2)], comparison), "{comparison:?}");
        }
        assert!(!name_taken(&boxes, "a", '/', &[], NameComparison::Exact), "exact comparison");
        assert!(!name_taken(&boxes, "b", '/', &[], NameComparison::Exact));
    }

    #[test]
    fn on_gmail_names_are_compared_as_read_and_without_case() {
        let boxes = [row(1, "Projects", None), row(2, "Projects/Alpha", None), row(3, "&BCEERwQ1BEIEMA-", None)];
        let fold = NameComparison::IgnoringCase;
        assert!(name_taken(&boxes, "projects", '/', &[], fold));
        assert!(name_taken(&boxes, "PROJECTS/alpha", '/', &[], fold));
        assert!(name_taken(&boxes, &encode_mailbox_name("сЧЕТА"), '/', &[], fold), "Unicode, decoded");
        assert!(!name_taken(&boxes, "Projects 2", '/', &[], fold));
        // Renaming "Projects" to "projects": itself and the labels inside it move along.
        assert!(!name_taken(&boxes, "projects", '/', &[MailboxId(1), MailboxId(2)], fold));
    }

    #[test]
    fn the_inbox_name_is_taken_in_any_case_at_the_top_level_only() {
        let boxes = [row(1, "Work", None)];
        for comparison in [NameComparison::Exact, NameComparison::IgnoringCase] {
            for name in ["INBOX", "inbox", "Inbox", "iNbOx"] {
                assert!(name_taken(&[], name, '/', &[], comparison), "{name} {comparison:?}");
            }
            assert!(!name_taken(&boxes, "Work/inbox", '/', &[], comparison), "{comparison:?}");
            assert!(!name_taken(&boxes, "Inboxes", '/', &[], comparison), "{comparison:?}");
        }
    }

    #[test]
    fn the_comparison_follows_the_account() {
        assert_eq!(NameComparison::for_account(true), NameComparison::IgnoringCase);
        assert_eq!(NameComparison::for_account(false), NameComparison::Exact);
    }

    #[test]
    fn a_prefix_is_found_whatever_its_case() {
        assert_eq!(strip_prefix_ignoring_case("projects/2026", "Projects"), Some("/2026"));
        assert_eq!(strip_prefix_ignoring_case("СЧЕТА", "Счета"), Some(""));
        assert_eq!(strip_prefix_ignoring_case("Pro", "Projects"), None);
        assert_eq!(strip_prefix_ignoring_case("Other", "Projects"), None);
    }
}
