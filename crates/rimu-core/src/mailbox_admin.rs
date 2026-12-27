//! Folder management: what may be created, renamed, moved or deleted, worked
//! out from the store before anything goes to the server, and the local half
//! of a rename or a move.
//!
//! The sync engine (`rimu_sync::create_mailbox_in`, `rename_mailbox`,
//! `move_mailbox`, `delete_mailbox`) asks for a plan here, sends the command, and comes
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
/// "Move failed: ", "Delete failed: " or "Create failed: ".
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum FolderRefusal {
    /// The folder (or one below it) is a special folder of the account
    /// (Inbox, Sent, Drafts, Trash, Spam, Archive, All Mail) or one of
    /// Gmail's own; on Gmail, also creating inside a special folder or
    /// moving into one.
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
    /// The folder would be moved into itself or a folder inside it.
    #[error("a folder cannot be moved into itself")]
    IntoItself,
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

/// Where a folder is moved to ([`Core::plan_move`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MoveParent {
    /// The top level, where [`Core::plan_create`] puts a folder without a
    /// parent.
    TopLevel,
    /// Inside a stored folder.
    Mailbox(MailboxId),
    /// Inside the folder of this full name, as people read it (decoded, with
    /// the server's delimiter between its levels). It need not be a mailbox:
    /// a server can have "Alarm.com/Notion" and list no "Alarm.com".
    Named(String),
}

/// A folder to rename or to move, as worked out by [`Core::plan_rename`] or
/// [`Core::plan_move`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RenamePlan {
    /// The folder as stored now.
    pub mailbox: Mailbox,
    /// Its new full name, in modified UTF-7.
    pub new_wire_name: String,
    /// The delimiter of its hierarchy.
    pub delimiter: char,
    /// The delimiter of the hierarchy its new name is in, when known. It is
    /// another one only for a folder without stored subfolders.
    pub new_delimiter: Option<char>,
}

