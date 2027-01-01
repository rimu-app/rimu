//! Starting a reply or a forward: who it goes to, its subject and the
//! original, carried along whole, apart from the text the user writes.

use rimu_mime::{attachment_data, display_body, inline_part, no_extract, parse_message, OutgoingAttachment};
use rimu_model::{Address, DocId};

use crate::compose::Draft;
use crate::encrypted_original::AnswerKind;
use crate::error::{CoreError, Result};
use crate::quoted::{forwarded_original, replied_original, CarriedOriginal};
use crate::Core;

mod recipients;

use recipients::{reply_recipients, Original};

impl Core {
    /// Prepare a reply to a message.
    ///
    /// Inputs: the message and whether to reply to everyone. The reply goes
    /// to `Reply-To` if present, otherwise to the sender; "reply all" also
    /// keeps the other `To` and `Cc` recipients, minus the user's own
    /// addresses (every account's address and aliases). A reply to a
    /// message the user sent goes to the people it was sent to instead of
    /// back to the user (see `recipients::reply_recipients`). It is sent from
    /// the address the original was sent to when that is one of the
    /// answering account's, otherwise from the account's default. The subject gets one `Re: ` prefix, and the
    /// Markdown body is two empty lines to type in. The original travels
    /// apart from the Markdown, as the draft's quoted original, so an HTML
    /// message keeps its tables and layout: a line saying who wrote it and
    /// when, then the original as it is shown (its HTML made safe to send,
    /// or its plain text), which is sent as a quote. Every inline image its
    /// HTML refers to is attached again; its regular attachments are not. A
    /// message opened from a file is answered from the first account it was
    /// sent to, else the first account. A reply to encrypted mail starts
    /// without the original and without a subject that was hidden
    /// ([`Core::encrypted_original`] gives them). Returns the draft, ready to
    /// edit and pass to [`Core::send`], or a not-found error when there is
    /// no account.
    pub fn reply_draft(&self, doc_id: DocId, reply_all: bool) -> Result<Draft> {
        self.withholding(doc_id, AnswerKind::Reply, self.whole_reply_draft(doc_id, reply_all)?)
    }

    /// [`Core::reply_draft`] with the original also of encrypted mail,
    /// decrypted.
    ///
    /// Inputs and errors as there. Returns the draft.
    pub(crate) fn whole_reply_draft(&self, doc_id: DocId, reply_all: bool) -> Result<Draft> {
        let details = self.message_details(doc_id)?;
        let raw = self.readable_message(doc_id)?;
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let (trackers, _) = self.tracker_lists().current();
        let carried = replied_original(&parsed, display_body(&raw), &trackers);
        let attachments = inline_images(&raw, &parsed, &carried);
        let account_id = self.answering_account(doc_id, details.to.iter().chain(&details.cc))?;
        let mine = self.own_addresses(account_id)?;
        let from = addressed_to(&mine, details.to.iter().chain(&details.cc));
        let original = Original { from: &details.from, reply_to: &details.reply_to, to: &details.to, cc: &details.cc };
        let recipients = reply_recipients(&original, &self.all_own_addresses()?, reply_all);

        Ok(Draft {
            account: account_id,
            from,
            to: recipients.to,
            cc: recipients.cc,
            bcc: Vec::new(),
            subject: reply_subject(&details.subject),
            markdown: "\n\n".to_string(),
            in_reply_to: Some(doc_id),
            forward_of: None,
            quoted: Some(carried.quoted),
            attachments,
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        })
    }

