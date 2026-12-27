//! Folder management across the bridge: creating a folder inside another,
//! renaming, moving and deleting one with everything below it, and what a
//! delete would take. The old `create_mailbox` (used by the Move picker) stays in
//! `lib.rs`. Refusals are their own `RimuError` cases (`MailboxProtected`,
//! `MailboxBusy`, `MailboxNameInvalid`, `MailboxExists`,
//! `MailboxIntoItself`), each with a message that reads after "Rename
//! failed: ".

use rimu_store::{AccountId, MailboxId};

use crate::types::MailboxInfo;
use crate::{Result, Rimu};

/// One folder a delete would take, and which mailbox it was then.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FolderToDelete {
    /// The folder.
    pub id: i64,
    /// The number the server gave the mailbox (UIDVALIDITY); another mailbox
    /// made with the same name has another one. `None` when no sync has
    /// opened the folder yet.
    pub uidvalidity: Option<u32>,
}

/// What deleting a folder would take with it, for the confirmation; what the
/// user approved is handed back to [`Rimu::delete_mailbox`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MailboxDeleteSummary {
    /// The folder, then the folders below it in the order of `subfolders`.
    pub folders: Vec<FolderToDelete>,
    /// Conversations with a message in the folder or a folder below it.
    pub conversations: u64,
    /// The folders below it, as paths under it with their names decoded
    /// ("2026", "2026/Q1"), each before the folders below it.
    pub subfolders: Vec<String>,
    /// Rules that move or label into the folder or one below it; their
    /// target is cleared by the delete.
    pub rules: u64,
}

impl From<rimu_store::MailboxDeleteSummary> for MailboxDeleteSummary {
    /// Carry what a delete would take across the bridge.
    ///
    /// Input: the store's summary. Returns the bridge's.
    fn from(summary: rimu_store::MailboxDeleteSummary) -> Self {
        MailboxDeleteSummary {
            folders: summary
                .folders
                .into_iter()
                .map(|folder| FolderToDelete { id: folder.id.0, uidvalidity: folder.uidvalidity })
                .collect(),
            conversations: summary.conversations,
            subfolders: summary.subfolders,
            rules: summary.rules,
        }
    }
}

impl From<MailboxDeleteSummary> for rimu_store::MailboxDeleteSummary {
    /// Carry what the user approved back across the bridge.
    ///
    /// Input: the bridge's summary. Returns the store's.
    fn from(summary: MailboxDeleteSummary) -> Self {
        rimu_store::MailboxDeleteSummary {
            folders: summary
                .folders
                .into_iter()
                .map(|folder| rimu_store::FolderToDelete { id: MailboxId(folder.id), uidvalidity: folder.uidvalidity })
                .collect(),
            conversations: summary.conversations,
            subfolders: summary.subfolders,
            rules: summary.rules,
        }
    }
}

/// What came of [`Rimu::delete_mailbox`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum MailboxDeletion {
    /// The folder and those below it are gone.
    Deleted {
        /// The folders removed.
        folder_ids: Vec<i64>,
    },
    /// Nothing was deleted: the delete would take more than was approved, or
    /// other folders because the server separates them differently now.
    MoreThanApproved {
        /// What it would take now, to ask again with.
        summary: MailboxDeleteSummary,
    },
}

impl From<rimu_sync::MailboxDeletion> for MailboxDeletion {
    /// Carry what came of a delete across the bridge.
    ///
    /// Input: the sync engine's result. Returns the bridge's.
    fn from(deletion: rimu_sync::MailboxDeletion) -> Self {
        match deletion {
            rimu_sync::MailboxDeletion::Deleted(folders) => {
                MailboxDeletion::Deleted { folder_ids: folders.into_iter().map(|id| id.0).collect() }
            }
            rimu_sync::MailboxDeletion::MoreThanApproved(summary) => {
                MailboxDeletion::MoreThanApproved { summary: summary.into() }
            }
        }
    }
}

/// A renamed or moved folder, and the saved searches that followed it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenamedMailbox {
    /// The folder under its new name, with its counts.
    pub mailbox: MailboxInfo,
    /// Saved searches whose `in:`, `folder:` or `label:` term was pointed at
    /// the new name; the app reloads its saved searches when this is not zero.
    pub saved_searches_rewritten: u32,
}

/// Where a folder is moved to ([`Rimu::move_mailbox`]).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum MoveParent {
    /// The top level.
    TopLevel,
    /// Inside a folder of the same account.
    Mailbox {
        /// The folder.
        id: i64,
    },
    /// Inside the folder of this name, which need not be a mailbox of its
    /// own ("Alarm.com" when the server lists only "Alarm.com/Notion").
    Named {
        /// Its full name as people read it, as [`MailboxInfo::name`] has it.
        name: String,
    },
}

