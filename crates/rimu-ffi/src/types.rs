//! Plain records that cross the bridge to Swift.

use crate::lost_undos::LostUndoInfo;
use crate::rules::RuleRun;
use rimu_core::{MessageDetails, SearchRow};
use rimu_model::Address;
use rimu_store::{
    Account, AuthKind, Contact, Conversation, Flags, Mailbox, MailboxRole, MessageSummary, OutboxItem, OutboxState,
    SignatureOptions, SignaturePlacement,
};

/// An account, as shown in the sidebar and settings.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AccountInfo {
    /// Account id.
    pub id: i64,
    /// E-mail address.
    pub email: String,
    /// The name it signs in with: the address unless another user name was set.
    pub username: String,
    /// The name on sent mail (the From header); may be empty.
    pub display_name: String,
    /// The name the app shows for the account; empty for none (the app then
    /// shows the display name, else the address).
    #[uniffi(default = "")]
    pub label: String,
    /// Signature in Markdown; may be empty.
    pub signature: String,
    /// Whether new mail gets the signature.
    #[uniffi(default = true)]
    pub signature_on_new: bool,
    /// Whether replies get the signature.
    #[uniffi(default = true)]
    pub signature_on_replies: bool,
    /// Whether forwards get the signature.
    #[uniffi(default = true)]
    pub signature_on_forwards: bool,
    /// Where the signature goes in a reply or forward: false right after
    /// the user's text, true at the very end, after the quoted or forwarded mail.
    #[uniffi(default = false)]
    pub signature_at_end: bool,
    /// True when an IMAP server is configured.
    pub can_sync: bool,
    /// How the account signs in; decides what the Keychain holds for it.
    pub auth: AuthMethod,
    /// True for Gmail, whose folders are labels (one message can carry several).
    pub uses_labels: bool,
    /// The addresses it can send from: its own address first, then aliases.
    /// Exactly one is the default.
    pub addresses: Vec<SenderAddressInfo>,
}

/// One address an account can send from.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SenderAddressInfo {
    /// The address.
    pub email: String,
    /// The name shown to recipients; may be empty.
    pub display_name: String,
    /// Whether this is the account's own address (it cannot be removed).
    pub is_main: bool,
    /// Whether new mail is sent from this address.
    pub is_default: bool,
}

impl From<rimu_store::SenderAddress> for SenderAddressInfo {
    /// Convert a store sender address.
    fn from(address: rimu_store::SenderAddress) -> Self {
        Self {
            email: address.email,
            display_name: address.display_name,
            is_main: address.is_main,
            is_default: address.is_default,
        }
    }
}

impl From<SenderAddressInfo> for rimu_store::SenderAddress {
    /// Convert the app's sender address.
    fn from(address: SenderAddressInfo) -> Self {
        Self {
            email: address.email,
            display_name: address.display_name,
            is_main: address.is_main,
            is_default: address.is_default,
        }
    }
}

/// How an account signs in.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AuthMethod {
    /// A password or app password; the secret passed to sync is that password.
    Password,
    /// Sign in with Google; the secret passed to sync is the refresh token.
    Google,
    /// Sign in with Microsoft (Outlook.com and Microsoft 365); the secret
    /// passed to sync is the refresh token.
    Microsoft,
}

impl From<AuthKind> for AuthMethod {
    /// Convert a store auth kind.
    fn from(kind: AuthKind) -> Self {
        match kind {
            AuthKind::Password => AuthMethod::Password,
            AuthKind::Google => AuthMethod::Google,
            AuthKind::Microsoft => AuthMethod::Microsoft,
        }
    }
}

impl From<AuthMethod> for AuthKind {
    /// Convert to a store auth kind.
    fn from(method: AuthMethod) -> Self {
        match method {
            AuthMethod::Password => AuthKind::Password,
            AuthMethod::Google => AuthKind::Google,
            AuthMethod::Microsoft => AuthKind::Microsoft,
        }
    }
}

/// Where an account's signature goes in a reply or forward.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SignaturePosition {
    /// Right after the user's text, above the quoted or forwarded mail.
    AfterText,
    /// At the very end, after the quoted or forwarded mail.
    AtEnd,
}

/// The quick filters of a mailbox list, as the app sets them. Each one that
/// is on must hold for a conversation to be listed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, uniffi::Record)]
pub struct ListFilter {
    /// Only conversations with an unread message in the list.
    pub unread: bool,
    /// Only conversations with a starred message in the list.
    pub starred: bool,
    /// Only conversations with a message in the list that carries a file.
    pub attachments: bool,
}

impl From<ListFilter> for rimu_store::ConversationFilter {
    /// Convert to the store's filters.
    fn from(filter: ListFilter) -> Self {
        Self { unread: filter.unread, starred: filter.starred, attachments: filter.attachments }
    }
}

/// An account's choices for its signature, as the app sets them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct SignatureChoices {
    /// Whether new mail gets the signature.
    pub on_new: bool,
    /// Whether replies get it.
    pub on_replies: bool,
    /// Whether forwards get it.
    pub on_forwards: bool,
    /// Where it goes in a reply or forward.
    pub position: SignaturePosition,
}

impl From<SignatureChoices> for SignatureOptions {
    /// Convert to the store's choices.
    fn from(choices: SignatureChoices) -> Self {
        Self {
            on_new: choices.on_new,
            on_replies: choices.on_replies,
            on_forwards: choices.on_forwards,
            placement: match choices.position {
                SignaturePosition::AfterText => SignaturePlacement::AfterText,
                SignaturePosition::AtEnd => SignaturePlacement::AtEnd,
            },
        }
    }
}

impl From<Account> for AccountInfo {
    /// Convert a store account.
    fn from(a: Account) -> Self {
        let uses_labels = a.uses_labels();
        Self {
            id: a.id.0,
            username: a.login_name().to_string(),
            email: a.email,
            display_name: a.display_name,
            label: a.label,
            signature: a.signature,
            signature_on_new: a.signature_options.on_new,
            signature_on_replies: a.signature_options.on_replies,
            signature_on_forwards: a.signature_options.on_forwards,
            signature_at_end: match a.signature_options.placement {
                SignaturePlacement::AfterText => false,
                SignaturePlacement::AtEnd => true,
            },
            // Filled in by `Rimu::accounts`, which reads them from the store.
            addresses: Vec::new(),
            can_sync: a.imap.is_some(),
            uses_labels,
            auth: a.auth.into(),
        }
    }
}

