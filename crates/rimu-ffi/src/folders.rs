//! Folder management across the bridge: creating a folder inside another,
//! renaming and deleting one with everything below it, and what a delete
//! would take. The old `create_mailbox` (used by the Move picker) stays in
//! `lib.rs`. Refusals are their own `RimuError` cases (`MailboxProtected`,
//! `MailboxBusy`, `MailboxNameInvalid`, `MailboxExists`), each with a
//! message that reads after "Rename failed: ".

use rimu_store::{AccountId, MailboxId};

use crate::types::MailboxInfo;
use crate::{Result, Rimu};

/// What deleting a folder would take with it, for the confirmation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MailboxDeleteSummary {
    /// Conversations with a message in the folder or a folder below it.
    pub conversations: u64,
    /// The folders below it, as paths under it with their names decoded
    /// ("2026", "2026/Q1"), each before the folders below it.
    pub subfolders: Vec<String>,
    /// Rules that move or label into the folder or one below it; their
    /// target is cleared by the delete.
    pub rules: u64,
}

/// A renamed folder, and the saved searches that followed it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenamedMailbox {
    /// The folder under its new name, with its counts.
    pub mailbox: MailboxInfo,
    /// Saved searches whose `in:` or `folder:` term was pointed at the new
    /// name; the app reloads its saved searches when this is not zero.
    pub saved_searches_rewritten: u32,
}

impl Rimu {
    /// A stored mailbox with its counts, for the bridge.
    ///
    /// Input: the stored mailbox. Returns its record.
    fn mailbox_info(&self, mailbox: rimu_store::Mailbox) -> Result<MailboxInfo> {
        let (total, unread) = self.core.store().mailbox_counts(mailbox.id)?;
        Ok(MailboxInfo::new(mailbox, total, unread))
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
        Ok(RenamedMailbox {
            mailbox: self.mailbox_info(renamed.mailbox)?,
            saved_searches_rewritten: renamed.saved_searches as u32,
        })
    }

    /// Delete a folder and every folder below it, on the server and here.
    ///
    /// Inputs: the account, its secret and the folder. Refused before
    /// anything is sent as `rename_mailbox` refuses a special or busy
    /// folder. Their messages leave the folder lists and counts at once;
    /// a message that was only there leaves search with the next sync.
    /// Rules that filed into them keep their place with no target. Blocks
    /// on the network. Returns the ids of the folders removed.
    pub fn delete_mailbox(&self, account_id: i64, secret: String, mailbox_id: i64) -> Result<Vec<i64>> {
        let account = self.core.store().account(AccountId(account_id))?;
        let credentials = self.credential_source(account.auth.into(), secret)?;
        let deleted = self.runtime.block_on(rimu_sync::delete_mailbox(
            &self.core,
            &account,
            credentials.as_ref(),
            MailboxId(mailbox_id),
        ))?;
        Ok(deleted.into_iter().map(|id| id.0).collect())
    }

    /// What deleting a folder would take with it, for the confirmation.
    ///
    /// Input: the folder. Reads the store only (no network). Returns the
    /// conversations in it and below it, its subfolders and the rules that
    /// file into any of them; `NotFound` for an unknown folder.
    pub fn mailbox_delete_summary(&self, mailbox_id: i64) -> Result<MailboxDeleteSummary> {
        let summary = self.core.store().mailbox_delete_summary(MailboxId(mailbox_id))?;
        Ok(MailboxDeleteSummary {
            conversations: summary.conversations,
            subfolders: summary.subfolders,
            rules: summary.rules,
        })
    }
}

#[cfg(test)]
mod tests {
    use rimu_core::{FolderRefusal, MailboxNameProblem as CoreProblem};
    use rimu_store::{Flags, Location, MailboxRole};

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

        let summary = rimu.mailbox_delete_summary(work.0).unwrap();
        assert_eq!((summary.conversations, summary.subfolders, summary.rules), (1, vec!["Счета".to_string()], 0));
        assert!(matches!(rimu.mailbox_delete_summary(999), Err(RimuError::NotFound { .. })));
        let _ = old;

        let cases: [(FolderRefusal, RimuError); 4] = [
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
