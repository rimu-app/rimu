//! Checking the data of a backup before it is put into a database.
//!
//! A file the user chose comes from anywhere, and a damaged database may
//! give up damaged rows, so nothing is taken as it is: lists are capped,
//! names lose what could reach beyond a name (path separators, control
//! characters), addresses that could break out of a line are dropped, and
//! words of closed sets that this build does not know cost their item. Text
//! the app renders (Markdown, a quoted original) is not judged here; it goes
//! through the same rendering as any other, and the core cleans quoted
//! originals of a chosen file first.

use super::data::*;
use super::error::BackupError;
use crate::imap_security::ImapSecurity;
use crate::outgoing_encryption::OutgoingEncryption;
use crate::outgoing_signing::OutgoingSigning;
use crate::rules::{MatchMode, RuleActionKind, RuleField, RuleTest};
use crate::saved_searches::SavedSearchSort;
use crate::types::{AuthKind, MailboxRole};

/// The most accounts of a backup.
const MAX_ACCOUNTS: usize = 1_000;
/// The most entries of any other list.
const MAX_ITEMS: usize = 100_000;
/// The most recipients of a message.
const MAX_RECIPIENTS: usize = 10_000;
/// The most characters of a name, an address, a subject or an id.
const MAX_LINE: usize = 2_000;
/// The most characters of a template's name that is made from its content.
const MAX_MADE_NAME: usize = 60;
/// The media type of a file whose own is no media type.
const PLAIN_BYTES: &str = "application/octet-stream";

/// Bring the data of a backup into the shape the database expects.
///
/// Input: the data; what cannot be used is taken out of it, only the drafts of
/// an account that cannot be stay, without one. Returns how many
/// items were taken out, or [`BackupError::TooLarge`] when a list is longer
/// than any real one.
pub(super) fn clean(data: &mut LocalData) -> Result<usize, BackupError> {
    check_sizes(data)?;
    let before = items(data);
    let accounts = std::mem::take(&mut data.accounts);
    let (usable, others): (Vec<_>, Vec<_>) = accounts.into_iter().partition(has_usable_address);
    data.accounts = usable;
    others.into_iter().for_each(|account| data.leave_drafts(account.drafts));
    for account in &mut data.accounts {
        clean_account(account);
    }
    for draft in &mut data.left_drafts {
        clean_draft(draft);
    }
    data.templates.retain_mut(|template| {
        clean_line(&mut template.name);
        clean_line(&mut template.subject);
        if template.name.is_empty() {
            template.name = name_from_content(template);
        }
        for file in &mut template.files {
            clean_file(&mut file.filename, &mut file.mime);
        }
        template.files.retain(|file| is_hash(&file.file) || file.is_missing());
        clean_key(&mut template.key);
        !template.name.is_empty()
    });
    data.saved_searches.retain_mut(|search| {
        clean_line(&mut search.name);
        clean_line(&mut search.query);
        !search.name.is_empty() && !search.query.is_empty() && SavedSearchSort::parse(&search.sort).is_ok()
    });
    for list in [&mut data.blocked_senders, &mut data.trusted_senders, &mut data.unsubscribe_requests] {
        list.retain_mut(|sender| {
            sender.email = rimu_model::mailbox_as_kept(&sender.email);
            is_address(&sender.email)
        });
    }
    data.settings.retain(|setting| super::snapshot::USER_SETTINGS.contains(&setting.name.as_str()));
    data.pgp_keys.retain_mut(|key| {
        key.emails.retain(|email| is_address(email));
        !key.emails.is_empty() && super::hex::decode(&key.key).is_some_and(|bytes| !bytes.is_empty())
    });
    Ok(before - items(data))
}

/// A name for a template that has none, which only damage leaves behind.
///
/// Input: the template. Returns its subject, the start of its text or the name
/// of a file, whichever it has; or nothing for an empty one.
fn name_from_content(template: &TemplateData) -> String {
    let files = template.files.iter().map(|file| file.filename.as_str());
    let texts = std::iter::once(template.subject.as_str()).chain(template.markdown.lines()).chain(files);
    let mut names = texts.map(|text| {
        let mut name: String = text.trim().chars().take(MAX_MADE_NAME).collect();
        clean_line(&mut name);
        name
    });
    names.find(|name| !name.is_empty()).unwrap_or_default()
}