/// The special purpose of a mailbox.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MailboxKind {
    /// The inbox.
    Inbox,
    /// Sent mail.
    Sent,
    /// Drafts.
    Drafts,
    /// Deleted mail.
    Trash,
    /// Spam.
    Junk,
    /// The archive folder.
    Archive,
    /// Gmail's "All Mail".
    All,
    /// An ordinary folder or label.
    Folder,
}

impl MailboxKind {
    /// Convert a store role; `None` is an ordinary folder.
    pub(crate) fn from_role(role: Option<MailboxRole>) -> Self {
        match role {
            Some(MailboxRole::Inbox) => MailboxKind::Inbox,
            Some(MailboxRole::Sent) => MailboxKind::Sent,
            Some(MailboxRole::Drafts) => MailboxKind::Drafts,
            Some(MailboxRole::Trash) => MailboxKind::Trash,
            Some(MailboxRole::Junk) => MailboxKind::Junk,
            Some(MailboxRole::Archive) => MailboxKind::Archive,
            Some(MailboxRole::All) => MailboxKind::All,
            None => MailboxKind::Folder,
        }
    }
}

/// A mailbox that gathers mail from every account: the top of the sidebar.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum SmartMailbox {
    /// Every account's inbox.
    AllInboxes,
    /// Starred mail from anywhere but Trash and Spam.
    Starred,
    /// Snoozed conversations, soonest back first; counted in conversations.
    Snoozed,
    /// Every account's drafts.
    Drafts,
    /// Every account's sent mail.
    Sent,
    /// Every account's archive (All Mail on Gmail).
    Archive,
    /// Every account's spam.
    Spam,
    /// Every account's trash.
    Trash,
}

/// A smart mailbox with its counts.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct SmartMailboxInfo {
    /// Which smart mailbox.
    pub kind: SmartMailbox,
    /// Number of messages.
    pub total: u32,
    /// Number of unread messages.
    pub unread: u32,
}

/// A mailbox with its counts.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MailboxInfo {
    /// Mailbox id.
    pub id: i64,
    /// Owning account.
    pub account_id: i64,
    /// Full name as people read it: the server's name with its modified
    /// UTF-7 decoded ("Счета/2026").
    pub name: String,
    /// Special purpose.
    pub kind: MailboxKind,
    /// Number of messages.
    pub total: u32,
    /// Number of unread messages.
    pub unread: u32,
    /// The hierarchy delimiter the server lists the mailbox with ("/" or
    /// "."): `name` splits into the path of folders on it. `None` until a
    /// sync listed the mailbox, and for a server without hierarchy.
    #[uniffi(default = None)]
    pub delimiter: Option<String>,
}

impl MailboxInfo {
    /// Combine a store mailbox with its counts.
    ///
    /// Inputs: the stored mailbox and its total and unread counts. Returns
    /// the record, with the name decoded for people.
    pub(crate) fn new(m: Mailbox, total: u32, unread: u32) -> Self {
        Self {
            id: m.id.0,
            account_id: m.account.0,
            name: rimu_store::decode_mailbox_name(&m.name),
            kind: MailboxKind::from_role(m.role),
            total,
            unread,
            delimiter: m.delimiter.map(String::from),
        }
    }
}

/// One row of a message list or of search results.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MessageRow {
    /// Message id.
    pub id: u64,
    /// Conversation id.
    pub thread_id: i64,
    /// `Date` header as Unix seconds.
    pub date: Option<i64>,
    /// Subject.
    pub subject: String,
    /// Sender display name.
    pub from_name: Option<String>,
    /// Sender address.
    pub from_email: Option<String>,
    /// Start of the body.
    pub preview: String,
    /// Whether the message has attachments.
    pub has_attachments: bool,
    /// Whether the message has been read.
    pub is_read: bool,
    /// Whether the message is starred.
    pub is_starred: bool,
    /// Search only: the highlighted excerpt; empty in mailbox lists.
    pub snippet: Vec<SnippetPart>,
    /// The mailbox to act on: the listed mailbox, or for a search hit the
    /// place the message most plausibly lives (inbox first). `None` when the
    /// message has no confirmed copy, in which case actions are unavailable.
    pub mailbox_id: Option<i64>,
    /// Conversation lists only: how many messages of the thread the row
    /// stands for. 1 everywhere else.
    pub thread_count: u32,
    /// Search only: found by meaning alone, not by any keyword; false in mailbox lists.
    pub meaning_only: bool,
    /// Conversation lists only: when the conversation comes back, Unix
    /// seconds, while it is snoozed. `None` in other lists.
    #[uniffi(default = None)]
    pub snoozed_until: Option<i64>,
    /// Conversation lists of Inbox mail (and [`crate::Rimu::return_due_snoozes`]):
    /// when the conversation came back from a snooze, Unix seconds, while it
    /// keeps the returned marker (until opened or new mail arrives). `None`
    /// elsewhere.
    #[uniffi(default = None)]
    pub returned_at: Option<i64>,
    /// Whether the message was answered, from here or in another mail
    /// program. In conversation lists it speaks of the newest message
    /// received among those the row stands for, so it goes when a new one
    /// arrives; in Sent, where nothing was received, of the newest one.
    #[uniffi(default = false)]
    pub is_answered: bool,
    /// Whether the message was forwarded; otherwise as `is_answered`. Both
    /// can hold.
    #[uniffi(default = false)]
    pub is_forwarded: bool,
    /// Search only: every mailbox that holds a copy of the message, copies
    /// still waiting for the server included, so that it follows a move or a
    /// label at once (`mailbox_id` does not). Empty in other lists.
    #[uniffi(default = [])]
    pub mailbox_ids: Vec<i64>,
}

/// Flags a message is taken to have when a search is asked about it
/// ([`crate::Rimu::search_among`]), whatever they are.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AssumedFlags {
    /// The message.
    pub message_id: u64,
    /// Whether it is read; `None` for what it is.
    pub read: Option<bool>,
    /// Whether it is starred; `None` for what it is.
    pub starred: Option<bool>,
}

impl From<AssumedFlags> for rimu_core::AssumedFlags {
    /// Convert to the core's record.
    fn from(flags: AssumedFlags) -> Self {
        Self { doc: flags.message_id, read: flags.read, starred: flags.starred }
    }
}

