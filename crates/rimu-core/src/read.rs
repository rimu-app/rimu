//! Reading mail: turn a stored message into something safe to display.

use rimu_extract::html_to_text;
use rimu_mime::{
    attachment_data, display_body, inline_part, no_extract, parse_message, AttachmentData, DisplayBody, InlinePart,
};
use rimu_model::{Address, DocId, ParsedAttachment};
use rimu_render::markdown_preview;
use rimu_render::{
    render_html_translated, render_plain_text_marked, shown_html, translate_plain_text, BlockedTracker, ColorSupport,
    ContentPolicy, FragmentTranslator, Layout, MatchFinder, Quotes, RemoteContent,
};
use rimu_search::Highlighter;
use rimu_store::{MailboxId, MailboxRole};

use crate::encrypted_mail::RemoteLimit;
use crate::error::{CoreError, Result};
use crate::file_messages::is_file_id;
use crate::sender_trust::sender_verified;
use crate::Core;

/// The words of a message, for telling its language.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MessageText {
    /// The subject line.
    pub subject: String,
    /// The body as text.
    pub body: String,
}

/// A message body ready for the web view.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RenderedMessage {
    /// A complete HTML document: sanitized, with a Content-Security-Policy,
    /// and with `cid:` images rewritten to the `rimu-cid:` scheme that
    /// [`Core::inline_image`] serves.
    pub document: String,
    /// True when the message refers to remote content that the blocking
    /// policy stops, so the UI can offer to load it. Trackers do not count.
    pub has_remote_content: bool,
    /// True when the document surely loads nothing from the network, even
    /// under a policy that allows it. Never withheld, unlike
    /// `has_remote_content`, which is also false where nothing may be
    /// offered.
    pub is_self_contained: bool,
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
    /// The sender's address, which the "always" rule is for.
    /// `None` when the message has no usable `From` address.
    pub sender: Option<String>,
    /// Whether an "always" rule for the sender applies to this message.
    pub sender_trust: SenderTrust,
    /// Whether no "always" rule loads remote content in this message,
    /// whoever sent it: it was encrypted. What may load then loads for one
    /// rendering at the user's request. `false` for a plain-text body, which
    /// has no remote content.
    pub only_on_request: bool,
    /// How the body is shown when the app is dark.
    pub dark_mode: DarkModeBody,
    /// Whether the message's body is HTML (it can be simplified); `false`
    /// for a plain-text body.
    pub is_html: bool,
    /// Whether the document is the simplified one ([`Layout::Simplified`]).
    /// Always `false` for a plain-text body.
    pub simplified: bool,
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

impl RemoteState {
    /// What the renderer does with remote content in this state.
    pub(crate) fn content(self) -> RemoteContent {
        match self {
            RemoteState::Blocked => RemoteContent::Block,
            RemoteState::LoadedOnce | RemoteState::AlwaysForSender => RemoteContent::Allow,
        }
    }
}

/// Whether a message is shown with its remote content, and why.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RemoteShown {
    /// The sender's rule.
    pub(crate) rule: SenderRule,
    /// How far the message may go.
    pub(crate) limit: RemoteLimit,
    /// The answer.
    pub(crate) state: RemoteState,
}

/// Whether "Always for this sender" can apply to a message.
///
/// The `From` header is not proof: an "always" rule loads remote content
/// only for a message that the account's provider vouches for and that is
/// not in Junk. "Load once" works in every case.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SenderTrust {
    /// The rule applies: the account's provider reports that DMARC passed
    /// for the `From` domain, or the message is the user's own (a copy in
    /// Sent or Drafts).
    Verified,
    /// The rule does not apply: the provider did not confirm that the
    /// message comes from the `From` domain (no result, a failed or missing
    /// DMARC check, a server Rimu cannot read results for, or several
    /// `From` addresses).
    NotVerified,
    /// The rule does not apply: the message has a copy in Junk. Checked
    /// before the sender.
    Junk,
    /// There is no rule to apply: the message has no usable `From` address
    /// (or is plain text, which has no remote content).
    NoSender,
}