impl RenamePlan {
    /// Whether the new full name is the one it has: nothing to do.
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
/// role and for Gmail's own ([`is_gmails_own`]).
fn is_protected(mailbox: &Mailbox, delimiter: char) -> bool {
    mailbox.role.is_some() || is_gmails_own(&decode_mailbox_name(&mailbox.name), delimiter)
}

/// Whether a full name is one Gmail keeps for itself.
///
/// Inputs: the name as people read it and the delimiter in it. Returns true
/// for Gmail's container and the folders directly in it (its system labels:
/// Important, Starred and the like).
fn is_gmails_own(name: &str, delimiter: char) -> bool {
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
    checked_level(name.trim(), delimiter)
}

/// Check one level of a folder's full name and write it for the server.
///
/// Inputs: the level's name, taken as it is, and the delimiter of the
/// hierarchy. Returns the name in modified UTF-7, or the problem.
fn checked_level(name: &str, delimiter: char) -> std::result::Result<String, MailboxNameProblem> {
    if name.trim().is_empty() {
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

/// Where a folder is created or moved to.
#[derive(Debug)]
struct Place {
    /// The full name, in modified UTF-7, of the folder it goes into, or
    /// `None` for the top level.
    parent: Option<String>,
    /// Whether that folder belongs to the mail service ([`is_protected`]).
    protected: bool,
    /// The server's delimiter there, when known.
    known_delimiter: Option<char>,
}

impl Place {
    /// The delimiter names are built with there.
    ///
    /// Returns the server's, or `/` while it is unknown.
    fn delimiter(&self) -> char {
        self.known_delimiter.unwrap_or(rimu_store::FALLBACK_DELIMITER)
    }

    /// Refuse a place that takes no folders.
    ///
    /// Input: whether the account is on Gmail ([`is_gmail`]). Returns
    /// [`FolderRefusal::Protected`] for a special folder on Gmail; elsewhere
    /// the server decides.
    fn check(&self, gmail: bool) -> std::result::Result<(), FolderRefusal> {
        if gmail && self.protected {
            return Err(FolderRefusal::Protected);
        }
        Ok(())
    }

    /// Whether it is a folder or lies inside it.
    ///
    /// Inputs: the folder's full name in modified UTF-7, its delimiter and
    /// how names are compared. Returns true when it does.
    fn is_within(&self, folder: &str, delimiter: char, comparison: NameComparison) -> bool {
        let folder = comparison.key(folder);
        self.parent
            .as_ref()
            .map(|parent| comparison.key(parent))
            .is_some_and(|parent| parent == folder || is_below(&parent, &folder, delimiter))
    }

    /// The full name of a folder there.
    ///
    /// Input: the folder's own name in modified UTF-7. Returns the full name:
    /// the parent's, the delimiter and `leaf`, or `leaf` alone at the top
    /// level (a personal namespace such as `INBOX.` is not added).
    fn full_name(&self, leaf: &str) -> String {
        match &self.parent {
            Some(parent) => format!("{parent}{}{leaf}", self.delimiter()),
            None => leaf.to_string(),
        }
    }
}

/// A folder with those below it, unless it has to stay as it is.
///
/// Inputs: the account's mailboxes, the account and the folder. Returns the
/// folder first, then its stored subfolders in tree order, with the
/// delimiter of its hierarchy; [`FolderRefusal::Protected`] when one of them
/// is a special folder, `NotFound` when the folder is not the account's.
fn changeable_tree(mailboxes: &[Mailbox], account: AccountId, mailbox: MailboxId) -> Result<(Vec<Mailbox>, char)> {
    let row = mailbox_of(mailboxes, account, mailbox)?;
    let delimiter = delimiter_for(&row, mailboxes);
    let subtree = subtree_of(&row, mailboxes);
    if subtree.iter().any(|m| is_protected(m, delimiter)) {
        return Err(FolderRefusal::Protected.into());
    }
    Ok((subtree, delimiter))
}

/// Whether a full name is taken: it is the Inbox's (`INBOX` in any letter
/// case at the top level, on every account, since IMAP reads that name
/// without case), a stored folder has it, or a stored folder lies below it
/// (a container the server lists as not selectable).
///
/// Inputs: the account's mailboxes, the name in modified UTF-7, the
/// delimiter, the folders to leave out (the one being renamed or moved and
/// those below it, which move with it) and how names are compared. Returns true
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
    /// Look up where a folder is to be created or moved to.
    ///
    /// Inputs: the account's mailboxes, the account and the parent. The
    /// delimiter is the parent's, else the account's
    /// ([`rimu_store::Store::account_delimiter`]). A parent given by the
    /// exact name of a mailbox is that mailbox; for another name every level
    /// is checked and encoded as a new folder's name is ([`checked_level`]).
    /// Returns the place, `NotFound` for a mailbox that is not the
    /// account's, or [`FolderRefusal::NameInvalid`].
    fn place(&self, mailboxes: &[Mailbox], account: AccountId, parent: &MoveParent) -> Result<Place> {
        let of_account = self.store().account_delimiter(account)?;
        let inside = |mailbox: &Mailbox| {
            let known_delimiter = mailbox.delimiter.or(of_account);
            let protected = is_protected(mailbox, known_delimiter.unwrap_or(rimu_store::FALLBACK_DELIMITER));
            Place { parent: Some(mailbox.name.clone()), protected, known_delimiter }
        };
        match parent {
            MoveParent::TopLevel => Ok(Place { parent: None, protected: false, known_delimiter: of_account }),
            MoveParent::Mailbox(id) => Ok(inside(&mailbox_of(mailboxes, account, *id)?)),
            MoveParent::Named(name) => {
                if let Some(mailbox) = mailboxes.iter().find(|m| decode_mailbox_name(&m.name) == *name) {
                    return Ok(inside(mailbox));
                }
                let delimiter = of_account.unwrap_or(rimu_store::FALLBACK_DELIMITER);
                let levels: std::result::Result<Vec<String>, MailboxNameProblem> =
                    name.split(delimiter).map(|level| checked_level(level, delimiter)).collect();
                Ok(Place {
                    parent: Some(levels.map_err(FolderRefusal::NameInvalid)?.join(&delimiter.to_string())),
                    protected: is_gmails_own(name, delimiter),
                    known_delimiter: of_account,
                })
            }
        }
    }

    /// Refuse a change of a folder's full name that cannot be made yet or
    /// whose new name is taken.
    ///
    /// Inputs: the account's mailboxes, the folder and those below it, the
    /// new full name in modified UTF-7, the delimiter in it and whether the
    /// account is on Gmail ([`is_gmail`]). Returns [`FolderRefusal::Busy`]
    /// when local work waits on one of the folders, and
    /// [`FolderRefusal::Exists`] when a folder outside them has the name
    /// ([`name_taken`]).
    fn check_new_name(
        &self,
        mailboxes: &[Mailbox],
        subtree: &[Mailbox],
        new_wire_name: &str,
        delimiter: char,
        gmail: bool,
    ) -> Result<()> {
        let ids: Vec<MailboxId> = subtree.iter().map(|m| m.id).collect();
        if self.store().mailboxes_have_local_work(&ids)? {
            return Err(FolderRefusal::Busy.into());
        }
        if name_taken(mailboxes, new_wire_name, delimiter, &ids, NameComparison::for_account(gmail)) {
            return Err(FolderRefusal::Exists.into());
        }
        Ok(())
    }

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
        let place = self.place(&mailboxes, account, &parent.map_or(MoveParent::TopLevel, MoveParent::Mailbox))?;
        let leaf = checked_leaf(name, place.delimiter()).map_err(FolderRefusal::NameInvalid)?;
        let gmail = is_gmail(&row, &mailboxes);
        place.check(gmail)?;
        let wire_name = place.full_name(&leaf);
        if name_taken(&mailboxes, &wire_name, place.delimiter(), &[], NameComparison::for_account(gmail)) {
            return Err(FolderRefusal::Exists.into());
        }
        Ok(CreatePlan { wire_name, delimiter: place.known_delimiter })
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
        let (subtree, delimiter) = changeable_tree(&mailboxes, account, mailbox)?;
        let row = subtree[0].clone();
        let leaf = checked_leaf(name, delimiter).map_err(FolderRefusal::NameInvalid)?;
        let new_wire_name = match row.name.rsplit_once(delimiter) {
            Some((parent, _)) => format!("{parent}{delimiter}{leaf}"),
            None => leaf,
        };
        let new_delimiter = row.delimiter;
        let plan = RenamePlan { mailbox: row, new_wire_name, delimiter, new_delimiter };
        if plan.unchanged() {
            return Ok(plan);
        }
        let gmail = is_gmail(&account_row, &mailboxes);
        self.check_new_name(&mailboxes, &subtree, &plan.new_wire_name, delimiter, gmail)?;
        Ok(plan)
    }

    /// Work out a folder's full name inside another parent, refusing what
    /// cannot be moved there.
    ///
    /// Inputs: the account, the folder and where to move it
    /// ([`MoveParent`]). Looks at the store only. The folder's own name stays
    /// as the server lists it. Refused: a special or busy folder, as
    /// [`Core::plan_rename`] refuses it; the folder itself or one below it as
    /// the parent, also one that is no mailbox
    /// ([`FolderRefusal::IntoItself`]); on Gmail a special folder as the
    /// parent; a parent's name with a level that is empty or has a control
    /// character in it; a name that is taken there, compared as for a rename;
    /// and, when the new parent's delimiter is another one than the folder's,
    /// a name with that delimiter in it and a folder with stored folders
    /// below it ([`FolderRefusal::Protected`]). Changes that wait in the new
    /// parent do not matter, since its name stays. Returns the plan, for
    /// [`Core::record_rename`] ([`RenamePlan::unchanged`] when the folder is
    /// there already), or [`CoreError::Folder`] (`NotFound` for a folder or
    /// a parent that is not the account's).
    pub fn plan_move(&self, account: AccountId, mailbox: MailboxId, parent: &MoveParent) -> Result<RenamePlan> {
        let account_row = self.store().account(account)?;
        let mailboxes = self.store().mailboxes(account)?;
        let (subtree, delimiter) = changeable_tree(&mailboxes, account, mailbox)?;
        let place = self.place(&mailboxes, account, parent)?;
        let gmail = is_gmail(&account_row, &mailboxes);
        if place.is_within(&subtree[0].name, delimiter, NameComparison::for_account(gmail)) {
            return Err(FolderRefusal::IntoItself.into());
        }
        let row = subtree[0].clone();
        let leaf = row.name.rsplit_once(delimiter).map_or(row.name.as_str(), |(_, leaf)| leaf);
        let new_wire_name = place.full_name(leaf);
        let splits = leaf.contains(place.delimiter());
        let plan = RenamePlan { mailbox: row, new_wire_name, delimiter, new_delimiter: place.known_delimiter };
        if plan.unchanged() {
            return Ok(plan);
        }
        place.check(gmail)?;
        if splits {
            let problem = MailboxNameProblem::ContainsDelimiter(place.delimiter());
            return Err(FolderRefusal::NameInvalid(problem).into());
        }
        // How a server names the folders below after such a RENAME is not
        // defined, and a wrong guess would lose their ids. The refusal reads
        // as a server's own `CANNOT` does.
        if subtree.len() > 1 && place.delimiter() != delimiter {
            return Err(FolderRefusal::Protected.into());
        }
        self.check_new_name(&mailboxes, &subtree, &plan.new_wire_name, place.delimiter(), gmail)?;
        Ok(plan)
    }

    /// Work out what deleting a folder takes, refusing what cannot be deleted.
    ///
    /// Inputs: the account and the folder. Looks at the store only. Refused
    /// as [`Core::plan_rename`] refuses a special or busy folder. Returns
    /// the folder with the stored folders below it.
    pub fn plan_delete(&self, account: AccountId, mailbox: MailboxId) -> Result<DeletePlan> {
        let mailboxes = self.store().mailboxes(account)?;
        let (subtree, delimiter) = changeable_tree(&mailboxes, account, mailbox)?;
        let ids: Vec<MailboxId> = subtree.iter().map(|m| m.id).collect();
        if self.store().mailboxes_have_local_work(&ids)? {
            return Err(FolderRefusal::Busy.into());
        }
        Ok(DeletePlan { subtree, delimiter })
    }

    /// Record a rename or a move the server carried out.
    ///
    /// Input: the plan its `RENAME` was sent with. Renames the folder and the
    /// stored folders below it, and rewrites every saved search whose `in:`
    /// or `folder:` term names the folder or one below it (by its full
    /// name as people read it, or as the server lists it; letter case
    /// ignored), or whose `label:` term does (`renamed_label`), to the new
    /// name; a folder moved to another hierarchy gets its delimiter. All in
    /// one transaction
    /// ([`rimu_store::Store::rename_mailbox_tree`]). Returns what changed.
    pub fn record_rename(&self, plan: &RenamePlan) -> Result<MailboxRenamed> {
        let old_wire = plan.mailbox.name.clone();
        let old_read = decode_mailbox_name(&old_wire);
        let new_read = decode_mailbox_name(&plan.new_wire_name);
        let delimiter = plan.delimiter;
        let new_delimiter = plan.new_delimiter.unwrap_or(delimiter);
        let rename = |value: &str| -> Option<String> {
            [(&old_read, false), (&old_wire, true)].into_iter().find_map(|(old, wire)| {
                let rest = strip_prefix_ignoring_case(value, old)?;
                if rest.is_empty() {
                    return Some(new_read.clone());
                }
                let below = rest.strip_prefix(delimiter)?;
                let below = if wire { decode_mailbox_name(below) } else { below.to_string() };
                Some(format!("{new_read}{new_delimiter}{below}"))
            })
        };
        let rename_label = |label: &str| renamed_label(label, (&old_read, delimiter), (&new_read, new_delimiter));
        let rewrite = |query: &str| {
            let folders = rewrite_mailbox_terms(query, &rename);
            rewrite_label_terms(folders.as_deref().unwrap_or(query), &rename_label).or(folders)
        };
        let new_name = (plan.new_wire_name.as_str(), plan.new_delimiter);
        Ok(self.store().rename_mailbox_tree(plan.mailbox.id, &old_wire, new_name, &rewrite)?)
    }
}

/// What a `label:` that names a renamed or moved folder, or one below it,
/// says after the change.
///
/// Inputs: the label as typed, and the folder's full name before and after,
/// as people read them, each with the delimiter in it. The label can be
/// written in any way [`label_spelling`] knows. Returns the new full name, with `/`
/// between folders, and what the label had below it, or `None` when the
/// label is another one.
fn renamed_label(label: &str, (old, delimiter): (&str, char), (new, new_delimiter): (&str, char)) -> Option<String> {
    let end = label.char_indices().map(|(at, _)| at).chain([label.len()]).nth(old.chars().count())?;
    let (name, below) = label.split_at(end);
    let is_it = label_spelling(name, Some(delimiter)) == label_spelling(old, Some(delimiter));
    let is_whole = below.is_empty() || below.starts_with(['/', delimiter]);
    (is_it && is_whole).then(|| format!("{}{below}", new.replace(new_delimiter, "/")))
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
        let renamed = |label: &str| renamed_label(label, ("Work.Old Plans", '.'), ("Jobs.2026", '.'));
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

    /// A core with one account whose mailboxes have the given names and
    /// roles, all listed with `delimiter`.
    fn core_with(
        delimiter: Option<char>,
        mailboxes: &[(&str, Option<rimu_store::MailboxRole>)],
    ) -> (tempfile::TempDir, Core, AccountId) {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        for (name, role) in mailboxes {
            core.store().upsert_listed_mailbox(account, name, *role, delimiter).unwrap();
        }
        (dir, core, account)
    }

    /// The id of the mailbox with the given server name.
    fn id_of(core: &Core, account: AccountId, name: &str) -> MailboxId {
        core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == name).unwrap().id
    }

