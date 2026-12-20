//! Who a reply goes to. Every way of starting a reply (Reply, Reply All,
//! the quick reply, the compose window) gets its recipients from
//! [`reply_recipients`] through [`crate::Core::reply_draft`].

use rimu_model::Address;

/// The address lists of the message being answered.
pub(crate) struct Original<'a> {
    /// Its `From`.
    pub from: &'a [Address],
    /// Its `Reply-To`, empty when it has none.
    pub reply_to: &'a [Address],
    /// Its `To`.
    pub to: &'a [Address],
    /// Its `Cc`.
    pub cc: &'a [Address],
}

/// The recipients of a reply.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct ReplyRecipients {
    /// The reply's `To`; empty only when the original names nobody at all.
    pub to: Vec<Address>,
    /// The reply's `Cc`; always empty for a plain reply.
    pub cc: Vec<Address>,
}

/// Work out who a reply goes to.
///
/// Inputs: the original's address lists, every address the user sends from
/// (all accounts and their aliases, lower-cased) and whether to reply to
/// everyone.
///
/// - A message someone else sent: a reply goes to `Reply-To`, else to the
///   sender. "Reply all" adds the original `To` and keeps its `Cc`, with
///   the user's own addresses left out of both.
/// - A message the user sent (its `From` is one of the user's addresses):
///   a reply goes to the original `To` without the user, or to `Reply-To`
///   when that names someone else. "Reply all" keeps the original `Cc` too,
///   again without the user.
/// - If that leaves `To` empty (a note the user sent to themself), the
///   reply goes to `Reply-To`, else to the sender, so it has a recipient.
///
/// Addresses are compared ignoring case; nobody is listed twice, and nobody
/// in `To` is repeated in `Cc`. Returns the two lists.
pub(crate) fn reply_recipients(original: &Original<'_>, mine: &[String], reply_all: bool) -> ReplyRecipients {
    let others = |list: &[Address]| -> Vec<Address> {
        list.iter().filter(|address| !mine.contains(&key(address))).cloned().collect()
    };
    let sent_by_me = original.from.iter().any(|address| mine.contains(&key(address)));
    // Whom the original asks to be answered, the user included.
    let asked: &[Address] = if original.reply_to.is_empty() { original.from } else { original.reply_to };

    let mut to: Vec<Address> = if sent_by_me {
        let mut to = others(original.reply_to);
        if reply_all || to.is_empty() {
            to.extend(others(original.to));
        }
        to
    } else if reply_all {
        let mut to = others(original.reply_to);
        if to.is_empty() {
            to = original.from.to_vec();
        }
        to.extend(others(original.to));
        to
    } else {
        asked.to_vec()
    };
    dedupe(&mut to, &[]);
    if to.is_empty() {
        to = asked.to_vec();
        dedupe(&mut to, &[]);
    }
    let mut cc: Vec<Address> = if reply_all { others(original.cc) } else { Vec::new() };
    dedupe(&mut cc, &to);
    ReplyRecipients { to, cc }
}

/// The form an address is compared in: its e-mail address as a mailbox
/// ([`rimu_model::mailbox_key`]); empty when it has none.
fn key(address: &Address) -> String {
    rimu_model::mailbox_key(address.email.as_deref().unwrap_or_default())
}

