//! Writing mail: turn a Markdown draft into a message in the outbox.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use rimu_mime::{
    build_draft_message, build_message, envelope_recipients, new_message_id, no_extract, parse_message,
    OutgoingAttachment, OutgoingMessage,
};
use rimu_model::{Address, DocId, QuotedOriginal};
use rimu_render::markdown_to_email;
use rimu_store::{AccountId, DraftId, MailKind, NewOutgoing, OutboxId, SignaturePlacement};

use crate::actions::unix_now;
use crate::error::{CoreError, Result};
use crate::quoted::{join_html, join_text, signature_block, with_signature_after};
use crate::Core;

/// A message the user has written.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Draft {
    /// The account to send from.
    pub account: AccountId,
    /// The address of that account to send from (its own address or an
    /// alias); `None`, or an address the account does not have, means its
    /// default address.
    pub from: Option<String>,
    /// `To` recipients.
    pub to: Vec<Address>,
    /// `Cc` recipients.
    pub cc: Vec<Address>,
    /// `Bcc` recipients.
    pub bcc: Vec<Address>,
    /// Subject.
    pub subject: String,
    /// The body in Markdown.
    pub markdown: String,
    /// The message this one replies to, if any; sets the threading headers.
    pub in_reply_to: Option<DocId>,
    /// The message this one forwards, if any; puts it in that conversation
    /// while it waits in the outbox (no headers are set).
    pub forward_of: Option<DocId>,
    /// The original a forward carries apart from the Markdown, if any; it
    /// is sent after the Markdown, unchanged.
    pub quoted: Option<QuotedOriginal>,
    /// Files to send along. An inline image has an `inline_cid` and is
    /// referred to as `cid:<id>`: in the Markdown as `![alt](cid:<id>)`, or
    /// from the quoted original's HTML.
    pub attachments: Vec<OutgoingAttachment>,
}

impl Core {
    /// Put a draft in the outbox.
    ///
    /// Inputs: the draft and the undo-send delay. The Markdown becomes the
    /// HTML part and, as written, the plain-text part; a quoted original
    /// follows it in both, as it is. `From` and the
    /// envelope sender are the draft's chosen address of the account with
    /// that address's display name (the account's default when none is
    /// chosen). A reply gets
    /// `In-Reply-To` and `References` from the original. The message is sent
    /// by the next sync after the delay. A reply or forward is anchored to
    /// the conversation of its original (the original's Message-ID), so the
    /// conversation shows it while it waits; the start of its text is kept
    /// for that row. Returns the outbox id for [`Core::cancel_send`], or
    /// [`CoreError::NoRecipients`].
    pub fn send(&self, draft: &Draft, undo_window: Duration) -> Result<OutboxId> {
        self.send_replacing(draft, undo_window, None)
    }

    /// Put a draft in the outbox and delete the saved draft it was written
    /// in, in one store transaction: either the message is queued and the
    /// saved draft is gone, or neither happened.
    ///
    /// Inputs: the draft, the undo-send delay and the saved draft's id (or
    /// `None`; one that no longer exists is not an error). Otherwise as
    /// [`Core::send`]. Returns the outbox id, or [`CoreError::NoRecipients`].
    pub fn send_replacing(&self, draft: &Draft, undo_window: Duration, saved: Option<DraftId>) -> Result<OutboxId> {
        let sender = self.store().sender_for(draft.account, draft.from.as_deref())?;
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default();
        let message_id = new_message_id(&sender.email, now.as_nanos());
        let message = self.outgoing_message(draft, message_id)?;
        let recipients = envelope_recipients(&message);
        if recipients.is_empty() {
            return Err(CoreError::NoRecipients);
        }
        let raw = build_message(&message);
        let anchor = match (&message.in_reply_to, draft.forward_of) {
            (Some(original), _) => Some(original.clone()),
            (None, Some(source)) => self.store().message_header_id(source)?,
            (None, None) => None,
        };
        let preview = parse_message(&raw, &no_extract).map(|parsed| parsed.preview).unwrap_or_default();
        let outgoing = NewOutgoing {
            account: draft.account,
            raw: &raw,
            mail_from: &sender.email,
            rcpt_to: &recipients,
            subject: &draft.subject,
            thread_anchor: anchor.as_deref(),
            preview: &preview,
        };
        Ok(self.store().enqueue_outgoing_replacing(&outgoing, saved, unix_now(), undo_window.as_secs() as i64)?)
    }

