//! Reading the local-only data out of a database.
//!
//! One reader serves the three uses: the store in use, a database of an
//! older schema just before it is migrated, and a damaged one. What cannot
//! be read is left out and named in [`Snapshot::incomplete`]; the caller
//! decides whether that is good enough.
//!
//! What is read, what is left out and why is listed table by table in
//! "Backup and recovery" in `docs/architecture.md`, and in [`tests`], which
//! fail when a table or column is added that neither list has.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::path::Path;

use rusqlite::{Connection, OptionalExtension};
use serde::{Deserialize, Serialize};

use super::data::*;
use super::format::HighestIds;
use super::hex;
use super::raw_table::{self, RawRow, Table};
use crate::blobs::{BlobStore, ContentHash};
use crate::outbox::OutboxState;

/// The settings in the database that are the user's own choice. The others
/// mark repairs that ran, and a database made anew has none to repair.
pub(super) const USER_SETTINGS: [&str; 1] = ["search-encrypted-mail"];

/// The most messages a snoozed conversation is known by.
pub(super) const SNOOZE_MESSAGES: usize = 50;

/// The tables a backup is read from, with the columns it takes.
pub(super) mod tables {
    use super::Table;

    pub const ACCOUNT: Table = Table {
        name: "account",
        columns: &[
            "id",
            "email",
            "display_name",
            "label",
            "username",
            "auth",
            "imap_host",
            "imap_port",
            "smtp_host",
            "smtp_port",
            "signature",
            "signature_on_new",
            "signature_on_replies",
            "signature_on_forwards",
            "signature_at_end",
            "default_from",
            "sign_outgoing",
            "imap_security",
        ],
        key: &["id"],
    };
    pub const ACCOUNT_ADDRESS: Table = Table {
        name: "account_address",
        columns: &["account_id", "email", "display_name"],
        key: &["account_id", "email"],
    };
    pub const MAILBOX: Table =
        Table { name: "mailbox", columns: &["id", "account_id", "name", "role", "delimiter"], key: &["id"] };
    pub const RULE: Table = Table {
        name: "rule",
        columns: &["id", "account_id", "name", "enabled", "match_mode", "position", "key", "revision"],
        key: &["id"],
    };
    pub const RULE_CONDITION: Table = Table {
        name: "rule_condition",
        columns: &["rule_id", "ord", "field", "test", "text"],
        key: &["rule_id", "ord"],
    };
    pub const RULE_ACTION: Table =
        Table { name: "rule_action", columns: &["rule_id", "ord", "kind", "mailbox_id"], key: &["rule_id", "ord"] };
    pub const SNOOZE: Table =
        Table { name: "snooze", columns: &["thread_id", "until", "returned_at", "key"], key: &["thread_id"] };
    pub const WAITING_SNOOZE: Table =
        Table { name: "waiting_snooze", columns: &["id", "account_id", "until", "returned_at", "key"], key: &["id"] };
    pub const WAITING_SNOOZE_MESSAGE: Table = Table {
        name: "waiting_snooze_message",
        columns: &["message_id", "snooze_id"],
        key: &["message_id", "snooze_id"],
    };
    pub const INVITE_ANSWER: Table = Table {
        name: "invite_answer",
        columns: &["account_id", "uid", "recurrence_id", "sequence", "answer", "answered_at"],
        key: &["account_id", "uid", "recurrence_id"],
    };
    pub const DRAFT: Table = Table {
        name: "draft",
        columns: &[
            "id",
            "account_id",
            "to_list",
            "cc_list",
            "bcc_list",
            "subject",
            "markdown",
            "in_reply_to",
            "updated_at",
            "message_id",
            "dirty",
            "from_address",
            "forward_of",
            "quoted_html",
            "quoted_text",
            "adds_signature",
            "encrypts",
            "may_hold_original",
            "key",
            "files",
        ],
        key: &["id"],
    };
    pub const DRAFT_ATTACHMENT: Table = Table {
        name: "draft_attachment",
        columns: &["draft_id", "ord", "filename", "mime", "inline_cid", "content_hash", "reduce_file_size"],
        key: &["draft_id", "ord"],
    };
    pub const LEFT_DRAFT: Table = Table {
        name: "left_draft",
        columns: &[
            "id",
            "to_list",
            "cc_list",
            "bcc_list",
            "subject",
            "markdown",
            "quoted_html",
            "quoted_text",
            "adds_signature",
            "encrypts",
            "may_hold_original",
            "in_reply_to",
            "forward_of",
            "updated_at",
            "key",
            "files",
        ],
        key: &["id"],
    };
    pub const LEFT_DRAFT_ATTACHMENT: Table = Table {
        name: "left_draft_attachment",
        columns: &["draft_id", "ord", "filename", "mime", "inline_cid", "content_hash", "reduce_file_size"],
        key: &["draft_id", "ord"],
    };
    pub const DRAFT_COPY: Table = Table {
        name: "draft_copy",
        columns: &["id", "account_id", "message_id", "content_hash", "added_at"],
        key: &["id"],
    };
    pub const WAITING_DRAFT_LINK: Table =
        Table { name: "waiting_draft_link", columns: &["draft_id", "kind", "message_id"], key: &["draft_id", "kind"] };
    pub const OUTBOX: Table = Table {
        name: "outbox",
        columns: &[
            "id",
            "account_id",
            "content_hash",
            "mail_from",
            "rcpt_to",
            "subject",
            "state",
            "attempts",
            "last_error",
            "queued_at",
            "thread_anchor",
            "preview",
            "date_on_send",
            "sign",
            "signed_as",
            "encrypt",
            "footer",
            "delivery_doubt",
            "handed_over",
            "key",
        ],
        key: &["id"],
    };
    pub const OUTBOX_FILE: Table = Table {
        name: "outbox_file",
        columns: &["outbox_id", "ord", "inline_cid", "place", "filename", "mime", "reduce_file_size", "content_hash"],
        key: &["outbox_id", "ord"],
    };
    pub const TEMPLATE: Table =
        Table { name: "template", columns: &["id", "name", "subject", "markdown", "key", "files"], key: &["id"] };
    pub const TEMPLATE_FILE: Table = Table {
        name: "template_file",
        columns: &["id", "template_id", "position", "filename", "mime", "key", "template_key"],
        key: &["id"],
    };
    /// Not among the local tables: no backup has it, and one that cannot be
    /// read only means that nobody knows what was removed.
    pub const TEMPLATE_REMOVED: Table = Table { name: "template_removed", columns: &["id", "key"], key: &["id"] };
    pub const SAVED_SEARCH: Table =
        Table { name: "saved_search", columns: &["id", "name", "query", "sort", "position"], key: &["id"] };
    pub const BLOCKED_SENDER: Table =
        Table { name: "blocked_sender", columns: &["email", "added_at"], key: &["email"] };
    pub const REMOTE_SENDER: Table = Table { name: "remote_sender", columns: &["email", "added_at"], key: &["email"] };
    pub const UNSUBSCRIBE_REQUEST: Table =
        Table { name: "unsubscribe_request", columns: &["email", "added_at"], key: &["email"] };
    pub const SETTING: Table = Table { name: "setting", columns: &["name", "value"], key: &["name"] };
    pub const PGP_KEY: Table =
        Table { name: "pgp_key", columns: &["fingerprint", "key", "first_seen"], key: &["fingerprint"] };
    pub const PGP_KEY_ID: Table =
        Table { name: "pgp_key_id", columns: &["key_id", "fingerprint"], key: &["key_id", "fingerprint"] };
    pub const PGP_KEY_ADDRESS: Table =
        Table { name: "pgp_key_address", columns: &["fingerprint", "email", "source"], key: &["fingerprint", "email"] };
}

