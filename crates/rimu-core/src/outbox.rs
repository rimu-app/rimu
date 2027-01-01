//! Looking at mail that is waiting to go out, and taking it back to edit.

use rimu_mime::{
    attachment_data, display_body, inline_part, no_extract, parse_message, parse_message_uncapped, AttachmentData,
    DisplayBody, DraftOriginal, InlinePart,
};
use rimu_model::{Address, ParsedAttachment};
use rimu_render::{render_html, render_plain_text, ContentPolicy, Layout, Quotes, RemoteContent};
use rimu_store::{
    Account, AttachedFile, DraftAttachment, DraftContent, DraftId, OutboxId, OutboxItem, OutboxState, OutgoingSigning,
    SentCopy, SignaturePlacement, TakenDraft,
};

use crate::actions::unix_now;
use crate::error::{CoreError, Result};
use crate::quoted::{
    quoted_document, signature_block, split_html, split_sent_with_signature, QuotedDocument, SentSignature,
};
use crate::Core;

/// An outgoing message as the recipient will get it, for the Outbox reading pane.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutgoingView {
    /// The body as a complete, safe HTML document (the same rendering as
    /// received mail, remote content blocked). For a message with a quoted
    /// original (a forward) this is the user's own text only.
    pub document: String,
    /// The quoted original of a forward, rendered the same way; `None` for
    /// other mail.
    pub quoted: Option<QuotedDocument>,
    /// `To` recipients.
    pub to: Vec<Address>,
    /// `Cc` recipients.
    pub cc: Vec<Address>,
    /// `Bcc` addresses: envelope recipients that are in neither header.
    pub bcc: Vec<String>,
    /// Regular attachments (inline images are part of the body).
    pub attachments: Vec<ParsedAttachment>,
}

/// The mailboxes of a header's addresses, each in the form mailboxes
/// are compared by ([`rimu_model::mailbox_key`]).
fn mailboxes(list: &[Address]) -> Vec<String> {
    list.iter().filter_map(|address| address.email.as_deref()).map(rimu_model::mailbox_key).collect()
}

/// The `Bcc` recipients of a queued message: the envelope recipients
/// that neither `To` nor `Cc` names.
///
/// Inputs: the envelope recipients and the parsed `To` and `Cc`. A
/// recipient is named when a header has its mailbox
/// ([`rimu_model::mailbox_key`]), so `rémi@` in `Bcc` beside `Rémi@` in
/// `To` is kept: they are two mailboxes. Returns the hidden recipients
/// as the envelope has them.
fn hidden_recipients(rcpt_to: &[String], to: &[Address], cc: &[Address]) -> Vec<String> {
    let named: Vec<String> = mailboxes(to).into_iter().chain(mailboxes(cc)).collect();
    rcpt_to.iter().filter(|rcpt| !named.contains(&rimu_model::mailbox_key(rcpt))).cloned().collect()
}

/// A message of the outbox as the draft it becomes again.
pub(crate) struct OutgoingDraft {
    /// The draft, without links to messages.
    pub(crate) content: DraftContent,
    /// The `Message-ID` of the message it answers, if any.
    answers: Option<String>,
    /// How the message is signed as its bytes show; `None` when it is not.
    signed: Option<OutgoingSigning>,
    /// The signature after its quoted original; empty for none, `None`
    /// without an original.
    footer: Option<String>,
    /// The smaller copies the message has of its pictures.
    sent_copies: Vec<SentCopy>,
}