/// What a message's copy in a mailbox says about it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum CopyKind {
    /// In Junk: never loads remote content by itself.
    Junk,
    /// In Sent or Drafts: written by the user.
    Own,
    /// Anywhere else.
    Received,
}

/// Subject prefixes mail programs put on a forward, lower-case, without the
/// colon (English, German, French, Spanish, Portuguese, Italian, Dutch,
/// Swedish, Norwegian and Danish).
pub(crate) const FORWARD_PREFIXES: &[&str] = &["fwd", "fw", "wg", "tr", "rv", "enc", "i", "doorst", "vb", "vs"];

/// Whether a subject says the mail is a forward.
///
/// Input: the subject. Returns `true` when its first prefix is a forward
/// prefix (`Fwd:`, `FW:`, `WG:` …); `Re: Fwd: …` is a reply.
pub(crate) fn is_forward_subject(subject: &str) -> bool {
    let Some((prefix, _)) = subject.trim_start().split_once(':') else {
        return false;
    };
    let prefix = prefix.trim_end().to_lowercase();
    FORWARD_PREFIXES.contains(&prefix.as_str())
}

/// Classify a mailbox for the remote content rule (and the unsubscribe
/// offer, which uses the same sender check).
///
/// Input: the mailbox role. Returns what a copy there says about the message.
pub(crate) fn copy_kind(role: Option<MailboxRole>) -> CopyKind {
    match role {
        Some(MailboxRole::Junk) => CopyKind::Junk,
        Some(MailboxRole::Sent) | Some(MailboxRole::Drafts) => CopyKind::Own,
        Some(MailboxRole::Inbox)
        | Some(MailboxRole::Archive)
        | Some(MailboxRole::All)
        | Some(MailboxRole::Trash)
        | None => CopyKind::Received,
    }
}

