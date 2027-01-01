//! What a backup holds: the data that exists only in this Mac's database.
//!
//! These types are the text part of a backup file (see `format.rs`), so
//! their field names are part of the format. A field may be added at any
//! time: an older file reads with its default. Renaming or removing one, or
//! changing what it means, needs a new format version and a step in
//! `format::STEPS`. Names of closed sets (a rule's action, a mailbox's role)
//! are kept as the words the database stores and parsed when they are put
//! back, so a word a newer build wrote costs that item and not the file.
//!
//! Row ids mean nothing outside the database they come from. Accounts are
//! named by address, folders by their server name and role, messages by
//! `Message-ID`, and files by the hash of their bytes.

use serde::{Deserialize, Serialize};

/// Everything a backup holds, apart from the bytes of the files.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct LocalData {
    /// The accounts, each with what belongs to it.
    pub accounts: Vec<AccountData>,
    /// The drafts without an account, in the order they were made. They have
    /// no `Message-ID`, sender or copies.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub left_drafts: Vec<DraftData>,
    /// The templates.
    pub templates: Vec<TemplateData>,
    /// The saved searches, in the order they are listed.
    pub saved_searches: Vec<SavedSearchData>,
    /// The blocked senders.
    pub blocked_senders: Vec<SenderData>,
    /// The senders whose remote content always loads.
    pub trusted_senders: Vec<SenderData>,
    /// The senders the user unsubscribed from.
    pub unsubscribe_requests: Vec<SenderData>,
    /// The user's settings kept in the database (`snapshot::USER_SETTINGS`).
    pub settings: Vec<SettingData>,
    /// The OpenPGP public keys the user added from files.
    pub pgp_keys: Vec<PgpKeyData>,
}

/// An account and what belongs to it. Never a password or a token.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct AccountData {
    /// Its row id, kept only when a damaged database is replaced: the app's
    /// own settings name accounts by it.
    pub id: i64,
    /// Its address.
    pub email: String,
    /// The name recipients see.
    pub display_name: String,
    /// The user's name for the account.
    pub label: String,
    /// The login name when it is not the address.
    pub username: Option<String>,
    /// How it signs in, as stored.
    pub auth: String,
    /// The IMAP server.
    pub imap: Option<ServerData>,
    /// How the connection to it is encrypted, as stored; TLS from the first
    /// byte when missing.
    pub imap_security: Option<String>,
    /// The SMTP server.
    pub smtp: Option<ServerData>,
    /// The signature, as Markdown.
    pub signature: String,
    /// Whether new mail is signed with it.
    pub signature_on_new: bool,
    /// Whether replies are.
    pub signature_on_replies: bool,
    /// Whether forwards are.
    pub signature_on_forwards: bool,
    /// Whether it goes after the quoted original.
    pub signature_at_end: bool,
    /// The alias new mail is sent from, when not the address itself.
    pub default_from: Option<String>,
    /// How outgoing mail is signed (S/MIME, PGP), as stored.
    pub sign_outgoing: Option<String>,
    /// Its other sender addresses.
    pub aliases: Vec<AliasData>,
    /// Its folders and labels, so rules can name them before the first sync.
    pub mailboxes: Vec<MailboxData>,
    /// Its rules, in the order they run.
    pub rules: Vec<RuleData>,
    /// Its snoozed conversations.
    pub snoozes: Vec<SnoozeData>,
    /// The user's answers to invitations.
    pub invite_answers: Vec<InviteAnswerData>,
    /// Its drafts.
    pub drafts: Vec<DraftData>,
    /// Its outbox.
    pub outbox: Vec<OutboxData>,
}

/// A mail server.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct ServerData {
    /// Its host name.
    pub host: String,
    /// Its port.
    pub port: u16,
}

/// A sender address of an account besides its own.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct AliasData {
    /// The address.
    pub email: String,
    /// The name recipients see.
    pub display_name: String,
}

/// A folder or label.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct MailboxData {
    /// Its name as the server lists it.
    pub name: String,
    /// Its role, as stored.
    pub role: Option<String>,
    /// The server's hierarchy delimiter.
    pub delimiter: Option<String>,
}

/// A mail rule.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct RuleData {
    /// Its permanent key, as that of a draft.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub key: String,
    /// The random value that changes with its conditions and actions: two of
    /// one key and one revision have the same. Empty where it is not known.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub revision: String,
    /// Whether some of its parts may be missing here, as a damaged database
    /// did not give them all up. Then it is put back switched off.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub is_partial: bool,
    /// Its name.
    pub name: String,
    /// Whether it runs.
    pub enabled: bool,
    /// Whether all conditions must match or any, as stored.
    pub match_mode: String,
    /// Its conditions, in order.
    pub conditions: Vec<RuleConditionData>,
    /// Its actions, in order.
    pub actions: Vec<RuleActionData>,
}