/// The files of a message of the outbox for the draft it becomes again.
///
/// Inputs: the raw message, its files as parsed, and those the user attached
/// otherwise ([`rimu_store::Store::outgoing_files`]). A file comes back as it
/// was attached, a picture that was sent smaller with its original bytes and
/// the choice to reduce it. Returns the files, and the smaller copies they
/// replace.
pub(crate) fn files_of_outgoing(
    raw: &[u8],
    parsed: &[ParsedAttachment],
    attached: &[AttachedFile],
) -> (Vec<DraftAttachment>, Vec<SentCopy>) {
    let (mut files, mut copies) = (Vec::new(), Vec::new());
    let (mut regular, mut place) = (0usize, 0usize);
    for part in parsed {
        let sent = if part.inline {
            let Some(content_id) = part.content_id.clone() else { continue };
            inline_part(raw, &content_id).map(|image| DraftAttachment {
                filename: part.filename.clone().unwrap_or_else(|| content_id.clone()),
                mime: image.mime,
                inline_cid: Some(content_id),
                reduce_file_size: false,
                data: image.data,
            })
        } else {
            regular += 1;
            attachment_data(raw, regular - 1).map(|file| DraftAttachment {
                filename: file.filename,
                mime: file.mime,
                inline_cid: None,
                reduce_file_size: false,
                data: file.data,
            })
        };
        // Rimu gives a content id to the pictures in the text only.
        let original = attached.iter().find(|file| match (&file.inline_cid, &part.content_id) {
            (Some(wanted), Some(content_id)) => wanted == content_id,
            (None, None) => file.place == place,
            (Some(_), None) | (None, Some(_)) => false,
        });
        place += usize::from(part.content_id.is_none());
        let Some(mut file) = sent else { continue };
        if let Some(original) = original {
            let copy = (std::mem::take(&mut file.filename), std::mem::take(&mut file.mime));
            (file.filename, file.mime) = (original.filename.clone(), original.mime.clone());
            file.reduce_file_size = original.reduce_file_size;
            file.inline_cid = original.inline_cid.clone();
            if let Some(data) = &original.data {
                let data = std::mem::replace(&mut file.data, data.clone());
                copies.push(SentCopy { attachment: files.len(), filename: copy.0, mime: copy.1, data });
            }
        }
        files.push(file);
    }
    (files, copies)
}

/// Build the draft a message of the outbox becomes again.
///
/// Inputs: the outbox entry, its raw message, its files as the user attached
/// them ([`rimu_store::Store::outgoing_files`]), the signature recorded when it
/// was queued ([`rimu_store::Store::outgoing_footer`]) and its account. See
/// [`Core::outgoing_to_draft`] for what the draft gets. Nothing is stored.
/// Returns the draft, or [`CoreError::NotAMessage`] for unparseable bytes.
pub(crate) fn draft_of_outgoing(
    item: &OutboxItem,
    raw: &[u8],
    attached: &[AttachedFile],
    recorded: Option<&str>,
    account: &Account,
) -> Result<OutgoingDraft> {
    let parsed = parse_message_uncapped(raw, &no_extract).ok_or(CoreError::NotAMessage)?;
    let (attachments, sent_copies) = files_of_outgoing(raw, &parsed.attachments, attached);
    // The text part is the Markdown as written, with mail line endings; a
    // forward's original follows it in both parts.
    let html = match display_body(raw) {
        Some(DisplayBody::Html(html)) => Some(html.replace("\r\n", "\n")),
        Some(DisplayBody::Text(_)) | None => None,
    };
    // What the message was built with, when it was queued by a
    // version that kept that; else the message itself is asked.
    let (markdown, quoted, signature) =
        split_sent_with_signature(html.as_deref(), &parsed.body_text.replace("\r\n", "\n"), recorded);
    let adds_signature = footer_choice_of_sent(account, quoted.is_some(), &signature, &markdown);
    // What Undo of Cancel puts after the original again: the
    // signature as it was written; none (also for one left in the
    // original, which goes with it); or, without an original,
    // nothing to say.
    let footer = quoted.as_ref().map(|_| match signature {
        SentSignature::Cut(block) => block,
        SentSignature::None | SentSignature::LeftIn => String::new(),
    });
    let may_hold_original = item.encrypt.is_some() && DraftOriginal::read(raw).needs_check(quoted.is_some());
    let content = DraftContent {
        account: item.account,
        from: Some(item.mail_from.clone()),
        to: parsed.to.iter().filter_map(|address| address.email.clone()).collect(),
        cc: parsed.cc.iter().filter_map(|address| address.email.clone()).collect(),
        bcc: hidden_recipients(&item.rcpt_to, &parsed.to, &parsed.cc),
        subject: parsed.subject.clone(),
        markdown,
        in_reply_to: None,
        quoted,
        attachments,
        encrypt: item.encrypt.is_some(),
        may_hold_original,
        adds_signature,
    };
    let answers = parsed.in_reply_to.first().cloned();
    // What the stored message is signed as, read from its own bytes:
    // an entry signed before the outbox kept that (migration 0045)
    // says nothing else about it, and Undo of Cancel must not send it
    // unsigned for that.
    let signed = match rimu_mime::signed_message(raw) {
        Some(rimu_mime::SignedMessage::Detached { kind: rimu_mime::SignatureKind::Smime, .. }) => {
            Some(OutgoingSigning::Smime)
        }
        Some(rimu_mime::SignedMessage::Detached { kind: rimu_mime::SignatureKind::Pgp, .. }) => {
            Some(OutgoingSigning::Pgp)
        }
        // Rimu signs detached only; anything else is not its signature.
        Some(rimu_mime::SignedMessage::Opaque { .. }) | None => None,
    };
    Ok(OutgoingDraft { content, answers, signed, footer, sent_copies })
}