    /// The full name a move into a mailbox (by its server name, `None` for
    /// the top level) is planned to give a folder, or its refusal.
    fn moved(
        core: &Core,
        account: AccountId,
        folder: &str,
        parent: Option<&str>,
    ) -> std::result::Result<String, FolderRefusal> {
        let parent = parent.map_or(MoveParent::TopLevel, |name| MoveParent::Mailbox(id_of(core, account, name)));
        moved_to(core, account, folder, &parent)
    }

    /// The full name a move is planned to give a folder, or its refusal.
    fn moved_to(
        core: &Core,
        account: AccountId,
        folder: &str,
        parent: &MoveParent,
    ) -> std::result::Result<String, FolderRefusal> {
        match core.plan_move(account, id_of(core, account, folder), parent) {
            Ok(plan) => {
                assert_eq!(plan.mailbox.name, folder);
                assert_eq!(plan.unchanged(), plan.new_wire_name == folder);
                Ok(plan.new_wire_name)
            }
            Err(CoreError::Folder(refusal)) => Err(refusal),
            Err(other) => panic!("{folder} into {parent:?}: {other:?}"),
        }
    }

    #[test]
    fn a_move_keeps_the_folders_own_name_and_changes_its_parent() {
        for d in ['/', '.'] {
            let path = |parts: &[&str]| parts.join(&d.to_string());
            // "&AGE-" is "a" in a form nobody writes: decoding it and
            // encoding it again would change it.
            let (deep, odd) = (path(&["Work", "2026", "Q1"]), path(&["Work", "&AGE-"]));
            let (_dir, core, account) = core_with(
                Some(d),
                &[("INBOX", Some(rimu_store::MailboxRole::Inbox)), ("Work", None), (&path(&["Work", "2026"]), None)],
            );
            for name in [&deep, &odd, "Clients", &path(&["Clients", "Acme"]), "Work 2025"] {
                core.store().upsert_listed_mailbox(account, name, None, Some(d)).unwrap();
            }
            let to = |folder: &str, parent: Option<&str>| moved(&core, account, folder, parent);
            assert_eq!(to("Work", Some("Clients")), Ok(path(&["Clients", "Work"])));
            assert_eq!(to(&deep, Some(&path(&["Clients", "Acme"]))), Ok(path(&["Clients", "Acme", "Q1"])));
            assert_eq!(to(&deep, Some("Work")), Ok(path(&["Work", "Q1"])), "up, past its parent");
            assert_eq!(to(&deep, None), Ok("Q1".to_string()));
            assert_eq!(to(&odd, None), Ok("&AGE-".to_string()));
            assert_eq!(to(&odd, Some("Clients")), Ok(path(&["Clients", "&AGE-"])));
            // The start of the name is the same, but it is another folder.
            assert_eq!(to("Work", Some("Work 2025")), Ok(path(&["Work 2025", "Work"])));
            // Outside Gmail the server decides about its special folders.
            assert_eq!(to("Work", Some("INBOX")), Ok(path(&["INBOX", "Work"])));
            // Already there.
            assert_eq!(to("Work", None), Ok("Work".to_string()));
            assert_eq!(to(&deep, Some(&path(&["Work", "2026"]))), Ok(deep.clone()));
        }
    }