/// How many items the data has: what [`clean`] counts.
fn items(data: &LocalData) -> usize {
    let of_accounts = data.accounts.iter().map(|account| {
        1 + account.aliases.len()
            + account.rules.len()
            + account.snoozes.len()
            + account.invite_answers.len()
            + account.outbox.len()
    });
    of_accounts.sum::<usize>()
        + data.all_drafts().map(|draft| 1 + draft.attachments.len()).sum::<usize>()
        + data.templates.iter().map(|template| 1 + template.files.len()).sum::<usize>()
        + data.saved_searches.len()
        + data.blocked_senders.len()
        + data.trusted_senders.len()
        + data.unsubscribe_requests.len()
        + data.settings.len()
        + data.pgp_keys.len()
}

/// Refuse lists no real backup has. Returns [`BackupError::TooLarge`] for one.
fn check_sizes(data: &LocalData) -> Result<(), BackupError> {
    let mut within = data.accounts.len() <= MAX_ACCOUNTS;
    let mut check = |length: usize| within &= length <= MAX_ITEMS;
    for account in &data.accounts {
        check(account.aliases.len());
        check(account.mailboxes.len());
        check(account.rules.len());
        check(account.snoozes.len());
        check(account.invite_answers.len());
        check(account.drafts.len());
        check(account.outbox.len());
    }
    check(data.left_drafts.len());
    check(data.templates.len());
    check(data.saved_searches.len());
    check(data.blocked_senders.len());
    check(data.trusted_senders.len());
    check(data.unsubscribe_requests.len());
    check(data.pgp_keys.len());
    if within {
        Ok(())
    } else {
        Err(BackupError::TooLarge)
    }
}

/// [`clean`] for one account, whose address is usable.
fn clean_account(account: &mut AccountData) {
    account.email = rimu_model::mailbox_as_kept(&account.email);
    clean_line(&mut account.display_name);
    clean_line(&mut account.label);
    if let Some(username) = &mut account.username {
        clean_line(username);
    }
    account.username = account.username.take().filter(|name| !name.is_empty());
    if AuthKind::parse(&account.auth).is_err() {
        account.auth = AuthKind::default().as_str().to_string();
    }
    for server in [&mut account.imap, &mut account.smtp] {
        *server = server.take().filter(|server| is_host(&server.host) && server.port != 0);
    }
    account.imap_security = account.imap_security.take().filter(|kind| ImapSecurity::parse(kind).is_some());
    account.sign_outgoing = account.sign_outgoing.take().filter(|way| OutgoingSigning::parse(way).is_ok());
    account.aliases.retain_mut(|alias| {
        clean_line(&mut alias.display_name);
        is_address(&alias.email)
    });
    account.mailboxes.retain(is_mailbox);
    for mailbox in &mut account.mailboxes {
        clean_mailbox(mailbox);
    }
    account.rules.retain_mut(clean_rule);
    account.snoozes.retain_mut(|snooze| {
        clean_key(&mut snooze.key);
        snooze.messages.retain(|id| is_stored_id(id));
        snooze.messages.truncate(super::snapshot::SNOOZE_MESSAGES);
        !snooze.messages.is_empty()
    });
    account.invite_answers.retain(|answer| {
        !answer.uid.is_empty()
            && answer.uid.len() <= MAX_LINE
            && answer.recurrence_id.len() <= MAX_LINE
            && u32::try_from(answer.sequence).is_ok()
            && crate::invite_answers::InviteAnswer::from_code(answer.answer).is_ok()
    });
    for draft in &mut account.drafts {
        clean_draft(draft);
    }
    account.outbox.retain_mut(|message| {
        clean_key(&mut message.key);
        clean_line(&mut message.subject);
        clean_line(&mut message.preview);
        message.rcpt_to.retain(|address| is_address(address));
        message.rcpt_to.truncate(MAX_RECIPIENTS);
        message.thread_anchor = message.thread_anchor.take().filter(|id| is_message_id(id));
        for way in [&mut message.sign, &mut message.signed_as] {
            *way = way.take().filter(|way| OutgoingSigning::parse(way).is_ok());
        }
        // A word nobody knows still says that it must not go readable; what
        // the keys allow is found out when it is sent.
        message.encrypt = message
            .encrypt
            .take()
            .map(|way| OutgoingEncryption::parse(&way).unwrap_or(OutgoingEncryption::Pgp).as_str().to_string());
        message.files.retain_mut(|file| {
            clean_file(&mut file.filename, &mut file.mime);
            file.place >= 0
                && file.inline_cid.as_deref().is_none_or(is_message_id)
                && file.file.as_deref().is_none_or(is_hash)
        });
        can_be_sent(message)
    });
}