/// The choice to add the account's signature that a queued message
/// was built with, for the draft it becomes again.
///
/// Inputs: the account, whether the message has a quoted original,
/// what became of the signature the core had put after it, and the
/// Markdown cut from the message. The choice shows in the message
/// only where the core adds the signature itself, after a quoted
/// original: a signature cut off there says the message was to have
/// one, whatever the account's switch says. One left in the original
/// (its start was not certain) goes with the original, and none is
/// added to it. None there, for an account that places a signature
/// at the very end, says it was not to have one, unless the text
/// carries the signature already (then none is added after the
/// original either way). Returns the choice; `None` where the
/// message does not say, and the draft follows the account as a new
/// one does.
pub(crate) fn footer_choice_of_sent(
    account: &Account,
    has_original: bool,
    signature: &SentSignature,
    markdown: &str,
) -> Option<bool> {
    if !has_original {
        return None;
    }
    match signature {
        SentSignature::Cut(_) => return Some(true),
        SentSignature::LeftIn => return Some(false),
        SentSignature::None => {}
    }
    let at_end = match account.signature_options.placement {
        SignaturePlacement::AfterText => false,
        SignaturePlacement::AtEnd => true,
    };
    let in_text = signature_block(&account.signature).map(|block| markdown.contains(block.as_str()));
    match (at_end, in_text) {
        (true, Some(false)) => Some(false),
        // No signature to add, one kept in the text, or one in the text already.
        (true, Some(true) | None) | (false, _) => None,
    }
}

impl Core {
    /// Show a waiting outgoing message.
    ///
    /// Input: the outbox id. Returns the view, `None` when the entry is gone
    /// (sent or cancelled), or [`CoreError::NotAMessage`] if its stored bytes
    /// do not parse.
    pub fn outgoing_view(&self, id: OutboxId) -> Result<Option<OutgoingView>> {
        let Some(item) = self.store().outgoing(id)? else {
            return Ok(None);
        };
        let Some(raw) = self.outgoing_bytes(id)? else {
            return Ok(None);
        };
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let (document, quoted) = match display_body(&raw).ok_or(CoreError::NotAMessage)? {
            DisplayBody::Html(html) => {
                let (trackers, _) = self.tracker_lists().current();
                let policy = ContentPolicy {
                    remote_content: RemoteContent::Block,
                    trackers: &trackers,
                    quotes: Quotes::Keep,
                    layout: Layout::AsSent,
                };
                let (note, original) = split_html(&html);
                (render_html(note, &policy).document, original.map(|original| quoted_document(original, &policy)))
            }
            DisplayBody::Text(text) => (render_plain_text(&text), None),
        };
        let bcc = hidden_recipients(&item.rcpt_to, &parsed.to, &parsed.cc);
        Ok(Some(OutgoingView {
            document,
            quoted,
            to: parsed.to,
            cc: parsed.cc,
            bcc,
            attachments: parsed.attachments.into_iter().filter(|attachment| !attachment.inline).collect(),
        }))
    }

    /// An inline image of a waiting outgoing message, for the `rimu-cid:` scheme.
    ///
    /// Inputs: the outbox id and the content id. Returns `None` when the
    /// entry or the image does not exist.
    pub fn outgoing_inline_image(&self, id: OutboxId, content_id: &str) -> Result<Option<InlinePart>> {
        Ok(self.outgoing_bytes(id)?.and_then(|raw| inline_part(&raw, content_id)))
    }

    /// One regular attachment of a waiting outgoing message, to open or save.
    ///
    /// Inputs: the outbox id and the attachment's position in
    /// [`OutgoingView::attachments`]. Returns `None` when there is none.
    pub fn outgoing_attachment(&self, id: OutboxId, index: usize) -> Result<Option<AttachmentData>> {
        Ok(self.outgoing_bytes(id)?.and_then(|raw| attachment_data(&raw, index)))
    }

    /// Take a waiting message out of the outbox and turn it back into a saved
    /// draft (Undo Send, Edit, and Cancel which "moves it to Drafts").
    ///
    /// Input: the outbox id. The draft gets the message's sender address,
    /// recipients (Bcc from the envelope), subject, the Markdown it was
    /// written in (kept as the plain-text part), the quoted original of a
    /// forward or reply (cut from both parts again), the choice to add the
    /// account's signature it was built with (`footer_choice_of_sent`) and
    /// the signature it then had after its original (kept for Undo of
    /// Cancel, see [`Core::send_cancelled_again`]), its
    /// attachments and inline images as they were attached, a picture that
    /// was sent smaller with its original, and the message it answered when
    /// that one is stored. The
    /// message leaves the outbox and the draft is saved in one store
    /// transaction. Returns the draft's id; `None` when the message is no
    /// longer waiting (already sent or cancelled); or
    /// [`CoreError::AlreadySending`] when it is being handed to the SMTP
    /// server. In both of those cases nothing is changed and no draft is left.
    pub fn outgoing_to_draft(&self, id: OutboxId) -> Result<Option<DraftId>> {
        Ok(self.take_back_outgoing(id)?.map(|(draft, _)| draft))
    }

