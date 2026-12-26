//! Accounts, mailboxes and their sync cursors.

use rusqlite::{params, OptionalExtension, Row, Transaction};

use crate::db::Store;
use crate::drafts::{DraftContent, DraftId};
use crate::error::{Result, StoreError};
use crate::imap_security::ImapSecurity;
use crate::ingest::delete_orphans;
use crate::left_drafts::{delete_chosen, leave_drafts, new_draft_id, GoingDrafts};
use crate::types::{
    Account, AccountId, AuthKind, Mailbox, MailboxId, MailboxRole, SignatureOptions, SignaturePlacement, SyncCursor,
};

/// What [`Store::remove_account_with_outgoing`] deleted and kept.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemovedRows {
    /// The ids of the deleted messages.
    pub messages: Vec<rimu_model::DocId>,
    /// The saved drafts that are without an account now, under their ids.
    pub drafts: Vec<DraftId>,
    /// The messages of the outbox that are drafts without an account now, oldest first.
    pub unsent: Vec<UnsentDraft>,
}

/// A message of the outbox that became a draft when its account was removed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnsentDraft {
    /// The entry it had in the outbox.
    pub outbox: crate::OutboxId,
    /// The draft without an account it is now ([`Store::left_drafts`]).
    pub draft: DraftId,
    /// What it says.
    pub content: DraftContent,
}

/// Columns selected for an [`Account`], in the order [`account_from_row`] reads them.
const ACCOUNT_COLUMNS: &str = "id, email, display_name, imap_host, imap_port, smtp_host, smtp_port, signature, auth, \
     username, signature_on_new, signature_on_replies, signature_on_forwards, signature_at_end, label, imap_security";

/// Columns selected for a [`Mailbox`], in the order [`mailbox_from_row`] reads them.
pub(crate) const MAILBOX_COLUMNS: &str = "id, account_id, name, role, uidvalidity, uidnext, highestmodseq, delimiter";

/// The `uidnext` kept while a download of a mailbox under its stored
/// UIDVALIDITY has not run to the end (see [`Store::begin_mailbox_generation`]).
/// A server never reports it: UIDNEXT is a number above zero.
const UNFINISHED_UIDNEXT: u32 = 0;

impl Mailbox {
    /// Whether a download of this mailbox ran to the end under its stored UIDVALIDITY.
    ///
    /// False while no UIDVALIDITY is stored, and while the download that
    /// [`Store::begin_mailbox_generation`] started has not ended with
    /// [`Store::set_sync_cursor`] (its `uidnext` reads `Some(0)` meanwhile).
    /// Mail a sync finds in a mailbox whose download finished is new mail.
    pub fn download_finished(&self) -> bool {
        self.uidvalidity.is_some() && self.uidnext != Some(UNFINISHED_UIDNEXT)
    }
}

impl Store {
    /// Add an account, or update the display name of an existing one.
    ///
    /// Inputs: the account's e-mail address (its unique key) and the name to
    /// show. A new account gets an id never issued before
    /// (`next_account_id`), also when an account with the same address
    /// was removed; an existing one keeps its id. Returns the account id.
    pub fn add_account(&self, email: &str, display_name: &str) -> Result<AccountId> {
        self.write(|tx| {
            let fresh = next_account_id(tx)?;
            let id = tx.query_row(
                "INSERT INTO account (id, email, display_name) VALUES (?3, ?1, ?2)
                 ON CONFLICT (email) DO UPDATE SET display_name = excluded.display_name
                 RETURNING id",
                params![email, display_name, fresh],
                |row| row.get(0),
            )?;
            Ok(AccountId(id))
        })
    }