/// A condition of a rule, its words as stored.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct RuleConditionData {
    /// The part of the message.
    pub field: String,
    /// The test.
    pub test: String,
    /// What to look for.
    pub text: String,
}

/// An action of a rule.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct RuleActionData {
    /// Its kind, as stored.
    pub kind: String,
    /// The folder or label it names; `None` for a kind without one and for a
    /// folder that was gone already.
    pub mailbox: Option<MailboxData>,
}

/// A snoozed conversation, or one that came back and is not opened yet.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SnoozeData {
    /// Its permanent key, as that of a draft.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub key: String,
    /// When it comes back, Unix seconds.
    pub until: i64,
    /// When it came back, Unix seconds.
    pub returned_at: Option<i64>,
    /// The `Message-ID`s of its messages, newest first
    /// (`snapshot::SNOOZE_MESSAGES` of them at most).
    pub messages: Vec<String>,
}

/// The user's answer to an invitation.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct InviteAnswerData {
    /// The event's `UID`.
    pub uid: String,
    /// The `RECURRENCE-ID` of one instance; empty for the whole event.
    pub recurrence_id: String,
    /// The `SEQUENCE` that was answered.
    pub sequence: i64,
    /// The answer, as stored.
    pub answer: i64,
    /// When it was given, Unix seconds.
    pub answered_at: i64,
}

/// A draft.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct DraftData {
    /// Its permanent key, which it has in an account and without one; empty
    /// in a backup from before there were any. A draft made from a chosen
    /// file gets another one.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub key: String,
    /// Its `Message-ID`.
    pub message_id: Option<String>,
    /// The address it is sent from, when not the account's default.
    pub from: Option<String>,
    /// To recipients.
    pub to: Vec<String>,
    /// Cc recipients.
    pub cc: Vec<String>,
    /// Bcc recipients.
    pub bcc: Vec<String>,
    /// The subject.
    pub subject: String,
    /// The text, as Markdown.
    pub markdown: String,
    /// The quoted original, HTML part.
    pub quoted_html: Option<String>,
    /// The quoted original, text part.
    pub quoted_text: Option<String>,
    /// The user's choice to add the signature, if made.
    pub adds_signature: Option<bool>,
    /// Whether it goes encrypted.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub encrypts: bool,
    /// Whether it may hold parts of an encrypted original
    /// ([`crate::DraftContent::may_hold_original`]).
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub may_hold_original: bool,
    /// The `Message-ID` it answers.
    pub reply_to: Option<String>,
    /// The `Message-ID` it forwards.
    pub forward_of: Option<String>,
    /// When it was last saved, Unix seconds.
    pub updated_at: i64,
    /// Whether it has changes the server did not get.
    pub dirty: bool,
    /// The copies on the server that are its own, oldest first.
    pub copies: Vec<DraftCopyData>,
    /// Its attachments, in order.
    pub attachments: Vec<AttachmentData>,
    /// Whether they are from the list in the draft's own row, and so certain
    /// when the table of the files could not be read whole. Only in what a
    /// recovery salvaged (`LocalData::forget_file_lists`).
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub has_file_list: bool,
}

/// A copy of a draft that Rimu itself put on the server.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct DraftCopyData {
    /// The content hash of the copy, hex.
    pub hash: String,
    /// When it was put there, Unix seconds.
    pub added_at: i64,
}

/// A file of a draft.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct AttachmentData {
    /// Its name.
    pub filename: String,
    /// Its media type.
    pub mime: String,
    /// Its content id when it is shown inside the text.
    pub inline_cid: Option<String>,
    /// Whether it is to be made smaller when sent.
    pub reduce_file_size: bool,
    /// The hash of its bytes, hex.
    pub file: String,
}

impl AttachmentData {
    /// Whether two records are of one file at one place in the text. A draft
    /// may have several that are the same.
    pub(super) fn is_same_file(&self, other: &Self) -> bool {
        (&self.file, &self.filename, &self.inline_cid) == (&other.file, &other.filename, &other.inline_cid)
    }
}