/// A piece of a search excerpt.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SnippetPart {
    /// The text.
    pub text: String,
    /// True when this piece matched the query and should be highlighted.
    pub highlighted: bool,
}

impl From<MessageSummary> for MessageRow {
    /// Convert a store summary (no snippet).
    fn from(m: MessageSummary) -> Self {
        Self {
            id: m.doc_id,
            thread_id: m.thread.0,
            date: m.date,
            subject: m.subject,
            from_name: m.from_name,
            from_email: m.from_email,
            preview: m.preview,
            has_attachments: m.has_attachments,
            is_read: m.flags.contains(Flags::SEEN),
            is_starred: m.flags.contains(Flags::FLAGGED),
            snippet: Vec::new(),
            mailbox_id: None,
            thread_count: 1,
            meaning_only: false,
            snoozed_until: None,
            returned_at: None,
            is_answered: m.flags.contains(Flags::ANSWERED),
            is_forwarded: m.flags.contains(Flags::FORWARDED),
            mailbox_ids: Vec::new(),
        }
    }
}

impl From<Conversation> for MessageRow {
    /// Convert a conversation list row: its newest message, the mailbox to
    /// act on, the number of messages it stands for and its snooze state.
    fn from(c: Conversation) -> Self {
        Self {
            mailbox_id: Some(c.mailbox.0),
            thread_count: c.count,
            snoozed_until: c.snoozed_until,
            returned_at: c.returned_at,
            ..MessageRow::from(c.newest)
        }
    }
}

impl From<SearchRow> for MessageRow {
    /// Convert a search hit, keeping its excerpt.
    fn from(row: SearchRow) -> Self {
        let snippet = row.snippet.into_iter().map(|f| SnippetPart { text: f.text, highlighted: f.hl }).collect();
        Self { snippet, meaning_only: row.meaning_only, ..MessageRow::from(row.summary) }
    }
}

/// A person in a message header.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Person {
    /// Display name, if the header had one.
    pub name: Option<String>,
    /// E-mail address; empty if the header had only a name.
    pub email: String,
}

/// What the mail on this Mac says about an address, over all accounts.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ContactDetails {
    /// Display name, if a message ever had one.
    pub name: Option<String>,
    /// Messages received from the address.
    pub received: u32,
    /// Messages the user sent to it.
    pub sent: u32,
    /// Date of the newest of them, Unix seconds; `None` when none had a date.
    pub last_message: Option<i64>,
}

impl From<Contact> for ContactDetails {
    /// Convert the store's record.
    fn from(contact: Contact) -> Self {
        Self { name: contact.name, received: contact.received, sent: contact.sent, last_message: contact.last_message }
    }
}

impl From<Address> for Person {
    /// Convert a model address.
    fn from(a: Address) -> Self {
        Self { name: a.name, email: a.email.unwrap_or_default() }
    }
}

/// An attachment listed under a message.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AttachmentInfo {
    /// File name; empty if the part has none.
    pub filename: String,
    /// MIME type.
    pub mime: String,
    /// Size in bytes.
    pub size: u64,
}

/// An attachment with its bytes, to open or save.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AttachmentFile {
    /// File name; never empty.
    pub filename: String,
    /// MIME type.
    pub mime: String,
    /// The file's bytes.
    pub data: Vec<u8>,
}

/// Header details of an open message.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MessageDetailsInfo {
    /// `From` people.
    pub from: Vec<Person>,
    /// `To` people.
    pub to: Vec<Person>,
    /// `Cc` people.
    pub cc: Vec<Person>,
    /// Subject.
    pub subject: String,
    /// Regular attachments.
    pub attachments: Vec<AttachmentInfo>,
    /// The mailbox to act on, as in [`MessageRow::mailbox_id`].
    pub mailbox_id: Option<i64>,
    /// What the message's OpenPGP or S/MIME signature says; `None` for
    /// mail that is not signed. Filled in by `Rimu::message_details`.
    #[uniffi(default = None)]
    pub signing: Option<crate::signed_mail::SigningStatus>,
    /// For encrypted mail, what became of opening it; `None` for mail
    /// that is not encrypted. Filled in by `Rimu::message_details`.
    #[uniffi(default = None)]
    pub encryption: Option<crate::encrypted_mail::EncryptionStatus>,
}

impl From<MessageDetails> for MessageDetailsInfo {
    /// Convert core details.
    fn from(d: MessageDetails) -> Self {
        let people = |list: Vec<Address>| list.into_iter().map(Person::from).collect();
        Self {
            from: people(d.from),
            to: people(d.to),
            cc: people(d.cc),
            subject: d.subject,
            attachments: d
                .attachments
                .into_iter()
                .map(|a| AttachmentInfo { filename: a.filename.unwrap_or_default(), mime: a.mime, size: a.size })
                .collect(),
            mailbox_id: d.mailbox.map(|m| m.0),
            signing: None,
            encryption: None,
        }
    }
}

/// One page of search results.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SearchResults {
    /// Number of matching messages (an estimate with semantic search on).
    pub total: u64,
    /// The requested window, best first.
    pub rows: Vec<MessageRow>,
    /// Words typed that matched nothing and the indexed word searched instead, in query order.
    pub corrections: Vec<SearchCorrection>,
    /// The words to show highlighted while these results are browsed.
    pub highlight: SearchHighlight,
}

/// The words a search matched, per place they are shown highlighted in.
///
/// Each list holds the index terms the search looked for there: the typed
/// words with their stems, completions and typo corrections; a quoted phrase
/// is one entry. A plain word is in every list, an operator's word only where
/// it looked (`from:anna` is in `sender` alone). Pass a list to
/// [`crate::highlight_text`] or `render_message_highlighted`. Rows with
/// `meaning_only` are not highlighted.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct SearchHighlight {
    /// Words highlighted in subjects.
    pub subject: Vec<String>,
    /// Words highlighted in sender names and addresses.
    pub sender: Vec<String>,
    /// Words highlighted in message bodies and body previews.
    pub body: Vec<String>,
    /// Words highlighted in attachment file names.
    pub attachment_names: Vec<String>,
}

impl From<rimu_core::SearchHighlight> for SearchHighlight {
    /// Convert the core's lists.
    fn from(h: rimu_core::SearchHighlight) -> Self {
        Self { subject: h.subject, sender: h.sender, body: h.body, attachment_names: h.attachment_names }
    }
}

