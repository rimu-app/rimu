//! Starting a reply or a forward: who it goes to, its subject and the
//! original's text.

use shide_mime::{attachment_data, inline_part, no_extract, parse_message, OutgoingAttachment};
use shide_model::{Address, DocId};

use crate::compose::Draft;
use crate::error::{CoreError, Result};
use crate::Core;

/// Lines of the original quoted in a reply at most; longer mail is cut with a note.
const MAX_QUOTED_LINES: usize = 200;

impl Core {
    /// Prepare a reply to a message.
    ///
    /// Inputs: the message and whether to reply to everyone. The reply goes
    /// to `Reply-To` if present, otherwise to the sender; "reply all" also
    /// keeps the other `To` and `Cc` recipients, minus the user's own
    /// addresses (the account's address and its aliases). It is sent from
    /// the address the original was sent to when that is one of them,
    /// otherwise from the account's default. The subject gets one `Re: ` prefix, and the body starts with
    /// two empty lines followed by the original quoted in Markdown. Returns
    /// the draft, ready to edit and pass to [`Core::send`].
    pub fn reply_draft(&self, doc_id: DocId, reply_all: bool) -> Result<Draft> {
        let account_id = self.store().message_account(doc_id)?;
        let mine = self.own_addresses(account_id)?;
        let details = self.message_details(doc_id)?;
        let is_me = |address: &Address| {
            address.email.as_deref().is_some_and(|email| mine.contains(&email.trim().to_lowercase()))
        };
        let from = addressed_to(&mine, details.to.iter().chain(&details.cc));

        let mut to: Vec<Address> =
            if details.reply_to.is_empty() { details.from.clone() } else { details.reply_to.clone() };
        let mut cc: Vec<Address> = Vec::new();
        if reply_all {
            to.extend(details.to.iter().filter(|a| !is_me(a)).cloned());
            cc.extend(details.cc.iter().filter(|a| !is_me(a)).cloned());
        }
        dedupe(&mut to, &[]);
        let already = to.clone();
        dedupe(&mut cc, &already);

        let author = details.from.first().map(Address::display).unwrap_or_default();
        Ok(Draft {
            account: account_id,
            from,
            to,
            cc,
            bcc: Vec::new(),
            subject: reply_subject(&details.subject),
            markdown: format!("\n\n{}", quote(&author, &details.body_text)),
            in_reply_to: Some(doc_id),
            forward_of: None,
            attachments: Vec::new(),
        })
    }

    /// Make a draft that sits in a Drafts mailbox editable here.
    ///
    /// Input: the message. If it is the server copy of a draft written in
    /// Shide, that local draft is returned. A draft written in another mail
    /// client is turned into a local draft: recipients, subject, the plain
    /// text as the Markdown body, its regular attachments, and the message
    /// it answers when that one is stored. The local draft takes the server
    /// copy's place: lists show it instead, and saving it replaces the copy
    /// on the server. Returns the draft's id, or `None` when the message is
    /// not in a Drafts mailbox.
    pub fn edit_draft_message(&self, doc_id: DocId) -> Result<Option<shide_store::DraftId>> {
        if let Some(existing) = self.store().draft_of_message(doc_id)? {
            return Ok(Some(existing));
        }
        let in_drafts =
            self.store().mailboxes_of(doc_id)?.iter().any(|(_, role)| *role == Some(shide_store::MailboxRole::Drafts));
        if !in_drafts {
            return Ok(None);
        }
        let account = self.store().message_account(doc_id)?;
        let raw = self.store().raw_message(doc_id)?;
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let emails = |list: &[Address]| list.iter().filter_map(|address| address.email.clone()).collect::<Vec<_>>();
        let regular = parsed.attachments.iter().filter(|attachment| !attachment.inline).count();
        let attachments = (0..regular)
            .filter_map(|index| attachment_data(&raw, index))
            .map(|file| shide_store::DraftAttachment {
                filename: file.filename,
                mime: file.mime,
                inline_cid: None,
                data: file.data,
            })
            .collect();
        let mine = self.own_addresses(account)?;
        let from = parsed
            .from
            .iter()
            .filter_map(|address| address.email.as_deref())
            .map(|email| email.trim().to_lowercase())
            .find(|email| mine.contains(email));
        let content = shide_store::DraftContent {
            account,
            from,
            to: emails(&parsed.to),
            cc: emails(&parsed.cc),
            bcc: emails(&parsed.bcc),
            subject: parsed.subject.clone(),
            markdown: parsed.body_text.replace("\r\n", "\n"),
            in_reply_to: None,
            attachments,
        };
        let answers = parsed.in_reply_to.first().or(parsed.references.last()).map(String::as_str);
        Ok(Some(self.store().adopt_draft(doc_id, &content, answers, crate::actions::unix_now())?))
    }

