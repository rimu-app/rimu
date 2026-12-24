//! Value types returned and accepted by the store.

use rimu_model::DocId;

use crate::error::{Result, StoreError};
use crate::imap_security::ImapSecurity;

/// Row id of an account.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct AccountId(pub i64);

/// Row id of a mailbox (an IMAP folder or Gmail label).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct MailboxId(pub i64);

/// Row id of a conversation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ThreadId(pub i64);

/// The special purpose of a mailbox, from IMAP SPECIAL-USE or its name.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum MailboxRole {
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
}

impl MailboxRole {
    /// Every role, for iteration in tests and UI lists.
    pub const ALL: [MailboxRole; 7] = [
        MailboxRole::Inbox,
        MailboxRole::Sent,
        MailboxRole::Drafts,
        MailboxRole::Trash,
        MailboxRole::Junk,
        MailboxRole::Archive,
        MailboxRole::All,
    ];

    /// The role's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            MailboxRole::Inbox => "inbox",
            MailboxRole::Sent => "sent",
            MailboxRole::Drafts => "drafts",
            MailboxRole::Trash => "trash",
            MailboxRole::Junk => "junk",
            MailboxRole::Archive => "archive",
            MailboxRole::All => "all",
        }
    }

    /// The role people mean by a folder name, whatever the server calls the
    /// folder with that role.
    ///
    /// Input: the name as typed, in any case. Returns `None` for a name that
    /// stands for no role; the input is arbitrary user text, so the final arm
    /// is a deliberate fallback for an open domain.
    pub fn named(name: &str) -> Option<Self> {
        match name.trim().to_lowercase().as_str() {
            "inbox" => Some(MailboxRole::Inbox),
            "sent" | "sent mail" | "sent items" | "sent messages" => Some(MailboxRole::Sent),
            "drafts" | "draft" => Some(MailboxRole::Drafts),
            "trash" | "bin" | "deleted" | "deleted items" | "deleted messages" => Some(MailboxRole::Trash),
            "junk" | "spam" | "junk email" | "junk e-mail" | "junk mail" | "bulk mail" => Some(MailboxRole::Junk),
            "archive" | "archives" | "archived" => Some(MailboxRole::Archive),
            "all" | "all mail" => Some(MailboxRole::All),
            _ => None,
        }
    }

    /// Parse a stored role name.
    ///
    /// Input: the database text. Returns the role, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        MailboxRole::ALL
            .into_iter()
            .find(|role| role.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("mailbox role {text:?}")))
    }
}

/// IMAP flags of one copy of a message, as a bit set: the system flags and
/// the forwarded keyword.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub struct Flags(pub u32);

impl Flags {
    /// `\Seen`: the message has been read.
    pub const SEEN: Flags = Flags(1);
    /// `\Flagged`: the message is starred.
    pub const FLAGGED: Flags = Flags(1 << 1);
    /// `\Answered`: the message has been replied to.
    pub const ANSWERED: Flags = Flags(1 << 2);
    /// `\Draft`: the message is a draft.
    pub const DRAFT: Flags = Flags(1 << 3);
    /// `\Deleted`: the message is marked for removal.
    pub const DELETED: Flags = Flags(1 << 4);
    /// `$Forwarded` (a keyword, RFC 5788): the message has been forwarded.
    pub const FORWARDED: Flags = Flags(1 << 5);

    /// Whether every bit of `other` is set in `self`.
    pub fn contains(self, other: Flags) -> bool {
        self.0 & other.0 == other.0
    }

    /// The union of two flag sets.
    pub fn with(self, other: Flags) -> Flags {
        Flags(self.0 | other.0)
    }

    /// `self` with the bits of `other` cleared.
    pub fn without(self, other: Flags) -> Flags {
        Flags(self.0 & !other.0)
    }
}

/// How an account signs in to its servers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub enum AuthKind {
    /// A password or app password.
    #[default]
    Password,
    /// Google OAuth: a refresh token is exchanged for access tokens.
    Google,
    /// Microsoft OAuth (Outlook.com and Microsoft 365): a refresh token is
    /// exchanged for access tokens.
    Microsoft,
}

impl AuthKind {
    /// Every kind, for iteration in tests.
    pub const ALL: [AuthKind; 3] = [AuthKind::Password, AuthKind::Google, AuthKind::Microsoft];

    /// The kind's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            AuthKind::Password => "password",
            AuthKind::Google => "google",
            AuthKind::Microsoft => "microsoft",
        }
    }

    /// Parse a stored kind name.
    ///
    /// Input: the database text. Returns the kind, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        AuthKind::ALL
            .into_iter()
            .find(|kind| kind.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("account auth kind {text:?}")))
    }
}