    #[test]
    fn a_folder_is_not_moved_into_itself_or_a_folder_inside_it() {
        let (_dir, core, account) = core_with(Some('/'), &[("A", None), ("A/b", None), ("A/b/c", None)]);
        for parent in ["A", "A/b", "A/b/c"] {
            assert_eq!(moved(&core, account, "A", Some(parent)), Err(FolderRefusal::IntoItself), "{parent}");
        }
        assert_eq!(moved(&core, account, "A/b", Some("A/b/c")), Err(FolderRefusal::IntoItself));
        assert_eq!(FolderRefusal::IntoItself.to_string(), "a folder cannot be moved into itself");
    }

    #[test]
    fn special_folders_stay_where_they_are() {
        use rimu_store::MailboxRole;
        let boxes = [
            ("INBOX", Some(MailboxRole::Inbox)),
            ("Mail", None),
            ("Mail/Old", None),
            ("Mail/Old/Sent", Some(MailboxRole::Sent)),
            ("Work", None),
        ];
        let (_dir, core, account) = core_with(Some('/'), &boxes);
        for folder in ["INBOX", "Mail", "Mail/Old", "Mail/Old/Sent"] {
            assert_eq!(moved(&core, account, folder, Some("Work")), Err(FolderRefusal::Protected), "{folder}");
        }
        assert_eq!(moved(&core, account, "Mail/Old", None), Err(FolderRefusal::Protected));
        assert_eq!(moved(&core, account, "Work", Some("Mail/Old/Sent")), Ok("Mail/Old/Sent/Work".to_string()));
    }

