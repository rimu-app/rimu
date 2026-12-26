//! Putting unsent drafts and their files back.

use rusqlite::{params, OptionalExtension};

use super::super::data::DraftData;
use super::super::omissions::LostFile;
use super::super::snapshot::tables;
use super::{message_file, Origin, Restore};
use crate::drafts::DraftId;
use crate::error::Result;
use crate::types::AccountId;
use crate::waiting;

impl Restore<'_> {
    /// Add a draft, unless the store has it.
    ///
    /// Known by its `Message-ID`, or by the same recipients, subject and
    /// text. From a chosen file, one that was sent since is left out, and one
    /// the server has a version of becomes a draft of its own, so the older
    /// text never replaces the newer one on the server.
    pub(super) fn draft(&mut self, account: AccountId, source: &DraftData) -> Result<()> {
        let list = |addresses: &[String]| addresses.join("\n");
        let there: Option<i64> = self.tx.query_row(
            "SELECT max(id) FROM draft WHERE account_id = ?1
                 AND (message_id = ?2 OR (to_list = ?3 AND cc_list = ?4 AND bcc_list = ?5 AND subject = ?6
                                          AND markdown = ?7))",
            params![
                account.0,
                source.message_id,
                list(&source.to),
                list(&source.cc),
                list(&source.bcc),
                source.subject,
                source.markdown
            ],
            |row| row.get(0),
        )?;
        let sent = match &source.message_id {
            Some(id) => crate::draft_copies::sent_at(self.tx, account, id)?.is_some(),
            None => false,
        };
        if there.is_some() || sent {
            self.report.already_there.drafts += 1;
            if let Some(draft) = there.filter(|_| self.incomplete.contains(tables::DRAFT_ATTACHMENT.name)) {
                self.draft_files(draft, source)?;
            }
            return Ok(());
        }
        let key = self.permanent_key(&source.key);
        self.tx.execute(
            "INSERT INTO draft (account_id, to_list, cc_list, bcc_list, subject, markdown, updated_at, from_address,
                                quoted_html, quoted_text, adds_signature, key)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
            params![
                account.0,
                list(&source.to),
                list(&source.cc),
                list(&source.bcc),
                source.subject,
                source.markdown,
                source.updated_at,
                source.from,
                source.quoted_html,
                source.quoted_text,
                source.adds_signature,
                key
            ],
        )?;
        let draft = crate::drafts::DraftId(self.tx.last_insert_rowid());
        let kept_id = self.usable_draft_id(account, source)?;
        let (message_id, dirty) = match (kept_id, self.origin) {
            (Some(id), Origin::Own) => (id.to_string(), source.dirty),
            (Some(id), Origin::ChosenFile) => (id.to_string(), true),
            (None, _) => (crate::drafts::new_draft_message_id(self.tx, draft, account)?, true),
        };
        self.tx.execute(
            "UPDATE draft SET message_id = ?2, dirty = ?3 WHERE id = ?1",
            params![draft.0, message_id, dirty],
        )?;
        if kept_id.is_some() && self.origin == Origin::Own {
            for copy in &source.copies {
                let Some(hash) = message_file(&copy.hash) else { continue };
                self.tx.execute(
                    "INSERT INTO draft_copy (account_id, message_id, content_hash, added_at) VALUES (?1, ?2, ?3, ?4)",
                    params![account.0, message_id, &hash.0[..], copy.added_at],
                )?;
            }
        }
        self.draft_files(draft.0, source)?;
        for (kind, target) in [(waiting::REPLY, &source.reply_to), (waiting::FORWARD, &source.forward_of)] {
            if let Some(target) = target {
                waiting::link_draft(self.tx, draft.0, kind, target)?;
            }
        }
        self.report.added.drafts += 1;
        Ok(())
    }

    /// Add a draft without an account, unless the store has it.
    ///
    /// Known by its recipients, subject and text, also when the user gave it
    /// an account since. The message it answers or forwards is found by its
    /// `Message-ID` only when it is stored: such a draft does not wait for mail.
    pub(super) fn left_draft(&mut self, source: &DraftData) -> Result<()> {
        let list = |addresses: &[String]| addresses.join("\n");
        let find = |table: &str| -> Result<Option<i64>> {
            let sql = format!(
                "SELECT max(id) FROM {table} WHERE to_list = ?1 AND cc_list = ?2 AND bcc_list = ?3 AND subject = ?4
                     AND markdown = ?5"
            );
            let lists = [list(&source.to), list(&source.cc), list(&source.bcc)];
            let values = params![lists[0], lists[1], lists[2], source.subject, source.markdown];
            Ok(self.tx.query_row(&sql, values, |row| row.get(0))?)
        };
        let there = find("left_draft")?;
        if there.is_some() || find("draft")?.is_some() {
            self.report.already_there.drafts += 1;
            let incomplete = self.incomplete.contains(tables::LEFT_DRAFT_ATTACHMENT.name);
            if let Some(draft) = there.filter(|_| incomplete) {
                self.files_of("left_draft_attachment", draft, source)?;
            }
            return Ok(());
        }
        let stored = |message: &Option<String>| -> Result<Option<i64>> {
            let Some(id) = message else { return Ok(None) };
            let sql = "SELECT m.id FROM account a CROSS JOIN message m ON m.account_id = a.id AND m.message_id = ?1
                       ORDER BY m.id LIMIT 1";
            Ok(self.tx.query_row(sql, [id], |row| row.get(0)).optional()?)
        };
        let draft = crate::left_drafts::new_draft_id(self.tx)?;
        let key = self.permanent_key(&source.key);
        self.tx.execute(
            "INSERT INTO left_draft (id, to_list, cc_list, bcc_list, subject, markdown, quoted_html, quoted_text,
                                     adds_signature, in_reply_to, forward_of, updated_at, key)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
            params![
                draft.0,
                list(&source.to),
                list(&source.cc),
                list(&source.bcc),
                source.subject,
                source.markdown,
                source.quoted_html,
                source.quoted_text,
                source.adds_signature,
                stored(&source.reply_to)?,
                stored(&source.forward_of)?,
                source.updated_at,
                key
            ],
        )?;
        self.files_of("left_draft_attachment", draft.0, source)?;
        self.report.added.drafts += 1;
        Ok(())
    }

    /// Add the files a draft of an account does not have
    /// ([`Restore::files_of`]).
    fn draft_files(&mut self, draft: i64, source: &DraftData) -> Result<()> {
        self.files_of("draft_attachment", draft, source)
    }

    /// Add the files a draft does not have, after those it has.
    ///
    /// Inputs: the table of the files, the draft's row id and the draft in
    /// the backup. A file that is not there is noted as lost.
    fn files_of(&mut self, table: &str, draft: i64, source: &DraftData) -> Result<()> {
        for file in &source.attachments {
            let Some(hash) = message_file(&file.file).filter(|_| self.files.contains(&file.file)) else {
                let (filename, hash) = (file.filename.clone(), file.file.clone());
                self.lose(&file.file, LostFile::DraftAttachment { draft: Some(DraftId(draft)), filename, file: hash });
                continue;
            };
            self.tx.execute(
                &format!(
                    "INSERT INTO {table} (draft_id, ord, filename, mime, inline_cid, content_hash, reduce_file_size)
                     SELECT ?1, (SELECT coalesce(max(ord), -1) + 1 FROM {table} WHERE draft_id = ?1),
                            ?2, ?3, ?4, ?5, ?6
                     WHERE NOT EXISTS (SELECT 1 FROM {table}
                                       WHERE draft_id = ?1 AND content_hash = ?5 AND filename = ?2)"
                ),
                params![draft, file.filename, file.mime, file.inline_cid, &hash.0[..], file.reduce_file_size],
            )?;
        }
        Ok(())
    }

    /// The `Message-ID` a restored draft may keep: from a chosen file, only
    /// one Rimu gives to drafts, under which the store has nothing.
    fn usable_draft_id<'s>(&self, account: AccountId, source: &'s DraftData) -> Result<Option<&'s str>> {
        let Some(id) = source.message_id.as_deref() else { return Ok(None) };
        match self.origin {
            Origin::Own => return Ok(Some(id)),
            Origin::ChosenFile => {}
        }
        let ours = std::iter::once(crate::drafts::MESSAGE_ID_PREFIX)
            .chain(crate::drafts::LEGACY_MESSAGE_ID_PREFIXES)
            .any(|prefix| id.starts_with(prefix));
        let taken: bool = self.tx.query_row(
            "SELECT EXISTS (SELECT 1 FROM message WHERE account_id = ?1 AND message_id = ?2)
                 OR EXISTS (SELECT 1 FROM draft_tombstone WHERE account_id = ?1 AND message_id = ?2)",
            params![account.0, id],
            |row| row.get(0),
        )?;
        Ok((ours && !taken).then_some(id))
    }
}