/// Remove repeated addresses, and addresses already in another list.
///
/// Inputs: the list to clean in place and the addresses to exclude.
/// Comparison is by e-mail address, ignoring case; entries without an
/// e-mail address are dropped.
fn dedupe(list: &mut Vec<Address>, exclude: &[Address]) {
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

#[cfg(test)]
mod tests {
    use super::*;

    /// The user's addresses in these tests: two accounts and one alias.
    const MINE: [&str; 3] = ["me@example.com", "sales@example.com", "me@work.example"];

    /// Addresses without display names.
    fn list(emails: &[&str]) -> Vec<Address> {
        emails.iter().map(|email| Address { name: None, email: Some((*email).to_string()) }).collect()
    }

    /// The recipients of a reply, as (`To`, `Cc`) e-mail addresses.
    ///
    /// Inputs: the original's `From`, `Reply-To`, `To` and `Cc`, and whether
    /// to reply to everyone.
    fn reply(from: &[&str], reply_to: &[&str], to: &[&str], cc: &[&str], all: bool) -> (Vec<String>, Vec<String>) {
        let (from, reply_to, to, cc) = (list(from), list(reply_to), list(to), list(cc));
        let mine: Vec<String> = MINE.iter().map(|email| (*email).to_string()).collect();
        let original = Original { from: &from, reply_to: &reply_to, to: &to, cc: &cc };
        let found = reply_recipients(&original, &mine, all);
        let emails = |list: Vec<Address>| list.into_iter().filter_map(|address| address.email).collect();
        (emails(found.to), emails(found.cc))
    }

    /// Owned strings, to compare with [`reply`].
    fn s(emails: &[&str]) -> Vec<String> {
        emails.iter().map(|email| (*email).to_string()).collect()
    }

    #[test]
    fn a_reply_to_my_own_message_goes_to_its_to() {
        let got = reply(&["me@example.com"], &[], &["anna@x.io", "bob@x.io"], &["carol@x.io"], false);
        assert_eq!(got, (s(&["anna@x.io", "bob@x.io"]), s(&[])));
    }

    #[test]
    fn reply_all_to_my_own_message_keeps_to_and_cc_without_me() {
        let got = reply(
            &["me@example.com"],
            &[],
            &["anna@x.io", "sales@example.com"],
            &["carol@x.io", "me@work.example"],
            true,
        );
        assert_eq!(got, (s(&["anna@x.io"]), s(&["carol@x.io"])));
    }

    #[test]
    fn reply_all_to_someone_else_leaves_out_my_addresses_and_aliases() {
        let got = reply(
            &["anna@x.io"],
            &[],
            &["me@example.com", "bob@x.io", "me@work.example"],
            &["sales@example.com", "carol@x.io"],
            true,
        );
        assert_eq!(got, (s(&["anna@x.io", "bob@x.io"]), s(&["carol@x.io"])));
    }

    #[test]
    fn my_addresses_match_in_any_case_and_with_spaces() {
        let got = reply(&["ME@Example.COM"], &[], &["anna@x.io", " Sales@Example.com "], &["Me@Work.Example"], true);
        assert_eq!(got, (s(&["anna@x.io"]), s(&[])));
    }

    #[test]
    fn reply_to_is_honoured() {
        // Someone else's message.
        assert_eq!(reply(&["anna@x.io"], &["list@x.io"], &["me@example.com"], &[], false).0, s(&["list@x.io"]));
        let all = reply(&["anna@x.io"], &["list@x.io"], &["me@example.com", "bob@x.io"], &["carol@x.io"], true);
        assert_eq!(all, (s(&["list@x.io", "bob@x.io"]), s(&["carol@x.io"])));
        // My own message asking for answers elsewhere.
        assert_eq!(reply(&["me@example.com"], &["desk@x.io"], &["anna@x.io"], &[], false).0, s(&["desk@x.io"]));
        let all = reply(&["me@example.com"], &["desk@x.io"], &["anna@x.io"], &["carol@x.io"], true);
        assert_eq!(all, (s(&["desk@x.io", "anna@x.io"]), s(&["carol@x.io"])));
        // My own message whose Reply-To is me again.
        assert_eq!(reply(&["me@example.com"], &["sales@example.com"], &["anna@x.io"], &[], false).0, s(&["anna@x.io"]));
    }

    #[test]
    fn a_message_only_to_myself_keeps_a_recipient() {
        assert_eq!(reply(&["me@example.com"], &[], &["me@example.com"], &[], false).0, s(&["me@example.com"]));
        let all = reply(&["me@example.com"], &[], &["me@example.com"], &["sales@example.com"], true);
        assert_eq!(all, (s(&["me@example.com"]), s(&[])));
        // Sent from one own address to another: the answer goes to the one it came from.
        assert_eq!(reply(&["sales@example.com"], &[], &["me@work.example"], &[], true).0, s(&["sales@example.com"]));
    }

    #[test]
    fn nobody_is_listed_twice() {
        let got = reply(
            &["anna@x.io"],
            &[],
            &["bob@x.io", "BOB@x.io", "anna@x.io"],
            &["bob@x.io", "carol@x.io", "Carol@X.io", "anna@x.io"],
            true,
        );
        assert_eq!(got, (s(&["anna@x.io", "bob@x.io"]), s(&["carol@x.io"])));
    }

    #[test]
    fn a_plain_reply_to_someone_else_is_the_sender_only() {
        let got = reply(&["anna@x.io"], &[], &["me@example.com", "bob@x.io"], &["carol@x.io"], false);
        assert_eq!(got, (s(&["anna@x.io"]), s(&[])));
    }
}