    /// Every address an account can send from, lower-cased.
    fn own_addresses(&self, account: shide_store::AccountId) -> Result<Vec<String>> {
        Ok(self
            .store()
            .sender_addresses(account)?
            .into_iter()
            .map(|address| address.email.trim().to_lowercase())
            .collect())
    }

    /// Prepare a forward of a message.
    ///
    /// Input: the message. The draft has no recipients, the subject with one
    /// `Fwd: ` prefix, and a body that starts with two empty lines followed
    /// by a "Forwarded message" block (sender, date, subject, recipients)
    /// and the original text, unquoted. The original's regular attachments
    /// are attached again, and so are the inline images its text refers to
    /// as `cid:` Markdown images; inline images that only the HTML part
    /// shows are not carried over. A forward
    /// starts its own conversation. Returns the draft, ready to edit and pass
    /// to [`Core::send`].
    pub fn forward_draft(&self, doc_id: DocId) -> Result<Draft> {
        let account_id = self.store().message_account(doc_id)?;
        let raw = self.store().raw_message(doc_id)?;
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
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
        // Images the text itself refers to (`![alt](cid:<id>)`, as mail
        // written in Markdown has them) travel as inline images again.
        for content_id in cid_references(&parsed.body_text) {
            if let Some(part) = inline_part(&raw, &content_id) {
                attachments.push(OutgoingAttachment {
                    filename: content_id.clone(),
                    mime: part.mime,
                    data: part.data,
                    inline_cid: Some(content_id),
                });
            }
        }
        let mine = self.own_addresses(account_id)?;
        Ok(Draft {
            account: account_id,
            from: addressed_to(&mine, parsed.to.iter().chain(&parsed.cc)),
            to: Vec::new(),
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: forward_subject(&parsed.subject),
            markdown: format!(
                "\n\n{}",
                forwarded_block(&parsed.from, parsed.date, &parsed.subject, &parsed.to, &parsed.body_text)
            ),
            in_reply_to: None,
            forward_of: Some(doc_id),
            attachments,
        })
    }
}

/// The address to answer from: the first of the original's recipients that
/// is one of the user's own addresses.
///
/// Inputs: the user's addresses (lower-cased) and the original's `To` then
/// `Cc`. Returns `None` when the original was sent to none of them (a
/// mailing list, a Bcc), which means the account's default.
fn addressed_to<'a>(mine: &[String], recipients: impl Iterator<Item = &'a Address>) -> Option<String> {
    recipients
        .filter_map(|address| address.email.as_deref())
        .map(|email| email.trim().to_lowercase())
        .find(|email| mine.contains(email))
}

/// The content ids of the Markdown images in a text: every `](cid:<id>)`,
/// once each, in order of appearance.
fn cid_references(text: &str) -> Vec<String> {
    let mut ids: Vec<String> = Vec::new();
    let mut rest = text;
    while let Some(start) = rest.find("](cid:") {
        rest = &rest[start + 6..];
        let end = rest.find(')').unwrap_or(rest.len());
        let id = rest[..end].trim().to_string();
        if !id.is_empty() && !ids.contains(&id) {
            ids.push(id);
        }
        rest = &rest[end..];
    }
    ids
}

/// The subject of a forward.
///
/// Input: the original subject. Returns it with exactly one `Fwd: ` prefix
/// (an existing `Fwd:` or `Fw:` is kept as it is).
fn forward_subject(subject: &str) -> String {
    let trimmed = subject.trim();
    let lower = trimmed.to_lowercase();
    if lower.starts_with("fwd:") || lower.starts_with("fw:") {
        trimmed.to_string()
    } else {
        format!("Fwd: {trimmed}")
    }
}

/// The "Forwarded message" block of a forward, in Markdown.
///
/// Inputs: the original's senders, date (Unix seconds), subject, `To`
/// recipients and plain text. Header lines end in a Markdown hard break so
/// they stay on separate lines; empty headers are left out. Returns the
/// block followed by the text.
fn forwarded_block(from: &[Address], date: Option<i64>, subject: &str, to: &[Address], body: &str) -> String {
    let people = |list: &[Address]| list.iter().map(Address::display).collect::<Vec<_>>().join(", ");
    let mut lines = vec!["---------- Forwarded message ----------".to_string()];
    if !from.is_empty() {
        lines.push(format!("From: {}", people(from)));
    }
    if let Some(date) = date {
        lines.push(format!("Date: {}", utc_date(date)));
    }
    lines.push(format!("Subject: {}", subject.trim()));
    if !to.is_empty() {
        lines.push(format!("To: {}", people(to)));
    }
    format!("{}\n\n{}\n", lines.join("  \n"), body.trim())
}