/// Every table a backup is read from.
pub(super) const LOCAL_TABLES: [Table; 28] = [
    tables::ACCOUNT,
    tables::ACCOUNT_ADDRESS,
    tables::MAILBOX,
    tables::RULE,
    tables::RULE_CONDITION,
    tables::RULE_ACTION,
    tables::SNOOZE,
    tables::WAITING_SNOOZE,
    tables::WAITING_SNOOZE_MESSAGE,
    tables::INVITE_ANSWER,
    tables::DRAFT,
    tables::DRAFT_ATTACHMENT,
    tables::LEFT_DRAFT,
    tables::LEFT_DRAFT_ATTACHMENT,
    tables::DRAFT_COPY,
    tables::WAITING_DRAFT_LINK,
    tables::OUTBOX,
    tables::OUTBOX_FILE,
    tables::TEMPLATE,
    tables::TEMPLATE_FILE,
    tables::SAVED_SEARCH,
    tables::BLOCKED_SENDER,
    tables::REMOTE_SENDER,
    tables::UNSUBSCRIBE_REQUEST,
    tables::SETTING,
    tables::PGP_KEY,
    tables::PGP_KEY_ID,
    tables::PGP_KEY_ADDRESS,
];

/// Where the bytes of a file named in the data are.
#[derive(Debug, Clone, PartialEq, Eq)]
enum FileSource {
    /// A message file of the store.
    Message(ContentHash),
    /// A file of the template-files directory, by its key.
    Template(String),
}

/// What is there of things of which the row that says what they are could not
/// be read.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub(super) struct UnreadRows {
    /// The accounts, each with its row id and all that belongs to it.
    pub accounts: Vec<AccountData>,
    /// The snoozes of which nobody knows the conversation: the mail could not
    /// be read.
    pub snoozes: Vec<SnoozeData>,
    /// The OpenPGP keys of which only a part could be read: the fingerprint
    /// and the addresses the user added it for, as far as there are any.
    pub pgp_keys: Vec<PgpKeyData>,
    /// The files of drafts of which nobody knows whether the draft still has
    /// them ([`FileLists::of`]). No draft has them here.
    pub disputed_attachments: Vec<AttachmentData>,
    /// The same of templates: the name of each with these files.
    pub disputed_templates: Vec<TemplateData>,
    /// The files of drafts whose own row does not say which draft has them, or
    /// names one that is not there although all were read.
    pub stray_attachments: Vec<AttachmentData>,
    /// The same of the files of unsent messages as they were attached, where
    /// the message does not have the same.
    pub stray_originals: Vec<OutboxFileData>,
    /// Such files that do name their message, which could not be read.
    pub named_originals: Vec<OutboxFileData>,
}

/// What stands for the account of a row that does not say which one it belongs
/// to.
pub(super) const NOBODY: i64 = crate::left_drafts::NO_ACCOUNT.0;

/// What stands for the time a snooze ends if that could not be read.
pub(super) const UNKNOWN_TIME: i64 = 0;

/// The local-only data of a database.
#[derive(Debug, Default)]
pub(super) struct Snapshot {
    /// The data.
    pub data: LocalData,
    /// The highest row ids in use.
    pub ids: HighestIds,
    /// The tables some of whose rows could not be read.
    pub incomplete: BTreeSet<&'static str>,
    /// The tables with rows that could be read and do not say what they belong
    /// to. To a recovery they are as good as not read. A backup is made all
    /// the same: it has everything else.
    pub senseless: BTreeSet<&'static str>,
    /// The templates whose own row could not be read: only the files listed
    /// for them and their keys. No backup is made of such a database;
    /// recovery needs them.
    pub unread_templates: Vec<TemplateData>,
    /// What belongs to rows that could not be read. Recovery needs it too.
    pub unread: UnreadRows,
    /// The keys of the templates the user removed, as far as they are known.
    pub removed_templates: BTreeSet<String>,
    /// Where the files are, by hash (hex).
    sources: HashMap<String, FileSource>,
}

/// What a snapshot is read with.
struct Reader<'a> {
    /// The database.
    conn: &'a Connection,
    /// The tables that could not be read whole.
    incomplete: BTreeSet<&'static str>,
    /// As in [`Snapshot`].
    senseless: BTreeSet<&'static str>,
    /// As in [`UnreadRows`].
    disputed_attachments: Vec<AttachmentData>,
    /// As in [`UnreadRows`].
    disputed_templates: Vec<TemplateData>,
    /// As in [`UnreadRows`].
    stray_attachments: Vec<AttachmentData>,
    /// As in [`UnreadRows`].
    stray_originals: Vec<OutboxFileData>,
    /// As in [`UnreadRows`].
    named_originals: Vec<OutboxFileData>,
}

/// The rows of a table of files.
struct FileRows {
    /// Those of a draft or template that was read, by its id.
    by_owner: HashMap<i64, Vec<RawRow>>,
    /// The others.
    strays: Vec<RawRow>,
    /// Which are missing.
    missing: Missing,
}

/// Which rows of a table could not be read, by its whole key.
#[derive(Debug, Clone)]
struct Missing {
    /// Whether there are any.
    any: bool,
    /// The last row before them: each comes after it.
    from: Option<Vec<i64>>,
    /// The first row behind them: each comes before it.
    to: Option<Vec<i64>>,
}

impl Missing {
    /// Whether the row with this key may be among them.
    fn may_have(&self, key: &[i64]) -> bool {
        self.any
            && self.from.as_ref().is_none_or(|from| &from[..] < key)
            && self.to.as_ref().is_none_or(|to| key < &to[..])
    }
}

/// The files of one draft or template as the two places say that have them,
/// each with what tells its row from the others of the same one.
struct FileLists<T> {
    /// Those of the list in its own row; `None` where there is no list.
    listed: Option<Vec<(i64, T)>>,
    /// Those of the rows of the table of files that could be read.
    read: Vec<(i64, T)>,
    /// Whether every row of that table was read.
    is_whole: bool,
}