/// A typed word that matched nothing and the indexed word searched instead.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchCorrection {
    /// The word as typed.
    pub typed: String,
    /// The indexed word the search used.
    pub used: String,
}

/// A message body ready for the web view.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenderedBody {
    /// A complete, sanitized HTML document with a Content-Security-Policy.
    pub document: String,
    /// True when the message has remote content that can be loaded
    /// (tracking pixels do not count).
    pub has_remote_content: bool,
    /// Remote images that load once remote content is allowed.
    pub remote_images: u32,
    /// Trackers removed from the document in every state: known trackers
    /// from the list and tracking pixels.
    pub trackers: u32,
    /// Vendors of the known trackers, unique, in order of first appearance.
    pub tracker_names: Vec<String>,
    /// Each distinct (vendor, host) among the removed trackers, in order of
    /// first appearance; tracking pixels with no list match have no vendor.
    pub blocked_trackers: Vec<crate::BlockedTracker>,
    /// Whether remote content was loaded for this rendering, and why.
    pub remote: RemoteLoading,
    /// The sender's address, which the "always" rule is for.
    /// Empty when the message has no usable `From` address.
    pub sender: String,
    /// Whether "Always for this sender" can apply to this message, and if
    /// not, why. Offer the link only for `Verified`, and not when
    /// `only_on_request` is set. A sender with an
    /// "always" rule whose message is not `Verified` stays blocked
    /// (`remote` is `Blocked`, or `LoadedOnce` after "Load once").
    pub sender_trust: SenderTrust,
    /// True when, in dark appearance, the body must be drawn with the light
    /// colour scheme on a light "paper" card: HTML that is styled for a
    /// light page and does not declare dark support. False for plain text,
    /// unstyled mail and mail that declares dark support, which follow the app.
    pub needs_light_paper: bool,
    /// True when the message's body is HTML, which can be shown simplified;
    /// false for a plain-text body.
    #[uniffi(default = false)]
    pub is_html: bool,
    /// True when the document is the simplified one
    /// ([`MessageLayout::Simplified`]): the sender's text, links, lists, data
    /// tables and pictures without the layout and styles.
    #[uniffi(default = false)]
    pub simplified: bool,
    /// True when the document surely loads nothing from the network, even
    /// on a page whose policy allows it. False also when the core cannot
    /// tell, and where `has_remote_content` is false only because nothing
    /// may be offered.
    #[uniffi(default = false)]
    pub is_self_contained: bool,
    /// True when no "always" rule loads remote content in this message,
    /// whatever `sender_trust` says, because it was encrypted. Offer only
    /// "Load once" then.
    #[uniffi(default = false)]
    pub only_on_request: bool,
}

/// How much of the sender's design a rendered message keeps.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MessageLayout {
    /// The mail as the sender designed it.
    AsSent,
    /// Without the sender's layout, styles and hidden text, in the reader's
    /// font and the app's colours.
    Simplified,
}

impl From<MessageLayout> for rimu_core::Layout {
    /// Convert to the core's layout.
    fn from(layout: MessageLayout) -> Self {
        match layout {
            MessageLayout::AsSent => rimu_core::Layout::AsSent,
            MessageLayout::Simplified => rimu_core::Layout::Simplified,
        }
    }
}

/// Whether a rendered message loads remote content.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RemoteLoading {
    /// Remote content is blocked (the default).
    Blocked,
    /// Loaded for this rendering only, at the user's request.
    LoadedOnce,
    /// Loaded because the sender is always allowed.
    AlwaysForSender,
}

/// Whether "Always for this sender" can apply to a rendered message.
///
/// The `From` address alone proves nothing, so an "always" rule loads
/// remote content only for mail the account's own provider vouches for and
/// that is not in Junk. "Load once" works in every case.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SenderTrust {
    /// "Always for this sender" applies: the account's mail provider
    /// confirmed that the message comes from the sender's domain (DMARC
    /// passed), or the message is the user's own (in Sent or Drafts).
    Verified,
    /// "Always for this sender" does not apply: the account's mail provider
    /// did not confirm that the message comes from the sender's domain, so
    /// the address may be forged. Also for a message with several senders,
    /// and for accounts on servers whose checks Rimu cannot read.
    NotVerified,
    /// "Always for this sender" does not apply: the message is in Junk.
    /// Takes precedence over `NotVerified`.
    Junk,
    /// No sender to apply a rule to: the message has no usable `From`
    /// address (`sender` is empty). Also for plain-text messages, which
    /// have no remote content.
    NoSender,
}

impl From<rimu_core::SenderTrust> for SenderTrust {
    /// Convert the core's value.
    fn from(trust: rimu_core::SenderTrust) -> Self {
        match trust {
            rimu_core::SenderTrust::Verified => Self::Verified,
            rimu_core::SenderTrust::NotVerified => Self::NotVerified,
            rimu_core::SenderTrust::Junk => Self::Junk,
            rimu_core::SenderTrust::NoSender => Self::NoSender,
        }
    }
}

impl From<rimu_core::RemoteState> for RemoteLoading {
    /// Convert the core's state.
    fn from(state: rimu_core::RemoteState) -> Self {
        match state {
            rimu_core::RemoteState::Blocked => Self::Blocked,
            rimu_core::RemoteState::LoadedOnce => Self::LoadedOnce,
            rimu_core::RemoteState::AlwaysForSender => Self::AlwaysForSender,
        }
    }
}

impl From<rimu_core::RenderedMessage> for RenderedBody {
    /// Convert the core's rendering.
    fn from(rendered: rimu_core::RenderedMessage) -> Self {
        Self {
            document: rendered.document,
            has_remote_content: rendered.has_remote_content,
            remote_images: rendered.remote_images,
            trackers: rendered.trackers,
            tracker_names: rendered.tracker_names,
            blocked_trackers: rendered.blocked_trackers.into_iter().map(Into::into).collect(),
            remote: rendered.remote.into(),
            sender: rendered.sender.unwrap_or_default(),
            sender_trust: rendered.sender_trust.into(),
            needs_light_paper: match rendered.dark_mode {
                rimu_core::DarkModeBody::FollowsApp => false,
                rimu_core::DarkModeBody::LightPaper => true,
            },
            is_html: rendered.is_html,
            simplified: rendered.simplified,
            is_self_contained: rendered.is_self_contained,
            only_on_request: rendered.only_on_request,
        }
    }
}