impl From<MoveParent> for rimu_core::MoveParent {
    /// Carry a folder's new place across the bridge.
    ///
    /// Input: the bridge's place. Returns the core's.
    fn from(parent: MoveParent) -> Self {
        match parent {
            MoveParent::TopLevel => rimu_core::MoveParent::TopLevel,
            MoveParent::Mailbox { id } => rimu_core::MoveParent::Mailbox(MailboxId(id)),
            MoveParent::Named { name } => rimu_core::MoveParent::Named(name),
        }
    }
}

impl Rimu {
    /// A stored mailbox with its counts, for the bridge.
    ///
    /// Input: the stored mailbox. Returns its record.
    fn mailbox_info(&self, mailbox: rimu_store::Mailbox) -> Result<MailboxInfo> {
        let (total, unread) = self.core.store().mailbox_counts(mailbox.id)?;
        Ok(MailboxInfo::new(mailbox, total, unread))
    }

    /// A renamed or moved mailbox with its counts, for the bridge.
    ///
    /// Input: what the sync engine did. Returns its record.
    fn renamed_mailbox(&self, renamed: rimu_sync::MailboxRename) -> Result<RenamedMailbox> {
        Ok(RenamedMailbox {
            mailbox: self.mailbox_info(renamed.mailbox)?,
            saved_searches_rewritten: renamed.saved_searches as u32,
        })
    }
}

#[uniffi::export]
impl Rimu {
    /// Create a folder (a label on Gmail) on an account's server, at the
    /// top level or inside another folder.
    ///
    /// Inputs: the account, its secret, the folder to create it in (`None`
    /// for the top level) and the new folder's own name as typed. The name
    /// is checked before anything is sent: an empty one, one with the
    /// server's delimiter or a control character in it is
    /// `MailboxNameInvalid`, one a folder in the same place has is
    /// `MailboxExists` (also when the server says so), and on Gmail a
    /// folder inside a special one is `MailboxProtected`. Blocks on the
    /// network; call it off the main thread. Returns the new folder, usable
    /// at once as a move destination.
    pub fn create_mailbox_in(
        &self,
        account_id: i64,
        secret: String,
        parent_id: Option<i64>,
        name: String,
    ) -> Result<MailboxInfo> {
        let account = self.core.store().account(AccountId(account_id))?;
        let credentials = self.credential_source(account.auth.into(), secret)?;
        let parent = parent_id.map(MailboxId);
        let created = self.runtime.block_on(rimu_sync::create_mailbox_in(
            &self.core,
            &account,
            credentials.as_ref(),
            parent,
            &name,
        ))?;
        self.mailbox_info(created)
    }

    /// Rename a folder on an account's server; the folders below it follow.
    ///
    /// Inputs: the account, its secret, the folder and its new name as
    /// typed (it stays inside the same parent). Refused before anything is
    /// sent: a special folder or one with a special folder below it
    /// (`MailboxProtected`), one with queued changes in it or below it
    /// (`MailboxBusy`), and names as for `create_mailbox_in`. Saved searches
    /// whose `in:` or `folder:` term names the folder (or one below it)
    /// are pointed at the new name in the same step. Blocks on the network.
    /// Returns the folder under its new name and how many saved searches
    /// changed; a name equal to the current one changes nothing.
    pub fn rename_mailbox(
        &self,
        account_id: i64,
        secret: String,
        mailbox_id: i64,
        name: String,
    ) -> Result<RenamedMailbox> {
        let account = self.core.store().account(AccountId(account_id))?;
        let credentials = self.credential_source(account.auth.into(), secret)?;
        let renamed = self.runtime.block_on(rimu_sync::rename_mailbox(
            &self.core,
            &account,
            credentials.as_ref(),
            MailboxId(mailbox_id),
            &name,
        ))?;
        self.renamed_mailbox(renamed)
    }

    /// Move a folder into another one, or to the top level, on an account's
    /// server; the folders below it follow.
    ///
    /// Inputs: the account, its secret, the folder and where to move it
    /// (`MoveParent`). It keeps its own name. A parent given by the name of
    /// a folder is that folder; one that is no mailbox comes into being with
    /// the move, as the server does it. Refused before
    /// anything is sent: a special or busy folder, as `rename_mailbox`
    /// refuses it, on Gmail a special folder as the new parent, and a folder
    /// with folders below it when the new parent's delimiter is another one
    /// (`MailboxProtected`); the folder itself or one inside it as the new
    /// parent (`MailboxIntoItself`); a place where a folder has its name
    /// (`MailboxExists`, also when the server says so); and a name that
    /// cannot be used there because it has the new parent's delimiter in it,
    /// or a parent's name with an empty level or a control character in it
    /// (`MailboxNameInvalid`). Saved searches follow as for a rename. Blocks
    /// on the network. Returns the folder under its new full name and how
    /// many saved searches changed; a folder that is there already is
    /// returned as it is, and nothing is sent.
    pub fn move_mailbox(
        &self,
        account_id: i64,
        secret: String,
        mailbox_id: i64,
        parent: MoveParent,
    ) -> Result<RenamedMailbox> {
        let account = self.core.store().account(AccountId(account_id))?;
        let credentials = self.credential_source(account.auth.into(), secret)?;
        let moved = self.runtime.block_on(rimu_sync::move_mailbox(
            &self.core,
            &account,
            credentials.as_ref(),
            MailboxId(mailbox_id),
            &parent.into(),
        ))?;
        self.renamed_mailbox(moved)
    }