    /// [`Core::outgoing_to_draft`] for a caller that goes on with the draft:
    /// it also gets what was saved, so nothing that deletes the draft right
    /// after (a removal of its account) can keep it from reading it.
    ///
    /// Input: the outbox id. Returns the draft's id and its content, which
    /// names no message it answers or forwards; else as
    /// [`Core::outgoing_to_draft`].
    pub fn take_back_outgoing(&self, id: OutboxId) -> Result<Option<(DraftId, DraftContent)>> {
        self.take_back_observed(id, &mut || {})
    }

    /// [`Core::outgoing_to_draft`], telling the caller when the entry was
    /// found waiting. For tests, which take or change the entry at that
    /// moment.
    ///
    /// Inputs: the outbox id, and a function called once the state was
    /// checked, before the message is read. Returns as
    /// [`Core::outgoing_to_draft`].
    #[doc(hidden)]
    pub fn outgoing_to_draft_observed(&self, id: OutboxId, checked: &mut dyn FnMut()) -> Result<Option<DraftId>> {
        Ok(self.take_back_observed(id, checked)?.map(|(draft, _)| draft))
    }

    /// The body of [`Core::take_back_outgoing`] and
    /// [`Core::outgoing_to_draft_observed`], with the inputs of the second
    /// and the result of the first.
    fn take_back_observed(&self, id: OutboxId, checked: &mut dyn FnMut()) -> Result<Option<(DraftId, DraftContent)>> {
        let Some(item) = self.store().outgoing(id)? else {
            return Ok(None);
        };
        match item.state {
            OutboxState::Queued | OutboxState::Failed => {}
            OutboxState::Sending => return Err(CoreError::AlreadySending),
            OutboxState::Sent => return Ok(None),
        }
        checked();
        let raw = match self.store().outgoing_raw(id) {
            Ok(raw) => raw,
            // Another Cancel or a send pass was faster: no failure to read it.
            Err(_) if self.no_longer_waits(id)? => return Ok(None),
            Err(error) => return Err(error.into()),
        };
        let account = self.store().account(item.account)?;
        let recorded = self.store().outgoing_footer(id)?;
        let attached = self.store().outgoing_files(id)?;
        let OutgoingDraft { content, answers, signed, footer, sent_copies } =
            draft_of_outgoing(&item, &raw, &attached, recorded.as_deref(), &account)?;
        let (answers, footer) = (answers.as_deref(), footer.as_deref());
        let taken = TakenDraft { content: &content, answers, signed, footer, sent_copies: &sent_copies };
        let taken = self.store().take_outgoing_as_draft(id, &taken, unix_now())?;
        if let Some(draft) = taken {
            return Ok(Some((draft, content)));
        }
        // A send pass claimed it (or it went) while the draft was being built.
        self.no_longer_waits(id)?;
        Ok(None)
    }

    /// Whether a message that was waiting a moment ago has been sent or
    /// cancelled since.
    ///
    /// Input: the outbox id. Returns false when it still waits, or
    /// [`CoreError::AlreadySending`] when it is being sent.
    fn no_longer_waits(&self, id: OutboxId) -> Result<bool> {
        match self.store().outgoing(id)?.map(|item| item.state) {
            Some(OutboxState::Sending) => Err(CoreError::AlreadySending),
            Some(OutboxState::Queued | OutboxState::Failed) => Ok(false),
            Some(OutboxState::Sent) | None => Ok(true),
        }
    }

    /// The bytes of a message in the Outbox, to show it or a part of it.
    ///
    /// Input: the outbox id. Returns `None` when the entry is gone, also
    /// when it went while it was read; an error when an entry that is
    /// there cannot be read.
    fn outgoing_bytes(&self, id: OutboxId) -> Result<Option<Vec<u8>>> {
        match self.store().outgoing_raw(id) {
            Ok(raw) => Ok(Some(raw)),
            Err(_) if self.store().outgoing(id)?.is_none() => Ok(None),
            Err(error) => Err(error.into()),
        }
    }
}