/// An inline image served to the web view through the `rimu-cid:` scheme.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct InlineImage {
    /// MIME type.
    pub mime: String,
    /// The bytes.
    pub data: Vec<u8>,
}

/// A message to send.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DraftInfo {
    /// Sending account.
    pub account_id: i64,
    /// The address of that account to send from (its own or an alias);
    /// `None` for the account's default.
    pub from_address: Option<String>,
    /// `To` addresses.
    pub to: Vec<String>,
    /// `Cc` addresses.
    pub cc: Vec<String>,
    /// `Bcc` addresses.
    pub bcc: Vec<String>,
    /// Subject.
    pub subject: String,
    /// Body in Markdown.
    pub markdown: String,
    /// Id of the message replied to, if any.
    pub in_reply_to: Option<u64>,
    /// Id of the message forwarded, if any: the conversation it belongs to
    /// shows the forward while it waits to be sent.
    #[uniffi(default = None)]
    pub forward_of: Option<u64>,
    /// Files to send along. An inline image has `inline_cid` set and is
    /// referred to as `cid:<id>`: from the Markdown as an image with that
    /// URL, or from the quoted original's HTML.
    pub attachments: Vec<DraftFile>,
    /// The original a forward carries apart from the Markdown; it is sent
    /// after the Markdown, unchanged. `None` for other drafts.
    #[uniffi(default = None)]
    pub quoted: Option<QuotedOriginal>,
    /// Whether the message is sent with the sending account's signature, as
    /// chosen for this message; `None` when no choice was made and the
    /// account's settings decide.
    #[uniffi(default = None)]
    pub adds_signature: Option<bool>,
    /// For sending only: the sender the editor showed when Send was
    /// pressed. The message is queued from that address and with that
    /// signature or not at all ([`crate::RimuError::SenderChanged`]).
    /// `None` queues it from whoever the draft resolves to by then.
    #[uniffi(default = None)]
    pub expected_sender: Option<ShownSender>,
    /// For the editor only: whether the message answered or forwarded is
    /// encrypted mail that opens. Without [`DraftInfo::quoted`] its
    /// original was left out ([`crate::Rimu::encrypted_original`] gives
    /// it); with it, it goes out too, unencrypted unless
    /// [`DraftInfo::encrypt`] is on.
    #[uniffi(default = false)]
    pub answers_encrypted: bool,
    /// Whether the message goes encrypted, and signed, or not at all.
    #[uniffi(default = false)]
    pub encrypt: bool,
    /// For a saved draft: whether its text, subject or files may hold parts
    /// of an encrypted original that nothing tells apart from what the
    /// writer added. The editor asks to check them before it stops
    /// encrypting. Kept only while [`DraftInfo::encrypt`] is on.
    #[uniffi(default = false)]
    pub may_hold_original: bool,
}

/// The sender an editor shows: the address after "From" and the signed mark.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ShownSender {
    /// The sending address, as the account has it.
    pub email: String,
    /// How the mark says the message is signed; `None` without a mark,
    /// which asks for nothing (the account's setting decides).
    pub signing: Option<crate::outgoing_signing::OutgoingSigning>,
}

impl From<ShownSender> for rimu_core::ExpectedSender {
    /// Convert to the core's record.
    fn from(shown: ShownSender) -> Self {
        Self { email: shown.email, signing: shown.signing.map(Into::into) }
    }
}

impl From<rimu_core::OutgoingAttachment> for DraftFile {
    /// Convert a file the core attached, to be sent as it is.
    fn from(file: rimu_core::OutgoingAttachment) -> Self {
        Self {
            filename: file.filename,
            mime: file.mime,
            data: file.data,
            inline_cid: file.inline_cid,
            reduce_file_size: false,
            original: None,
        }
    }
}

/// The original message a forward draft carries along unchanged.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QuotedOriginal {
    /// HTML fragment that follows the user's text in the HTML part: a
    /// "Forwarded message" header block, then the original, already safe to
    /// send. Inline images are referred to as `src="cid:<id>"` with the id
    /// percent-encoded (every byte outside `A-Za-z0-9-._~`).
    pub html: String,
    /// The same content as plain text, for the plain-text part.
    pub text: String,
}

impl From<rimu_model::QuotedOriginal> for QuotedOriginal {
    /// Convert the core's pair.
    fn from(quoted: rimu_model::QuotedOriginal) -> Self {
        Self { html: quoted.html, text: quoted.text }
    }
}

impl From<QuotedOriginal> for rimu_model::QuotedOriginal {
    /// Convert the bridge's pair.
    fn from(quoted: QuotedOriginal) -> Self {
        Self { html: quoted.html, text: quoted.text }
    }
}

/// Which kind of message a quoted original belongs to.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum QuotedKind {
    /// The original of a forward.
    Forwarded,
    /// The original of a reply.
    Replied,
}

impl From<rimu_core::QuotedKind> for QuotedKind {
    /// Convert the core's kind.
    fn from(kind: rimu_core::QuotedKind) -> Self {
        match kind {
            rimu_core::QuotedKind::Forwarded => Self::Forwarded,
            rimu_core::QuotedKind::Replied => Self::Replied,
        }
    }
}

/// A draft's quoted original rendered for display.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QuotedDocument {
    /// A complete, sanitized HTML document; inline images use the
    /// `rimu-cid:` scheme. A reply's original is shown without the quote it
    /// is sent in.
    pub document: String,
    /// True when, in dark appearance, the document must be drawn with the
    /// light colour scheme on a light "paper" card (see
    /// [`RenderedBody::needs_light_paper`]).
    pub needs_light_paper: bool,
    /// Whether this is the original of a forward or of a reply; the app
    /// words its caption by it.
    pub kind: QuotedKind,
    /// Who sent the original message (display name, or address without
    /// one); empty when unknown. The document leaves the header block (a
    /// forward's "Forwarded message" lines, a reply's line saying who wrote
    /// the original) out, so the app draws this itself.
    pub sender: String,
    /// When the original message was sent, Unix seconds, if known.
    pub date: Option<i64>,
}