    /// Delete a folder and every folder below it, on the server and here.
    ///
    /// Inputs: the account, its secret, the folder and what the user approved
    /// to lose with it ([`Rimu::mailbox_delete_summary`]). When there is more
    /// by now, here or on the server (a folder, a rule, or mail where there
    /// was none), or another mailbox in the place of one of them, nothing is
    /// deleted and what there is comes back. Refused before anything is sent
    /// as `rename_mailbox` refuses a special or busy folder. Their messages
    /// leave the folder lists and counts at once; a message that was only
    /// there leaves search with the next sync.
    /// Rules that filed into them keep their place with no target. Blocks
    /// on the network. Returns what came of it.
    pub fn delete_mailbox(
        &self,
        account_id: i64,
        secret: String,
        mailbox_id: i64,
        approved: MailboxDeleteSummary,
    ) -> Result<MailboxDeletion> {
        let account = self.core.store().account(AccountId(account_id))?;
        let credentials = self.credential_source(account.auth.into(), secret)?;
        let deleted = self.runtime.block_on(rimu_sync::delete_mailbox(
            &self.core,
            &account,
            credentials.as_ref(),
            MailboxId(mailbox_id),
            &approved.into(),
        ))?;
        Ok(deleted.into())
    }

    /// What deleting a folder would take with it, for the confirmation.
    ///
    /// Input: the folder. Reads the store only (no network). Returns the
    /// conversations in it and below it, its subfolders and the rules that
    /// file into any of them; `NotFound` for an unknown folder.
    pub fn mailbox_delete_summary(&self, mailbox_id: i64) -> Result<MailboxDeleteSummary> {
        Ok(self.core.store().mailbox_delete_summary(MailboxId(mailbox_id))?.into())
    }
}

#[cfg(test)]
mod tests {
    use rimu_core::{FolderRefusal, MailboxNameProblem as CoreProblem};
    use rimu_store::{Flags, Location, MailboxRole, SyncCursor};

    use super::MoveParent;
    use crate::error::MailboxNameProblem;
    use crate::{Rimu, RimuError};

    /// The delimiter and the delete summary cross the bridge; folder
    /// refusals become their own cases with their words.
    #[test]
    fn folders_cross_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        store.upsert_listed_mailbox(account, "INBOX", Some(MailboxRole::Inbox), Some('.')).unwrap();
        let work = store.upsert_listed_mailbox(account, "Work", None, Some('.')).unwrap();
        store.upsert_listed_mailbox(account, "Work.&BCEERwQ1BEIEMA-", None, Some('.')).unwrap();
        let old = store.upsert_mailbox(account, "Old", None).unwrap();
        let raw = "Message-ID: <1@x>\r\nFrom: a@example.com\r\nSubject: Hi\r\n\r\nHello.\r\n";
        rimu.core
            .ingest(&Location { mailbox: work, uid: 1, flags: Flags::default(), modseq: None }, raw.as_bytes())
            .unwrap();

        let infos = rimu.mailboxes(account.0).unwrap();
        let delimiters: Vec<(String, Option<String>)> = infos.into_iter().map(|m| (m.name, m.delimiter)).collect();
        assert!(delimiters.contains(&("Work.Счета".to_string(), Some(".".to_string()))), "{delimiters:?}");
        assert!(delimiters.contains(&("Old".to_string(), None)));

        let cursor = SyncCursor { uidvalidity: Some(7), uidnext: Some(2), highestmodseq: None };
        store.set_sync_cursor(work, cursor).unwrap();
        let summary = rimu.mailbox_delete_summary(work.0).unwrap();
        assert_eq!((summary.conversations, summary.rules), (1, 0));
        assert_eq!(summary.subfolders, ["Счета"]);
        assert_eq!(summary.folders[0], super::FolderToDelete { id: work.0, uidvalidity: Some(7) });
        assert_eq!(summary.folders[1].uidvalidity, None, "not opened by a sync yet");
        let approved: rimu_store::MailboxDeleteSummary = summary.clone().into();
        assert_eq!(approved, store.mailbox_delete_summary(work).unwrap(), "handed back as it came");
        let grown = rimu_sync::MailboxDeletion::MoreThanApproved(approved);
        assert_eq!(super::MailboxDeletion::from(grown), super::MailboxDeletion::MoreThanApproved { summary });
        assert!(matches!(rimu.mailbox_delete_summary(999), Err(RimuError::NotFound { .. })));
        let _ = old;