impl<T> FileLists<T> {
    /// Say which files there are.
    ///
    /// The table decides if it is whole. Otherwise the list fills in the rows
    /// that could not be read. If a row that was read is not in the list, or is
    /// another file there, or the row of a listed file is not where it could be
    /// read, the list is not of the same time as the table: then only what both
    /// have is certain. Inputs: whether two records are of one file and
    /// whether a row may be among those not read. Returns the files, in
    /// order, and those of which nobody can tell.
    fn of(self, is_same: impl Fn(&T, &T) -> bool, may_be_unread: impl Fn(i64) -> bool) -> (Vec<T>, Vec<T>) {
        let files = |list: Vec<(i64, T)>| -> Vec<T> { list.into_iter().map(|(_, file)| file).collect() };
        let (Some(mut listed), false) = (self.listed, self.is_whole) else { return (files(self.read), Vec::new()) };
        let read: HashMap<i64, &T> = self.read.iter().map(|(row, file)| (*row, file)).collect();
        let agreeing = |(row, file): &&(i64, T)| read.get(row).is_some_and(|there| is_same(there, file));
        let is_current = listed.iter().filter(agreeing).count() == read.len()
            && listed.iter().all(|(row, _)| read.contains_key(row) || may_be_unread(*row));
        if is_current {
            return (files(listed), Vec::new());
        }
        let (mut both, mut disputed) = (Vec::new(), Vec::new());
        for (_, file) in self.read {
            match listed.iter().position(|(_, one)| is_same(&file, one)) {
                Some(place) => {
                    listed.remove(place);
                    both.push(file);
                }
                None => disputed.push(file),
            }
        }
        disputed.extend(files(listed));
        (both, disputed)
    }
}

impl Reader<'_> {
    /// Read a table of files.
    ///
    /// Inputs: the table, the column that says whose they are, and the table
    /// of these with its rows. Returns the files and which are missing: all of
    /// them when the table is not there, and any where a row does not say whose
    /// it is, or names one that is not there although all were read.
    fn files_by(&mut self, table: &Table, column: &str, (owner, owners): (&Table, &[RawRow])) -> FileRows {
        let read = raw_table::read(self.conn, table);
        if !read.complete {
            self.incomplete.insert(table.name);
        }
        let end = |row: Option<&RawRow>| -> Option<Vec<i64>> {
            row.and_then(|row| table.key.iter().map(|column| row.int(column)).collect())
        };
        let (first, last) = read.rows.split_at(read.from_start);
        let any = !read.complete || !raw_table::exists(self.conn, table.name);
        let mut missing = Missing { any, from: end(first.last()), to: end(last.first()) };
        let ids: BTreeSet<i64> = owners.iter().filter_map(|row| row.int("id")).collect();
        let has_owner = |row: &RawRow| row.int(column).is_some_and(|id| ids.contains(&id));
        let (owned, strays): (Vec<_>, Vec<_>) = read.rows.into_iter().partition(has_owner);
        let has_all_owners = !self.incomplete.contains(owner.name);
        if strays.iter().any(|row| has_all_owners || row.int(column).is_none()) {
            self.senseless.insert(table.name);
            missing = Missing { any: true, from: None, to: None };
        }
        FileRows { by_owner: grouped(owned, column), strays, missing }
    }

    /// Read a table, noting when rows are missing. Returns its rows.
    fn rows(&mut self, table: &Table) -> Vec<RawRow> {
        let read = raw_table::read(self.conn, table);
        if !read.complete {
            self.incomplete.insert(table.name);
        }
        read.rows
    }

    /// Read a table grouped by the integer column that says what a row belongs
    /// to, noting when one does not say it.
    ///
    /// Inputs: the table and the column. Returns the rows as [`grouped`] does.
    fn rows_by(&mut self, table: &Table, column: &str) -> HashMap<i64, Vec<RawRow>> {
        let groups = grouped(self.rows(table), column);
        if groups.contains_key(&NOBODY) {
            self.senseless.insert(table.name);
        }
        groups
    }

    /// Whether some rows of a table are missing or make no sense.
    fn has_gaps(&self, table: &Table) -> bool {
        self.incomplete.contains(table.name) || self.senseless.contains(table.name)
    }

    /// Ask for one value by a key; an error notes the table as incomplete.
    fn one<T: rusqlite::types::FromSql>(&mut self, table: &'static str, sql: &str, id: i64) -> Option<T> {
        match self.conn.query_row(sql, [id], |row| row.get::<_, Option<T>>(0)).optional() {
            Ok(value) => value.flatten(),
            Err(_) => {
                self.incomplete.insert(table);
                None
            }
        }
    }

    /// The `Message-ID` of a stored message.
    fn message_id(&mut self, id: Option<i64>) -> Option<String> {
        self.one("message", "SELECT message_id FROM message WHERE id = ?1", id?)
    }
}

/// Rows by the value of an integer column, each group in their order. Inputs: the
/// rows and the column. One without a number there is under [`NOBODY`].
fn grouped(rows: Vec<RawRow>, column: &str) -> HashMap<i64, Vec<RawRow>> {
    let mut groups: HashMap<i64, Vec<RawRow>> = HashMap::new();
    for row in rows {
        groups.entry(row.int(column).unwrap_or(NOBODY)).or_default().push(row);
    }
    groups
}

impl Snapshot {
    /// What is known of a database that cannot be read at all: nothing,
    /// with every table missing. Input: the templates of which the files were
    /// read before.
    pub(super) fn unreadable(unread_templates: Vec<TemplateData>) -> Self {
        let incomplete = LOCAL_TABLES.iter().map(|table| table.name).collect();
        Self { incomplete, unread_templates, ..Self::default() }
    }

    /// Read the local-only data of a database.
    ///
    /// Inputs: a connection to it (inside a transaction, when others write)
    /// and the directory of template files. Nothing is written. Returns what
    /// could be read; it does not fail.
    pub fn read(conn: &Connection, template_files: &Path) -> Self {
        let mut reader = Reader {
            conn,
            incomplete: BTreeSet::new(),
            senseless: BTreeSet::new(),
            disputed_attachments: Vec::new(),
            disputed_templates: Vec::new(),
            stray_attachments: Vec::new(),
            stray_originals: Vec::new(),
            named_originals: Vec::new(),
        };
        let mut sources = HashMap::new();
        let (templates, unread_templates) = templates(&mut reader, template_files, &mut sources);
        let removed = raw_table::read(conn, &tables::TEMPLATE_REMOVED).rows;
        let removed_keys = removed.iter().filter_map(|row| row.text("key"));
        let removed_templates = removed_keys.filter(|key| !key.is_empty()).collect();
        let (accounts, unowned, mut unread) = accounts(&mut reader, &mut sources);
        let (pgp_keys, unread_keys) = pgp_keys(&mut reader);
        unread.pgp_keys = unread_keys;
        let mut data = LocalData {
            accounts,
            left_drafts: left_drafts(&mut reader, &mut sources),
            templates,
            saved_searches: saved_searches(&mut reader),
            blocked_senders: senders(&mut reader, &tables::BLOCKED_SENDER),
            trusted_senders: senders(&mut reader, &tables::REMOTE_SENDER),
            unsubscribe_requests: senders(&mut reader, &tables::UNSUBSCRIBE_REQUEST),
            settings: settings(&mut reader),
            pgp_keys,
        };
        data.leave_drafts(unowned);
        unread.disputed_attachments = reader.disputed_attachments;
        unread.disputed_templates = reader.disputed_templates;
        unread.stray_attachments = reader.stray_attachments;
        unread.stray_originals = reader.stray_originals;
        unread.named_originals = reader.named_originals;
        let (ids, incomplete, senseless) = (highest_ids(conn), reader.incomplete, reader.senseless);
        Self { data, ids, incomplete, senseless, unread_templates, unread, removed_templates, sources }
    }