impl From<rimu_core::QuotedDocument> for QuotedDocument {
    /// Convert the core's rendering.
    fn from(quoted: rimu_core::QuotedDocument) -> Self {
        Self {
            kind: quoted.kind.into(),
            sender: quoted.sender,
            date: quoted.date,
            document: quoted.document,
            needs_light_paper: match quoted.dark_mode {
                rimu_core::DarkModeBody::FollowsApp => false,
                rimu_core::DarkModeBody::LightPaper => true,
            },
        }
    }
}

/// A file attached to a draft.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DraftFile {
    /// File name shown to the recipient.
    pub filename: String,
    /// MIME type.
    pub mime: String,
    /// The file's bytes.
    pub data: Vec<u8>,
    /// Content id for an image shown inside the text; `None` for a regular attachment.
    pub inline_cid: Option<String>,
    /// Whether the image is sent as a smaller copy ("Reduce file size");
    /// the draft keeps the original bytes. The app makes the smaller copy
    /// before it sends; the core only remembers the choice with the draft.
    #[uniffi(default = false)]
    pub reduce_file_size: bool,
    /// For sending only: the file as the user attached it, when the above is
    /// a smaller copy of it. The draft that a message taken back becomes
    /// ([`crate::Rimu::outgoing_to_draft`]) has this one again.
    #[uniffi(default = None)]
    pub original: Option<OriginalFile>,
}

/// A picture as the user attached it, of which a smaller copy is sent.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OriginalFile {
    /// File name.
    pub filename: String,
    /// MIME type.
    pub mime: String,
    /// The file's bytes.
    pub data: Vec<u8>,
}

/// A saved draft in the drafts list.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DraftEntry {
    /// Draft id.
    pub id: i64,
    /// Sending account.
    pub account_id: i64,
    /// `To` addresses.
    pub to: Vec<String>,
    /// Subject.
    pub subject: String,
    /// Start of the body.
    pub preview: String,
    /// When it was last saved, Unix seconds.
    pub updated_at: i64,
    /// The message it replies to, if any.
    pub in_reply_to: Option<u64>,
    /// The conversation of that message: the thread a reply draft belongs to
    /// (quick reply restores it there).
    pub reply_thread_id: Option<i64>,
    /// The message a forward was started from in the reading pane, if any.
    pub forward_of: Option<u64>,
    /// The conversation of that message: the thread such a forward belongs to.
    pub forward_thread_id: Option<i64>,
}

/// Where an outgoing message is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum OutboxStatus {
    /// Waiting to be sent (possibly still undoable).
    Queued,
    /// Being handed to the SMTP server; it can no longer be cancelled or edited.
    Sending,
    /// Sent; being filed in the Sent mailbox.
    Sent,
    /// Refused by the server.
    Failed,
}

/// What was deleted with an account ([`crate::Rimu::remove_account`]).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RemovedAccount {
    /// How many messages were deleted locally.
    pub messages: u64,
    /// The saved drafts that are without an account now, under their ids
    /// ([`crate::Rimu::left_drafts`]).
    pub drafts: Vec<i64>,
    /// The messages in its outbox that were not handed to the server, oldest first.
    pub unsent: Vec<UnsentMessage>,
    /// Those that do not come back, oldest first: the server may have them,
    /// or they could not be read. One the server accepted is not named.
    pub undelivered: Vec<UndeliveredMessage>,
}

/// A message that was not sent when its account was removed.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UnsentMessage {
    /// The entry it had in the outbox.
    pub outbox_id: i64,
    /// The draft without an account it is now ([`crate::Rimu::left_drafts`]).
    pub draft_id: i64,
    /// What it says. The account it names is gone.
    pub draft: DraftInfo,
}

/// A draft without an account ([`crate::Rimu::left_drafts`]).
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LeftDraft {
    /// Its id, which no other draft has.
    pub draft_id: i64,
    /// What it says. It names no account: its account id is 0.
    pub draft: DraftInfo,
}

/// A message of a removed account that may have been sent.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UndeliveredMessage {
    /// The entry it had in the outbox.
    pub outbox_id: i64,
    /// Its subject.
    pub subject: String,
    /// What is known about it, as [`OutboxEntry::error`].
    pub error: String,
}

/// A waiting message that was taken out of the outbox and saved as a draft.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TakenBack {
    /// The saved draft, for [`crate::Rimu::load_draft`].
    pub draft_id: i64,
    /// What was saved, as [`crate::Rimu::load_draft`] gives it.
    pub draft: DraftInfo,
}

/// One outbox entry.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OutboxEntry {
    /// Outbox id.
    pub id: i64,
    /// Sending account.
    pub account_id: i64,
    /// The address it is sent from.
    pub from_address: String,
    /// Subject.
    pub subject: String,
    /// Recipient addresses (To, Cc and Bcc).
    pub recipients: Vec<String>,
    /// Where the message is.
    pub status: OutboxStatus,
    /// Why the last attempt failed, if it did.
    pub error: Option<String>,
    /// How many times sending was attempted and failed.
    pub attempts: u32,
    /// When it was queued, Unix seconds (0 when unknown).
    pub queued_at: i64,
    /// Unix seconds before which it is not sent (the undo-send delay).
    pub not_before: i64,
    /// When the last failed attempt was made, Unix seconds.
    pub last_attempt: Option<i64>,
    /// The start of its text (the thread's "Outgoing message" row, the list row's snippet).
    #[uniffi(default = "")]
    pub preview: String,
    /// Whether it waits for a time the user chose ("Send Later"; that time
    /// is `not_before`) rather than out its undo-send delay. Cleared once it
    /// is being sent, made due with [`crate::Rimu::send_now`] or retried, so
    /// a failed message reads as any other.
    #[uniffi(default = false)]
    pub scheduled: bool,
}

impl From<OutboxItem> for OutboxEntry {
    /// Convert a store outbox entry.
    fn from(item: OutboxItem) -> Self {
        let status = match item.state {
            OutboxState::Queued => OutboxStatus::Queued,
            OutboxState::Sending => OutboxStatus::Sending,
            OutboxState::Sent => OutboxStatus::Sent,
            OutboxState::Failed => OutboxStatus::Failed,
        };
        Self {
            id: item.id.0,
            account_id: item.account.0,
            from_address: item.mail_from,
            subject: item.subject,
            recipients: item.rcpt_to,
            status,
            error: item.last_error,
            attempts: item.attempts,
            queued_at: item.queued_at,
            not_before: item.not_before,
            last_attempt: item.last_attempt,
            preview: item.preview,
            scheduled: item.scheduled,
        }
    }
}