/// Whether an account can be put back: its address is one.
pub(super) fn has_usable_address(account: &AccountData) -> bool {
    is_address(&account.email)
}

/// Whether a message can be put back into an outbox: its file has a name, and
/// it goes from an address to at least one.
pub(super) fn can_be_sent(message: &OutboxData) -> bool {
    is_hash(&message.file)
        && is_address(&message.mail_from)
        && message.rcpt_to.iter().any(|address| is_address(address))
}

/// Clean a rule. Returns whether it can be used: every condition and action
/// is one this build knows, and together they make a rule.
fn clean_rule(rule: &mut RuleData) -> bool {
    clean_key(&mut rule.key);
    clean_key(&mut rule.revision);
    rule.enabled &= !rule.is_partial;
    clean_line(&mut rule.name);
    let conditions = rule.conditions.iter().all(|condition| {
        match (RuleField::parse(&condition.field), RuleTest::parse(&condition.test)) {
            (Ok(field), Ok(test)) => {
                field.tests().contains(&test) && !(test.takes_text() && condition.text.trim().is_empty())
            }
            (Err(_), _) | (_, Err(_)) => false,
        }
    });
    for action in &mut rule.actions {
        if RuleActionKind::parse(&action.kind).is_ok_and(|kind| !kind.takes_mailbox()) {
            action.mailbox = None;
        }
        action.mailbox = action.mailbox.take().filter(is_mailbox);
        if let Some(mailbox) = &mut action.mailbox {
            clean_mailbox(mailbox);
        }
    }
    let actions = rule.actions.iter().all(|action| RuleActionKind::parse(&action.kind).is_ok());
    !rule.name.is_empty()
        && MatchMode::parse(&rule.match_mode).is_ok()
        && !rule.conditions.is_empty()
        && !rule.actions.is_empty()
        && rule.conditions.len() + rule.actions.len() <= MAX_LINE
        && conditions
        && actions
}

/// Clean a draft; every draft can be used.
fn clean_draft(draft: &mut DraftData) {
    clean_key(&mut draft.key);
    for list in [&mut draft.to, &mut draft.cc, &mut draft.bcc] {
        // What the user typed, finished or not; one entry is one line.
        for address in list.iter_mut() {
            clean_line(address);
        }
        list.retain(|address| !address.is_empty());
        list.truncate(MAX_RECIPIENTS);
    }
    draft.from = draft.from.take().filter(|address| is_address(address));
    clean_line(&mut draft.subject);
    draft.message_id = draft.message_id.take().filter(|id| is_message_id(id));
    for id in [&mut draft.reply_to, &mut draft.forward_of] {
        *id = id.take().filter(|id| is_stored_id(id));
    }
    // One half without the other is no original.
    if draft.quoted_html.is_none() || draft.quoted_text.is_none() {
        draft.quoted_html = None;
        draft.quoted_text = None;
    }
    draft.copies.retain(|copy| is_hash(&copy.hash));
    for file in &mut draft.attachments {
        clean_file(&mut file.filename, &mut file.mime);
        file.inline_cid = file.inline_cid.take().filter(|id| is_message_id(id));
    }
    draft.attachments.retain(|file| is_hash(&file.file));
}

/// Empty a permanent key that is none.
fn clean_key(key: &mut String) {
    if !crate::templates::valid_key(key) {
        key.clear();
    }
}

/// Whether a mailbox has a name that can be one.
fn is_mailbox(mailbox: &MailboxData) -> bool {
    !mailbox.name.is_empty() && mailbox.name.len() <= MAX_LINE && !mailbox.name.chars().any(char::is_control)
}

