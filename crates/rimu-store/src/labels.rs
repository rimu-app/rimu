//! Finding mailboxes by the exact name of a label or folder, as `label:` in
//! a search names them.
//!
//! `in:` takes a piece of a name; `label:` takes the name itself, written as
//! Gmail writes it in a search: letter case does not count, `-` can stand
//! for a space, and `/` stands between a label and the one inside it (Gmail
//! also writes `-` there).

use crate::db::Store;
use crate::error::Result;
use crate::mailbox_name::decode_mailbox_name;
use crate::types::{MailboxId, MailboxRole};

/// A label's name in the one spelling names are compared in.
///
/// Inputs: the name as people read it and the character the server puts
/// between a folder and the one inside it, if known. Returns the name in
/// lower case, with `-` for every space and `/` for that character.
pub fn label_spelling(name: &str, delimiter: Option<char>) -> String {
    name.trim()
        .chars()
        .map(|c| match c {
            c if Some(c) == delimiter => '/',
            c if c.is_whitespace() => '-',
            c => c,
        })
        .collect::<String>()
        .to_lowercase()
}

/// Whether a label as typed names a mailbox.
///
/// Inputs: the label, the mailbox name as the server lists it and the
/// server's delimiter. The label is the whole name (`work/projects`, also
/// written `work-projects`) or the end of it from a folder on (`projects`,
/// and `starred` for `[Gmail]/Starred`). Returns true when it is.
fn names_mailbox(label: &str, name: &str, delimiter: Option<char>) -> bool {
    let wanted = label_spelling(label, delimiter);
    let full = label_spelling(&decode_mailbox_name(name), delimiter);
    let is_it = |path: &str| path == wanted || path.replace('/', "-") == wanted;
    !wanted.is_empty() && (is_it(&full) || full.match_indices('/').any(|(at, _)| is_it(&full[at + 1..])))
}

impl Store {
    /// Find mailboxes by the name of a label or folder, across all accounts.
    ///
    /// Input: the text of a `label:` search filter. A mailbox matches when
    /// the text is its name (see the module description) or names its role
    /// ([`MailboxRole::named`]: "spam" finds "Junk Email"). Returns the
    /// matching mailbox ids, none when there is no such label.
    pub fn mailboxes_labelled(&self, label: &str) -> Result<Vec<MailboxId>> {
        let role = MailboxRole::named(label);
        let mut found = Vec::new();
        for account in self.accounts()? {
            for mailbox in self.mailboxes(account.id)? {
                if (role.is_some() && mailbox.role == role) || names_mailbox(label, &mailbox.name, mailbox.delimiter) {
                    found.push(mailbox.id);
                }
            }
        }
        Ok(found)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A label is its whole name or its end, in any case, with Gmail's `-`.
    #[test]
    fn a_label_is_named_whole() {
        let cases = [
            ("work", "Work", true),
            ("Old-Projects", "Old Projects", true),
            ("old projects", "Old Projects", true),
            ("work/old-projects", "Work/Old Projects", true),
            ("work-old-projects", "Work/Old Projects", true),
            ("old-projects", "Work/Old Projects", true),
            ("starred", "[Gmail]/Starred", true),
            ("счета", "&BCEERwQ1BEIEMA-", true),
            ("wor", "Work", false),
            ("projects", "Work/Old Projects", false),
            ("work", "Work/Old Projects", false),
            ("work", "Homework", false),
            ("", "Work", false),
            (" ", "Work", false),
        ];
        for (label, name, expected) in cases {
            assert_eq!(names_mailbox(label, name, Some('/')), expected, "{label} {name}");
        }
    }

    /// `/` stands for the server's own delimiter, which works too.
    #[test]
    fn a_slash_stands_for_the_servers_delimiter() {
        assert!(names_mailbox("work/plans", "INBOX.Work.Plans", Some('.')));
        assert!(names_mailbox("work.plans", "INBOX.Work.Plans", Some('.')));
        assert!(names_mailbox("v1.2", "v1.2", Some('/')));
        assert!(!names_mailbox("2", "v1.2", Some('/')));
        assert!(names_mailbox("work", "Work", None));
    }
}