/// A waiting outgoing message as the recipient will get it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OutgoingMessage {
    /// The body as a complete, sanitized HTML document. For a forward or a
    /// reply this is the user's own text only; the original is in
    /// `quoted_document`.
    pub document: String,
    /// `To` recipients, with names.
    pub to: Vec<Person>,
    /// `Cc` recipients, with names.
    pub cc: Vec<Person>,
    /// `Bcc` addresses.
    pub bcc: Vec<String>,
    /// Regular attachments (inline images are part of the body).
    pub attachments: Vec<AttachmentInfo>,
    /// The quoted original of a forward or a reply as a complete, sanitized
    /// HTML document, shown under the body, without its header block;
    /// `None` for other mail.
    #[uniffi(default = None)]
    pub quoted_document: Option<String>,
    /// Whether `quoted_document` is the original of a forward or of a
    /// reply; `None` when there is no quoted original.
    #[uniffi(default = None)]
    pub quoted_kind: Option<QuotedKind>,
    /// True when, in dark appearance, `quoted_document` must be drawn with
    /// the light colour scheme on a light "paper" card.
    #[uniffi(default = false)]
    pub quoted_needs_light_paper: bool,
    /// Who sent the original message (display name, or address without
    /// one); empty when unknown or when there is no quoted original.
    #[uniffi(default = "")]
    pub quoted_sender: String,
    /// When the original message was sent, Unix seconds, if known.
    #[uniffi(default = None)]
    pub quoted_date: Option<i64>,
}

/// The servers of an account.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ServerInfo {
    /// IMAP host.
    pub imap_host: String,
    /// IMAP port, normally 993, or 143 with STARTTLS.
    pub imap_port: u16,
    /// SMTP submission host.
    pub smtp_host: String,
    /// SMTP port: 465 for implicit TLS, otherwise STARTTLS is required.
    pub smtp_port: u16,
    /// How the connection to the IMAP server is encrypted. `None`, for a
    /// caller that knows only the port, means what the port stands for:
    /// STARTTLS on 143, implicit TLS on every other. The core always says it.
    #[uniffi(default = None)]
    pub imap_security: Option<ImapSecurity>,
}

/// How the connection to an IMAP server is encrypted. A server without TLS
/// is never used.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ImapSecurity {
    /// TLS from the first byte, normally on port 993.
    Tls,
    /// TLS after STARTTLS, normally on port 143. Nothing is sent before TLS
    /// is up but the request for it.
    StartTls,
}

impl From<rimu_store::ImapSecurity> for ImapSecurity {
    /// Convert for the bridge.
    fn from(security: rimu_store::ImapSecurity) -> Self {
        match security {
            rimu_store::ImapSecurity::Tls => ImapSecurity::Tls,
            rimu_store::ImapSecurity::StartTls => ImapSecurity::StartTls,
        }
    }
}

impl From<ImapSecurity> for rimu_store::ImapSecurity {
    /// Convert from the bridge.
    fn from(security: ImapSecurity) -> Self {
        match security {
            ImapSecurity::Tls => rimu_store::ImapSecurity::Tls,
            ImapSecurity::StartTls => rimu_store::ImapSecurity::StartTls,
        }
    }
}

impl ServerInfo {
    /// The IMAP server as the core uses it.
    ///
    /// Returns the trimmed host, the port and how the connection is
    /// encrypted, which the port decides when `imap_security` does not say.
    pub(crate) fn imap_server(&self) -> rimu_sync::ImapServer {
        let security = self
            .imap_security
            .map_or_else(|| rimu_store::ImapSecurity::for_port(self.imap_port), rimu_store::ImapSecurity::from);
        rimu_sync::ImapServer { host: self.imap_host.trim().to_string(), port: self.imap_port, security }
    }
}

/// Something that changed in the core while the app was not asking.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum CoreEvent {
    /// Mail arrived or changed in an account's inbox; lists and counts should be read again.
    MailChanged {
        /// The account.
        account_id: i64,
        /// How many of the changes are new messages (for a notification).
        new_messages: u32,
    },
    /// A sync started with [`crate::Rimu::sync`] stored another batch of
    /// mail. The batch is already searchable; lists should be read again.
    SyncProgress {
        /// The account.
        account_id: i64,
        /// The mailbox being downloaded.
        mailbox: String,
        /// Messages stored locally so far, across the account.
        done: u64,
        /// Messages on the server, across the account.
        total: u64,
    },
    /// The live connection starts an attempt to connect: the first, one
    /// after the wait that followed a drop, or one asked for with
    /// `refresh_push`. Sent before every attempt.
    PushConnecting {
        /// The account.
        account_id: i64,
    },
    /// The live connection is up (the first time, or again after a drop) and
    /// the inbox is current. Sent once per connection, also when no mail changed.
    PushConnected {
        /// The account.
        account_id: i64,
    },
    /// The live connection dropped and will be retried.
    PushDisconnected {
        /// The account.
        account_id: i64,
        /// Why it dropped.
        error: String,
        /// Seconds until the next attempt.
        retry_in: u64,
    },
    /// The server refused the password; live updates for the account have stopped.
    PushLoginFailed {
        /// The account.
        account_id: i64,
        /// The server's reason.
        error: String,
    },
    /// The account's rules matched new mail found by the live connection.
    /// Sent after the [`CoreEvent::MailChanged`] of the same sync, or on its
    /// own when the rules ran on mail an earlier sync stored. What the rules
    /// changed shows locally already and is queued for the server: the app
    /// delivers it with [`crate::Rimu::deliver`].
    RulesRan {
        /// The account.
        account_id: i64,
        /// What each rule that matched did, in running order.
        rules: Vec<RuleRun>,
    },
}

/// What one delivery pass did: see [`crate::Rimu::deliver`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DeliverySummary {
    /// Messages sent from the outbox.
    pub sent: u32,
    /// Outgoing messages the server refused.
    pub send_failures: u32,
    /// Queued actions applied on the server.
    pub actions_applied: u32,
    /// Queued actions the server refused (rolled back locally).
    pub actions_rejected: u32,
    /// Why the due mail could not be sent at all (no SMTP server set, no
    /// connection, sign-in refused), or `None`. The mail stays queued with
    /// this error on it, and the actions were applied anyway.
    #[uniffi(default = None)]
    pub send_error: Option<String>,
    /// Undos the user saw done that did not happen after all, one for each
    /// message, told once by a round or a delivery pass that succeeded.
    #[uniffi(default = [])]
    pub lost_undos: Vec<LostUndoInfo>,
}