/// A Unix time as `16 Nov 2026 10:00 UTC`.
///
/// Input: seconds since the epoch. Uses the proleptic Gregorian calendar.
fn utc_date(seconds: i64) -> String {
    const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    let days = seconds.div_euclid(86_400);
    let of_day = seconds.rem_euclid(86_400);
    // Civil date from a day count (Howard Hinnant's algorithm).
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let day_of_era = z.rem_euclid(146_097);
    let year_of_era = (day_of_era - day_of_era / 1_460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let shifted_month = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * shifted_month + 2) / 5 + 1;
    let month = if shifted_month < 10 { shifted_month + 3 } else { shifted_month - 9 };
    let year = year_of_era + era * 400 + i64::from(month <= 2);
    format!("{day} {} {year} {:02}:{:02} UTC", MONTHS[(month - 1) as usize], of_day / 3_600, of_day % 3_600 / 60)
}

/// Remove repeated addresses, and addresses already in another list.
///
/// Inputs: the list to clean in place and the addresses to exclude.
/// Comparison is by e-mail address, ignoring case.
fn dedupe(list: &mut Vec<Address>, exclude: &[Address]) {
    let key = |a: &Address| a.email.as_deref().unwrap_or_default().to_lowercase();
    let mut seen: Vec<String> = exclude.iter().map(key).collect();
    list.retain(|address| {
        let k = key(address);
        if k.is_empty() || seen.contains(&k) {
            return false;
        }
        seen.push(k);
        true
    });
}

/// The subject of a reply.
///
/// Input: the original subject. Returns it with exactly one `Re: ` prefix.
fn reply_subject(subject: &str) -> String {
    let trimmed = subject.trim();
    if trimmed.len() >= 3 && trimmed[..3].eq_ignore_ascii_case("re:") {
        trimmed.to_string()
    } else {
        format!("Re: {trimmed}")
    }
}

/// Quote a message body in Markdown.
///
/// Inputs: who wrote the original and its plain text. Returns an attribution
/// line followed by the text with every line prefixed `> `; very long mail is
/// cut after [`MAX_QUOTED_LINES`] lines.
fn quote(author: &str, body: &str) -> String {
    let mut out = if author.is_empty() { String::new() } else { format!("{author} wrote:\n\n") };
    let lines: Vec<&str> = body.trim().lines().collect();
    for line in lines.iter().take(MAX_QUOTED_LINES) {
        out.push_str(if line.is_empty() { ">" } else { "> " });
        out.push_str(line.trim_end());
        out.push('\n');
    }
    if lines.len() > MAX_QUOTED_LINES {
        out.push_str("> […]\n");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn forwards_get_one_prefix_and_a_header_block() {
        assert_eq!(forward_subject("Lunch"), "Fwd: Lunch");
        assert_eq!(forward_subject(" FW: Lunch"), "FW: Lunch");
        assert_eq!(forward_subject("fwd: Lunch"), "fwd: Lunch");
        assert_eq!(
            cid_references("a ![x](cid:one.png) b ![y](cid:two) ![x](cid:one.png) [l](https://x)"),
            ["one.png", "two"]
        );
        assert_eq!(utc_date(1_794_823_200), "16 Nov 2026 10:00 UTC");
        assert_eq!(utc_date(0), "1 Jan 1970 00:00 UTC");
        assert_eq!(utc_date(951_782_399), "28 Feb 2000 23:59 UTC");
        assert_eq!(utc_date(951_782_400), "29 Feb 2000 00:00 UTC");
        let anna = Address { name: Some("Anna".into()), email: Some("a@x.io".into()) };
        let block = forwarded_block(std::slice::from_ref(&anna), Some(0), " Lunch ", &[], "Pizza?\n");
        assert_eq!(
            block,
            "---------- Forwarded message ----------  \nFrom: Anna <a@x.io>  \nDate: 1 Jan 1970 00:00 UTC  \nSubject: Lunch\n\nPizza?\n"
        );
    }

    #[test]
    fn subjects_get_one_prefix() {
        assert_eq!(reply_subject("Lunch"), "Re: Lunch");
        assert_eq!(reply_subject(" RE: Lunch "), "RE: Lunch");
        assert_eq!(reply_subject(""), "Re: ");
        assert_eq!(reply_subject("Ré"), "Re: Ré");
    }

    #[test]
    fn quoting_prefixes_every_line_and_cuts_long_mail() {
        assert_eq!(quote("Anna <a@x.io>", "Hi,\n\nsee you\n"), "Anna <a@x.io> wrote:\n\n> Hi,\n>\n> see you\n");
        let long = "line\n".repeat(MAX_QUOTED_LINES + 5);
        let quoted = quote("", &long);
        assert_eq!(quoted.lines().count(), MAX_QUOTED_LINES + 1);
        assert!(quoted.ends_with("> […]\n"));
    }
}