/// An account row.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Account {
    /// Row id.
    pub id: AccountId,
    /// The account's e-mail address; also its name in `account:` searches.
    pub email: String,
    /// The name written into the From header of sent mail; empty for none.
    pub display_name: String,
    /// The name the app shows for the account; empty for none (see [`Account::shown_name`]).
    pub label: String,
    /// IMAP server host and port, once configured. The password is never
    /// stored here; it lives in the system keychain.
    pub imap: Option<(String, u16)>,
    /// How the connection to the IMAP server is encrypted.
    pub imap_security: ImapSecurity,
    /// SMTP server host and port, once configured.
    pub smtp: Option<(String, u16)>,
    /// Signature in Markdown, offered when composing; empty for none.
    pub signature: String,
    /// Which mail gets the signature, and where it goes.
    pub signature_options: SignatureOptions,
    /// How the account signs in.
    pub auth: AuthKind,
    /// The name it signs in with when that differs from the address.
    pub username: Option<String>,
}

/// A kind of mail the user writes, as far as the signature is concerned.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MailKind {
    /// A new message.
    New,
    /// A reply (to the sender or to everyone).
    Reply,
    /// A forward.
    Forward,
}

impl MailKind {
    /// Every kind.
    pub const ALL: [MailKind; 3] = [MailKind::New, MailKind::Reply, MailKind::Forward];
}

/// Where the signature goes in a reply or forward.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum SignaturePlacement {
    /// Right after the user's text, above the quoted or forwarded mail.
    #[default]
    AfterText,
    /// At the very end, after the quoted or forwarded mail.
    AtEnd,
}

/// An account's choices for its signature.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SignatureOptions {
    /// Whether new mail gets the signature.
    pub on_new: bool,
    /// Whether replies get it.
    pub on_replies: bool,
    /// Whether forwards get it.
    pub on_forwards: bool,
    /// Where it goes in a reply or forward.
    pub placement: SignaturePlacement,
}

impl Default for SignatureOptions {
    /// Every kind of mail is signed, right after the user's text.
    fn default() -> Self {
        Self { on_new: true, on_replies: true, on_forwards: true, placement: SignaturePlacement::AfterText }
    }
}

impl SignatureOptions {
    /// Whether a kind of mail gets the signature.
    ///
    /// Input: the kind. Returns the matching switch.
    pub fn signs(&self, kind: MailKind) -> bool {
        match kind {
            MailKind::New => self.on_new,
            MailKind::Reply => self.on_replies,
            MailKind::Forward => self.on_forwards,
        }
    }
}

impl Account {
    /// The name to sign in with on the IMAP and SMTP servers: the configured
    /// user name, or the e-mail address when none is set.
    pub fn login_name(&self) -> &str {
        self.username.as_deref().unwrap_or(&self.email)
    }

    /// The name the app shows for the account: its label, else its display
    /// name, else its e-mail address.
    pub fn shown_name(&self) -> &str {
        [&self.label, &self.display_name].into_iter().find(|name| !name.is_empty()).unwrap_or(&self.email)
    }

    /// Whether the account's folders are Gmail labels, from what the store
    /// knows (no network).
    ///
    /// Returns true for Google sign-in, and for a password account whose
    /// IMAP host is `gmail.com` or `googlemail.com` or a host under either
    /// ([`crate::is_gmail_host`]: `imap.notgmail.com` is not); an account
    /// that signs in with Microsoft has folders.
    pub fn uses_labels(&self) -> bool {
        let gmail_host = self.imap.as_ref().is_some_and(|(host, _)| crate::is_gmail_host(host));
        match self.auth {
            AuthKind::Google => true,
            AuthKind::Password => gmail_host,
            AuthKind::Microsoft => false,
        }
    }
}

/// A mailbox row with its sync cursor.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mailbox {
    /// Row id.
    pub id: MailboxId,
    /// Owning account.
    pub account: AccountId,
    /// Full server-side name, e.g. `INBOX` or `Work/Receipts`.
    pub name: String,
    /// Special purpose, if any.
    pub role: Option<MailboxRole>,
    /// IMAP UIDVALIDITY seen at the last sync.
    pub uidvalidity: Option<u32>,
    /// IMAP UIDNEXT seen at the last sync.
    pub uidnext: Option<u32>,
    /// IMAP HIGHESTMODSEQ seen at the last sync.
    pub highestmodseq: Option<u64>,
    /// The hierarchy delimiter the server's LIST gave the mailbox (`/` or
    /// `.`); `None` until a sync listed it, and for a server without
    /// hierarchy.
    pub delimiter: Option<char>,
}

/// The sync position of a mailbox, saved after each sync step.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct SyncCursor {
    /// IMAP UIDVALIDITY.
    pub uidvalidity: Option<u32>,
    /// IMAP UIDNEXT.
    pub uidnext: Option<u32>,
    /// IMAP HIGHESTMODSEQ.
    pub highestmodseq: Option<u64>,
}