    #[test]
    fn on_gmail_a_label_is_not_moved_into_a_special_one() {
        use rimu_store::MailboxRole;
        let boxes = [
            ("INBOX", Some(MailboxRole::Inbox)),
            ("[Gmail]/All Mail", Some(MailboxRole::All)),
            ("[Gmail]/Important", None),
            ("[Gmail]/Important/Mine", None),
            ("Work", None),
        ];
        let (_dir, core, account) = core_with(Some('/'), &boxes);
        for parent in ["INBOX", "[Gmail]/All Mail", "[Gmail]/Important"] {
            assert_eq!(moved(&core, account, "Work", Some(parent)), Err(FolderRefusal::Protected), "{parent}");
        }
        assert_eq!(moved(&core, account, "[Gmail]/Important", Some("Work")), Err(FolderRefusal::Protected));
        let mine = "[Gmail]/Important/Mine";
        assert_eq!(moved(&core, account, mine, Some("Work")), Ok("Work/Mine".to_string()));
        assert_eq!(moved(&core, account, mine, Some("[Gmail]/Important")), Ok(mine.to_string()), "already there");
    }

    #[test]
    fn a_name_taken_in_the_new_place_is_refused() {
        let boxes = [
            ("A", None),
            ("A/x", None),
            ("B", None),
            ("B/X", None),
            ("B/inbox", None),
            ("C/x/deep", None),
            ("x", None),
        ];
        let (_dir, core, account) = core_with(Some('/'), &boxes);
        assert_eq!(moved(&core, account, "A/x", None), Err(FolderRefusal::Exists));
        assert_eq!(moved(&core, account, "x", Some("A")), Err(FolderRefusal::Exists));
        assert_eq!(moved(&core, account, "B/inbox", None), Err(FolderRefusal::Exists), "the Inbox has that name");
        assert_eq!(moved(&core, account, "A/x", Some("B")), Ok("B/x".to_string()), "letter case counts");
        core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
        assert_eq!(moved(&core, account, "A/x", Some("B")), Err(FolderRefusal::Exists), "not on Gmail");
        // The store knows "C/x" only from the folder inside it.
        core.store().upsert_listed_mailbox(account, "C", None, Some('/')).unwrap();
        assert_eq!(moved(&core, account, "x", Some("C")), Err(FolderRefusal::Exists));
    }