/// The order of search results.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SearchSort {
    /// Best match first (the default).
    Relevance,
    /// Newest first.
    NewestFirst,
    /// Oldest first.
    OldestFirst,
}

impl From<SearchSort> for rimu_core::SortOrder {
    /// The core's name for the order.
    fn from(sort: SearchSort) -> Self {
        match sort {
            SearchSort::Relevance => Self::Relevance,
            SearchSort::NewestFirst => Self::Date,
            SearchSort::OldestFirst => Self::DateAscending,
        }
    }
}

/// How many messages are kept on this device, without their size on disk.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct MessageCounts {
    /// Messages stored.
    pub messages: u64,
    /// Stored messages still waiting for the search index.
    pub unindexed: u64,
}

/// How much mail is kept on this device.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct StorageStats {
    /// Messages stored.
    pub messages: u64,
    /// Stored messages still waiting for the search index.
    pub unindexed: u64,
    /// Bytes on disk of the message store and the search index together,
    /// minus the cached sender logo images kept in the same database.
    pub bytes: u64,
}

/// What one step of background embedding (for search by meaning) did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct EmbedProgress {
    /// Messages embedded by this step.
    pub embedded: u64,
    /// Indexed messages still waiting to be embedded.
    pub remaining: u64,
    /// Messages in the search index, embedded or not.
    pub indexed: u64,
}

/// What one sync round did.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SyncSummary {
    /// Messages sent from the outbox.
    pub sent: u32,
    /// Outgoing messages the server refused.
    pub send_failures: u32,
    /// New messages downloaded.
    pub new_messages: u32,
    /// Queued actions applied on the server.
    pub actions_applied: u32,
    /// Queued actions the server refused (rolled back).
    pub actions_rejected: u32,
    /// Messages added to the search index.
    pub indexed: u32,
    /// What the account's rules did with the new mail in the Inbox: one
    /// entry per rule that matched, in running order. Their actions went to
    /// the server during the round.
    #[uniffi(default = [])]
    pub rules: Vec<RuleRun>,
    /// Why the due mail could not be sent at all (no SMTP server set, no
    /// connection, sign-in refused), or `None`. The mail stays queued with
    /// this error on it, and the rest of the round ran anyway.
    #[uniffi(default = None)]
    pub send_error: Option<String>,
    /// The outbox ids of sent messages that still wait for their copy in the
    /// Sent mailbox because their stored file cannot be read. Every round
    /// names them again.
    #[uniffi(default = [])]
    pub sent_copies_unreadable: Vec<i64>,
    /// The mailboxes in which a move left a second copy of a message, one
    /// for each message, told once. The copies stay there: the server did not
    /// say which ones the moves made.
    #[uniffi(default = [])]
    pub copies_left: Vec<i64>,
    /// Undos the user saw done that did not happen after all, one for each
    /// message, told once by a round or a delivery pass that succeeded.
    #[uniffi(default = [])]
    pub lost_undos: Vec<LostUndoInfo>,
}

/// A sender whose new Inbox mail goes to Junk without a notification.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BlockedSenderInfo {
    /// The address (`rimu_model::mailbox_as_kept`).
    pub address: String,
    /// When it was blocked, Unix seconds; pass it to
    /// [`crate::Rimu::restore_blocked_sender`] to undo an unblock.
    pub added_at: i64,
}

impl From<rimu_store::BlockedSender> for BlockedSenderInfo {
    /// Carry a stored blocked sender across the bridge.
    ///
    /// Input: the store's entry. Returns the record with the same address and time.
    fn from(sender: rimu_store::BlockedSender) -> Self {
        Self { address: sender.email, added_at: sender.added_at }
    }
}

/// How a message lets the user unsubscribe. The one-click link and the
/// subject and body of an unsubscribe message stay in the core, which
/// reads them again from the message when asked to act.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum UnsubscribeMethod {
    /// A one-click request ([`crate::Rimu::unsubscribe_one_click`]).
    OneClick {
        /// The host the request goes to, lower-case.
        host: String,
    },
    /// A message to this address ([`crate::Rimu::unsubscribe_email`]).
    Email {
        /// The recipient.
        address: String,
    },
    /// A web page to open in the browser.
    WebPage {
        /// The page, an `https:` URL with a host name.
        url: String,
        /// Its host, lower-case.
        host: String,
    },
}

impl From<rimu_core::UnsubscribeMethod> for UnsubscribeMethod {
    /// Carry the core's method across the bridge, leaving out the one-click
    /// URL and the message's subject and body.
    ///
    /// Input: the core's method. Returns the bridge's.
    fn from(method: rimu_core::UnsubscribeMethod) -> Self {
        match method {
            rimu_core::UnsubscribeMethod::OneClick { url: _, host } => Self::OneClick { host },
            rimu_core::UnsubscribeMethod::Email { address, subject: _, body: _ } => Self::Email { address },
            rimu_core::UnsubscribeMethod::WebPage { url, host } => Self::WebPage { url, host },
        }
    }
}

/// What unsubscribing from a message's sender would do.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UnsubscribeOffer {
    /// The sender's address (`rimu_model::mailbox_as_kept`).
    pub sender: String,
    /// The user's address the message was sent to, or the account's
    /// default; an unsubscribe message is sent from it.
    pub own_address: String,
    /// The method to use.
    pub method: UnsubscribeMethod,
    /// Whether the account's mail provider confirmed the message is from
    /// `sender`; when false the app warns before it acts.
    pub sender_verified: bool,
}

impl From<rimu_core::UnsubscribeOffer> for UnsubscribeOffer {
    /// Carry the core's offer across the bridge.
    ///
    /// Input: the core's offer. Returns the record.
    fn from(offer: rimu_core::UnsubscribeOffer) -> Self {
        Self {
            sender: offer.sender,
            own_address: offer.own_address,
            method: offer.method.into(),
            sender_verified: offer.sender_verified,
        }
    }
}
