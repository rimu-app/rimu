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
const ARCHIVE_NAMES: &[&str] = &["Archive", "Archives"];

/// Folder names taken as the spam folder when the server marks none, in order of preference.
const JUNK_NAMES: &[&str] = &["Spam", "Junk", "Junk Email", "Junk E-mail", "Bulk Mail"];

/// Folder names taken as Sent when the server marks none, in order of
/// preference: Apple Mail's, Outlook's and Thunderbird's among them.
const SENT_NAMES: &[&str] = &["Sent", "Sent Items", "Sent Messages", "Sent Mail", "Sent Email"];

/// Folder names taken as Drafts when the server marks none, in order of preference.
const DRAFTS_NAMES: &[&str] = &["Drafts", "Draft"];

/// Folder names taken as the trash when the server marks none, in order of preference.
const TRASH_NAMES: &[&str] = &["Trash", "Deleted Items", "Deleted Messages", "Deleted", "Bin"];

/// Give the folders of a server that does not mark them the roles their
/// names stand for.
///
/// Inputs: every selectable mailbox with its declared role, and the
/// account's hierarchy delimiter when the listing gave one. Each of Archive,
/// Junk, Sent, Drafts and Trash that no mailbox has is given to the one
/// [`by_name`] finds, if any. No archive is looked for next to an "All Mail"
/// (there archiving means leaving the inbox).
pub(crate) fn roles_by_name(mailboxes: &mut [(&str, Option<MailboxRole>)], delimiter: Option<char>) {
    for (role, names) in [
        (MailboxRole::Archive, ARCHIVE_NAMES),
        (MailboxRole::Junk, JUNK_NAMES),
        (MailboxRole::Sent, SENT_NAMES),
        (MailboxRole::Drafts, DRAFTS_NAMES),
        (MailboxRole::Trash, TRASH_NAMES),
    ] {
        let has = |role: MailboxRole| mailboxes.iter().any(|(_, r)| *r == Some(role));
        if has(role) || (role == MailboxRole::Archive && has(MailboxRole::All)) {
            continue;
        }
        if let Some(found) = by_name(mailboxes, names, delimiter) {
            mailboxes[found].1 = Some(role);
        }
    }
}

/// Find a mailbox without a role by name.
///
/// Inputs: the mailboxes with their roles, the names looked for in order of
/// preference and the hierarchy delimiter when known. A mailbox fits whose
/// name, or last path part (after the delimiter; after `/` or `.` while it
/// is unknown), is the name looked for; case does not matter, and a
/// top-level folder wins over a nested one. Returns its position.
fn by_name(mailboxes: &[(&str, Option<MailboxRole>)], names: &[&str], delimiter: Option<char>) -> Option<usize> {
    let position = |fits: &dyn Fn(&str) -> bool| mailboxes.iter().position(|(name, role)| role.is_none() && fits(name));
    names.iter().find_map(|wanted| {
        position(&|name| name.eq_ignore_ascii_case(wanted))
            .or_else(|| position(&|name| leaf(name, delimiter).eq_ignore_ascii_case(wanted)))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The position of the mailbox given a role by name; `None` when no
    /// mailbox was, or one had it already.
    fn given(role: MailboxRole, mailboxes: &[(&str, Option<MailboxRole>)], delimiter: Option<char>) -> Option<usize> {
        let mut after = mailboxes.to_vec();
        roles_by_name(&mut after, delimiter);
        (0..after.len()).find(|&at| after[at].1 == Some(role) && mailboxes[at].1.is_none())
    }

    /// [`given`] for the archive.
    fn archive_by_name(mailboxes: &[(&str, Option<MailboxRole>)], delimiter: Option<char>) -> Option<usize> {
        given(MailboxRole::Archive, mailboxes, delimiter)
    }

    /// [`given`] for the spam folder.
    fn junk_by_name(mailboxes: &[(&str, Option<MailboxRole>)], delimiter: Option<char>) -> Option<usize> {
        given(MailboxRole::Junk, mailboxes, delimiter)
    }

    #[test]
    fn sent_drafts_and_trash_are_found_by_name_only_when_none_is_declared() {
        let inbox = ("INBOX", Some(MailboxRole::Inbox));
        for (role, name) in [
            (MailboxRole::Sent, "Sent"),
            (MailboxRole::Sent, "Sent Items"),
            (MailboxRole::Sent, "INBOX.Sent Messages"),
            (MailboxRole::Drafts, "INBOX.Drafts"),
            (MailboxRole::Trash, "Deleted Items"),
            (MailboxRole::Trash, "trash"),
        ] {
            assert_eq!(given(role, &[inbox, ("Work", None), (name, None)], None), Some(2), "{name}");
            assert_eq!(given(role, &[inbox, ("Marked", Some(role)), (name, None)], None), None, "{name}");
        }
        assert_eq!(given(MailboxRole::Sent, &[inbox, ("Sent to Anna", None)], None), None, "whole names only");
    }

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