    #[test]
    fn a_moved_folders_own_subfolders_do_not_take_its_new_name() {
        // "A" is a container the store does not have.
        let (_dir, core, account) = core_with(Some('/'), &[("A/A", None), ("A/A/A", None)]);
        assert_eq!(moved(&core, account, "A/A", None), Ok("A".to_string()));
        core.store().upsert_listed_mailbox(account, "A", None, Some('/')).unwrap();
        assert_eq!(moved(&core, account, "A/A", None), Err(FolderRefusal::Exists));
    }

    #[test]
    fn a_folder_with_waiting_changes_is_not_moved_but_can_take_others() {
        let (_dir, core, account) = core_with(Some('/'), &[("A", None), ("A/b", None), ("B", None), ("C", None)]);
        let (from, to) = (id_of(&core, account, "C"), id_of(&core, account, "A/b"));
        let location = rimu_store::Location { mailbox: from, uid: 1, flags: Default::default(), modseq: None };
        let doc = core.ingest(&location, b"Message-ID: <1@x>\r\nSubject: Hi\r\n\r\nHello.\r\n").unwrap().doc_id;
        core.store().enqueue_move(from, doc, to, i64::MAX / 4, 0).unwrap();
        for folder in ["A", "A/b", "C"] {
            assert_eq!(moved(&core, account, folder, Some("B")), Err(FolderRefusal::Busy), "{folder}");
        }
        assert_eq!(moved(&core, account, "A", None), Ok("A".to_string()), "already there");
        assert_eq!(moved(&core, account, "B", Some("A/b")), Ok("A/b/B".to_string()));
    }