    /// List all accounts in creation order.
    pub fn accounts(&self) -> Result<Vec<Account>> {
        self.read(|conn| {
            let mut stmt = conn.prepare(&format!("SELECT {ACCOUNT_COLUMNS} FROM account ORDER BY id"))?;
            let rows = stmt.query_map([], account_from_row)?.collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Fetch one account.
    ///
    /// Input: its id. Returns the account or [`StoreError::NotFound`].
    pub fn account(&self, id: AccountId) -> Result<Account> {
        self.read(|conn| {
            conn.query_row(&format!("SELECT {ACCOUNT_COLUMNS} FROM account WHERE id = ?1"), [id.0], account_from_row)
                .optional()?
                .ok_or(StoreError::NotFound("account"))
        })
    }

    /// Set the IMAP server of an account, encrypted as its port says.
    ///
    /// Inputs: the account, the host name and the port, which also decides
    /// how the connection is encrypted ([`ImapSecurity::for_port`]). Returns
    /// [`StoreError::NotFound`] if the account does not exist.
    pub fn set_imap_server(&self, account: AccountId, host: &str, port: u16) -> Result<()> {
        self.set_secured_imap_server(account, host, port, ImapSecurity::for_port(port))
    }

    /// Set the IMAP server of an account and how its connection is encrypted.
    ///
    /// Inputs: the account, the host name, the port and the kind of
    /// encryption. Returns [`StoreError::NotFound`] if the account does not
    /// exist.
    pub fn set_secured_imap_server(
        &self,
        account: AccountId,
        host: &str,
        port: u16,
        security: ImapSecurity,
    ) -> Result<()> {
        self.write(|tx| {
            let changed = tx.execute(
                "UPDATE account SET imap_host = ?2, imap_port = ?3, imap_security = ?4 WHERE id = ?1",
                params![account.0, host, port, security.as_str()],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("account"));
            }
            Ok(())
        })
    }

    /// Set the SMTP server of an account.
    ///
    /// Inputs: the account, the host name and the port. Returns
    /// [`StoreError::NotFound`] if the account does not exist.
    pub fn set_smtp_server(&self, account: AccountId, host: &str, port: u16) -> Result<()> {
        self.write(|tx| {
            let changed = tx.execute(
                "UPDATE account SET smtp_host = ?2, smtp_port = ?3 WHERE id = ?1",
                params![account.0, host, port],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("account"));
            }
            Ok(())
        })
    }

    /// Set the signature of an account.
    ///
    /// Inputs: the account and the signature in Markdown (empty for none).
    /// Returns [`StoreError::NotFound`] if the account does not exist.
    pub fn set_signature(&self, account: AccountId, signature: &str) -> Result<()> {
        self.write(|tx| {
            let changed =
                tx.execute("UPDATE account SET signature = ?2 WHERE id = ?1", params![account.0, signature])?;
            if changed == 0 {
                return Err(StoreError::NotFound("account"));
            }
            Ok(())
        })
    }

    /// Set which mail gets an account's signature and where it goes.
    ///
    /// Inputs: the account and its choices. Returns
    /// [`StoreError::NotFound`] if the account does not exist.
    pub fn set_signature_options(&self, account: AccountId, options: &SignatureOptions) -> Result<()> {
        let at_end = match options.placement {
            SignaturePlacement::AfterText => false,
            SignaturePlacement::AtEnd => true,
        };
        self.write(|tx| {
            let changed = tx.execute(
                "UPDATE account SET signature_on_new = ?2, signature_on_replies = ?3, signature_on_forwards = ?4,
                 signature_at_end = ?5 WHERE id = ?1",
                params![account.0, options.on_new, options.on_replies, options.on_forwards, at_end],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("account"));
            }
            Ok(())
        })
    }

    /// Set the name the app shows for an account.
    ///
    /// Inputs: the account and the new label (empty for none: the app then
    /// shows the display name, else the address). The name on sent mail is
    /// not changed. Returns [`StoreError::NotFound`] if the account does not
    /// exist.
    pub fn set_label(&self, account: AccountId, label: &str) -> Result<()> {
        self.write(|tx| {
            let changed = tx.execute("UPDATE account SET label = ?2 WHERE id = ?1", params![account.0, label])?;
            if changed == 0 {
                return Err(StoreError::NotFound("account"));
            }
            Ok(())
        })
    }

    /// Set the name an account puts in the From header of sent mail.
    ///
    /// Inputs: the account and the new display name (empty for none).
    /// Returns [`StoreError::NotFound`] if the account does not exist.
    pub fn set_display_name(&self, account: AccountId, display_name: &str) -> Result<()> {
        self.write(|tx| {
            let changed =
                tx.execute("UPDATE account SET display_name = ?2 WHERE id = ?1", params![account.0, display_name])?;
            if changed == 0 {
                return Err(StoreError::NotFound("account"));
            }
            Ok(())
        })
    }

