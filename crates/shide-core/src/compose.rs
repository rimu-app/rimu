//! Writing mail: turn a Markdown draft into a message in the outbox.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use shide_mime::{
    build_message, envelope_recipients, new_message_id, no_extract, parse_message, OutgoingAttachment, OutgoingMessage,
};
use shide_model::{Address, DocId};
use shide_render::markdown_to_email;
use shide_store::{AccountId, NewOutgoing, OutboxId};

use crate::actions::unix_now;
use crate::error::{CoreError, Result};
use crate::Core;

/// A message the user has written.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Draft {
    /// The account to send from.
    pub account: AccountId,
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
    /// Files to send along. An inline image has an `inline_cid` and is
    /// referred to in the Markdown as `![alt](cid:<id>)`.
    pub attachments: Vec<OutgoingAttachment>,
}

impl Core {
    /// Put a draft in the outbox.
    ///
    /// Inputs: the draft and the undo-send delay. The Markdown becomes the
    /// HTML part and, as written, the plain-text part. A reply gets
    /// `In-Reply-To` and `References` from the original. The message is sent
    /// by the next sync after the delay. Returns the outbox id for
    /// [`Core::cancel_send`], or [`CoreError::NoRecipients`].
    pub fn send(&self, draft: &Draft, undo_window: Duration) -> Result<OutboxId> {
        let account = self.store().account(draft.account)?;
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
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default();
        let message = OutgoingMessage {
            message_id: new_message_id(&account.email, now.as_nanos()),
            date: now.as_secs() as i64,
            from: Address {
                name: Some(account.display_name.clone()).filter(|name| !name.is_empty()),
                email: Some(account.email.clone()),
            },
            to: draft.to.clone(),
            cc: draft.cc.clone(),
            bcc: draft.bcc.clone(),
            subject: draft.subject.clone(),
            text: body.text,
            html: Some(body.html),
            in_reply_to,
            references,
            attachments: draft.attachments.clone(),
        };
        let recipients = envelope_recipients(&message);
        if recipients.is_empty() {
            return Err(CoreError::NoRecipients);
        }
        let raw = build_message(&message);
        let outgoing = NewOutgoing {
            account: draft.account,
            raw: &raw,
            mail_from: &account.email,
            rcpt_to: &recipients,
            subject: &draft.subject,
        };
        Ok(self.store().enqueue_outgoing(&outgoing, unix_now(), undo_window.as_secs() as i64)?)
    }

    /// Take a message back out of the outbox (undo send).
    ///
    /// Input: the outbox id. Returns true when the message had not been sent
    /// and is now discarded, false when it is already on its way.
    pub fn cancel_send(&self, id: OutboxId) -> Result<bool> {
        Ok(self.store().cancel_outgoing(id)?)
    }
}