    /// Build the message for a draft.
    ///
    /// Inputs: the draft and the Message-ID to give it. The Markdown becomes
    /// the HTML part and, as written, the plain-text part. A quoted original
    /// follows it: in the HTML part after a marker comment, in the plain-text
    /// part after a blank line; the account's signature follows the original
    /// when it is placed at the very end (see
    /// [`Core::signature_after_quoted`]). A reply gets its threading headers from the
    /// original. Returns the message, dated now.
    fn outgoing_message(&self, draft: &Draft, message_id: String) -> Result<OutgoingMessage> {
        let sender = self.store().sender_for(draft.account, draft.from.as_deref())?;
        let (in_reply_to, references) = match draft.in_reply_to {
            Some(doc_id) => {
                let original = self.store().raw_message(doc_id)?;
                let parsed = parse_message(&original, &no_extract).ok_or(CoreError::NotAMessage)?;
                let mut references = parsed.references;
                references.push(parsed.message_id.clone());
                (Some(parsed.message_id), references)
            }
            None => (None, Vec::new()),
        };
        let body = markdown_to_email(&draft.markdown);
        let (text, html) = match &draft.quoted {
            Some(quoted) => {
                let quoted = match self.signature_after_quoted(draft)? {
                    Some(block) => with_signature_after(quoted, &block),
                    None => quoted.clone(),
                };
                (join_text(&body.text, &quoted.text), join_html(&body.html, &quoted.html))
            }
            None => (body.text, body.html),
        };
        Ok(OutgoingMessage {
            message_id,
            date: unix_now(),
            from: Address {
                name: Some(sender.display_name.clone()).filter(|name| !name.is_empty()),
                email: Some(sender.email.clone()),
            },
            to: draft.to.clone(),
            cc: draft.cc.clone(),
            bcc: draft.bcc.clone(),
            subject: draft.subject.clone(),
            text,
            html: Some(html),
            in_reply_to,
            references,
            attachments: draft.attachments.clone(),
        })
    }

    /// The signature to put after a forward's quoted original.
    ///
    /// Input: a draft with a quoted original (a forward). The account's
    /// signature goes there when the account signs forwards and places its
    /// signature at the very end. Anywhere else the signature is part of the
    /// Markdown, where the editor puts it; a draft whose Markdown already
    /// carries the signature block (written before the choice changed) is
    /// not signed twice. Returns the block to add, or `None`.
    fn signature_after_quoted(&self, draft: &Draft) -> Result<Option<String>> {
        let account = self.store().account(draft.account)?;
        let options = account.signature_options;
        let at_end = match options.placement {
            SignaturePlacement::AfterText => false,
            SignaturePlacement::AtEnd => true,
        };
        if !at_end || !options.signs(MailKind::Forward) {
            return Ok(None);
        }
        Ok(signature_block(&account.signature)
            .filter(|block| !draft.markdown.replace("\r\n", "\n").contains(block.as_str())))
    }

    /// Render a saved draft as the message to keep in the server's Drafts mailbox.
    ///
    /// Inputs: the saved draft, the account whose server it goes to and the
    /// stable Message-ID its versions share. Returns the raw message, with
    /// its `Bcc` header so the recipients survive on the server (it is never
    /// what gets sent), and the draft's revision it was made from, to pass to
    /// [`rimu_store::Store::mark_draft_uploaded`]. Returns `None` when the
    /// draft is gone or now belongs to another account, so nothing is
    /// uploaded there. If the message it replied to is gone, the draft is
    /// rendered without threading headers.
    pub fn saved_draft_message(
        &self,
        id: DraftId,
        account: AccountId,
        message_id: &str,
    ) -> Result<Option<(Vec<u8>, i64)>> {
        let Some((content, revision)) = self.store().draft_to_upload(id, account)? else {
            return Ok(None);
        };
        let addresses =
            |list: &[String]| list.iter().map(|email| Address { name: None, email: Some(email.clone()) }).collect();
        let reply_exists = match content.in_reply_to {
            Some(doc_id) => self.store().message_account(doc_id).is_ok(),
            None => false,
        };
        let draft = Draft {
            account: content.account,
            from: content.from,
            to: addresses(&content.to),
            cc: addresses(&content.cc),
            bcc: addresses(&content.bcc),
            subject: content.subject,
            markdown: content.markdown,
            in_reply_to: content.in_reply_to.filter(|_| reply_exists),
            forward_of: None,
            quoted: content.quoted,
            attachments: content
                .attachments
                .into_iter()
                .map(|a| OutgoingAttachment {
                    filename: a.filename,
                    mime: a.mime,
                    data: a.data,
                    inline_cid: a.inline_cid,
                })
                .collect(),
        };
        Ok(Some((build_draft_message(&self.outgoing_message(&draft, message_id.to_string())?), revision)))
    }

    /// Take a message back out of the outbox (undo send).
    ///
    /// Input: the outbox id. Returns true when the message had not been sent
    /// and is now discarded, false when it is already on its way (being
    /// sent or sent).
    pub fn cancel_send(&self, id: OutboxId) -> Result<bool> {
        Ok(self.store().cancel_outgoing(id)?)
    }

    /// File a message the SMTP server has just accepted in its account's
    /// Sent mailbox locally, so its conversation shows it as delivered at
    /// once; the server's copy takes its place when it is downloaded.
    ///
    /// Inputs: the account, the outbox id and the raw bytes that were sent.
    /// Returns true when it was filed, false when the account has no Sent
    /// mailbox yet; [`CoreError::NotAMessage`] for unparseable bytes.
    pub fn file_sent_locally(&self, account: AccountId, id: OutboxId, raw: &[u8]) -> Result<bool> {
        let parsed = parse_message(raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        Ok(self.store().file_sent_locally(account, id, raw, &parsed)?.is_some())
    }
}