    /// Delete an account with everything that belongs to it.
    ///
    /// Input: the account. One transaction removes every copy of its
    /// messages, its messages (leaving removal notes for the system's search
    /// index, as [`Store::purge_orphans`]) and the account row, with which
    /// mailboxes, queued actions, outbox, drafts and the address book go
    /// (foreign keys cascade). So a sync of the account still running
    /// meanwhile cannot store a message in between that the removal misses,
    /// and stores nothing for it afterwards. Other accounts' messages are not
    /// looked at. After the commit the files of its messages, outbox entries
    /// and draft attachments, and those kept from a database that was
    /// replaced (see `kept_files.rs`), are deleted, each unless a message, outbox entry
    /// or draft attachment that is left still uses the same bytes; a
    /// file that cannot be deleted is logged and left behind, since the
    /// account is gone by then. Returns the ids of the messages deleted with
    /// it, which the caller must also remove from the search indexes, or
    /// [`StoreError::NotFound`] if the account does not exist. A sync pass
    /// of the account that is still running stores nothing from then on
    /// (see [`Store::fenced`]). The id is never issued again
    /// (`next_account_id`).
    pub fn remove_account(&self, account: AccountId) -> Result<Vec<rimu_model::DocId>> {
        Ok(self.remove_account_with_outgoing(account, None, &mut |_| None)?.messages)
    }

    /// [`Store::remove_account`] that keeps what the user wrote, as drafts
    /// without an account ([`Store::left_drafts`]), in the same transaction.
    ///
    /// Inputs: the account, the saved drafts that go with it
    /// ([`Store::drafts_going_with`]; `None` for all), and what is asked
    /// about every entry of its outbox, oldest first: the draft it becomes,
    /// or `None` for one that goes. A message queued just before is among
    /// them, and one queued later is refused. Returns what was deleted and
    /// kept; fails as [`Store::remove_account`], with nothing changed.
    pub fn remove_account_with_outgoing(
        &self,
        account: AccountId,
        going: Option<&GoingDrafts>,
        unsent: &mut dyn FnMut(&crate::RemovedOutgoing) -> Option<DraftContent>,
    ) -> Result<RemovedRows> {
        let mut put = Vec::new();
        let written = self.write(|tx| {
            let exists: bool =
                tx.query_row("SELECT EXISTS (SELECT 1 FROM account WHERE id = ?1)", params![account.0], |row| {
                    row.get(0)
                })?;
            if !exists {
                return Err(StoreError::NotFound("account"));
            }
            let (deleted, drafts) = match going {
                // First: what is left below is not among those deleted.
                Some(going) => (delete_chosen(tx, going)?, leave_drafts(tx, account, going)?),
                None => (Vec::new(), Vec::new()),
            };
            let mut kept = Vec::new();
            for message in self.outgoing_to_remove(tx, account)? {
                if let Some(content) = unsent(&message) {
                    let draft = new_draft_id(tx)?;
                    self.write_left_draft(tx, draft, &content, None, message.item.queued_at, &mut put)?;
                    kept.push(UnsentDraft { outbox: message.item.id, draft, content });
                }
            }
            self.note_removed_account(account);
            tx.execute(
                "DELETE FROM mailbox_message WHERE mailbox_id IN (SELECT id FROM mailbox WHERE account_id = ?1)",
                params![account.0],
            )?;
            // A waiting deletion would keep its message from the next step.
            tx.execute("DELETE FROM action WHERE account_id = ?1", params![account.0])?;
            // Deleting the messages here (rather than letting the cascade
            // take them) is what reports the ids and the files.
            let messages = delete_orphans(tx, account)?;
            let mut stmt = tx.prepare(
                "SELECT content_hash FROM outbox WHERE account_id = ?1
                 UNION
                 SELECT f.content_hash FROM outbox_file f JOIN outbox o ON o.id = f.outbox_id
                 WHERE o.account_id = ?1 AND f.content_hash IS NOT NULL
                 UNION
                 SELECT a.content_hash FROM draft_attachment a JOIN draft d ON d.id = a.draft_id
                 WHERE d.account_id = ?1
                 UNION
                 SELECT c.content_hash FROM draft_sent_copy c JOIN draft d ON d.id = c.draft_id
                 WHERE d.account_id = ?1
                 UNION
                 SELECT content_hash FROM kept_file WHERE account_id = ?1",
            )?;
            let mut files =
                stmt.query_map(params![account.0], |row| row.get(0))?.collect::<rusqlite::Result<Vec<Vec<u8>>>>()?;
            drop(stmt);
            files.extend(deleted.iter().map(|hash| hash.0.to_vec()));
            tx.execute("DELETE FROM account WHERE id = ?1", params![account.0])?;
            Ok((messages, files, drafts, kept))
        });
        let (messages, files, drafts, unsent) = match written {
            Ok(written) => written,
            Err(error) => {
                for hash in &put {
                    self.discard_blob_if_unused(hash);
                }
                return Err(error);
            }
        };
        let mut removed = Vec::with_capacity(messages.len());
        for (id, hash) in &messages {
            self.discard_stored_hash(hash);
            removed.push(*id as rimu_model::DocId);
        }
        for hash in &files {
            self.discard_stored_hash(hash);
        }
        Ok(RemovedRows { messages: removed, drafts, unsent })
    }

