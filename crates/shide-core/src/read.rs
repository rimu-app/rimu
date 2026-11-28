//! Reading mail: turn a stored message into something safe to display.

use shide_mime::{
    attachment_data, display_body, inline_part, no_extract, parse_message, AttachmentData, DisplayBody, InlinePart,
};
use shide_model::{Address, DocId, ParsedAttachment};
use shide_render::markdown_preview;
use shide_render::{render_html, render_plain_text, ContentPolicy, RemoteContent};
use shide_store::{MailboxId, MailboxRole};

use crate::error::{CoreError, Result};
use crate::Core;

/// A message body ready for the web view.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RenderedMessage {
    /// A complete HTML document: sanitized, with a Content-Security-Policy,
    /// and with `cid:` images rewritten to the `shide-cid:` scheme that
    /// [`Core::inline_image`] serves.
    pub document: String,
    /// True when the message refers to remote content that the blocking
    /// policy stops, so the UI can offer to load it.
    pub has_remote_content: bool,
}

/// The header details of a message that lists do not carry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MessageDetails {
    /// `From` addresses.
    pub from: Vec<Address>,
    /// `To` addresses.
    pub to: Vec<Address>,
    /// `Cc` addresses.
    pub cc: Vec<Address>,
    /// `Reply-To` addresses.
    pub reply_to: Vec<Address>,
    /// Subject.
    pub subject: String,
    /// Plain-text body, for quoting in a reply.
    pub body_text: String,
    /// Regular attachments (inline images are part of the body).
    pub attachments: Vec<ParsedAttachment>,
    /// The mailbox to act on when the message is opened without a mailbox
    /// context, such as from search: see [`Core::default_mailbox`].
    pub mailbox: Option<MailboxId>,
}

/// Preference order of mailboxes when a message sits in several: the place
/// the user most likely thinks of it as being in comes first.
fn mailbox_rank(role: Option<MailboxRole>) -> u8 {
    match role {
        Some(MailboxRole::Inbox) => 0,
        None => 1,
        Some(MailboxRole::Sent) => 2,
        Some(MailboxRole::Drafts) => 3,
        Some(MailboxRole::Archive) => 4,
        Some(MailboxRole::All) => 5,
        Some(MailboxRole::Junk) => 6,
        Some(MailboxRole::Trash) => 7,
    }
}

impl Core {
    /// The mailbox in which to act on a message when the UI has no mailbox
    /// context (search results, notifications).
    ///
    /// Input: the message id. Returns the inbox copy's mailbox if there is
    /// one, then an ordinary folder, and All Mail, Junk and Trash last;
    /// `None` when the message has no confirmed copy.
    pub fn default_mailbox(&self, doc_id: DocId) -> Result<Option<MailboxId>> {
        let mut boxes = self.store().mailboxes_of(doc_id)?;
        boxes.sort_by_key(|(id, role)| (mailbox_rank(*role), id.0));
        Ok(boxes.first().map(|(id, _)| *id))
    }

    /// Header details of a message: recipients, attachments, quotable text.
    ///
    /// Input: the message id. Returns the details, or
    /// [`CoreError::NotAMessage`] if the stored bytes do not parse.
    pub fn message_details(&self, doc_id: DocId) -> Result<MessageDetails> {
        let raw = self.store().raw_message(doc_id)?;
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        Ok(MessageDetails {
            from: parsed.from,
            to: parsed.to,
            cc: parsed.cc,
            reply_to: parsed.reply_to,
            subject: parsed.subject,
            body_text: parsed.body_text,
            attachments: parsed.attachments.into_iter().filter(|a| !a.inline).collect(),
            mailbox: self.default_mailbox(doc_id)?,
        })
    }

    /// Render a Markdown draft as a document for the live preview pane.
    ///
    /// Input: the Markdown source. Returns a complete HTML document with the
    /// same Content-Security-Policy as received mail.
    pub fn preview_markdown(&self, markdown: &str) -> String {
        markdown_preview(markdown)
    }

    /// Render a message body for display.
    ///
    /// Inputs: the message and whether remote content (images) may load for
    /// it. HTML mail is sanitized; plain text is escaped and wrapped. Returns
    /// the document, or [`CoreError::NotAMessage`] if the stored bytes have
    /// no displayable body.
    pub fn render_message(&self, doc_id: DocId, allow_remote: bool) -> Result<RenderedMessage> {
        let raw = self.store().raw_message(doc_id)?;
        match display_body(&raw).ok_or(CoreError::NotAMessage)? {
            DisplayBody::Html(html) => {
                let remote_content = if allow_remote { RemoteContent::Allow } else { RemoteContent::Block };
                let rendered = render_html(&html, &ContentPolicy { remote_content });
                Ok(RenderedMessage { document: rendered.document, has_remote_content: rendered.has_remote_content })
            }
            DisplayBody::Text(text) => {
                Ok(RenderedMessage { document: render_plain_text(&text), has_remote_content: false })
            }
        }
    }

    /// Fetch one attachment of a message, to open or save it.
    ///
    /// Inputs: the message and the attachment's position in
    /// [`MessageDetails::attachments`]. Returns the file, or `None` when the
    /// message has no attachment at that position.
    pub fn attachment(&self, doc_id: DocId, index: usize) -> Result<Option<AttachmentData>> {
        let raw = self.store().raw_message(doc_id)?;
        Ok(attachment_data(&raw, index))
    }

    /// Fetch an inline image of a message, for the `shide-cid:` scheme.
    ///
    /// Inputs: the message and the content id from the URL. Returns the
    /// part's type and bytes, or `None` when the message has no such part.
    pub fn inline_image(&self, doc_id: DocId, content_id: &str) -> Result<Option<InlinePart>> {
        let raw = self.store().raw_message(doc_id)?;
        Ok(inline_part(&raw, content_id))
    }
}