    /// Whether the templates read before, from the same database, are here too.
    ///
    /// Inputs: the data of that reading and the templates of which it had only
    /// the files. Each has to have its name and files.
    pub(super) fn has_templates_of(&self, before: &LocalData, unread: &[TemplateData]) -> bool {
        let is_in = |old: &TemplateData, templates: &[TemplateData]| {
            templates.iter().any(|new| {
                let has = |file: &TemplateFileData| new.files.iter().any(|one| one.key == file.key);
                new.name == old.name && old.files.iter().all(has)
            })
        };
        before.templates.iter().all(|old| is_in(old, &self.data.templates))
            && unread.iter().all(|old| is_in(old, &self.unread_templates))
    }

    /// Read a file the data names.
    ///
    /// Inputs: its hash (hex), the store's message files and the directory
    /// of template files. Returns its bytes, or `None` when it is missing or
    /// cannot be read.
    pub fn file(&self, hash: &str, messages: &BlobStore, template_files: &Path) -> Option<Vec<u8>> {
        match self.sources.get(hash)? {
            FileSource::Message(hash) => messages.get(hash).ok(),
            FileSource::Template(key) => std::fs::read(crate::templates::file_path(template_files, key)?).ok(),
        }
    }
}

/// The highest account, mailbox and message ids of a database; 0 for one
/// that cannot be read.
pub(super) fn highest_ids(conn: &Connection) -> HighestIds {
    let highest = |queries: &[&str]| {
        let found = queries.iter().filter_map(|sql| conn.query_row(sql, [], |row| row.get::<_, Option<i64>>(0)).ok());
        found.flatten().max().unwrap_or(0)
    };
    HighestIds {
        account: highest(&["SELECT max(id) FROM account", "SELECT id FROM account_id_floor"]),
        mailbox: highest(&["SELECT max(id) FROM mailbox", "SELECT id FROM mailbox_id_floor"]),
        message: highest(&["SELECT max(id) FROM message", "SELECT id FROM message_id_floor"]),
    }
}

/// The accounts with everything that belongs to them, by id. Returns them, the
/// drafts that do not say whose they are, and what could be read of accounts
/// without a row. One whose address is none is among the first.
fn accounts(
    reader: &mut Reader<'_>,
    sources: &mut HashMap<String, FileSource>,
) -> (Vec<AccountData>, Vec<DraftData>, UnreadRows) {
    let rows = reader.rows(&tables::ACCOUNT);
    let mut aliases = reader.rows_by(&tables::ACCOUNT_ADDRESS, "account_id");
    let mailbox_rows = reader.rows(&tables::MAILBOX);
    let mut mailboxes: HashMap<i64, Vec<MailboxData>> = HashMap::new();
    let mut mailbox_by_id: HashMap<i64, MailboxData> = HashMap::new();
    for row in mailbox_rows {
        // Another name would be another folder, and rules move mail there.
        if row.is_garbled("name") {
            reader.senseless.insert(tables::MAILBOX.name);
        }
        let name = row.text("name").filter(|_| !row.is_garbled("name"));
        let (Some(id), Some(name)) = (row.int("id"), name) else { continue };
        let mailbox = MailboxData { name, role: row.text("role"), delimiter: row.text("delimiter") };
        mailbox_by_id.insert(id, mailbox.clone());
        if let Some(account) = row.int("account_id") {
            mailboxes.entry(account).or_default().push(mailbox);
        }
    }
    let mut rules = rules(reader, &mailbox_by_id);
    let (mut snoozes, unread_snoozes) = snoozes(reader);
    let mut answers = reader.rows_by(&tables::INVITE_ANSWER, "account_id");
    let mut drafts = drafts(reader, sources);
    let unowned = drafts.remove(&NOBODY).unwrap_or_default();
    let mut outbox = outbox(reader, sources);
    let mut ids: BTreeSet<i64> = aliases.keys().chain(mailboxes.keys()).chain(rules.keys()).copied().collect();
    ids.extend(snoozes.keys().chain(answers.keys()).chain(drafts.keys()).chain(outbox.keys()));
    let mut belongings = |id: i64| {
        let aliases = aliases.remove(&id).unwrap_or_default().into_iter().map(|alias| AliasData {
            email: alias.text_or_empty("email"),
            display_name: alias.text_or_empty("display_name"),
        });
        let answers = answers.remove(&id).unwrap_or_default().into_iter().map(|answer| InviteAnswerData {
            uid: answer.text_or_empty("uid"),
            recurrence_id: answer.text_or_empty("recurrence_id"),
            sequence: answer.int("sequence").unwrap_or(0),
            answer: answer.int("answer").unwrap_or(-1),
            answered_at: answer.int("answered_at").unwrap_or(0),
        });
        AccountData {
            id,
            aliases: aliases.collect(),
            mailboxes: mailboxes.remove(&id).unwrap_or_default(),
            rules: rules.remove(&id).unwrap_or_default(),
            snoozes: snoozes.remove(&id).unwrap_or_default(),
            invite_answers: answers.collect(),
            drafts: drafts.remove(&id).unwrap_or_default(),
            outbox: outbox.remove(&id).unwrap_or_default(),
            ..AccountData::default()
        }
    };
    let mut accounts = Vec::new();
    for row in rows {
        let Some(id) = row.int("id") else { continue };
        let server = |host: &str, port: &str| {
            let port = row.int(port).and_then(|port| u16::try_from(port).ok())?;
            Some(ServerData { host: row.text(host)?, port })
        };
        ids.remove(&id);
        accounts.push(AccountData {
            email: row.text_or_empty("email"),
            display_name: row.text_or_empty("display_name"),
            label: row.text_or_empty("label"),
            username: row.text("username"),
            auth: row.text_or_empty("auth"),
            imap: server("imap_host", "imap_port"),
            imap_security: row.text("imap_security"),
            smtp: server("smtp_host", "smtp_port"),
            signature: row.text_or_empty("signature"),
            signature_on_new: row.flag("signature_on_new", true),
            signature_on_replies: row.flag("signature_on_replies", true),
            signature_on_forwards: row.flag("signature_on_forwards", true),
            signature_at_end: row.flag("signature_at_end", false),
            default_from: row.text("default_from"),
            sign_outgoing: row.text("sign_outgoing"),
            ..belongings(id)
        });
    }
    let unread = ids.into_iter().map(belongings).collect();
    (accounts, unowned, UnreadRows { accounts: unread, snoozes: unread_snoozes, ..UnreadRows::default() })
}

