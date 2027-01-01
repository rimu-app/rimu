//! Putting unsent drafts and their files back.

use rusqlite::{params, OptionalExtension};

use super::super::data::DraftData;
use super::super::omissions::LostFile;
use super::super::validate::clean_name;
use super::{hex, message_file, Origin, Restore};
use crate::drafts::DraftId;
use crate::error::Result;
use crate::types::AccountId;
use crate::waiting;

impl Restore<'_> {
    /// Add a draft, unless the store has it ([`Restore::has_draft`]).
    ///
    /// From a chosen file, one that was sent since is left out, and one
    /// the server has a version of becomes a draft of its own, so the older
    /// text never replaces the newer one on the server.
    pub(super) fn draft(&mut self, account: AccountId, source: &DraftData) -> Result<()> {
        let list = |addresses: &[String]| addresses.join("\n");
        let sent = match &source.message_id {
            Some(id) => crate::draft_copies::sent_at(self.tx, account, id)?.is_some(),
            None => false,
        };
        if sent || self.has_draft(Some(account), source)? {
            self.report.already_there.drafts += 1;
            return Ok(());
        }
        let key = self.permanent_key(&source.key);
        self.tx.execute(
            "INSERT INTO draft (account_id, to_list, cc_list, bcc_list, subject, markdown, updated_at, from_address,
                                quoted_html, quoted_text, adds_signature, key, encrypts, may_hold_original)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)",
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
                key,
                source.encrypts,
                source.may_hold_original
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
        self.files_of("draft_attachment", draft.0, source)?;
        self.taken_drafts.insert(draft.0);
        for (kind, target) in [(waiting::REPLY, &source.reply_to), (waiting::FORWARD, &source.forward_of)] {
            if let Some(target) = target {
                waiting::link_draft(self.tx, draft.0, kind, target)?;
            }
        }
        self.report.added.drafts += 1;
        Ok(())
    }

    /// Add a draft without an account, unless the store has it
    /// ([`Restore::has_draft`]).
    ///
    /// The message it answers or forwards is found by its `Message-ID` only
    /// when it is stored: such a draft does not wait for mail.
    pub(super) fn left_draft(&mut self, source: &DraftData) -> Result<()> {
        let list = |addresses: &[String]| addresses.join("\n");
        if self.has_draft(None, source)? {
            self.report.already_there.drafts += 1;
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
                                     adds_signature, in_reply_to, forward_of, updated_at, key, encrypts,
                                     may_hold_original)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)",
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
                key,
                source.encrypts,
                source.may_hold_original
            ],
        )?;
        self.files_of("left_draft_attachment", draft.0, source)?;
        self.taken_drafts.insert(draft.0);
        self.report.added.drafts += 1;
        Ok(())
    }

    /// Whether the store has a draft of the backup, which it then stands for.
    ///
    /// Inputs: the account it is in, if any, and the draft. In a recovery only
    /// the permanent key says so. For a chosen file it is the `Message-ID`, or
    /// what is in the draft: the same recipients, subject, text and files.
    /// One without an account is looked for in the accounts too, where the user
    /// may have put it since.
    fn has_draft(&mut self, account: Option<AccountId>, source: &DraftData) -> Result<bool> {
        match self.origin {
            Origin::Own => return Ok(!source.key.is_empty() && self.keys_before.contains(&source.key)),
            Origin::ChosenFile => {}
        }
        let of_account = account.map(|account| account.0);
        if source.message_id.is_some() {
            let sql = "SELECT id FROM draft WHERE account_id = ?1 AND message_id = ?2 ORDER BY id";
            let named = self.ids(sql, params![of_account, source.message_id])?;
            if let Some(draft) = named.into_iter().find(|draft| !self.taken_drafts.contains(draft)) {
                return Ok(self.taken_drafts.insert(draft));
            }
        }
        let list = |addresses: &[String]| addresses.join("\n");
        let lists = [list(&source.to), list(&source.cc), list(&source.bcc)];
        let saved = ("draft", "draft_attachment", "AND (?6 IS NULL OR account_id = ?6)");
        let left = ("left_draft", "left_draft_attachment", "AND ?6 IS NULL");
        for (table, files, condition) in [left, saved] {
            let sql = format!(
                "SELECT id FROM {table} WHERE to_list = ?1 AND cc_list = ?2 AND bcc_list = ?3 AND subject = ?4
                     AND markdown = ?5 {condition} ORDER BY id"
            );
            let equal = params![lists[0], lists[1], lists[2], source.subject, source.markdown, of_account];
            for draft in self.ids(&sql, equal)? {
                if !self.taken_drafts.contains(&draft) && self.has_files(files, draft, source)? {
                    return Ok(self.taken_drafts.insert(draft));
                }
            }
        }
        Ok(false)
    }

    /// The row ids a query finds. Inputs: the query and its parameters.
    pub(super) fn ids(&self, sql: &str, values: &[&dyn rusqlite::ToSql]) -> Result<Vec<i64>> {
        let mut stmt = self.tx.prepare_cached(sql)?;
        let ids = stmt.query_map(values, |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }

    /// Whether a draft of the store has the files of one of the backup, in
    /// order.
    ///
    /// Inputs: the table of the files, the draft's row id and the one in the
    /// backup. A file whose bytes the backup lacks may be missing in the store:
    /// a draft put back from such a backup has only the others.
    fn has_files(&self, table: &str, draft: i64, source: &DraftData) -> Result<bool> {
        let sql = format!("SELECT filename, content_hash, inline_cid FROM {table} WHERE draft_id = ?1 ORDER BY ord");
        let mut stmt = self.tx.prepare_cached(&sql)?;
        let stored = stmt
            .query_map([draft], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
            .collect::<rusqlite::Result<Vec<(String, Vec<u8>, Option<String>)>>>()?;
        let mut stored =
            stored.into_iter().map(|(name, hash, cid)| (clean_name(&name), hex::encode(&hash), cid)).peekable();
        for file in &source.attachments {
            let is_it = |(name, hash, cid): &(String, String, Option<String>)| {
                (name, hash, cid) == (&file.filename, &file.file, &file.inline_cid)
            };
            if stored.next_if(is_it).is_none() && self.files.contains(&file.file) {
                return Ok(false);
            }
        }
        Ok(stored.next().is_none())
    }

    /// Give a draft that was just put back its files, in order.
    ///
    /// Inputs: the table of the files, the draft's row id and the draft in
    /// the backup. The same file twice is two, each with its content id. One
    /// whose bytes are not there is noted as lost.
    fn files_of(&mut self, table: &str, draft: i64, source: &DraftData) -> Result<()> {
        for (ord, file) in source.attachments.iter().enumerate() {
            let Some(hash) = message_file(&file.file).filter(|_| self.files.contains(&file.file)) else {
                let (filename, hash) = (file.filename.clone(), file.file.clone());
                self.lose(&file.file, LostFile::DraftAttachment { draft: Some(DraftId(draft)), filename, file: hash });
                continue;
            };
            self.tx.execute(
                &format!(
                    "INSERT INTO {table} (draft_id, ord, filename, mime, inline_cid, content_hash, reduce_file_size)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)"
                ),
                params![
                    draft,
                    ord as i64,
                    file.filename,
                    file.mime,
                    file.inline_cid,
                    &hash.0[..],
                    file.reduce_file_size
                ],
            )?;
        }
        Ok(())
    }

    /// The `Message-ID` a restored draft may keep: one that no other draft of
    /// the account has, and from a chosen file, only one Rimu gives to drafts,
    /// under which the store has nothing.
    fn usable_draft_id<'s>(&self, account: AccountId, source: &'s DraftData) -> Result<Option<&'s str>> {
        let Some(id) = source.message_id.as_deref() else { return Ok(None) };
        let of_draft = "SELECT id FROM draft WHERE account_id = ?1 AND message_id = ?2";
        if !self.ids(of_draft, params![account.0, id])?.is_empty() {
            return Ok(None);
        }
        match self.origin {
            Origin::Own => return Ok(Some(id)),
            Origin::ChosenFile => {}
        }
        let ours = id.starts_with(crate::drafts::MESSAGE_ID_PREFIX);
        let taken: bool = self.tx.query_row(
            "SELECT EXISTS (SELECT 1 FROM message WHERE account_id = ?1 AND message_id = ?2)
                 OR EXISTS (SELECT 1 FROM draft_tombstone WHERE account_id = ?1 AND message_id = ?2)",
            params![account.0, id],
            |row| row.get(0),
        )?;
        Ok((ours && !taken).then_some(id))
    }
}