/// Drop a mailbox's role or delimiter when it is none.
fn clean_mailbox(mailbox: &mut MailboxData) {
    mailbox.role = mailbox.role.take().filter(|role| MailboxRole::parse(role).is_ok());
    mailbox.delimiter = mailbox.delimiter.take().filter(|delimiter| delimiter.chars().count() == 1);
}

/// Make a text one line of a sane length: control characters become spaces,
/// and spaces around it go.
fn clean_line(text: &mut String) {
    let line: String = text.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
    *text = line.trim().chars().take(MAX_LINE).collect::<String>();
}

/// Make a file name a name.
///
/// Input: the name. Returns only the part after the last path separator,
/// without control characters, and never `.`, `..` or nothing.
pub(super) fn clean_name(name: &str) -> String {
    let last = name.rsplit(['/', '\\']).next().unwrap_or_default();
    let mut last: String = last.chars().filter(|c| !c.is_control()).take(255).collect();
    if last.trim_matches(['.', ' ']).is_empty() {
        last = "file".into();
    }
    last
}

/// Make a file name a name ([`clean_name`]), and a media type that is none
/// [`PLAIN_BYTES`].
fn clean_file(name: &mut String, mime: &mut String) {
    *name = clean_name(name);
    let token =
        |part: &str| !part.is_empty() && part.bytes().all(|b| b.is_ascii_alphanumeric() || b"!#$&-^_.+".contains(&b));
    if !mime.split_once('/').is_some_and(|(kind, sub)| token(kind) && token(sub)) {
        *mime = PLAIN_BYTES.into();
    }
}

/// Whether a text can stand as one address in a list and in an SMTP command.
fn is_address(text: &str) -> bool {
    let inner = text.trim();
    let bad = |c: char| c.is_control() || c.is_whitespace() || matches!(c, '<' | '>');
    let two_parts = inner.split_once('@').is_some_and(|(local, domain)| !local.is_empty() && !domain.is_empty());
    two_parts && inner.len() <= MAX_LINE && !inner.contains(bad)
}

/// Whether a text can stand as a `Message-ID` or content id in a header.
fn is_message_id(text: &str) -> bool {
    !text.is_empty()
        && text.len() <= MAX_LINE
        && !text.contains(|c: char| c.is_control() || c.is_whitespace() || matches!(c, '<' | '>'))
}

/// Whether a text can be the `Message-ID` of a stored message, which is only
/// compared and never written out. Senders write ids that break the rules.
fn is_stored_id(text: &str) -> bool {
    !text.is_empty() && text.len() <= MAX_LINE && !text.contains(char::is_control)
}

/// Whether a text can be a host name or an IP address.
fn is_host(text: &str) -> bool {
    let allowed = |c: char| c.is_alphanumeric() || matches!(c, '.' | '-' | ':' | '[' | ']');
    !text.is_empty() && text.len() <= 253 && text.chars().all(allowed)
}