    /// Set the name an account signs in with.
    ///
    /// Inputs: the account and the user name; `None`, an empty name or the
    /// account's own address mean "the address is the user name". Returns
    /// [`StoreError::NotFound`] if the account does not exist.
    pub fn set_username(&self, account: AccountId, username: Option<&str>) -> Result<()> {
        self.write(|tx| {
            let wanted = username.map(str::trim).filter(|name| !name.is_empty());
            let changed = tx.execute(
                "UPDATE account SET username = CASE WHEN ?2 = email THEN NULL ELSE ?2 END WHERE id = ?1",
                params![account.0, wanted],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("account"));
            }
            Ok(())
        })
    }

    /// Set how an account signs in.
    ///
    /// Inputs: the account and the kind. Returns [`StoreError::NotFound`] if
    /// the account does not exist.
    pub fn set_account_auth(&self, account: AccountId, auth: AuthKind) -> Result<()> {
        self.write(|tx| {
            let changed =
                tx.execute("UPDATE account SET auth = ?2 WHERE id = ?1", params![account.0, auth.as_str()])?;
            if changed == 0 {
                return Err(StoreError::NotFound("account"));
            }
            Ok(())
        })
    }

    /// Create a mailbox, or update the role of an existing one.
    ///
    /// Inputs: the owning account, the full server-side name and the special
    /// role, if any. A new row gets an id never issued before
    /// (`next_mailbox_id`). Returns the mailbox id.
    pub fn upsert_mailbox(&self, account: AccountId, name: &str, role: Option<MailboxRole>) -> Result<MailboxId> {
        self.write(|tx| {
            let fresh = next_mailbox_id(tx)?;
            let id = tx.query_row(
                "INSERT INTO mailbox (id, account_id, name, role) VALUES (?4, ?1, ?2, ?3)
                 ON CONFLICT (account_id, name) DO UPDATE SET role = excluded.role
                 RETURNING id",
                params![account.0, name, role.map(MailboxRole::as_str), fresh],
                |row| row.get(0),
            )?;
            Ok(MailboxId(id))
        })
    }

    /// Create a mailbox as a LIST answer names it, or update a stored one.
    ///
    /// Inputs: the owning account, the full server-side name, the role and
    /// the hierarchy delimiter the answer gives it (`None` for a server
    /// without hierarchy). Unlike [`Store::upsert_mailbox`] this also
    /// stores the delimiter, on every pass, so rows from before the column
    /// get it and a server that changed it is followed. Returns the mailbox id.
    pub fn upsert_listed_mailbox(
        &self,
        account: AccountId,
        name: &str,
        role: Option<MailboxRole>,
        delimiter: Option<char>,
    ) -> Result<MailboxId> {
        self.write(|tx| upsert_listed(tx, account, name, role, delimiter))
    }

    /// The hierarchy delimiter of an account, for names of new folders.
    ///
    /// Input: the account. Returns the delimiter its Inbox was listed with,
    /// else the one most of its mailboxes have (the smallest character on a
    /// tie), or `None` while no mailbox of it was listed with one.
    pub fn account_delimiter(&self, account: AccountId) -> Result<Option<char>> {
        let mailboxes = self.mailboxes(account)?;
        Ok(delimiter_of_account(&mailboxes))
    }

    /// List the mailboxes of an account by name.
    pub fn mailboxes(&self, account: AccountId) -> Result<Vec<Mailbox>> {
        self.read(|conn| {
            let sql = format!("SELECT {MAILBOX_COLUMNS} FROM mailbox WHERE account_id = ?1 ORDER BY name");
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map([account.0], mailbox_from_row)?.collect::<rusqlite::Result<Vec<_>>>()?;
            rows.into_iter().collect()
        })
    }

    /// Fetch one mailbox.
    ///
    /// Input: its id. Returns the mailbox or [`StoreError::NotFound`].
    pub fn mailbox(&self, id: MailboxId) -> Result<Mailbox> {
        self.read(|conn| {
            let sql = format!("SELECT {MAILBOX_COLUMNS} FROM mailbox WHERE id = ?1");
            conn.query_row(&sql, [id.0], mailbox_from_row).optional()?.ok_or(StoreError::NotFound("mailbox"))?
        })
    }

    /// Find mailboxes by a name fragment, across all accounts.
    ///
    /// Input: the text of an `in:` search filter. A mailbox matches when the
    /// fragment names its role ([`MailboxRole::named`]: "spam" finds "Junk
    /// Email") or its name contains the fragment, both ignoring case. The name is tried as people read it ("Счета") and as the server
    /// lists it (modified UTF-7). Returns the matching mailbox ids.
    pub fn mailboxes_matching(&self, fragment: &str) -> Result<Vec<MailboxId>> {
        let needle = fragment.to_lowercase();
        let wanted = MailboxRole::named(fragment).map(MailboxRole::as_str);
        self.read(|conn| {
            let mut stmt = conn.prepare_cached("SELECT id, name, role FROM mailbox ORDER BY id")?;
            let rows = stmt
                .query_map([], |row| {
                    Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?, row.get::<_, Option<String>>(2)?))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows
                .into_iter()
                .filter(|(_, name, role)| {
                    (wanted.is_some() && role.as_deref() == wanted)
                        || name.to_lowercase().contains(&needle)
                        || crate::mailbox_name::decode_mailbox_name(name).to_lowercase().contains(&needle)
                })
                .map(|(id, _, _)| MailboxId(id))
                .collect())
        })
    }

    /// Mailboxes with the given role, across all accounts.
    ///
    /// Input: the role. Returns the matching mailbox ids.
    pub fn mailboxes_with_role(&self, role: MailboxRole) -> Result<Vec<MailboxId>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached("SELECT id FROM mailbox WHERE role = ?1 ORDER BY id")?;
            let rows = stmt
                .query_map([role.as_str()], |row| row.get(0).map(MailboxId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Save the sync position of a mailbox.
    ///
    /// Inputs: the mailbox and the cursor values to store; sync writes them
    /// once a download ran to the end, which finishes one started with
    /// [`Store::begin_mailbox_generation`]. Returns
    /// [`StoreError::NotFound`] if the mailbox does not exist.
    pub fn set_sync_cursor(&self, mailbox: MailboxId, cursor: SyncCursor) -> Result<()> {
        self.write(|tx| {
            let changed = tx.execute(
                "UPDATE mailbox SET uidvalidity = ?2, uidnext = ?3, highestmodseq = ?4 WHERE id = ?1",
                params![mailbox.0, cursor.uidvalidity, cursor.uidnext, cursor.highestmodseq.map(|v| v as i64)],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("mailbox"));
            }
            Ok(())
        })
    }

    /// Record the UIDVALIDITY under which UIDs of a mailbox are about to be stored.
    ///
    /// Inputs: the mailbox, the UIDVALIDITY the server reports for it, and
    /// whether copies with a server UID already stored there count as of that
    /// numbering (`adopt_stored_copies`: the sync's call once it found nothing
    /// against them). Nothing changes when a UIDVALIDITY is already stored,
    /// nor, without `adopt_stored_copies`, when the mailbox holds a copy with
    /// a server UID, because which numbering that one came from is unknown.
    /// One recorded here marks the download as unfinished
    /// ([`Mailbox::download_finished`]) until [`Store::set_sync_cursor`] writes
    /// the whole cursor, so a sync interrupted before then leaves the
    /// UIDVALIDITY its copies were stored under. Returns whether the stored
    /// UIDVALIDITY is now `uidvalidity`; false for a mailbox that does not exist.
    pub fn begin_mailbox_generation(
        &self,
        mailbox: MailboxId,
        uidvalidity: u32,
        adopt_stored_copies: bool,
    ) -> Result<bool> {
        self.write(|tx| begin_generation(tx, mailbox, uidvalidity, adopt_stored_copies))
    }

    /// Forget every copy in a mailbox, for a UIDVALIDITY change.
    ///
    /// Input: the mailbox. Its cursor is cleared and its copies with a
    /// server UID are removed; the messages themselves stay until
    /// [`Store::purge_orphans`]. Queued actions on its old UIDs would hit
    /// other messages after the renumbering, so they are dropped in the same
    /// transaction, with their local change undone as for a refused action
    /// (a placeholder they put elsewhere goes too). Local placeholders in the
    /// mailbox (a queued move or label into it, sent mail waiting for its
    /// server copy) carry no server UID and stay. Returns the number of
    /// copies removed.
    pub fn reset_mailbox(&self, mailbox: MailboxId) -> Result<usize> {
        self.write(|tx| {
            crate::actions::drop_pending_actions_in(tx, mailbox)?;
            let removed = tx.execute("DELETE FROM mailbox_message WHERE mailbox_id = ?1 AND uid > 0", [mailbox.0])?;
            tx.execute(
                "UPDATE mailbox SET uidvalidity = NULL, uidnext = NULL, highestmodseq = NULL, read_at = 0 WHERE id = ?1",
                [mailbox.0],
            )?;
            Ok(removed)
        })
    }

    /// Delete mailboxes the server no longer has, with their copies.
    ///
    /// Input: the mailboxes to delete; which ones are gone is the caller's
    /// call (see `rimu_sync`'s use after a complete listing). A mailbox that
    /// local work still waits on is kept: a pending queued action from it or
    /// into it, or a local placeholder copy in it (a queued move or label,
    /// sent mail waiting for its server copy); it goes on a later call, once
    /// that work was sent or refused. Everything is checked and deleted in
    /// one transaction. Its copies are removed first, so the sidebar counts
    /// follow; the messages stay until [`Store::purge_orphans`], as after
    /// [`Store::reset_mailbox`]. A rule's label or folder that was one of
    /// them becomes NULL (foreign key), so the rule is reported as missing
    /// its mailbox instead of running; queued actions already done on it
    /// (kept for undo) go with it. An id that does not exist is passed over.
    /// A sync pass still working on a deleted mailbox stores nothing more in
    /// it (see [`Store::fenced`]). The ids are never given to a new mailbox
    /// (`next_mailbox_id`). Returns the ids that were deleted, in the
    /// order given.
    pub fn retire_mailboxes(&self, mailboxes: &[MailboxId]) -> Result<Vec<MailboxId>> {
        self.write(|tx| self.retire_in(tx, mailboxes))
    }

    /// [`Store::retire_mailboxes`] inside a transaction.
    ///
    /// Inputs: the transaction and the mailboxes to delete. Returns the ids
    /// that were deleted, in the order given.
    pub(crate) fn retire_in(&self, tx: &Transaction<'_>, mailboxes: &[MailboxId]) -> Result<Vec<MailboxId>> {
        let mut retired = Vec::new();
        for mailbox in mailboxes {
            let exists: bool =
                tx.query_row("SELECT EXISTS (SELECT 1 FROM mailbox WHERE id = ?1)", [mailbox.0], |row| row.get(0))?;
            if !exists || mailbox_has_local_work(tx, *mailbox)? {
                continue;
            }
            crate::lost_undos::note_retired(tx, *mailbox)?;
            tx.execute("DELETE FROM mailbox_message WHERE mailbox_id = ?1", [mailbox.0])?;
            tx.execute("DELETE FROM mailbox WHERE id = ?1", [mailbox.0])?;
            self.note_retired_mailbox(*mailbox);
            retired.push(*mailbox);
        }
        Ok(retired)
    }
}

