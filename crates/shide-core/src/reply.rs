//! Starting a reply: who it goes to, its subject and the quoted original.

use shide_model::{Address, DocId};

use crate::compose::Draft;
use crate::error::Result;
use crate::Core;

/// Lines of the original quoted in a reply at most; longer mail is cut with a note.
const MAX_QUOTED_LINES: usize = 200;

impl Core {
    /// Prepare a reply to a message.
    ///
    /// Inputs: the message and whether to reply to everyone. The reply goes
    /// to `Reply-To` if present, otherwise to the sender; "reply all" also
    /// keeps the other `To` and `Cc` recipients, minus the user's own
    /// address. The subject gets one `Re: ` prefix, and the body starts with
    /// two empty lines followed by the original quoted in Markdown. Returns
    /// the draft, ready to edit and pass to [`Core::send`].
    pub fn reply_draft(&self, doc_id: DocId, reply_all: bool) -> Result<Draft> {
        let account_id = self.store().message_account(doc_id)?;
        let me = self.store().account(account_id)?.email.to_lowercase();
        let details = self.message_details(doc_id)?;
        let is_me = |address: &Address| address.email.as_deref().is_some_and(|email| email.to_lowercase() == me);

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
            to,
            cc,
            bcc: Vec::new(),
            subject: reply_subject(&details.subject),
            markdown: format!("\n\n{}", quote(&author, &details.body_text)),
            in_reply_to: Some(doc_id),
            attachments: Vec::new(),
        })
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
