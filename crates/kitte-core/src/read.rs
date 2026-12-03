//! Reading mail: turn a stored message into something safe to display.

use kitte_mime::{
    attachment_data, display_body, inline_part, no_extract, parse_message, AttachmentData, DisplayBody, InlinePart,
};
use kitte_model::{Address, DocId, ParsedAttachment};
use kitte_render::markdown_preview;
use kitte_render::{
    render_html_marked, render_plain_text_marked, BlockedTracker, ColorSupport, ContentPolicy, MatchFinder,
    RemoteContent,
};
use kitte_search::Highlighter;
use kitte_store::{MailboxId, MailboxRole};

use crate::error::{CoreError, Result};
use crate::Core;

/// A message body ready for the web view.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RenderedMessage {
    /// A complete HTML document: sanitized, with a Content-Security-Policy,
    /// and with `cid:` images rewritten to the `kitte-cid:` scheme that
    /// [`Core::inline_image`] serves.
    pub document: String,
    /// True when the message refers to remote content that the blocking
    /// policy stops, so the UI can offer to load it. Trackers do not count.
    pub has_remote_content: bool,
    /// Remote images that load once remote content is allowed.
    pub remote_images: u32,
    /// Trackers removed from the document in every state: references that
    /// match the known-tracker list, and tracking pixels.
    pub trackers: u32,
    /// Vendors of the trackers that matched the list, unique, in order of
    /// first appearance.
    pub tracker_names: Vec<String>,
    /// Each distinct (vendor, host) among the removed trackers, in order of
    /// first appearance; tracking pixels with no list match have no vendor.
    pub blocked_trackers: Vec<BlockedTracker>,
    /// Whether remote content was loaded for this rendering, and why.
    pub remote: RemoteState,
    /// The sender's address, lower-cased: the key of the "always" rule.
    /// `None` when the message has no usable `From` address.
    pub sender: Option<String>,
    /// How the body is shown when the app is dark.
    pub dark_mode: DarkModeBody,
}

/// How a message body is shown when the app is in dark appearance. In light
/// appearance every body is shown the same way.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DarkModeBody {
    /// Follows the app: plain text, mail that sets no colours of its own
    /// (such as mail written in Markdown), and HTML that declares dark
    /// support are drawn with the dark colour scheme on the pane's surface.
    FollowsApp,
    /// HTML styled for a light page: drawn with the light colour scheme on a
    /// light "paper" card.
    LightPaper,
}

/// Whether a rendered message loads remote content.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RemoteState {
    /// Remote content is blocked (the default).
    Blocked,
    /// Loaded for this rendering only, at the user's request.
    LoadedOnce,
    /// Loaded because the sender is always allowed.
    AlwaysForSender,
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
    /// Inputs: the message and whether the user asked to load its remote
    /// content (images) this once. Remote content also loads when the sender
    /// is always allowed (see [`Core::set_remote_sender`]); otherwise it is
    /// blocked. Known trackers and tracking pixels are removed in every case,
    /// with "Load once" and "Always for this sender" too. HTML mail is
    /// sanitized; plain text is escaped and wrapped. Returns the document and
    /// what was found, or [`CoreError::NotAMessage`] if the stored bytes have
    /// no displayable body.
    pub fn render_message(&self, doc_id: DocId, load_once: bool) -> Result<RenderedMessage> {
        self.render_message_marked(doc_id, load_once, &[])
    }

    /// [`Core::render_message`] with the words a search matched marked in
    /// the body.
    ///
    /// Inputs: as [`Core::render_message`], plus the words to mark
    /// ([`crate::SearchHighlight::body`]; an empty list marks nothing). Each
    /// matched word is wrapped whole in `<mark class="kitte-match">`, which
    /// the document's base style draws as a background. Returns the document
    /// and what was found.
    pub fn render_message_marked(&self, doc_id: DocId, load_once: bool, terms: &[String]) -> Result<RenderedMessage> {
        let highlighter = Highlighter::from_term_list(terms);
        let find = |text: &str| highlighter.ranges(text);
        let matches: Option<&MatchFinder<'_>> = if highlighter.is_empty() { None } else { Some(&find) };
        let raw = self.store().raw_message(doc_id)?;
        match display_body(&raw).ok_or(CoreError::NotAMessage)? {
            DisplayBody::Html(html) => {
                let sender = parse_message(&raw, &no_extract)
                    .and_then(|parsed| parsed.from.into_iter().find_map(|address| address.email))
                    .map(|email| email.trim().to_lowercase())
                    .filter(|email| !email.is_empty());
                let always = match &sender {
                    Some(email) => self.store().is_remote_sender(email)?,
                    None => false,
                };
                let remote = if always {
                    RemoteState::AlwaysForSender
                } else if load_once {
                    RemoteState::LoadedOnce
                } else {
                    RemoteState::Blocked
                };
                let remote_content = match remote {
                    RemoteState::Blocked => RemoteContent::Block,
                    RemoteState::LoadedOnce | RemoteState::AlwaysForSender => RemoteContent::Allow,
                };
                let (trackers, _) = self.tracker_lists().current();
                let rendered =
                    render_html_marked(&html, &ContentPolicy { remote_content, trackers: &trackers }, matches);
                Ok(RenderedMessage {
                    document: rendered.document,
                    has_remote_content: rendered.has_remote_content,
                    remote_images: rendered.remote_images,
                    trackers: rendered.trackers,
                    tracker_names: rendered.tracker_names,
                    blocked_trackers: rendered.blocked_trackers,
                    remote,
                    sender,
                    dark_mode: match rendered.color_support {
                        ColorSupport::DeclaresDark | ColorSupport::Unstyled => DarkModeBody::FollowsApp,
                        ColorSupport::LightOnly => DarkModeBody::LightPaper,
                    },
                })
            }
            DisplayBody::Text(text) => Ok(RenderedMessage {
                document: render_plain_text_marked(&text, matches),
                has_remote_content: false,
                remote_images: 0,
                trackers: 0,
                tracker_names: Vec::new(),
                blocked_trackers: Vec::new(),
                remote: RemoteState::Blocked,
                sender: None,
                dark_mode: DarkModeBody::FollowsApp,
            }),
        }
    }

    /// Always load remote content from a sender, or stop doing so.
    ///
    /// Inputs: the sender's address (case does not matter) and whether its
    /// remote content should always load. Trackers stay blocked either way.
    pub fn set_remote_sender(&self, email: &str, always: bool) -> Result<()> {
        if always {
            self.store().allow_remote_sender(email, crate::actions::unix_now())?;
        } else {
            self.store().forget_remote_sender(email)?;
        }
        Ok(())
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

    /// Fetch an inline image of a message, for the `kitte-cid:` scheme.
    ///
    /// Inputs: the message and the content id from the URL. Returns the
    /// part's type and bytes, or `None` when the message has no such part.
    pub fn inline_image(&self, doc_id: DocId, content_id: &str) -> Result<Option<InlinePart>> {
        let raw = self.store().raw_message(doc_id)?;
        Ok(inline_part(&raw, content_id))
    }
}