/// The remote content rule for one message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct SenderRule {
    /// The sender's address (`rimu_model::mailbox_as_kept`); `None` without a usable `From`.
    pub(crate) sender: Option<String>,
    /// Whether an "always" rule can apply.
    pub(crate) trust: SenderTrust,
    /// Whether remote content loads for every rendering: the trust is
    /// [`SenderTrust::Verified`] and the sender has an "always" rule.
    pub(crate) always: bool,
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
    /// Input: the message id. The attachments are the regular ones, minus
    /// the calendar files an invitation card stands in for (see
    /// [`Core::invite_card`]); [`Core::attachment`] counts them the same
    /// way. A message opened from a file has no mailbox. Returns the
    /// details, or [`CoreError::NotAMessage`] if the bytes do not parse.
    pub fn message_details(&self, doc_id: DocId) -> Result<MessageDetails> {
        let raw = self.readable_message(doc_id)?;
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let hidden = self.hidden_calendar_attachments(doc_id, &raw)?;
        Ok(MessageDetails {
            from: parsed.from,
            to: parsed.to,
            cc: parsed.cc,
            reply_to: parsed.reply_to,
            subject: parsed.subject,
            body_text: parsed.body_text,
            attachments: parsed
                .attachments
                .into_iter()
                .filter(|a| !a.inline)
                .enumerate()
                .filter(|(index, _)| !hidden.contains(index))
                .map(|(_, attachment)| attachment)
                .collect(),
            mailbox: if is_file_id(doc_id) { None } else { self.default_mailbox(doc_id)? },
        })
    }

    /// Decide whether a stored message loads remote content by the sender's
    /// "always" rule.
    ///
    /// Inputs: the message and its raw bytes. The sender is the first
    /// `From` address. In order: no usable address gives
    /// [`SenderTrust::NoSender`]; a confirmed copy in Junk gives
    /// [`SenderTrust::Junk`]; a copy in Sent or Drafts (the user's own
    /// mail) or a single `From` whose domain passed DMARC by the account
    /// provider's own `Authentication-Results` (see `sender_trust.rs`)
    /// gives [`SenderTrust::Verified`]; anything else
    /// [`SenderTrust::NotVerified`]. A message opened from a file has no
    /// account or mailbox to vouch for it: with a usable address it is
    /// [`SenderTrust::NotVerified`], whatever rule its sender has, and the
    /// store is not asked about it. Returns the sender, the trust and
    /// whether remote content always loads.
    pub(crate) fn sender_rule(&self, doc_id: DocId, raw: &[u8]) -> Result<SenderRule> {
        let from = parse_message(raw, &no_extract).map(|parsed| parsed.from).unwrap_or_default();
        let sender = from
            .iter()
            .find_map(|address| address.email.as_deref())
            .map(rimu_model::mailbox_as_kept)
            .filter(|email| !email.is_empty());
        let Some(email) = sender.as_deref() else {
            return Ok(SenderRule { sender: None, trust: SenderTrust::NoSender, always: false });
        };
        if is_file_id(doc_id) {
            // Nobody vouches for a file: it has no account and no mailbox.
            return Ok(SenderRule { sender, trust: SenderTrust::NotVerified, always: false });
        }
        let copies: Vec<CopyKind> =
            self.store().mailboxes_of(doc_id)?.into_iter().map(|(_, role)| copy_kind(role)).collect();
        let trust = if copies.contains(&CopyKind::Junk) {
            SenderTrust::Junk
        } else if copies.contains(&CopyKind::Own) {
            SenderTrust::Verified
        } else if from.len() != 1 {
            SenderTrust::NotVerified
        } else {
            let account = self.store().account(self.store().message_account(doc_id)?)?;
            let host = account.imap.as_ref().map(|(host, _)| host.as_str());
            if sender_verified(raw, host, email) {
                SenderTrust::Verified
            } else {
                SenderTrust::NotVerified
            }
        };
        let always = match trust {
            SenderTrust::Verified => self.store().is_remote_sender(email)?,
            SenderTrust::NotVerified | SenderTrust::Junk | SenderTrust::NoSender => false,
        };
        Ok(SenderRule { sender, trust, always })
    }

    /// Whether a message really comes from the address it names, as far as
    /// the account's provider can tell.
    ///
    /// Input: the message. The answer is the one behind remote images
    /// ([`SenderTrust::Verified`]): false for mail in Junk, for a message
    /// opened from a file and wherever the provider did not vouch for the
    /// sender. For encrypted mail the outer header decides, so nothing is
    /// decrypted. Returns the not-found error as [`Core::raw_message`].
    pub fn is_sender_verified(&self, doc_id: DocId) -> Result<bool> {
        let raw = self.raw_message(doc_id)?;
        Ok(match self.sender_rule(doc_id, &raw)?.trust {
            SenderTrust::Verified => true,
            SenderTrust::NotVerified | SenderTrust::Junk | SenderTrust::NoSender => false,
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
    /// is always allowed (see [`Core::set_remote_sender`]) and the message
    /// is [`SenderTrust::Verified`] (vouched for by the account's provider,
    /// not in Junk); otherwise it is blocked. Known trackers and tracking
    /// pixels are removed in every case, with "Load once" and "Always for
    /// this sender" too. HTML mail is
    /// sanitized; plain text is escaped and wrapped. The earlier messages
    /// quoted in the body are folded: each sits in a closed
    /// `<details class="rimu-quote" data-rimu-level="N">` behind a three-dot
    /// button (`rimu_render::Quotes::Fold`), and the app opens the levels the
    /// user wants shown. In a forward (a subject starting with `Fwd:`, `FW:`
    /// and the like) the forwarded message itself stays as it is. Returns
    /// the document and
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
    /// matched word is wrapped whole in `<mark class="rimu-match">`, which
    /// the document's base style draws as a background. Returns the document
    /// and what was found.
    pub fn render_message_marked(&self, doc_id: DocId, load_once: bool, terms: &[String]) -> Result<RenderedMessage> {
        self.render_message_with(doc_id, load_once, terms, Layout::AsSent, None)
    }

    /// [`Core::render_message_marked`] in a chosen layout.
    ///
    /// Inputs: as [`Core::render_message_marked`], plus the layout. With
    /// [`Layout::Simplified`] an HTML body loses the sender's layout and
    /// styles and what the sender hid, keeps its text, links, lists, data
    /// tables and pictures, follows the app's colours
    /// ([`DarkModeBody::FollowsApp`]) and is shown in the reader's font;
    /// remote content, trackers, folded quotes and marked words are as in
    /// the mail as sent. A plain-text body is the same in both layouts.
    /// Returns the document and what was found.
    pub fn render_message_laid_out(
        &self,
        doc_id: DocId,
        load_once: bool,
        terms: &[String],
        layout: Layout,
    ) -> Result<RenderedMessage> {
        self.render_message_with(doc_id, load_once, terms, layout, None)
    }

    /// [`Core::render_message_marked`] with the body's text translated.
    ///
    /// Inputs: as [`Core::render_message_laid_out`], plus the translator: it
    /// is given the body's text as fragments (a paragraph each, with the
    /// inline tags inside it for HTML mail, escaped text for plain mail)
    /// and returns their translations in order. Everything else is as in
    /// an untranslated render: the markup, links and images stay, remote
    /// content and trackers are blocked the same way, quoted earlier
    /// messages are folded and matched words are marked, both in the
    /// translated text. A fragment whose translation changes its markup is
    /// shown untranslated. Returns the document and what was found.
    pub fn render_message_translated(
        &self,
        doc_id: DocId,
        load_once: bool,
        terms: &[String],
        layout: Layout,
        translate: &FragmentTranslator<'_>,
    ) -> Result<RenderedMessage> {
        self.render_message_with(doc_id, load_once, terms, layout, Some(translate))
    }

    /// The text of a message that says what language it is written in.
    ///
    /// Input: the message. Returns its subject and the text of the body that
    /// is shown, or [`CoreError::NotAMessage`] when the stored bytes are not
    /// a message. For HTML mail that is the HTML's own text: the plain-text
    /// alternative sent with it can be empty, or a line in another language
    /// asking for a program that shows HTML. Text the sender hid, such as a
    /// line for the message list, is left out.
    pub fn message_text(&self, doc_id: DocId) -> Result<MessageText> {
        let raw = self.readable_message(doc_id)?;
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let body = match display_body(&raw) {
            Some(DisplayBody::Html(html)) => html_to_text(&shown_html(&html)),
            Some(DisplayBody::Text(_)) | None => parsed.body_text,
        };
        Ok(MessageText { subject: parsed.subject, body })
    }

    /// Renders a message in a layout, translated when a translator is given; the body
    /// of [`Core::render_message_laid_out`] and
    /// [`Core::render_message_translated`].
    fn render_message_with(
        &self,
        doc_id: DocId,
        load_once: bool,
        terms: &[String],
        layout: Layout,
        translate: Option<&FragmentTranslator<'_>>,
    ) -> Result<RenderedMessage> {
        let highlighter = Highlighter::from_term_list(terms);
        let find = |text: &str| highlighter.ranges(text);
        let matches: Option<&MatchFinder<'_>> = if highlighter.is_empty() { None } else { Some(&find) };
        let raw = self.readable_message(doc_id)?;
        let is_forward = parse_message(&raw, &no_extract).is_some_and(|parsed| is_forward_subject(&parsed.subject));
        let quotes = Quotes::Fold { is_forward };
        match display_body(&raw).ok_or(CoreError::NotAMessage)? {
            DisplayBody::Html(html) => {
                let RemoteShown { rule: SenderRule { sender, trust: sender_trust, always: _ }, limit, state: remote } =
                    self.remote_shown(doc_id, &raw, load_once)?;
                let remote_content = remote.content();
                let (trackers, _) = self.tracker_lists().current();
                let policy = ContentPolicy { remote_content, trackers: &trackers, quotes, layout };
                let rendered = render_html_translated(&html, &policy, matches, translate);
                Ok(RenderedMessage {
                    document: rendered.document,
                    is_self_contained: rendered.is_self_contained,
                    // Nothing to offer where nothing may load.
                    has_remote_content: match limit {
                        RemoteLimit::None | RemoteLimit::OnRequest => rendered.has_remote_content,
                        RemoteLimit::Never => false,
                    },
                    remote_images: match limit {
                        RemoteLimit::None | RemoteLimit::OnRequest => rendered.remote_images,
                        RemoteLimit::Never => 0,
                    },
                    trackers: rendered.trackers,
                    tracker_names: rendered.tracker_names,
                    blocked_trackers: rendered.blocked_trackers,
                    remote,
                    sender,
                    sender_trust,
                    only_on_request: match limit {
                        RemoteLimit::None => false,
                        RemoteLimit::OnRequest | RemoteLimit::Never => true,
                    },
                    dark_mode: match rendered.color_support {
                        ColorSupport::DeclaresDark | ColorSupport::Unstyled => DarkModeBody::FollowsApp,
                        ColorSupport::LightOnly => DarkModeBody::LightPaper,
                    },
                    is_html: true,
                    simplified: match layout {
                        Layout::AsSent => false,
                        Layout::Simplified => true,
                    },
                })
            }
            DisplayBody::Text(text) => Ok(RenderedMessage {
                document: match translate {
                    Some(translate) => {
                        render_plain_text_marked(&translate_plain_text(&text, translate), matches, quotes)
                    }
                    None => render_plain_text_marked(&text, matches, quotes),
                },
                has_remote_content: false,
                is_self_contained: true,
                remote_images: 0,
                trackers: 0,
                tracker_names: Vec::new(),
                blocked_trackers: Vec::new(),
                remote: RemoteState::Blocked,
                sender: None,
                sender_trust: SenderTrust::NoSender,
                only_on_request: false,
                dark_mode: DarkModeBody::FollowsApp,
                is_html: false,
                simplified: false,
            }),
        }
    }

    /// Whether a message is shown with its remote content.
    ///
    /// Inputs: the message, its readable bytes, and whether the reader asked
    /// for the content. Returns the answer and what it follows from.
    pub(crate) fn remote_shown(&self, doc_id: DocId, raw: &[u8], load_once: bool) -> Result<RemoteShown> {
        let rule = self.sender_rule(doc_id, raw)?;
        // Decrypted mail loads nothing by a sender's rule, and nothing at
        // all when its encryption has no integrity check (see `encrypted_mail`).
        let limit = self.remote_limit(doc_id)?;
        let (always, load_once) = match limit {
            RemoteLimit::None => (rule.always, load_once),
            RemoteLimit::OnRequest => (false, load_once),
            RemoteLimit::Never => (false, false),
        };
        let state = if always {
            RemoteState::AlwaysForSender
        } else if load_once {
            RemoteState::LoadedOnce
        } else {
            RemoteState::Blocked
        };
        Ok(RemoteShown { rule, limit, state })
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
    /// [`MessageDetails::attachments`], which leaves out the calendar files
    /// an invitation card stands in for; the position is mapped past them
    /// to the part it names. Returns the file, or `None` when the message
    /// has no attachment at that position.
    pub fn attachment(&self, doc_id: DocId, index: usize) -> Result<Option<AttachmentData>> {
        let raw = self.readable_message(doc_id)?;
        let hidden = self.hidden_calendar_attachments(doc_id, &raw)?;
        let mut position = index;
        for skipped in hidden {
            if skipped <= position {
                position += 1;
            }
        }
        Ok(attachment_data(&raw, position))
    }

    /// Fetch an inline image of a message, for the `rimu-cid:` scheme.
    ///
    /// Inputs: the message and the content id from the URL. Returns the
    /// part's type and bytes, or `None` when the message has no such part.
    pub fn inline_image(&self, doc_id: DocId, content_id: &str) -> Result<Option<InlinePart>> {
        let raw = self.readable_message(doc_id)?;
        Ok(inline_part(&raw, content_id))
    }
}

#[cfg(test)]
mod tests {
    use super::is_forward_subject;

    /// The first subject prefix decides: forwards in several languages are
    /// forwards, a reply to a forward is a reply.
    #[test]
    fn forward_subjects_are_known_by_their_first_prefix() {
        for subject in ["Fwd: Plan", "FW: Plan", "fw : Plan", "  WG: Plan", "TR: Plan", "RV: Plan", "I: Plan"] {
            assert!(is_forward_subject(subject), "{subject}");
        }
        for subject in ["Plan", "Re: Plan", "Re: Fwd: Plan", "AW: WG: Plan", "Forward planning: notes", ""] {
            assert!(!is_forward_subject(subject), "{subject}");
        }
    }
}