/// The rules by account, in the order they run. One of which a condition, an
/// action or a folder may be missing or is not as it was written is marked so:
/// it would match mail it was not written for.
fn rules(reader: &mut Reader<'_>, mailboxes: &HashMap<i64, MailboxData>) -> HashMap<i64, Vec<RuleData>> {
    let mut rows = reader.rows(&tables::RULE);
    rows.sort_by_key(|row| (row.int("position"), row.int("id")));
    let mut conditions = reader.rows_by(&tables::RULE_CONDITION, "rule_id");
    let mut actions = reader.rows_by(&tables::RULE_ACTION, "rule_id");
    // A part of a rule that is not there may be of any other.
    let ids: BTreeSet<i64> = rows.iter().filter_map(|row| row.int("id")).collect();
    let has_all_rules = !reader.incomplete.contains(tables::RULE.name);
    for (table, parts) in [(&tables::RULE_CONDITION, &conditions), (&tables::RULE_ACTION, &actions)] {
        if has_all_rules && parts.keys().any(|id| !ids.contains(id)) {
            reader.senseless.insert(table.name);
        }
    }
    let parts_missing = reader.has_gaps(&tables::RULE_CONDITION) || reader.has_gaps(&tables::RULE_ACTION);
    if rows.iter().any(|row| row.int("account_id").is_none()) {
        reader.senseless.insert(tables::RULE.name);
    }
    let mut by_account: HashMap<i64, Vec<RuleData>> = HashMap::new();
    for row in rows {
        let Some(id) = row.int("id") else { continue };
        let account = row.int("account_id").unwrap_or(NOBODY);
        let conditions = conditions.remove(&id).unwrap_or_default();
        let actions = actions.remove(&id).unwrap_or_default();
        let folder_missing =
            actions.iter().filter_map(|part| part.int("mailbox_id")).any(|id| !mailboxes.contains_key(&id));
        let of_condition = |part: &RawRow| ["field", "test", "text"].iter().any(|column| part.is_garbled(column));
        let of_action = |part: &RawRow| part.is_garbled("kind") || part.is_no_int("mailbox_id");
        let garbled = [
            (&tables::RULE_CONDITION, conditions.iter().any(of_condition)),
            (&tables::RULE_ACTION, actions.iter().any(of_action)),
        ];
        let garbled = garbled.iter().filter(|(_, is_garbled)| *is_garbled).map(|(table, _)| table.name);
        let garbled: Vec<&'static str> = garbled.collect();
        reader.senseless.extend(&garbled);
        by_account.entry(account).or_default().push(RuleData {
            key: row.text_or_empty("key"),
            revision: row.text_or_empty("revision"),
            // Its last parts may be among the rows that could not be read.
            is_partial: parts_missing || folder_missing || !garbled.is_empty(),
            name: row.text_or_empty("name"),
            enabled: row.flag("enabled", false),
            match_mode: row.text_or_empty("match_mode"),
            conditions: conditions
                .iter()
                .map(|part| RuleConditionData {
                    field: part.text_or_empty("field"),
                    test: part.text_or_empty("test"),
                    text: part.text_or_empty("text"),
                })
                .collect(),
            actions: actions
                .iter()
                .map(|part| RuleActionData {
                    kind: part.text_or_empty("kind"),
                    mailbox: part.int("mailbox_id").and_then(|id| mailboxes.get(&id).cloned()),
                })
                .collect(),
        });
    }
    by_account
}

/// The snoozed conversations by account: those tied to stored mail and
/// those of an earlier restore that still wait for theirs. Returns them and
/// those of which the account, the time or every message could not be read.
fn snoozes(reader: &mut Reader<'_>) -> (HashMap<i64, Vec<SnoozeData>>, Vec<SnoozeData>) {
    let mut by_account: HashMap<i64, Vec<SnoozeData>> = HashMap::new();
    let mut unread = Vec::new();
    let mut add = |account: Option<i64>, row: &RawRow, messages: Vec<String>| {
        let until = row.int("until").unwrap_or(UNKNOWN_TIME);
        let (key, returned_at) = (row.text_or_empty("key"), row.int("returned_at"));
        let snooze = SnoozeData { key, until, returned_at, messages };
        match account {
            Some(account) if !snooze.messages.is_empty() && until != UNKNOWN_TIME => {
                by_account.entry(account).or_default().push(snooze);
            }
            Some(_) | None => unread.push(snooze),
        }
    };
    for row in reader.rows(&tables::SNOOZE) {
        let Some(thread) = row.int("thread_id") else { continue };
        let account = reader.one("thread", "SELECT account_id FROM thread WHERE id = ?1", thread);
        let messages = conversation(reader, thread);
        add(account, &row, messages);
    }
    let mut waiting_messages: HashMap<i64, Vec<String>> = HashMap::new();
    for row in reader.rows(&tables::WAITING_SNOOZE_MESSAGE) {
        if let (Some(id), Some(message)) = (row.int("snooze_id"), row.text("message_id")) {
            waiting_messages.entry(id).or_default().push(message);
        }
    }
    for row in reader.rows(&tables::WAITING_SNOOZE) {
        let Some(id) = row.int("id") else { continue };
        add(row.int("account_id"), &row, waiting_messages.remove(&id).unwrap_or_default());
    }
    (by_account, unread)
}

/// The `Message-ID`s of a conversation's newest messages.
fn conversation(reader: &mut Reader<'_>, thread: i64) -> Vec<String> {
    let mut messages = Vec::new();
    let mut read = || -> rusqlite::Result<()> {
        let mut stmt = reader.conn.prepare_cached(
            "SELECT message_id FROM message WHERE thread_id = ?1 ORDER BY date DESC, id DESC LIMIT ?2",
        )?;
        let mut rows = stmt.query([thread, SNOOZE_MESSAGES as i64])?;
        while let Some(row) = rows.next()? {
            messages.push(row.get(0)?);
        }
        Ok(())
    };
    if read().is_err() {
        reader.incomplete.insert("message");
    }
    messages
}