        let cases: [(FolderRefusal, RimuError); 5] = [
            (
                FolderRefusal::Protected,
                RimuError::MailboxProtected { message: "this is a special folder of the mail service".into() },
            ),
            (
                FolderRefusal::Busy,
                RimuError::MailboxBusy { message: "this folder has changes that are still being sent".into() },
            ),
            (
                FolderRefusal::NameInvalid(CoreProblem::ContainsDelimiter('/')),
                RimuError::MailboxNameInvalid {
                    reason: MailboxNameProblem::ContainsDelimiter { delimiter: "/".into() },
                    message: "a folder name cannot contain “/”".into(),
                },
            ),
            (
                FolderRefusal::Exists,
                RimuError::MailboxExists { message: "a folder with this name already exists here".into() },
            ),
            (
                FolderRefusal::IntoItself,
                RimuError::MailboxIntoItself { message: "a folder cannot be moved into itself".into() },
            ),
        ];
        for (refusal, expected) in cases {
            let crossed = RimuError::from(rimu_sync::SyncError::Core(rimu_core::CoreError::Folder(refusal)));
            assert_eq!(format!("{crossed:?}"), format!("{expected:?}"));
        }
        let empty = RimuError::from(rimu_core::CoreError::Folder(FolderRefusal::NameInvalid(CoreProblem::Empty)));
        assert_eq!(empty.to_string(), "the name is empty");
        let control =
            RimuError::from(rimu_core::CoreError::Folder(FolderRefusal::NameInvalid(CoreProblem::ControlCharacter)));
        assert_eq!(control.to_string(), "the name contains a control character");
    }

    /// A move that is refused or has nothing to do is answered without a
    /// server: the account here has none.
    #[test]
    fn a_move_is_checked_before_anything_is_sent() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let up = |name: &str, role: Option<MailboxRole>| {
            store.upsert_listed_mailbox(account, name, role, Some('/')).unwrap().0
        };
        let (inbox, work) = (up("INBOX", Some(MailboxRole::Inbox)), up("Work", None));
        let (inside, plans) = (up("Work/Plans", None), up("Plans", None));
        let moved = |mailbox: i64, parent: MoveParent| rimu.move_mailbox(account.0, "secret".into(), mailbox, parent);
        let into = |id: i64| MoveParent::Mailbox { id };
        let named = |name: &str| MoveParent::Named { name: name.into() };
        assert!(matches!(moved(work, into(inside)), Err(RimuError::MailboxIntoItself { .. })));
        assert!(matches!(moved(work, named("Work/Gone")), Err(RimuError::MailboxIntoItself { .. })));
        assert!(matches!(moved(inbox, into(work)), Err(RimuError::MailboxProtected { .. })));
        assert!(matches!(moved(plans, into(work)), Err(RimuError::MailboxExists { .. })));
        assert!(matches!(moved(plans, named("Work")), Err(RimuError::MailboxExists { .. })));
        assert!(matches!(moved(plans, named("Gone//x")), Err(RimuError::MailboxNameInvalid { .. })));
        assert!(matches!(moved(inside, MoveParent::TopLevel), Err(RimuError::MailboxExists { .. })));
        assert!(matches!(moved(work, into(999)), Err(RimuError::NotFound { .. })));
        assert!(matches!(moved(999, MoveParent::TopLevel), Err(RimuError::NotFound { .. })));
        for parent in [into(work), named("Work")] {
            let stayed = moved(inside, parent).unwrap();
            assert_eq!((stayed.mailbox.id, stayed.mailbox.name.as_str()), (inside, "Work/Plans"));
            assert_eq!(stayed.saved_searches_rewritten, 0);
        }
    }

    /// The bridge's `uses_labels` reads a password account as Gmail only
    /// on Gmail's own hosts, not on a host that merely ends in the same
    /// letters.
    #[test]
    fn the_label_flag_follows_the_exact_gmail_host() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let flag = |host: &str| {
            store.set_imap_server(account, host, 993).unwrap();
            rimu.accounts().unwrap().into_iter().find(|a| a.id == account.0).unwrap().uses_labels
        };
        for host in ["imap.gmail.com", "gmail.com", "IMAP.GMAIL.COM.", "imap.googlemail.com"] {
            assert!(flag(host), "{host}");
        }
        for host in
            ["notgmail.com", "imap.notgmail.com", "gmail.com.evil.example", "imap.gmail.com.evil.example", "mygmail.co"]
        {
            assert!(!flag(host), "{host}");
        }
    }
}