    #[test]
    fn a_folder_and_its_new_parent_are_the_accounts_own() {
        let (_dir, core, account) = core_with(Some('/'), &[("A", None)]);
        let other = core.store().add_account("other@example.com", "Other").unwrap();
        let theirs = core.store().upsert_listed_mailbox(other, "B", None, Some('/')).unwrap();
        let ours = id_of(&core, account, "A");
        let cases = [
            (ours, MoveParent::Mailbox(theirs)),
            (ours, MoveParent::Mailbox(MailboxId(999))),
            (theirs, MoveParent::TopLevel),
            (theirs, MoveParent::Mailbox(ours)),
            (theirs, MoveParent::Named("A".into())),
        ];
        for (folder, parent) in cases {
            let refused = core.plan_move(account, folder, &parent).unwrap_err();
            assert!(matches!(refused, CoreError::Store(rimu_store::StoreError::NotFound(_))), "{refused:?}");
        }
    }

    /// A move to a parent given by its name.
    fn named(
        core: &Core,
        account: AccountId,
        folder: &str,
        parent: &str,
    ) -> std::result::Result<String, FolderRefusal> {
        moved_to(core, account, folder, &MoveParent::Named(parent.into()))
    }

    #[test]
    fn a_parent_that_is_no_mailbox_is_given_by_its_name() {
        let boxes = [("Alarm.com/Notion", None), ("Notes", None), ("Work", None), ("Work/a", None)];
        let (_dir, core, account) = core_with(Some('/'), &boxes);
        assert_eq!(named(&core, account, "Notes", "Alarm.com"), Ok("Alarm.com/Notes".to_string()));
        assert_eq!(named(&core, account, "Alarm.com/Notion", "Alarm.com"), Ok("Alarm.com/Notion".to_string()));
        assert_eq!(named(&core, account, "Notes", "Gone/Счета"), Ok("Gone/&BCEERwQ1BEIEMA-/Notes".to_string()));
        // Kept as it is, spaces too: it is a name the server gave.
        assert_eq!(named(&core, account, "Notes", "R&D "), Ok("R&-D /Notes".to_string()));
        // Every level is checked as a typed name is.
        for (parent, problem) in [
            ("", MailboxNameProblem::Empty),
            ("Gone//x", MailboxNameProblem::Empty),
            ("Gone/", MailboxNameProblem::Empty),
            ("Gone/ /x", MailboxNameProblem::Empty),
            ("Gone/a\tb", MailboxNameProblem::ControlCharacter),
        ] {
            assert_eq!(named(&core, account, "Notes", parent), Err(FolderRefusal::NameInvalid(problem)), "{parent:?}");
        }
        // Into itself, also when that folder is no mailbox.
        for parent in ["Work", "Work/a", "Work/gone", "Work/gone/deeper"] {
            assert_eq!(named(&core, account, "Work", parent), Err(FolderRefusal::IntoItself), "{parent}");
        }
        assert_eq!(named(&core, account, "Work", "Work gone"), Ok("Work gone/Work".to_string()));
        // The name is taken by a folder the store has below that parent.
        core.store().upsert_listed_mailbox(account, "Notion", None, Some('/')).unwrap();
        assert_eq!(named(&core, account, "Notion", "Alarm.com"), Err(FolderRefusal::Exists));
    }

    #[test]
    fn a_parent_named_as_a_mailbox_is_that_mailbox() {
        use rimu_store::MailboxRole;
        // "&AGE-" reads as "a", which would be written "a".
        let boxes = [("INBOX", Some(MailboxRole::Inbox)), ("&AGE-", None), ("Work", None), ("[Gmail]/Starred", None)];
        let (_dir, core, account) = core_with(Some('/'), &boxes);
        assert_eq!(named(&core, account, "Work", "a"), Ok("&AGE-/Work".to_string()));
        // The account is on Gmail by its container, which is no mailbox.
        for parent in ["INBOX", "[Gmail]/Starred", "[Gmail]", "[Gmail]/Gone"] {
            assert_eq!(named(&core, account, "Work", parent), Err(FolderRefusal::Protected), "{parent}");
        }
    }