/// Whether local work still waits on a mailbox.
///
/// Inputs: the transaction and the mailbox. Returns true when a pending
/// queued action is from or into it, or it holds a local placeholder copy
/// (a UID at or below zero: a queued move or label, sent mail waiting for
/// its server copy).
pub(crate) fn mailbox_has_local_work(tx: &Transaction<'_>, mailbox: MailboxId) -> Result<bool> {
    Ok(tx.query_row(
        "SELECT EXISTS (SELECT 1 FROM action WHERE state = 'pending'
                        AND (mailbox_id = ?1 OR dest_mailbox_id = ?1))
         OR EXISTS (SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND uid <= 0)",
        [mailbox.0],
        |row| row.get(0),
    )?)
}

/// The id for an account row about to be inserted: one above every id ever
/// issued, so an id is never reused after its account is removed.
///
/// Input: the transaction the row is inserted in. Reads the highest id
/// ever issued (`account_id_floor`, migration 0036, kept by the trigger
/// `account_id_issued`) and the highest stored one. Returns the larger plus
/// one. Every `INSERT INTO account` gives this id explicitly; the trigger
/// refuses a row whose id is not above the floor.
pub(crate) fn next_account_id(tx: &Transaction<'_>) -> Result<i64> {
    Ok(tx.query_row(
        "SELECT MAX((SELECT id FROM account_id_floor WHERE one = 1), COALESCE((SELECT MAX(id) FROM account), 0)) + 1",
        [],
        |row| row.get(0),
    )?)
}

