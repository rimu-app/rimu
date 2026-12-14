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
    /// The hierarchy delimiter the server gives the mailbox, if any.
    pub delimiter: Option<char>,
}

/// Interpret a LIST response line.
///
/// Inputs: the mailbox name and its attributes. Returns whether the mailbox
/// can be opened and its role, if the server declares one; the delimiter is
/// left `None` for the caller to fill in from the line.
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
    Listing { selectable, role, delimiter: None }
}

/// The last part of a mailbox's path.
///
/// Inputs: the name and the server's delimiter. With a known delimiter the
/// name is split on it alone; while it is unknown, on `/` and `.`, the two
/// servers use. Returns the part after the last delimiter (the whole name
/// without one).
fn leaf(name: &str, delimiter: Option<char>) -> &str {
    match delimiter {
        Some(delimiter) => name.rsplit(delimiter).next().unwrap_or(name),
        None => name.rsplit(['/', '.']).next().unwrap_or(name),
    }
}

/// Folder names taken as the archive when the server marks none, in order of preference.
const ARCHIVE_NAMES: [&str; 2] = ["Archive", "Archives"];

/// Pick an archive mailbox by name for a server that declares none.
///
/// Inputs: every selectable mailbox with its declared role, and the
/// account's hierarchy delimiter when the listing gave one. When no mailbox
/// has the archive role and none is "All Mail" (where archiving means
/// leaving the inbox), a mailbox whose name, or last path part (after the
/// delimiter; after `/` or `.` while it is unknown), is "Archive" is chosen,
/// then "Archives" (case does not matter; a top-level folder wins over a
/// nested one). Returns its position, or `None` when the server has an
/// archive already or no such folder.
pub(crate) fn archive_by_name(mailboxes: &[(&str, Option<MailboxRole>)], delimiter: Option<char>) -> Option<usize> {
    let declared = |role: MailboxRole| mailboxes.iter().any(|(_, r)| *r == Some(role));
    if declared(MailboxRole::Archive) || declared(MailboxRole::All) {
        return None;
    }
    for wanted in ARCHIVE_NAMES {
        let exact = mailboxes.iter().position(|(name, role)| role.is_none() && name.eq_ignore_ascii_case(wanted));
        let nested = || {
            mailboxes
                .iter()
                .position(|(name, role)| role.is_none() && leaf(name, delimiter).eq_ignore_ascii_case(wanted))
        };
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
/// Inputs: every selectable mailbox with its declared role, and the
/// account's hierarchy delimiter when the listing gave one. When no mailbox
/// has the junk role (`\Junk` always wins), a mailbox with no role whose
/// name, or last path part (after the delimiter; after `/` or `.` while it
/// is unknown), is "Spam" is chosen, then "Junk", "Junk Email", "Junk
/// E-mail" and "Bulk Mail" (case does not matter; a top-level folder wins
/// over a nested one, so "[Gmail]/Spam" is found by its last part). Returns
/// its position, or `None` when the server has a spam folder already or no
/// such folder.
pub(crate) fn junk_by_name(mailboxes: &[(&str, Option<MailboxRole>)], delimiter: Option<char>) -> Option<usize> {
    if mailboxes.iter().any(|(_, role)| *role == Some(MailboxRole::Junk)) {
        return None;
    }
    for wanted in JUNK_NAMES {
        let exact = mailboxes.iter().position(|(name, role)| role.is_none() && name.eq_ignore_ascii_case(wanted));
        let nested = || {
            mailboxes
                .iter()
                .position(|(name, role)| role.is_none() && leaf(name, delimiter).eq_ignore_ascii_case(wanted))
        };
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
            assert_eq!(junk_by_name(&[inbox, ("Work", None), (name, None)], None), Some(2), "{name}");
        }
        assert_eq!(junk_by_name(&[inbox, ("[Gmail]/Spam", None)], None), Some(1), "the last path part counts");
        assert_eq!(junk_by_name(&[inbox, ("INBOX.Junk", None)], None), Some(1));
        assert_eq!(
            junk_by_name(&[inbox, ("Junk", None), ("Spam", None)], None),
            Some(2),
            "Spam is preferred over Junk"
        );
        assert_eq!(junk_by_name(&[("Work/Spam", None), ("Spam", None)], None), Some(1), "top level wins");
        assert_eq!(
            junk_by_name(&[("Filtered", Some(MailboxRole::Junk)), ("Spam", None)], None),
            None,
            "a declared one wins"
        );
        assert_eq!(
            junk_by_name(&[("Spam", Some(MailboxRole::Trash)), ("Work", None)], None),
            None,
            "a folder with a role is left"
        );
        assert_eq!(junk_by_name(&[inbox, ("Spam reports", None), ("Not Junk", None)], None), None, "whole names only");
    }

    #[test]
    fn an_archive_folder_is_found_by_name_only_when_none_is_declared() {
        let plain = [("INBOX", Some(MailboxRole::Inbox)), ("Archives", None), ("Work", None), ("archive", None)];
        assert_eq!(archive_by_name(&plain, None), Some(3), "Archive is preferred over Archives");
        assert_eq!(archive_by_name(&plain[..3], None), Some(1));
        assert_eq!(archive_by_name(&[("INBOX", Some(MailboxRole::Inbox)), ("INBOX.Archive", None)], None), Some(1));
        assert_eq!(archive_by_name(&[("Work/Archive", None), ("Archive", None)], None), Some(1), "top level wins");
        assert_eq!(archive_by_name(&[("Old", Some(MailboxRole::Archive)), ("Archive", None)], None), None);
        assert_eq!(archive_by_name(&[("[Gmail]/All Mail", Some(MailboxRole::All)), ("Archive", None)], None), None);
        assert_eq!(archive_by_name(&[("Archive", Some(MailboxRole::Trash)), ("Work", None)], None), None);
    }

    #[test]
    fn a_known_delimiter_alone_splits_names_for_the_fallbacks() {
        let inbox = ("INBOX", Some(MailboxRole::Inbox));
        // On a "/" server a folder "Old.Spam" is not a Spam folder.
        assert_eq!(junk_by_name(&[inbox, ("Old.Spam", None)], Some('/')), None);
        assert_eq!(junk_by_name(&[inbox, ("Old.Spam", None)], None), Some(1), "either while unknown");
        assert_eq!(junk_by_name(&[inbox, ("INBOX.Spam", None)], Some('.')), Some(1));
        assert_eq!(archive_by_name(&[inbox, ("Work/Archive", None)], Some('.')), None);
        assert_eq!(archive_by_name(&[inbox, ("Work.Archive", None)], Some('.')), Some(1));
        assert_eq!(leaf("a/b.c", Some('/')), "b.c");
        assert_eq!(leaf("a/b.c", None), "c");
    }

    #[test]
    fn inbox_by_name_and_special_use_by_attribute() {
        assert_eq!(classify("inbox", &[]).role, Some(MailboxRole::Inbox));
        assert_eq!(classify("[Gmail]/All Mail", &[NameAttribute::All]).role, Some(MailboxRole::All));
        assert_eq!(classify("Bin", &[NameAttribute::Trash]).role, Some(MailboxRole::Trash));
        assert_eq!(classify("Spam", &[NameAttribute::Junk]).role, Some(MailboxRole::Junk));
        assert_eq!(
            classify("Work", &[NameAttribute::Marked]),
            Listing { selectable: true, role: None, delimiter: None }
        );
    }

    #[test]
    fn containers_are_not_selectable() {
        assert!(!classify("[Gmail]", &[NameAttribute::NoSelect]).selectable);
        assert!(!classify("Gone", &[NameAttribute::Extension("\\NonExistent".into())]).selectable);
    }
}