/// Where a downloaded message sits on the server.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Location {
    /// The mailbox holding this copy.
    pub mailbox: MailboxId,
    /// IMAP UID of the copy within the mailbox.
    pub uid: u32,
    /// Flags of the copy.
    pub flags: Flags,
    /// IMAP MODSEQ of the copy, if the server reports it.
    pub modseq: Option<u64>,
}

/// What the store knows of one server copy, to tell whether a UID still
/// names it ([`crate::Store::copy_identities`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CopyIdentity {
    /// The copy's UID.
    pub uid: u32,
    /// The message's size in bytes, as downloaded.
    pub size: u64,
    /// The message's `Message-ID` as stored: without angle brackets, or
    /// synthetic (`shide-<hash>@synthetic`) for a message that has none.
    pub message_id: String,
    /// The message's `X-GM-MSGID`, when known.
    pub gmail_id: Option<u64>,
    /// Whether a queued action names this UID.
    pub acted_on: bool,
}

/// Result of [`crate::Store::ingest`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ingested {
    /// Id of the message, new or existing.
    pub doc_id: DocId,
    /// Conversation the message belongs to.
    pub thread: ThreadId,
    /// True when the message was not in the store before, so it needs
    /// indexing; false when only a new copy was recorded.
    pub is_new: bool,
}

/// One row of a message list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MessageSummary {
    /// Message id.
    pub doc_id: DocId,
    /// Conversation id.
    pub thread: ThreadId,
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
    /// Flags of the listed copy (for thread lists: of any one copy).
    pub flags: Flags,
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every role is found by its stored name; other words for one too, and a
    /// folder's own name stands for none.
    #[test]
    fn roles_are_found_by_the_names_people_use() {
        for role in MailboxRole::ALL {
            assert_eq!(MailboxRole::named(role.as_str()), Some(role));
        }
        for (name, role) in
            [("Spam", MailboxRole::Junk), ("Junk Email", MailboxRole::Junk), (" bin ", MailboxRole::Trash)]
        {
            assert_eq!(MailboxRole::named(name), Some(role), "{name}");
        }
        for name in ["", "Projects", "spam reports", "[Gmail]/Spam"] {
            assert_eq!(MailboxRole::named(name), None, "{name}");
        }
    }

    #[test]
    fn every_auth_kind_round_trips() {
        for kind in AuthKind::ALL {
            assert_eq!(AuthKind::parse(kind.as_str()).unwrap(), kind);
        }
        assert!(AuthKind::parse("nope").is_err());
    }

    /// Every sign-in kind decides whether the folders are Gmail labels, with
    /// the IMAP host deciding for a password account.
    #[test]
    fn every_auth_kind_says_whether_folders_are_labels() {
        let account = |auth: AuthKind, host: Option<&str>| Account {
            id: AccountId(1),
            email: "me@example.com".into(),
            display_name: String::new(),
            label: String::new(),
            imap: host.map(|host| (host.to_string(), 993)),
            imap_security: ImapSecurity::Tls,
            smtp: None,
            signature: String::new(),
            signature_options: SignatureOptions::default(),
            auth,
            username: None,
        };
        for auth in AuthKind::ALL {
            let expected = match auth {
                AuthKind::Password => [false, false, true, true],
                AuthKind::Google => [true, true, true, true],
                AuthKind::Microsoft => [false, false, false, false],
            };
            let hosts = [None, Some("imap.example.com"), Some("IMAP.Gmail.com"), Some("imap.googlemail.com")];
            let found: Vec<bool> = hosts.iter().map(|host| account(auth, *host).uses_labels()).collect();
            assert_eq!(found, expected, "{auth:?}");
        }
        // A password account is Gmail only on Gmail's own hosts, not on one
        // whose name merely ends in the same letters.
        for host in ["imap.gmail.com", "gmail.com", "IMAP.GMAIL.COM.", "imap.googlemail.com"] {
            assert!(account(AuthKind::Password, Some(host)).uses_labels(), "{host}");
        }
        for host in
            ["notgmail.com", "imap.notgmail.com", "gmail.com.evil.example", "imap.gmail.com.evil.example", "mygmail.co"]
        {
            assert!(!account(AuthKind::Password, Some(host)).uses_labels(), "{host}");
        }
    }

    #[test]
    fn every_role_round_trips() {
        for role in MailboxRole::ALL {
            assert_eq!(MailboxRole::parse(role.as_str()).unwrap(), role);
        }
        assert!(MailboxRole::parse("nope").is_err());
    }

    #[test]
    fn flag_set_operations() {
        let f = Flags::SEEN.with(Flags::FLAGGED);
        assert!(f.contains(Flags::SEEN) && f.contains(Flags::FLAGGED));
        assert!(!f.contains(Flags::DRAFT));
        assert_eq!(f.without(Flags::SEEN), Flags::FLAGGED);
        assert!(!Flags::default().contains(Flags::SEEN));
    }
}