/// The id for a mailbox row about to be inserted: one above every id ever
/// issued, so an id is never reused after its mailbox is deleted.
///
/// Input: the transaction the row is inserted in. Reads the highest id
/// ever issued (`mailbox_id_floor`, migration 0035, kept by the trigger
/// `mailbox_id_issued`) and the highest stored one. Returns the larger plus
/// one. Every `INSERT INTO mailbox` gives this id explicitly; the trigger
/// refuses a row whose id is not above the floor.
pub(crate) fn next_mailbox_id(tx: &Transaction<'_>) -> Result<i64> {
    Ok(tx.query_row(
        "SELECT MAX((SELECT id FROM mailbox_id_floor WHERE one = 1), COALESCE((SELECT MAX(id) FROM mailbox), 0)) + 1",
        [],
        |row| row.get(0),
    )?)
}

/// [`Store::upsert_listed_mailbox`] inside a transaction.
///
/// Inputs: the transaction, the account, the name, the role and the
/// delimiter. A new row gets an id never issued before
/// ([`next_mailbox_id`]). Returns the mailbox id.
pub(crate) fn upsert_listed(
    tx: &Transaction<'_>,
    account: AccountId,
    name: &str,
    role: Option<MailboxRole>,
    delimiter: Option<char>,
) -> Result<MailboxId> {
    let fresh = next_mailbox_id(tx)?;
    let id = tx.query_row(
        "INSERT INTO mailbox (id, account_id, name, role, delimiter) VALUES (?5, ?1, ?2, ?3, ?4)
         ON CONFLICT (account_id, name) DO UPDATE SET role = excluded.role, delimiter = excluded.delimiter
         RETURNING id",
        params![account.0, name, role.map(MailboxRole::as_str), delimiter.map(String::from), fresh],
        |row| row.get(0),
    )?;
    Ok(MailboxId(id))
}

