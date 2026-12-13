//! Mapping IMAP mailbox attributes to Rimu's mailbox roles.

use async_imap::types::NameAttribute;
use rimu_store::MailboxRole;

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

/// Folder names taken as the archive when the server marks none, in order of preference.
const ARCHIVE_NAMES: [&str; 2] = ["Archive", "Archives"];

/// Pick an archive mailbox by name for a server that declares none.
///
/// Input: every selectable mailbox with its declared role. When no mailbox
/// has the archive role and none is "All Mail" (where archiving means
/// leaving the inbox), a mailbox whose name, or last path part after `/` or
/// `.`, is "Archive" is chosen, then "Archives" (case does not matter; a
/// top-level folder wins over a nested one). Returns its position, or `None`
/// when the server has an archive already or no such folder.
pub(crate) fn archive_by_name(mailboxes: &[(&str, Option<MailboxRole>)]) -> Option<usize> {
    let declared = |role: MailboxRole| mailboxes.iter().any(|(_, r)| *r == Some(role));
    if declared(MailboxRole::Archive) || declared(MailboxRole::All) {
        return None;
    }
    let leaf = |name: &'_ str| name.rsplit(['/', '.']).next().unwrap_or(name).to_string();
    for wanted in ARCHIVE_NAMES {
        let exact = mailboxes.iter().position(|(name, role)| role.is_none() && name.eq_ignore_ascii_case(wanted));
        let nested =
            || mailboxes.iter().position(|(name, role)| role.is_none() && leaf(name).eq_ignore_ascii_case(wanted));
        if let Some(found) = exact.or_else(nested) {
            return Some(found);
        }
    }
    None
}

/// Folder names taken as the spam folder when the server marks none, in order of preference.
const JUNK_NAMES: [&str; 5] = ["Spam", "Junk", "Junk Email", "Junk E-mail", "Bulk Mail"];

/// Pick a spam mailbox by name for a server that declares none.
///
/// Input: every selectable mailbox with its declared role. When no mailbox
/// has the junk role (`\Junk` always wins), a mailbox with no role whose
/// name, or last path part after `/` or `.`, is "Spam" is chosen, then
/// "Junk", "Junk Email", "Junk E-mail" and "Bulk Mail" (case does not
/// matter; a top-level folder wins over a nested one, so "[Gmail]/Spam" is
/// found by its last part). Returns its position, or `None` when the server
/// has a spam folder already or no such folder.
pub(crate) fn junk_by_name(mailboxes: &[(&str, Option<MailboxRole>)]) -> Option<usize> {
    if mailboxes.iter().any(|(_, role)| *role == Some(MailboxRole::Junk)) {
        return None;
    }
    let leaf = |name: &'_ str| name.rsplit(['/', '.']).next().unwrap_or(name).to_string();
    for wanted in JUNK_NAMES {
        let exact = mailboxes.iter().position(|(name, role)| role.is_none() && name.eq_ignore_ascii_case(wanted));
        let nested =
            || mailboxes.iter().position(|(name, role)| role.is_none() && leaf(name).eq_ignore_ascii_case(wanted));
        if let Some(found) = exact.or_else(nested) {
            return Some(found);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_spam_folder_is_found_by_name_only_when_none_is_declared() {
        let inbox = ("INBOX", Some(MailboxRole::Inbox));
        for name in ["Spam", "spam", "Junk", "Junk Email", "Junk E-mail", "junk e-mail", "Bulk Mail", "BULK MAIL"] {
            assert_eq!(junk_by_name(&[inbox, ("Work", None), (name, None)]), Some(2), "{name}");
        }
        assert_eq!(junk_by_name(&[inbox, ("[Gmail]/Spam", None)]), Some(1), "the last path part counts");
        assert_eq!(junk_by_name(&[inbox, ("INBOX.Junk", None)]), Some(1));
        assert_eq!(junk_by_name(&[inbox, ("Junk", None), ("Spam", None)]), Some(2), "Spam is preferred over Junk");
        assert_eq!(junk_by_name(&[("Work/Spam", None), ("Spam", None)]), Some(1), "top level wins");
        assert_eq!(junk_by_name(&[("Filtered", Some(MailboxRole::Junk)), ("Spam", None)]), None, "a declared one wins");
        assert_eq!(junk_by_name(&[("Spam", Some(MailboxRole::Trash)), ("Work", None)]), None, "a folder with a role is left");
        assert_eq!(junk_by_name(&[inbox, ("Spam reports", None), ("Not Junk", None)]), None, "whole names only");
    }

    #[test]
    fn an_archive_folder_is_found_by_name_only_when_none_is_declared() {
        let plain = [("INBOX", Some(MailboxRole::Inbox)), ("Archives", None), ("Work", None), ("archive", None)];
        assert_eq!(archive_by_name(&plain), Some(3), "Archive is preferred over Archives");
        assert_eq!(archive_by_name(&plain[..3]), Some(1));
        assert_eq!(archive_by_name(&[("INBOX", Some(MailboxRole::Inbox)), ("INBOX.Archive", None)]), Some(1));
        assert_eq!(archive_by_name(&[("Work/Archive", None), ("Archive", None)]), Some(1), "top level wins");
        assert_eq!(archive_by_name(&[("Old", Some(MailboxRole::Archive)), ("Archive", None)]), None);
        assert_eq!(archive_by_name(&[("[Gmail]/All Mail", Some(MailboxRole::All)), ("Archive", None)]), None);
        assert_eq!(archive_by_name(&[("Archive", Some(MailboxRole::Trash)), ("Work", None)]), None);
    }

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