/// A message in the outbox. Put back, it is held: it may have been sent.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct OutboxData {
    /// Its permanent key, as that of a draft.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub key: String,
    /// The hash of the complete raw message, hex.
    pub file: String,
    /// The envelope sender.
    pub mail_from: String,
    /// The envelope recipients.
    pub rcpt_to: Vec<String>,
    /// The subject.
    pub subject: String,
    /// The state it was in, as stored.
    pub state: String,
    /// Why the last attempt failed.
    pub last_error: Option<String>,
    /// Whether the server may have it without having said so
    /// ([`crate::OutboxItem::delivery_doubt`]).
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub in_doubt: bool,
    /// How many times sending was tried.
    pub attempts: i64,
    /// When it was queued, Unix seconds.
    pub queued_at: i64,
    /// The `Message-ID` that puts it in a conversation.
    pub thread_anchor: Option<String>,
    /// The start of its text.
    pub preview: String,
    /// Whether its date is set when it is sent.
    pub date_on_send: bool,
    /// How it is still to be signed, as stored.
    pub sign: Option<String>,
    /// How it was signed when it was handed to the server, as stored.
    pub signed_as: Option<String>,
    /// How it is encrypted when it goes, as stored; none for a readable one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub encrypt: Option<String>,
    /// The signature text after its quoted original.
    pub footer: Option<String>,
    /// Its files as the user attached them, where it does not say so itself.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub files: Vec<OutboxFileData>,
}

/// A file of a message in the outbox as the user attached it.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct OutboxFileData {
    /// The content id of a picture that the text of the message shows.
    pub inline_cid: Option<String>,
    /// The place of any other among the regular attachments, from 0.
    pub place: i64,
    /// Its name.
    pub filename: String,
    /// Its media type.
    pub mime: String,
    /// Whether it was to be made smaller when sent.
    pub reduce_file_size: bool,
    /// The hash of its bytes, hex; `None` when the message has the same.
    pub file: Option<String>,
}

/// A template.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct TemplateData {
    /// Its name.
    pub name: String,
    /// The subject.
    pub subject: String,
    /// The text, as Markdown.
    pub markdown: String,
    /// Its files, in order.
    pub files: Vec<TemplateFileData>,
    /// Its random key, which never changes: a recovery knows the template
    /// again by it, whatever became of its name, text and files. Empty in
    /// files of an earlier version.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub key: String,
    /// Whether its files are from the list in its own row, as
    /// [`DraftData::has_file_list`].
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub has_file_list: bool,
}

/// A file of a template.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct TemplateFileData {
    /// Its name.
    pub filename: String,
    /// Its media type.
    pub mime: String,
    /// The hash of its bytes, hex; or, when they could not be read, a mark
    /// in place of the hash nobody knows ([`TemplateFileData::missing`]).
    pub file: String,
    /// The random key the store has it under, which never names other bytes:
    /// a recovery finds a missing file by it in an older backup. Empty in
    /// files of an earlier version.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub key: String,
}

/// How the mark of a template's file whose bytes could not be read starts.
const MISSING_MARK: &str = "missing:";

impl TemplateFileData {
    /// The mark of a file whose bytes could not be read.
    ///
    /// Input: the row of the file, so that no two have the same. Returns
    /// what stands in place of the hash: no file of a backup has that name,
    /// so this one is counted as missing.
    pub(crate) fn missing(row: i64) -> String {
        format!("{MISSING_MARK}{row}")
    }

    /// Whether the bytes could not be read when the backup was made.
    ///
    /// Returns true when the file has a well-formed mark instead of a hash.
    pub(crate) fn is_missing(&self) -> bool {
        self.file.strip_prefix(MISSING_MARK).is_some_and(|row| row.parse::<i64>().is_ok())
    }
}

/// A saved search.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SavedSearchData {
    /// Its name.
    pub name: String,
    /// The query.
    pub query: String,
    /// The order of its results, as stored.
    pub sort: String,
}

/// A sender on one of the global lists.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SenderData {
    /// The address.
    pub email: String,
    /// When it was listed, Unix seconds.
    pub added_at: i64,
}

/// A setting of the user's.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SettingData {
    /// Its name.
    pub name: String,
    /// Its value.
    pub value: String,
}

/// An OpenPGP public key the user added from a file.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PgpKeyData {
    /// The key, binary, as hex.
    pub key: String,
    /// The fingerprint, upper-case hex. Trusted only in Rimu's own backups.
    pub fingerprint: String,
    /// Its key ids. Trusted only in Rimu's own backups.
    pub key_ids: Vec<String>,
    /// The addresses it was added for.
    pub emails: Vec<String>,
    /// When it was first seen, Unix seconds.
    pub first_seen: i64,
}