/// The hierarchy delimiter of an account, from its mailboxes.
///
/// Input: the account's mailboxes. Returns the Inbox's delimiter when it has
/// one, else the delimiter most mailboxes have (the smallest character on a
/// tie), or `None` when none has one.
pub(crate) fn delimiter_of_account(mailboxes: &[Mailbox]) -> Option<char> {
    if let Some(inbox) = mailboxes.iter().find(|m| m.role == Some(MailboxRole::Inbox)).and_then(|m| m.delimiter) {
        return Some(inbox);
    }
    let mut counts: Vec<(char, usize)> = Vec::new();
    for delimiter in mailboxes.iter().filter_map(|m| m.delimiter) {
        match counts.iter_mut().find(|(c, _)| *c == delimiter) {
            Some((_, count)) => *count += 1,
            None => counts.push((delimiter, 1)),
        }
    }
    counts.sort_by(|(a, count_a), (b, count_b)| count_b.cmp(count_a).then(a.cmp(b)));
    counts.first().map(|(c, _)| *c)
}

/// [`Store::begin_mailbox_generation`] inside a transaction.
///
/// Inputs: the transaction, the mailbox, the UIDVALIDITY and whether stored
/// copies are taken as of it. Returns whether the stored UIDVALIDITY is now
/// `uidvalidity`.
pub(crate) fn begin_generation(
    tx: &Transaction<'_>,
    mailbox: MailboxId,
    uidvalidity: u32,
    adopt_stored_copies: bool,
) -> Result<bool> {
    tx.execute(
        "UPDATE mailbox SET uidvalidity = ?2, uidnext = ?3, highestmodseq = NULL
         WHERE id = ?1 AND uidvalidity IS NULL
           AND (?4 OR NOT EXISTS (SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND uid > 0))",
        params![mailbox.0, uidvalidity, UNFINISHED_UIDNEXT, adopt_stored_copies],
    )?;
    let stored: Option<Option<u32>> =
        tx.query_row("SELECT uidvalidity FROM mailbox WHERE id = ?1", [mailbox.0], |row| row.get(0)).optional()?;
    Ok(stored.flatten() == Some(uidvalidity))
}

