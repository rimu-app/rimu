//! Accounts, mailboxes and their sync cursors.

use rusqlite::{params, OptionalExtension, Row};

use crate::blobs::ContentHash;
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::types::{
    Account, AccountId, AuthKind, Mailbox, MailboxId, MailboxRole, SignatureOptions, SignaturePlacement, SyncCursor,
};

/// Columns selected for an [`Account`], in the order [`account_from_row`] reads them.
const ACCOUNT_COLUMNS: &str = "id, email, display_name, imap_host, imap_port, smtp_host, smtp_port, signature, auth, \
     username, signature_on_new, signature_on_replies, signature_on_forwards, signature_at_end";

/// Columns selected for a [`Mailbox`], in the order [`mailbox_from_row`] reads them.
const MAILBOX_COLUMNS: &str = "id, account_id, name, role, uidvalidity, uidnext, highestmodseq";

impl Store {
    /// Add an account, or update the display name of an existing one.
    ///
    /// Inputs: the account's e-mail address (its unique key) and the name to
    /// show. Returns the account id.
    pub fn add_account(&self, email: &str, display_name: &str) -> Result<AccountId> {
        self.write(|tx| {
            let id = tx.query_row(
                "INSERT INTO account (email, display_name) VALUES (?1, ?2)
                 ON CONFLICT (email) DO UPDATE SET display_name = excluded.display_name
                 RETURNING id",
                params![email, display_name],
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

    /// Set the IMAP server of an account.
    ///
    /// Inputs: the account, the host name and the port. Returns
    /// [`StoreError::NotFound`] if the account does not exist.
    pub fn set_imap_server(&self, account: AccountId, host: &str, port: u16) -> Result<()> {
        self.write(|tx| {
            let changed = tx.execute(
                "UPDATE account SET imap_host = ?2, imap_port = ?3 WHERE id = ?1",
                params![account.0, host, port],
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

    /// Set the name shown for an account.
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
    /// Input: the account. Removes every copy of its messages first and
    /// returns the ids of the messages deleted with it, which the caller must
    /// also remove from the search indexes; their raw files are deleted here.
    /// Mailboxes, queued actions, outbox, drafts and the address book go with
    /// the account row (foreign keys cascade); the files of its outbox
    /// entries and draft attachments are deleted after that, each unless a
    /// message, outbox entry or draft attachment of another account still
    /// uses the same bytes. Returns [`StoreError::NotFound`] if the account
    /// does not exist.
    pub fn remove_account(&self, account: AccountId) -> Result<Vec<rimu_model::DocId>> {
        self.write(|tx| {
            let exists: bool =
                tx.query_row("SELECT EXISTS (SELECT 1 FROM account WHERE id = ?1)", params![account.0], |row| {
                    row.get(0)
                })?;
            if !exists {
                return Err(StoreError::NotFound("account"));
            }
            tx.execute(
                "DELETE FROM mailbox_message WHERE mailbox_id IN (SELECT id FROM mailbox WHERE account_id = ?1)",
                params![account.0],
            )?;
            Ok(())
        })?;
        // Deleting the orphans (rather than letting the cascade take the
        // message rows) is what removes the raw files and reports the ids.
        let removed = self.purge_orphans()?;
        // Read with the delete, so nothing queued in between is missed; the
        // files can only be checked once the cascade has dropped these rows.
        let hashes: Vec<Vec<u8>> = self.write(|tx| {
            let mut stmt = tx.prepare(
                "SELECT content_hash FROM outbox WHERE account_id = ?1
                 UNION
                 SELECT a.content_hash FROM draft_attachment a JOIN draft d ON d.id = a.draft_id
                 WHERE d.account_id = ?1",
            )?;
            let hashes = stmt.query_map(params![account.0], |row| row.get(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
            drop(stmt);
            tx.execute("DELETE FROM account WHERE id = ?1", params![account.0])?;
            Ok(hashes)
        })?;
        for hash in hashes {
            self.remove_blob_if_unused(&ContentHash::from_slice(&hash)?)?;
        }
        Ok(removed)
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
    /// role, if any. Returns the mailbox id.
    pub fn upsert_mailbox(&self, account: AccountId, name: &str, role: Option<MailboxRole>) -> Result<MailboxId> {
        self.write(|tx| {
            let id = tx.query_row(
                "INSERT INTO mailbox (account_id, name, role) VALUES (?1, ?2, ?3)
                 ON CONFLICT (account_id, name) DO UPDATE SET role = excluded.role
                 RETURNING id",
                params![account.0, name, role.map(MailboxRole::as_str)],
                |row| row.get(0),
            )?;
            Ok(MailboxId(id))
        })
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
    /// Input: the text of an `in:` search filter. A mailbox matches when its
    /// role name equals the fragment or its name contains it, both ignoring
    /// case. The name is tried as people read it ("Счета") and as the server
    /// lists it (modified UTF-7). Returns the matching mailbox ids.
    pub fn mailboxes_matching(&self, fragment: &str) -> Result<Vec<MailboxId>> {
        let needle = fragment.to_lowercase();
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
                    role.as_deref() == Some(needle.as_str())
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
    /// Inputs: the mailbox and the cursor values to store. Returns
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
                "UPDATE mailbox SET uidvalidity = NULL, uidnext = NULL, highestmodseq = NULL WHERE id = ?1",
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
    /// Returns the ids that were deleted, in the order given.
    pub fn retire_mailboxes(&self, mailboxes: &[MailboxId]) -> Result<Vec<MailboxId>> {
        self.write(|tx| {
            let mut retired = Vec::new();
            for mailbox in mailboxes {
                let free: bool = tx.query_row(
                    "SELECT EXISTS (SELECT 1 FROM mailbox WHERE id = ?1)
                     AND NOT EXISTS (SELECT 1 FROM action WHERE state = 'pending'
                                     AND (mailbox_id = ?1 OR dest_mailbox_id = ?1))
                     AND NOT EXISTS (SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND uid <= 0)",
                    [mailbox.0],
                    |row| row.get(0),
                )?;
                if !free {
                    continue;
                }
                tx.execute("DELETE FROM mailbox_message WHERE mailbox_id = ?1", [mailbox.0])?;
                tx.execute("DELETE FROM mailbox WHERE id = ?1", [mailbox.0])?;
                retired.push(*mailbox);
            }
            Ok(retired)
        })
    }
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
        imap: host.zip(port),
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
fn mailbox_from_row(row: &Row<'_>) -> rusqlite::Result<Result<Mailbox>> {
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
    }))
}
