//! Mapping IMAP mailbox attributes to Shide's mailbox roles.

use async_imap::types::NameAttribute;
use shide_store::MailboxRole;

/// What LIST says about one mailbox.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Listing {
    /// False for `\Noselect` containers, which hold no messages.
    pub selectable: bool,
    /// Special role from SPECIAL-USE attributes or the name `INBOX`.
    pub role: Option<MailboxRole>,
}

/// Interpret a LIST response line.
///
/// Inputs: the mailbox name and its attributes. Returns whether the mailbox
/// can be opened and its role, if the server declares one.
pub(crate) fn classify(name: &str, attributes: &[NameAttribute<'_>]) -> Listing {
    let mut selectable = true;
    let mut role = name.eq_ignore_ascii_case("INBOX").then_some(MailboxRole::Inbox);
    for attribute in attributes {
        match attribute {
            NameAttribute::NoSelect => selectable = false,
            NameAttribute::All => role = Some(MailboxRole::All),
            NameAttribute::Archive => role = Some(MailboxRole::Archive),
            NameAttribute::Drafts => role = Some(MailboxRole::Drafts),
            NameAttribute::Junk => role = Some(MailboxRole::Junk),
            NameAttribute::Sent => role = Some(MailboxRole::Sent),
            NameAttribute::Trash => role = Some(MailboxRole::Trash),
            NameAttribute::Extension(text) => {
                // RFC 5258 spells it `\NonExistent`; treat it like `\Noselect`.
                if text.eq_ignore_ascii_case("\\NonExistent") {
                    selectable = false;
                }
            }
            NameAttribute::NoInferiors | NameAttribute::Marked | NameAttribute::Unmarked | NameAttribute::Flagged => {}
            // `NameAttribute` is a non-exhaustive enum from imap-proto:
            // attributes added by future versions carry no role for us.
            _ => {}
        }
    }
    Listing { selectable, role }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inbox_by_name_and_special_use_by_attribute() {
        assert_eq!(classify("inbox", &[]).role, Some(MailboxRole::Inbox));
        assert_eq!(classify("[Gmail]/All Mail", &[NameAttribute::All]).role, Some(MailboxRole::All));
        assert_eq!(classify("Bin", &[NameAttribute::Trash]).role, Some(MailboxRole::Trash));
        assert_eq!(classify("Spam", &[NameAttribute::Junk]).role, Some(MailboxRole::Junk));
        assert_eq!(classify("Work", &[NameAttribute::Marked]), Listing { selectable: true, role: None });
    }

    #[test]
    fn containers_are_not_selectable() {
        assert!(!classify("[Gmail]", &[NameAttribute::NoSelect]).selectable);
        assert!(!classify("Gone", &[NameAttribute::Extension("\\NonExistent".into())]).selectable);
    }
}