impl PgpKeyData {
    /// The key's bytes, or `None` when they are not written as hex.
    pub fn key_bytes(&self) -> Option<Vec<u8>> {
        super::hex::decode(&self.key)
    }
}

impl LocalData {
    /// Whether there is nothing worth a backup.
    ///
    /// Returns true when every list is empty.
    pub fn is_empty(&self) -> bool {
        *self == LocalData::default()
    }

    /// Every draft: those of the accounts, then those without one.
    pub(crate) fn all_drafts(&self) -> impl Iterator<Item = &DraftData> {
        self.accounts.iter().flat_map(|account| &account.drafts).chain(&self.left_drafts)
    }

    /// Every draft, in an account or without one, to change it.
    pub fn all_drafts_mut(&mut self) -> impl Iterator<Item = &mut DraftData> {
        self.accounts.iter_mut().flat_map(|account| &mut account.drafts).chain(&mut self.left_drafts)
    }

    /// Keep drafts of an account that is not put back, without one.
    ///
    /// Input: the drafts. What belongs to a copy on a server and to the
    /// sender's address is left out.
    pub(super) fn leave_drafts(&mut self, drafts: Vec<DraftData>) {
        self.left_drafts.extend(drafts.into_iter().map(|draft| DraftData {
            message_id: None,
            from: None,
            copies: Vec::new(),
            ..draft
        }));
    }

    /// Bring every `Message-ID` into the form the store keeps
    /// ([`rimu_model::message_id_as_kept`]).
    ///
    /// An earlier version may have written the backup, or the database a
    /// recovery read. The ids are compared with those of stored and of newly
    /// downloaded mail.
    pub(super) fn keep_message_ids(&mut self) {
        let keep = |id: &mut String| *id = rimu_model::message_id_as_kept(id);
        for account in &mut self.accounts {
            account.snoozes.iter_mut().flat_map(|snooze| &mut snooze.messages).for_each(keep);
            account.outbox.iter_mut().flat_map(|message| &mut message.thread_anchor).for_each(keep);
        }
        for draft in self.all_drafts_mut() {
            [&mut draft.message_id, &mut draft.reply_to, &mut draft.forward_of].into_iter().flatten().for_each(keep);
        }
    }

    /// Forget which files are from a list in the row of what has them. A backup
    /// does not say it: only a recovery asks, of what it salvaged itself.
    pub(super) fn forget_file_lists(&mut self) {
        self.all_drafts_mut().for_each(|draft| draft.has_file_list = false);
        self.templates.iter_mut().for_each(|template| template.has_file_list = false);
    }

    /// The hashes of the files the data refers to, each once, in the order
    /// they are first named.
    ///
    /// Returns them as hex.
    pub(crate) fn file_hashes(&self) -> Vec<&str> {
        let mut seen = std::collections::HashSet::new();
        self.named_files().into_iter().map(|file| file.hash).filter(|hash| seen.insert(*hash)).collect()
    }

    /// Every use of a file in the data, with what the user knows it by:
    /// those of drafts, of the outbox and of templates.
    ///
    /// Returns a file once for each draft, message or template that has it,
    /// and as often as that one has it.
    pub(crate) fn named_files(&self) -> Vec<NamedFile<'_>> {
        let drafts = self.all_drafts();
        let attachments = drafts.flat_map(|draft| {
            let owner = &*draft.subject;
            draft.attachments.iter().map(move |file| NamedFile { hash: &file.file, name: &file.filename, owner })
        });
        let outbox = self.accounts.iter().flat_map(|account| &account.outbox);
        let outbox = outbox.flat_map(|message| {
            let owner = &*message.subject;
            let attached = message
                .files
                .iter()
                .filter_map(move |file| Some(NamedFile { hash: file.file.as_deref()?, name: &file.filename, owner }));
            std::iter::once(NamedFile { hash: &message.file, name: owner, owner: "" }).chain(attached)
        });
        let templates = self.templates.iter().flat_map(|template| {
            let owner = &*template.name;
            template.files.iter().map(move |file| NamedFile { hash: &file.file, name: &file.filename, owner })
        });
        attachments.chain(outbox).chain(templates).collect()
    }
}

/// A file as something in the data uses it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct NamedFile<'a> {
    /// Its hash, hex; of a template's file it may be the mark of a missing one.
    pub(crate) hash: &'a str,
    /// The filename of a draft's or template's file or of a picture a message
    /// of the outbox has smaller; the subject of such a message, which is the
    /// file.
    pub(crate) name: &'a str,
    /// The subject of the draft or message or the name of the template; empty
    /// for a message of the outbox itself.
    pub(crate) owner: &'a str,
}