    /// Make a draft that sits in a Drafts mailbox editable here.
    ///
    /// Input: the message. If it is the server copy of a draft written in
    /// Rimu, that local draft is returned. A draft written in another mail
    /// client is turned into a local draft: recipients, subject, its text with
    /// formatting, links and pictures as the Markdown body, its regular
    /// attachments, and the message it answers when that one is stored. The local draft takes the server
    /// copy's place: lists show it instead, and saving it replaces the copy
    /// on the server. A version another client wrote of a draft that is also
    /// here becomes a draft of its own. An encrypted draft is decrypted and
    /// stays one to encrypt, its original apart from its text
    /// (`Core::adopted_draft`). Returns the draft's id, or `None` when the message is
    /// not in a Drafts mailbox (a message opened from a file never is) or is
    /// encrypted and does not open.
    pub fn edit_draft_message(&self, doc_id: DocId) -> Result<Option<rimu_store::DraftId>> {
        if crate::file_messages::is_file_id(doc_id) {
            return Ok(None);
        }
        if let Some(existing) = self.store().draft_of_message(doc_id)? {
            return Ok(Some(existing));
        }
        let in_drafts =
            self.store().mailboxes_of(doc_id)?.iter().any(|(_, role)| *role == Some(rimu_store::MailboxRole::Drafts));
        if !in_drafts {
            return Ok(None);
        }
        let account = self.store().message_account(doc_id)?;
        let raw = self.store().raw_message(doc_id)?;
        if !self.opens_as_draft(&raw) {
            return Ok(None);
        }
        let draft = self.adopted_draft(account, &raw)?;
        let (content, answers) = (draft.content, draft.answers);
        Ok(Some(self.store().adopt_draft(doc_id, &content, answers.as_deref(), crate::actions::unix_now())?))
    }

    /// Every address an account can send from, as it is stored.
    ///
    /// Input: the account. Returns its own address and its aliases, or
    /// a not-found error when the account does not exist. Compare them
    /// as mailboxes ([`rimu_model::mailbox_key`]), not as text.
    pub(crate) fn own_addresses(&self, account: rimu_store::AccountId) -> Result<Vec<String>> {
        Ok(self.store().sender_addresses(account)?.into_iter().map(|address| address.email).collect())
    }

    /// Every address the user can send from, in any account, each in the
    /// form mailboxes are compared by ([`rimu_model::mailbox_key`]).
    ///
    /// Returns each account's own address and its aliases; empty when there
    /// is no account.
    pub(crate) fn all_own_addresses(&self) -> Result<Vec<String>> {
        let mut all: Vec<String> = Vec::new();
        for account in self.store().accounts()? {
            all.extend(self.own_addresses(account.id)?.iter().map(|own| rimu_model::mailbox_key(own)));
        }
        Ok(all)
    }

    /// Prepare a forward of a message.
    ///
    /// Input: the message. The draft has no recipients, the subject with one
    /// `Fwd: ` prefix, and a Markdown body of two empty lines to type in.
    /// The original travels apart from the Markdown, as the draft's quoted
    /// original: a "Forwarded message" block (sender, date, subject,
    /// recipients) followed by the original as it is shown: its HTML made
    /// safe to send (known trackers and tracking pixels removed, inline
    /// images still `cid:`), or its plain text. The original's regular
    /// attachments are attached again, and so is every inline image its HTML
    /// refers to. A forward starts its own conversation. A message opened
    /// from a file is forwarded from the account chosen as for
    /// [`Core::reply_draft`]. A forward of encrypted mail starts without the
    /// original, its attachments and a subject that was hidden
    /// ([`Core::encrypted_original`] gives them). Returns the draft, ready to
    /// edit and pass to [`Core::send`].
    pub fn forward_draft(&self, doc_id: DocId) -> Result<Draft> {
        self.withholding(doc_id, AnswerKind::Forward, self.whole_forward_draft(doc_id)?)
    }

    /// [`Core::forward_draft`] with the original also of encrypted mail,
    /// decrypted.
    ///
    /// Input and errors as there. Returns the draft.
    pub(crate) fn whole_forward_draft(&self, doc_id: DocId) -> Result<Draft> {
        let raw = self.readable_message(doc_id)?;
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let account_id = self.answering_account(doc_id, parsed.to.iter().chain(&parsed.cc))?;
        let regular = parsed.attachments.iter().filter(|attachment| !attachment.inline).count();
        let mut attachments: Vec<OutgoingAttachment> = (0..regular)
            .filter_map(|index| attachment_data(&raw, index))
            .map(|file| OutgoingAttachment {
                filename: file.filename,
                mime: file.mime,
                data: file.data,
                inline_cid: None,
            })
            .collect();
        let (trackers, _) = self.tracker_lists().current();
        let original = forwarded_original(&parsed, display_body(&raw), &trackers);
        attachments.extend(inline_images(&raw, &parsed, &original));
        let mine = self.own_addresses(account_id)?;
        Ok(Draft {
            account: account_id,
            from: addressed_to(&mine, parsed.to.iter().chain(&parsed.cc)),
            to: Vec::new(),
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: forward_subject(&parsed.subject),
            markdown: "\n\n".to_string(),
            in_reply_to: None,
            forward_of: Some(doc_id),
            quoted: Some(original.quoted),
            attachments,
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        })
    }
}