/// Whether a text is a content hash as the backup writes it.
fn is_hash(text: &str) -> bool {
    text.len() == 64 && text.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A content hash.
    fn hash() -> String {
        "ab".repeat(32)
    }

    #[test]
    fn names_lose_what_reaches_beyond_a_name() {
        for (given, kept) in [
            ("../../etc/passwd", "passwd"),
            ("C:\\Users\\me\\a.txt", "a.txt"),
            ("..", "file"),
            ("", "file"),
            ("a\n\0b.pdf", "ab.pdf"),
            (".hidden", ".hidden"),
        ] {
            let (mut name, mut mime) = (given.to_string(), "text/plain\r\nX: y".to_string());
            clean_file(&mut name, &mut mime);
            assert_eq!((name.as_str(), mime.as_str()), (kept, PLAIN_BYTES), "{given:?}");
        }
        let mut mime = "image/svg+xml".to_string();
        clean_file(&mut "a.svg".into(), &mut mime);
        assert_eq!(mime, "image/svg+xml");
    }

    /// Nothing that could add a line to an SMTP command, a header or a
    /// stored list gets through.
    #[test]
    fn values_that_break_out_of_their_line_are_dropped() {
        let mut data = LocalData {
            accounts: vec![
                AccountData {
                    email: "me@example.com".into(),
                    label: "Work\nlabel".into(),
                    imap: Some(ServerData { host: "imap.example.com\r\nX".into(), port: 993 }),
                    smtp: Some(ServerData { host: "smtp.example.com".into(), port: 465 }),
                    outbox: vec![
                        OutboxData {
                            file: hash(),
                            mail_from: "me@example.com".into(),
                            rcpt_to: vec!["a@x.io".into(), "b@x.io\r\nDATA".into()],
                            thread_anchor: Some("a@x>\r\nBcc: c@x".into()),
                            sign: Some("rot13".into()),
                            ..Default::default()
                        },
                        OutboxData {
                            file: "../secret".into(),
                            mail_from: "me@example.com".into(),
                            ..Default::default()
                        },
                    ],
                    drafts: vec![DraftData {
                        to: vec!["a@x.io\nb@x.io".into(), " ".into()],
                        message_id: Some("a b".into()),
                        quoted_html: Some("<p>".into()),
                        ..Default::default()
                    }],
                    snoozes: vec![SnoozeData { messages: vec!["a@x\r\nb".into()], ..Default::default() }],
                    ..Default::default()
                },
                AccountData { email: "no address".into(), ..Default::default() },
            ],
            ..Default::default()
        };
        assert_eq!(clean(&mut data).unwrap(), 3, "an account, a snooze and a message");
        let account = &data.accounts[0];
        assert_eq!((account.label.as_str(), &account.imap), ("Work label", &None));
        assert!(account.smtp.is_some());
        assert_eq!(account.outbox.len(), 1);
        assert_eq!(account.outbox[0].rcpt_to, ["a@x.io"]);
        assert_eq!((&account.outbox[0].thread_anchor, &account.outbox[0].sign), (&None, &None));
        assert_eq!(account.drafts[0].to, ["a@x.io b@x.io"]);
        assert_eq!((&account.drafts[0].message_id, &account.drafts[0].quoted_html), (&None, &None));
        assert!(account.snoozes.is_empty());
    }

    /// What was written in an account that cannot be put back stays, without
    /// one and as clean as any other draft.
    #[test]
    fn drafts_of_an_account_without_a_usable_address_stay() {
        let draft = DraftData {
            subject: "Hello\nthere".into(),
            message_id: Some("draft@example.com".into()),
            from: Some("alias@example.com".into()),
            ..Default::default()
        };
        let account = AccountData { email: "broken".into(), drafts: vec![draft], ..Default::default() };
        let mut data = LocalData { accounts: vec![account], ..Default::default() };
        assert_eq!(clean(&mut data).unwrap(), 1, "the account");
        let left = DraftData { subject: "Hello there".into(), ..Default::default() };
        assert_eq!(data, LocalData { left_drafts: vec![left], ..Default::default() });
    }

    /// A rule with a word this build does not know is dropped whole: with a
    /// part missing it would do something else.
    #[test]
    fn a_rule_is_kept_only_whole() {
        let rule = |field: &str, kind: &str| RuleData {
            name: "Bills".into(),
            match_mode: "all".into(),
            conditions: vec![RuleConditionData { field: field.into(), test: "contains".into(), text: "bill".into() }],
            actions: vec![RuleActionData { kind: kind.into(), mailbox: None }],
            enabled: true,
            ..RuleData::default()
        };
        assert!(clean_rule(&mut rule("subject", "star")));
        assert!(clean_rule(&mut rule("subject", "move_to")), "a folder that is gone is a state rules have");
        assert!(!clean_rule(&mut rule("subject", "forward_to_stranger")));
        assert!(!clean_rule(&mut rule("mood", "star")));
        assert!(!clean_rule(&mut rule("has_attachment", "star")), "a test its field does not have");
        assert!(!clean_rule(&mut RuleData { conditions: Vec::new(), ..rule("subject", "star") }));
    }

    #[test]
    fn lists_no_backup_has_are_refused() {
        let mut data = LocalData { blocked_senders: vec![SenderData::default(); MAX_ITEMS + 1], ..Default::default() };
        assert!(matches!(clean(&mut data), Err(BackupError::TooLarge)));
        let mut data = LocalData { accounts: vec![AccountData::default(); MAX_ACCOUNTS + 1], ..Default::default() };
        assert!(matches!(clean(&mut data), Err(BackupError::TooLarge)));
    }
}