    #[test]
    fn on_gmail_letter_case_does_not_hide_that_a_parent_is_the_label_itself() {
        let (_dir, core, account) = core_with(Some('/'), &[("Work", None), ("[Gmail]/Starred", None)]);
        assert_eq!(named(&core, account, "Work", "work/gone"), Err(FolderRefusal::IntoItself));
        let (_dir, core, account) = core_with(Some('/'), &[("Work", None)]);
        assert_eq!(named(&core, account, "Work", "work/gone"), Ok("work/gone/Work".to_string()));
    }

    #[test]
    fn a_move_uses_the_delimiter_a_folder_created_there_would_get() {
        // No delimiter known: the same name as creating inside gives.
        let (_dir, core, account) = core_with(None, &[("A", None), ("B", None)]);
        let created = core.plan_create(account, Some(id_of(&core, account, "B")), "A").unwrap();
        assert_eq!(moved(&core, account, "A", Some("B")), Ok(created.wire_name));
        // Two hierarchies with delimiters of their own.
        core.store().upsert_listed_mailbox(account, "Shared", None, Some('.')).unwrap();
        core.store().upsert_listed_mailbox(account, "C/v1.2", None, Some('/')).unwrap();
        core.store().upsert_listed_mailbox(account, "C/plain", None, Some('/')).unwrap();
        assert_eq!(moved(&core, account, "C/plain", Some("Shared")), Ok("Shared.plain".to_string()));
        let split = FolderRefusal::NameInvalid(MailboxNameProblem::ContainsDelimiter('.'));
        assert_eq!(moved(&core, account, "C/v1.2", Some("Shared")), Err(split));
    }

    #[test]
    fn a_folder_with_subfolders_stays_in_the_hierarchy_of_its_delimiter() {
        let inbox = ("INBOX", Some(rimu_store::MailboxRole::Inbox));
        let (_dir, core, account) =
            core_with(Some('/'), &[inbox, ("Work", None), ("Work/2026", None), ("Work/2026/Q1", None)]);
        for name in ["Shared", "Shared.Team", "Shared.Team.Plans"] {
            core.store().upsert_listed_mailbox(account, name, None, Some('.')).unwrap();
        }
        assert_eq!(moved(&core, account, "Work/2026", Some("Shared")), Err(FolderRefusal::Protected));
        assert_eq!(named(&core, account, "Work/2026", "Shared"), Err(FolderRefusal::Protected));
        assert_eq!(moved(&core, account, "Shared.Team", Some("Work")), Err(FolderRefusal::Protected));
        assert_eq!(moved(&core, account, "Shared.Team", None), Err(FolderRefusal::Protected));
        // Within a hierarchy, and without subfolders, a move is one full name for another.
        assert_eq!(moved(&core, account, "Work/2026", None), Ok("2026".to_string()));
        let there = "Shared.Team";
        assert_eq!(moved(&core, account, there, Some("Shared")), Ok(there.to_string()), "already there");
        assert_eq!(moved(&core, account, "Work/2026/Q1", Some("Shared")), Ok("Shared.Q1".to_string()));
    }

    #[test]
    fn a_folder_moved_to_another_hierarchy_gets_its_delimiter_and_keeps_its_searches() {
        let (_dir, core, account) = core_with(Some('/'), &[("Work", None), ("Work/Q1", None)]);
        let shared = core.store().upsert_listed_mailbox(account, "Shared", None, Some('.')).unwrap();
        let q1 = id_of(&core, account, "Work/Q1");
        for query in ["in:Work/Q1", "label:work/q1"] {
            core.store().save_search(query, query, rimu_store::SavedSearchSort::Relevance).unwrap();
        }
        let plan = core.plan_move(account, q1, &MoveParent::Mailbox(shared)).unwrap();
        assert_eq!(core.record_rename(&plan).unwrap().mailboxes, [q1]);
        let row = core.store().mailbox(q1).unwrap();
        assert_eq!((row.name.as_str(), row.delimiter), ("Shared.Q1", Some('.')));
        let queries: Vec<String> = core.store().saved_searches().unwrap().into_iter().map(|s| s.query).collect();
        assert_eq!(queries, ["in:Shared.Q1", "label:Shared/Q1"]);
        // A folder made inside it follows the new hierarchy, and one renamed keeps it.
        assert_eq!(core.plan_create(account, Some(q1), "Week").unwrap().wire_name, "Shared.Q1.Week");
        core.record_rename(&core.plan_rename(account, q1, "Q2").unwrap()).unwrap();
        assert_eq!(core.store().mailbox(q1).unwrap().delimiter, Some('.'));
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