/// The drafts by account, oldest first; those that do not say which it is are
/// under [`NOBODY`].
fn drafts(reader: &mut Reader<'_>, sources: &mut HashMap<String, FileSource>) -> HashMap<i64, Vec<DraftData>> {
    let rows = reader.rows(&tables::DRAFT);
    let FileRows { by_owner: mut attachments, strays, missing } =
        reader.files_by(&tables::DRAFT_ATTACHMENT, "draft_id", (&tables::DRAFT, &rows));
    note_strays(reader, &tables::DRAFT, &strays, sources);
    let copies = reader.rows_by(&tables::DRAFT_COPY, "account_id");
    let mut links = reader.rows_by(&tables::WAITING_DRAFT_LINK, "draft_id");
    let mut by_account: HashMap<i64, Vec<DraftData>> = HashMap::new();
    for row in rows {
        let Some(id) = row.int("id") else { continue };
        let account = row.int("account_id").unwrap_or(NOBODY);
        let links = links.remove(&id).unwrap_or_default();
        let waiting = |kind: &str| {
            let of_kind = |link: &&RawRow| link.text("kind").as_deref() == Some(kind);
            links.iter().find(of_kind).and_then(|link| link.text("message_id"))
        };
        let message_id = row.text("message_id");
        let own_copies = copies
            .get(&account)
            .into_iter()
            .flatten()
            .filter(|copy| message_id.is_some() && copy.text("message_id") == message_id);
        let files = attachments.remove(&id).unwrap_or_default();
        let written = written_draft(reader, &row, (files, &missing), sources);
        by_account.entry(account).or_default().push(DraftData {
            from: row.text("from_address"),
            reply_to: written.reply_to.or_else(|| waiting(crate::waiting::REPLY)),
            forward_of: written.forward_of.or_else(|| waiting(crate::waiting::FORWARD)),
            dirty: row.flag("dirty", true),
            copies: own_copies
                .filter_map(|copy| {
                    let hash = hex::encode(copy.bytes("content_hash")?);
                    Some(DraftCopyData { hash, added_at: copy.int("added_at").unwrap_or(0) })
                })
                .collect(),
            message_id,
            ..written
        });
    }
    by_account
}

/// The drafts without an account, by id.
fn left_drafts(reader: &mut Reader<'_>, sources: &mut HashMap<String, FileSource>) -> Vec<DraftData> {
    let rows = reader.rows(&tables::LEFT_DRAFT);
    let FileRows { by_owner: mut attachments, strays, missing } =
        reader.files_by(&tables::LEFT_DRAFT_ATTACHMENT, "draft_id", (&tables::LEFT_DRAFT, &rows));
    note_strays(reader, &tables::LEFT_DRAFT, &strays, sources);
    let mut drafts = Vec::with_capacity(rows.len());
    for row in rows {
        let files = row.int("id").and_then(|id| attachments.remove(&id)).unwrap_or_default();
        drafts.push(written_draft(reader, &row, (files, &missing), sources));
    }
    drafts
}

/// Note the files of which nobody can tell which draft has them.
///
/// Inputs: the reader, where they are noted, the table of the drafts, the rows
/// of the files without one and the files so far. Those of a draft that could
/// not be read are not among them: they are missing with it.
fn note_strays(reader: &mut Reader<'_>, drafts: &Table, strays: &[RawRow], sources: &mut HashMap<String, FileSource>) {
    let has_all_drafts = !reader.incomplete.contains(drafts.name);
    let strays = strays.iter().filter(|row| has_all_drafts || row.int("draft_id").is_none());
    reader.stray_attachments.extend(strays.map(|row| attachment(row, sources)));
}

/// A file of a draft.
///
/// Inputs: its row and the files so far. Its hash is empty when the row does
/// not have one.
fn attachment(row: &RawRow, sources: &mut HashMap<String, FileSource>) -> AttachmentData {
    AttachmentData {
        filename: row.text_or_empty("filename"),
        mime: row.text_or_empty("mime"),
        inline_cid: row.text("inline_cid"),
        reduce_file_size: row.flag("reduce_file_size", false),
        file: row.bytes("content_hash").and_then(|hash| message_file(hash, sources)).unwrap_or_default(),
    }
}

/// What the user wrote in a draft: the columns that `draft` and `left_draft`
/// have in common.
///
/// Inputs: the reader, the draft's row, those of its files with which are missing
/// in their table, and the files so far. Which files it has, the table and
/// the list in the draft's own row say together ([`FileLists::of`]); those in
/// dispute are noted in the reader. Returns it as one that was never uploaded.
fn written_draft(
    reader: &mut Reader<'_>,
    row: &RawRow,
    (files, missing): (Vec<RawRow>, &Missing),
    sources: &mut HashMap<String, FileSource>,
) -> DraftData {
    let listed = row.text("files").and_then(|list| listed_files(&list, sources));
    let has_file_list = listed.is_some();
    let mut read = Vec::with_capacity(files.len());
    // A row that makes no sense is as good as one that was not read.
    let mut senseless = Vec::new();
    for file in &files {
        let place = file.int("ord");
        let attachment = attachment(file, sources);
        match place {
            Some(at) if !attachment.file.is_empty() => read.push((at, attachment)),
            Some(_) | None => senseless.push((place, attachment)),
        }
    }
    let senseless_places: Vec<Option<i64>> = senseless.iter().map(|(place, _)| *place).collect();
    if !has_file_list {
        // Nothing else says which file it is.
        let (known, unknown): (Vec<_>, Vec<_>) =
            senseless.into_iter().map(|(_, file)| file).partition(|file| !file.file.is_empty());
        read.extend((0..).zip(known).map(|(number, file)| (i64::MAX - number, file)));
        reader.disputed_attachments.extend(unknown);
    }
    let is_whole = !missing.any && senseless_places.is_empty();
    let may_be_unread = |place: i64| {
        senseless_places.iter().any(|one| one.is_none_or(|one| one == place))
            || row.int("id").is_none_or(|id| missing.may_have(&[id, place]))
    };
    // A draft is saved with its files numbered from 0.
    let listed = listed.map(|files| (0..).zip(files).collect());
    let lists = FileLists { listed, read, is_whole };
    let (attachments, disputed) = lists.of(AttachmentData::is_same_file, may_be_unread);
    reader.disputed_attachments.extend(disputed);
    DraftData {
        key: row.text_or_empty("key"),
        to: lines(row, "to_list"),
        cc: lines(row, "cc_list"),
        bcc: lines(row, "bcc_list"),
        subject: row.text_or_empty("subject"),
        markdown: row.text_or_empty("markdown"),
        quoted_html: row.text("quoted_html"),
        quoted_text: row.text("quoted_text"),
        adds_signature: row.int("adds_signature").map(|choice| choice != 0),
        // Damage never turns the lock off.
        encrypts: row.int("encrypts").map_or(!row.is_null("encrypts"), |closed| closed != 0),
        may_hold_original: row.int("may_hold_original").map_or(!row.is_null("may_hold_original"), |may| may != 0),
        attachments,
        has_file_list,
        reply_to: reader.message_id(row.int("in_reply_to")),
        forward_of: reader.message_id(row.int("forward_of")),
        updated_at: row.int("updated_at").unwrap_or(0),
        dirty: true,
        ..DraftData::default()
    }
}