/// The address to answer from: the first of the original's recipients that
/// is one of the user's own addresses.
///
/// Inputs: the user's addresses as they are stored and the original's
/// `To` then `Cc`. An address is the user's when it is the same mailbox
/// ([`rimu_model::mailbox_key`]: the domain in either spelling, a local
/// part outside ASCII exactly). Returns the user's address as stored,
/// so the draft sends from that very alias; `None` when the original
/// was sent to none of them (a mailing list, a Bcc), which means the
/// account's default.
pub(crate) fn addressed_to<'a>(mine: &[String], recipients: impl Iterator<Item = &'a Address>) -> Option<String> {
    let keyed: Vec<(String, &String)> = mine.iter().map(|own| (rimu_model::mailbox_key(own), own)).collect();
    recipients
        .filter_map(|address| address.email.as_deref())
        .map(rimu_model::mailbox_key)
        .find_map(|key| keyed.iter().find(|(own, _)| *own == key).map(|(_, stored)| (*stored).clone()))
}

/// The subject of a forward.
///
/// Input: the original subject. Returns it with exactly one `Fwd: ` prefix
/// (an existing `Fwd:` or `Fw:` is kept as it is).
pub(crate) fn forward_subject(subject: &str) -> String {
    let trimmed = subject.trim();
    let lower = trimmed.to_lowercase();
    if lower.starts_with("fwd:") || lower.starts_with("fw:") {
        trimmed.to_string()
    } else {
        format!("Fwd: {trimmed}")
    }
}

/// The subject of a reply.
///
/// Input: the original subject. Returns it with exactly one `Re: ` prefix.
pub(crate) fn reply_subject(subject: &str) -> String {
    let trimmed = subject.trim();
    if trimmed.get(..3).is_some_and(|start| start.eq_ignore_ascii_case("re:")) {
        trimmed.to_string()
    } else {
        format!("Re: {trimmed}")
    }
}

/// The images an original shows inside its text, to travel as inline images again.
///
/// Inputs: the original's raw bytes, the same message parsed, and the
/// original as it is carried along, whose HTML names the images as `cid:`.
/// Returns one inline attachment for each content id the message has a part
/// for, named as the original names it (else by its content id).
fn inline_images(
    raw: &[u8],
    parsed: &rimu_model::ParsedMessage,
    original: &CarriedOriginal,
) -> Vec<OutgoingAttachment> {
    let mut images = Vec::new();
    for content_id in &original.content_ids {
        if let Some(part) = inline_part(raw, content_id) {
            let filename = parsed
                .attachments
                .iter()
                .find(|attachment| attachment.content_id.as_deref() == Some(content_id.as_str()))
                .and_then(|attachment| attachment.filename.clone())
                .unwrap_or_else(|| content_id.clone());
            images.push(OutgoingAttachment {
                filename,
                mime: part.mime,
                data: part.data,
                inline_cid: Some(content_id.clone()),
            });
        }
    }
    images
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn forwards_get_one_prefix() {
        assert_eq!(forward_subject("Lunch"), "Fwd: Lunch");
        assert_eq!(forward_subject(" FW: Lunch"), "FW: Lunch");
        assert_eq!(forward_subject("fwd: Lunch"), "fwd: Lunch");
    }

    #[test]
    fn subjects_get_one_prefix() {
        assert_eq!(reply_subject("Lunch"), "Re: Lunch");
        assert_eq!(reply_subject(" RE: Lunch "), "RE: Lunch");
        assert_eq!(reply_subject(""), "Re: ");
        assert_eq!(reply_subject("Ré"), "Re: Ré");
    }

    #[test]
    fn subjects_with_multibyte_characters_at_the_prefix_boundary_do_not_panic() {
        assert_eq!(reply_subject("Привет"), "Re: Привет");
        assert_eq!(reply_subject("🎉 Party"), "Re: 🎉 Party");
        assert_eq!(reply_subject("a€"), "Re: a€");
        assert_eq!(reply_subject("RE: x"), "RE: x");
        assert_eq!(reply_subject("re: x"), "re: x");
    }
}
