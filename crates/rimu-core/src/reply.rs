//! Starting a reply or a forward: who it goes to, its subject and the
//! original (quoted in Markdown for a reply, carried along whole for a forward).

use rimu_mime::{
    attachment_data, display_body, inline_part, no_extract, parse_message, parse_message_uncapped, OutgoingAttachment,
};
use rimu_model::{Address, DocId};

use crate::compose::Draft;
use crate::error::{CoreError, Result};
use crate::quoted::forwarded_original;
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
    /// two empty lines followed by the original quoted in Markdown. A
    /// message opened from a file is answered from the first account it was
    /// sent to, else the first account. Returns the draft, ready to edit
    /// and pass to [`Core::send`], or a not-found error when there is no
    /// account.
    pub fn reply_draft(&self, doc_id: DocId, reply_all: bool) -> Result<Draft> {
        let details = self.message_details(doc_id)?;
        let account_id = self.answering_account(doc_id, details.to.iter().chain(&details.cc))?;
        let mine = self.own_addresses(account_id)?;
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
            quoted: None,
            attachments: Vec::new(),
        })
    }

    /// Make a draft that sits in a Drafts mailbox editable here.
    ///
    /// Input: the message. If it is the server copy of a draft written in
    /// Rimu, that local draft is returned. A draft written in another mail
    /// client is turned into a local draft: recipients, subject, the plain
    /// text as the Markdown body, its regular attachments, and the message
    /// it answers when that one is stored. The local draft takes the server
    /// copy's place: lists show it instead, and saving it replaces the copy
    /// on the server. Returns the draft's id, or `None` when the message is
    /// not in a Drafts mailbox (a message opened from a file never is).
    pub fn edit_draft_message(&self, doc_id: DocId) -> Result<Option<rimu_store::DraftId>> {
        if crate::file_messages::is_file_id(doc_id) {
            return Ok(None);
        }
        if let Some(existing) = self.store().draft_of_message(doc_id)? {
            return Ok(Some(existing));
        }
        let in_drafts =
            self.store().mailboxes_of(doc_id)?.iter().any(|(_, role)| *role == Some(rimu_store::MailboxRole::Drafts));
        if !in_drafts {
            return Ok(None);
        }
        let account = self.store().message_account(doc_id)?;
        let raw = self.store().raw_message(doc_id)?;
        let parsed = parse_message_uncapped(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let emails = |list: &[Address]| list.iter().filter_map(|address| address.email.clone()).collect::<Vec<_>>();
        let regular = parsed.attachments.iter().filter(|attachment| !attachment.inline).count();
        let attachments = (0..regular)
            .filter_map(|index| attachment_data(&raw, index))
            .map(|file| rimu_store::DraftAttachment {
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
        let content = rimu_store::DraftContent {
            account,
            from,
            to: emails(&parsed.to),
            cc: emails(&parsed.cc),
            bcc: emails(&parsed.bcc),
            subject: parsed.subject.clone(),
            markdown: parsed.body_text.replace("\r\n", "\n"),
            in_reply_to: None,
            quoted: None,
            attachments,
        };
        let answers = parsed.in_reply_to.first().or(parsed.references.last()).map(String::as_str);
        Ok(Some(self.store().adopt_draft(doc_id, &content, answers, crate::actions::unix_now())?))
    }

    /// Every address an account can send from, lower-cased.
    ///
    /// Input: the account. Returns its own address and its aliases, or
    /// a not-found error when the account does not exist.
    pub(crate) fn own_addresses(&self, account: rimu_store::AccountId) -> Result<Vec<String>> {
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
    /// `Fwd: ` prefix, and a Markdown body of two empty lines to type in.
    /// The original travels apart from the Markdown, as the draft's quoted
    /// original: a "Forwarded message" block (sender, date, subject,
    /// recipients) followed by the original as it is shown: its HTML made
    /// safe to send (known trackers and tracking pixels removed, inline
    /// images still `cid:`), or its plain text. The original's regular
    /// attachments are attached again, and so is every inline image its HTML
    /// refers to. A forward starts its own conversation. A message opened
    /// from a file is forwarded from the account chosen as for
    /// [`Core::reply_draft`]. Returns the draft, ready to edit and pass to
    /// [`Core::send`].
    pub fn forward_draft(&self, doc_id: DocId) -> Result<Draft> {
        let raw = self.raw_message(doc_id)?;
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let account_id = self.answering_account(doc_id, parsed.to.iter().chain(&parsed.cc))?;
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
        let (trackers, _) = self.tracker_lists().current();
        let original = forwarded_original(&parsed, display_body(&raw), &trackers);
        // Images the original shows inside its text travel as inline images again.
        for content_id in original.content_ids {
            if let Some(part) = inline_part(&raw, &content_id) {
                let filename = parsed
                    .attachments
                    .iter()
                    .find(|attachment| attachment.content_id.as_deref() == Some(content_id.as_str()))
                    .and_then(|attachment| attachment.filename.clone())
                    .unwrap_or_else(|| content_id.clone());
                attachments.push(OutgoingAttachment {
                    filename,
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
            markdown: "\n\n".to_string(),
            in_reply_to: None,
            forward_of: Some(doc_id),
            quoted: Some(original.quoted),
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
pub(crate) fn addressed_to<'a>(mine: &[String], recipients: impl Iterator<Item = &'a Address>) -> Option<String> {
    recipients
        .filter_map(|address| address.email.as_deref())
        .map(|email| email.trim().to_lowercase())
        .find(|email| mine.contains(email))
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
    if trimmed.get(..3).is_some_and(|start| start.eq_ignore_ascii_case("re:")) {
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
    fn forwards_get_one_prefix() {
        assert_eq!(forward_subject("Lunch"), "Fwd: Lunch");
        assert_eq!(forward_subject(" FW: Lunch"), "FW: Lunch");
        assert_eq!(forward_subject("fwd: Lunch"), "fwd: Lunch");
    }

    #[test]
    fn subjects_get_one_prefix() {
        assert_eq!(reply_subject("Lunch"), "Re: Lunch");
        assert_eq!(reply_subject(" RE: Lunch "), "RE: Lunch");
        assert_eq!(reply_subject(""), "Re: ");
        assert_eq!(reply_subject("Ré"), "Re: Ré");
    }

    #[test]
    fn subjects_with_multibyte_characters_at_the_prefix_boundary_do_not_panic() {
        assert_eq!(reply_subject("Привет"), "Re: Привет");
        assert_eq!(reply_subject("🎉 Party"), "Re: 🎉 Party");
        assert_eq!(reply_subject("a€"), "Re: a€");
        assert_eq!(reply_subject("RE: x"), "RE: x");
        assert_eq!(reply_subject("re: x"), "re: x");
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