/// Build an [`Account`] from a row selected with [`ACCOUNT_COLUMNS`].
///
/// Input: the row. Returns the account.
fn account_from_row(row: &Row<'_>) -> rusqlite::Result<Account> {
    let host: Option<String> = row.get(3)?;
    let port: Option<u16> = row.get(4)?;
    let smtp_host: Option<String> = row.get(5)?;
    let smtp_port: Option<u16> = row.get(6)?;
    Ok(Account {
        id: AccountId(row.get(0)?),
        email: row.get(1)?,
        display_name: row.get(2)?,
        label: row.get(14)?,
        imap: host.zip(port),
        // An unknown kind (written by a newer build) falls back to TLS from the first byte.
        imap_security: ImapSecurity::parse(&row.get::<_, String>(15)?).unwrap_or_default(),
        smtp: smtp_host.zip(smtp_port),
        signature: row.get(7)?,
        signature_options: SignatureOptions {
            on_new: row.get(10)?,
            on_replies: row.get(11)?,
            on_forwards: row.get(12)?,
            placement: if row.get::<_, bool>(13)? { SignaturePlacement::AtEnd } else { SignaturePlacement::AfterText },
        },
        // An unknown kind (written by a newer build) falls back to password sign-in.
        auth: AuthKind::parse(&row.get::<_, String>(8)?).unwrap_or_default(),
        username: row.get(9)?,
    })
}

/// Build a [`Mailbox`] from a row selected with [`MAILBOX_COLUMNS`].
///
/// Input: the row. Returns the mailbox; the inner error reports an unknown
/// role name.
pub(crate) fn mailbox_from_row(row: &Row<'_>) -> rusqlite::Result<Result<Mailbox>> {
    let role: Option<String> = row.get(3)?;
    let role = match role.as_deref().map(MailboxRole::parse).transpose() {
        Ok(role) => role,
        Err(e) => return Ok(Err(e)),
    };
    Ok(Ok(Mailbox {
        id: MailboxId(row.get(0)?),
        account: AccountId(row.get(1)?),
        name: row.get(2)?,
        role,
        uidvalidity: row.get(4)?,
        uidnext: row.get(5)?,
        highestmodseq: row.get::<_, Option<i64>>(6)?.map(|v| v as u64),
        delimiter: row.get::<_, Option<String>>(7)?.and_then(|text| text.chars().next()),
    }))
}