/// The files a draft's own row lists (`draft_file_list`, migration 0091).
///
/// Inputs: the list, JSON, and the files so far. Returns the files in order,
/// or `None` when the list or a hash in it makes no sense.
fn listed_files(list: &str, sources: &mut HashMap<String, FileSource>) -> Option<Vec<AttachmentData>> {
    let mut files: Vec<AttachmentData> = serde_json::from_str(list).ok()?;
    for file in &mut files {
        file.file = message_file(&hex::decode(&file.file)?, sources)?;
    }
    Some(files)
}

/// The messages in the outbox by account; those that do not say which it is
/// are under [`NOBODY`].
fn outbox(reader: &mut Reader<'_>, sources: &mut HashMap<String, FileSource>) -> HashMap<i64, Vec<OutboxData>> {
    let messages = reader.rows(&tables::OUTBOX);
    let mut files = reader.rows_by(&tables::OUTBOX_FILE, "outbox_id");
    let mut by_account: HashMap<i64, Vec<OutboxData>> = HashMap::new();
    for message in messages {
        let files = message.int("id").and_then(|id| files.remove(&id)).unwrap_or_default();
        let account = message.int("account_id").unwrap_or(NOBODY);
        by_account.entry(account).or_default().push(outbox_message(&message, files, reader, sources));
    }
    let has_all = !reader.incomplete.contains(tables::OUTBOX.name);
    for (message, files) in files {
        let originals: Vec<_> = files.iter().map(|file| original(file, reader, sources)).collect();
        let originals = originals.into_iter().filter(|file| file.file.is_some());
        if has_all || message == NOBODY {
            reader.senseless.insert(tables::OUTBOX_FILE.name);
            reader.stray_originals.extend(originals);
        } else {
            reader.named_originals.extend(originals);
        }
    }
    by_account
}

/// An outbox message.
///
/// Inputs: its row, those of its files as they were attached, the reader, for
/// [`original`], and the files so far. Without a usable hash of its own the message
/// has an empty one.
fn outbox_message(
    row: &RawRow,
    files: Vec<RawRow>,
    reader: &mut Reader<'_>,
    sources: &mut HashMap<String, FileSource>,
) -> OutboxData {
    let files = files.iter().map(|file| original(file, reader, sources)).collect();
    let state = row.text_or_empty("state");
    // Only while it is being sent does it matter whether its end went out; a
    // schema without that column cannot tell.
    let is_handed_over = state == OutboxState::Sending.as_str() && row.flag("handed_over", true);
    OutboxData {
        key: row.text_or_empty("key"),
        file: row.bytes("content_hash").and_then(|hash| message_file(hash, sources)).unwrap_or_default(),
        mail_from: row.text_or_empty("mail_from"),
        rcpt_to: lines(row, "rcpt_to"),
        subject: row.text_or_empty("subject"),
        state,
        last_error: row.text("last_error"),
        in_doubt: row.flag("delivery_doubt", false) || is_handed_over,
        attempts: row.int("attempts").unwrap_or(0),
        queued_at: row.int("queued_at").unwrap_or(0),
        thread_anchor: row.text("thread_anchor"),
        preview: row.text_or_empty("preview"),
        date_on_send: row.flag("date_on_send", false),
        sign: row.text("sign"),
        signed_as: row.text("signed_as"),
        // Damage never makes a message go readable.
        encrypt: row.text("encrypt").or_else(|| row.is_garbled("encrypt").then(String::new)),
        footer: row.text("footer"),
        files,
    }
}

/// A file of an outbox message as it was attached.
///
/// Inputs: its row, the reader, where one that makes no sense is noted, and the
/// files so far. Without a usable hash the file has an empty one, and if nobody can
/// tell which file of the message it is, the place -1.
fn original(row: &RawRow, reader: &mut Reader<'_>, sources: &mut HashMap<String, FileSource>) -> OutboxFileData {
    let hash = row.bytes("content_hash").and_then(|hash| message_file(hash, sources));
    let file = if row.is_null("content_hash") { None } else { Some(hash.unwrap_or_default()) };
    let is_placed = !row.is_garbled("inline_cid") && row.int("place").is_some();
    if !is_placed || file.as_ref().is_some_and(String::is_empty) {
        reader.senseless.insert(tables::OUTBOX_FILE.name);
    }
    OutboxFileData {
        inline_cid: row.text("inline_cid").filter(|_| is_placed),
        place: row.int("place").filter(|_| is_placed).unwrap_or(-1),
        filename: row.text_or_empty("filename"),
        mime: row.text_or_empty("mime"),
        reduce_file_size: row.flag("reduce_file_size", false),
        file,
    }
}

/// A column that holds a list, one entry per line.
fn lines(row: &RawRow, column: &str) -> Vec<String> {
    row.text_or_empty(column).lines().map(String::from).collect()
}

/// Note a message file the data names.
///
/// Inputs: its hash as stored and the files so far. Returns the hash as hex,
/// or `None` when it is no hash.
fn message_file(stored: &[u8], sources: &mut HashMap<String, FileSource>) -> Option<String> {
    let hash = ContentHash::from_slice(stored).ok()?;
    let name = hash.to_hex();
    sources.insert(name.clone(), FileSource::Message(hash));
    Some(name)
}

/// A row of `template_file`, as the list in the template's own row has it too
/// (`template_file_list`, migration 0091).
#[derive(Debug, Clone, Deserialize)]
struct TemplateFileRow {
    /// The row id.
    id: i64,
    /// The file's name.
    filename: String,
    /// Its media type.
    mime: String,
    /// The key the store has it under.
    key: String,
}

impl TemplateFileRow {
    /// The files of a template in order.
    ///
    /// Input: their rows. One without an id is left out.
    fn in_order(mut rows: Vec<RawRow>) -> Vec<Self> {
        rows.sort_by_key(|row| (row.int("position"), row.int("id")));
        let files = rows.iter().filter_map(|row| {
            let (filename, mime) = (row.text_or_empty("filename"), row.text_or_empty("mime"));
            Some(Self { id: row.int("id")?, filename, mime, key: row.text_or_empty("key") })
        });
        files.collect()
    }
}

/// The templates, by id. Which files one has, their table and the list in the
/// template's own row say together ([`FileLists::of`]); those in dispute are
/// noted in the reader. The files are hashed here:
/// the store names them by random keys. A file that is gone or cannot be read is still named, by
/// a mark in place of its hash ([`TemplateFileData::missing`]). Returns them
/// and those of which only the files are listed, with nothing but these and
/// the key.
fn templates(
    reader: &mut Reader<'_>,
    template_files: &Path,
    sources: &mut HashMap<String, FileSource>,
) -> (Vec<TemplateData>, Vec<TemplateData>) {
    let rows = reader.rows(&tables::TEMPLATE);
    let FileRows { by_owner: mut files, strays, missing } =
        reader.files_by(&tables::TEMPLATE_FILE, "template_id", (&tables::TEMPLATE, &rows));
    let mut described = |files: Vec<TemplateFileRow>| -> Vec<TemplateFileData> {
        let described = files.into_iter().map(|TemplateFileRow { id, filename, mime, key }| {
            let missing = TemplateFileData::missing(id);
            let hash = match crate::templates::file_path(template_files, &key).and_then(|path| hash_file(&path)) {
                Some(hash) => {
                    sources.entry(hash.clone()).or_insert_with(|| FileSource::Template(key.clone()));
                    hash
                }
                None => missing,
            };
            TemplateFileData { filename, mime, file: hash, key }
        });
        described.collect()
    };
    let mut templates = Vec::new();
    for row in rows {
        let Some(id) = row.int("id") else { continue };
        let name = row.text_or_empty("name");
        let read = files.remove(&id).unwrap_or_default();
        let listed: Option<Vec<TemplateFileRow>> = row.text("files").and_then(|list| serde_json::from_str(&list).ok());
        let has_file_list = listed.is_some();
        let by_id = |files: Vec<TemplateFileRow>| files.into_iter().map(|file| (file.id, file)).collect();
        let read = by_id(TemplateFileRow::in_order(read));
        let is_same = |a: &TemplateFileRow, b: &TemplateFileRow| a.key == b.key;
        let lists = FileLists { listed: listed.map(by_id), read, is_whole: !missing.any };
        let (files, disputed) = lists.of(is_same, |id| missing.may_have(&[id]));
        if !disputed.is_empty() {
            let files = described(disputed);
            reader.disputed_templates.push(TemplateData { name: name.clone(), files, ..TemplateData::default() });
        }
        templates.push(TemplateData {
            name,
            subject: row.text_or_empty("subject"),
            markdown: row.text_or_empty("markdown"),
            has_file_list,
            files: described(files),
            key: row.text_or_empty("key"),
        });
    }
    // The list of a template may have a file whose own row does not say so.
    let known: BTreeSet<&str> =
        templates.iter().flat_map(|one: &TemplateData| &one.files).map(|file| file.key.as_str()).collect();
    let mut unread: BTreeMap<(i64, String), Vec<RawRow>> = BTreeMap::new();
    for file in strays.into_iter().filter(|file| !file.text("key").is_some_and(|key| known.contains(key.as_str()))) {
        let owner = match file.int("template_id") {
            Some(id) => (id, String::new()),
            None => (NOBODY, file.text_or_empty("template_key")),
        };
        unread.entry(owner).or_default().push(file);
    }
    let unread = unread.into_values().map(|files| {
        let key = files.iter().find_map(|file| file.text("template_key")).unwrap_or_default();
        TemplateData { files: described(TemplateFileRow::in_order(files)), key, ..TemplateData::default() }
    });
    (templates, unread.collect())
}

/// The hash of a file's bytes as hex, or `None` when it cannot be read.
pub(super) fn hash_file(path: &Path) -> Option<String> {
    let mut hash = blake3::Hasher::new();
    std::io::copy(&mut std::fs::File::open(path).ok()?, &mut hash).ok()?;
    Some(hash.finalize().to_hex().to_string())
}

/// The saved searches in the order they are listed.
fn saved_searches(reader: &mut Reader<'_>) -> Vec<SavedSearchData> {
    let mut rows = reader.rows(&tables::SAVED_SEARCH);
    rows.sort_by_key(|row| (row.int("position"), row.int("id")));
    rows.iter()
        .map(|row| {
            let (name, query) = (row.text_or_empty("name"), row.text_or_empty("query"));
            SavedSearchData { name, query, sort: row.text_or_empty("sort") }
        })
        .collect()
}

/// One of the global lists of senders, by address.
fn senders(reader: &mut Reader<'_>, table: &Table) -> Vec<SenderData> {
    let rows = reader.rows(table);
    rows.iter()
        .map(|row| SenderData { email: row.text_or_empty("email"), added_at: row.int("added_at").unwrap_or(0) })
        .collect()
}

/// The user's own settings ([`USER_SETTINGS`]).
fn settings(reader: &mut Reader<'_>) -> Vec<SettingData> {
    let rows = reader.rows(&tables::SETTING);
    rows.iter()
        .filter_map(|row| Some(SettingData { name: row.text("name")?, value: row.text("value")? }))
        .filter(|setting| USER_SETTINGS.contains(&setting.name.as_str()))
        .collect()
}

/// The OpenPGP public keys the user added for an address. Keys learned from
/// mail are left out: the mail brings them again. Returns them, and with only
/// their fingerprint and addresses those of which the key itself or, as it
/// may be, every address could not be read.
fn pgp_keys(reader: &mut Reader<'_>) -> (Vec<PgpKeyData>, Vec<PgpKeyData>) {
    let rows = reader.rows(&tables::PGP_KEY);
    let ids = reader.rows(&tables::PGP_KEY_ID);
    let file = crate::signing_keys::PgpKeySource::File.as_str();
    let mut emails: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for address in reader.rows(&tables::PGP_KEY_ADDRESS) {
        let by_user = address.text("source").as_deref() == Some(file);
        if let (true, Some(fingerprint), Some(email)) = (by_user, address.text("fingerprint"), address.text("email")) {
            emails.entry(fingerprint).or_default().push(email);
        }
    }
    let (mut keys, mut unread) = (Vec::new(), Vec::new());
    for row in &rows {
        let Some(fingerprint) = row.text("fingerprint") else { continue };
        let of_key = |other: &&RawRow| other.text("fingerprint").as_deref() == Some(&fingerprint);
        match (emails.remove(&fingerprint), row.bytes("key")) {
            (Some(emails), Some(key)) => keys.push(PgpKeyData {
                key: hex::encode(key),
                key_ids: ids.iter().filter(of_key).filter_map(|id| id.text("key_id")).collect(),
                emails,
                first_seen: row.int("first_seen").unwrap_or(0),
                fingerprint,
            }),
            (emails, _) => {
                unread.push(PgpKeyData { fingerprint, emails: emails.unwrap_or_default(), ..PgpKeyData::default() });
            }
        }
    }
    let alone = emails.into_iter();
    unread.extend(alone.map(|(fingerprint, emails)| PgpKeyData { fingerprint, emails, ..PgpKeyData::default() }));
    (keys, unread)
}

#[cfg(test)]
#[path = "snapshot_tests.rs"]
mod tests;
