//! Who a reply goes to, through [`Core::reply_draft`]: answering mail the
//! user sent, and leaving every one of the user's own addresses out of
//! "reply all". Sample accounts and messages only.

use rimu_core::{Core, Draft};
use rimu_model::Address;
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole};

/// A core with two accounts and one alias, and the first account's inbox.
struct Fixture {
    /// Keeps the scratch data directory alive.
    _dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The account `me@example.com`, with the alias `sales@example.com`.
    account: AccountId,
    /// The inbox of `account`.
    inbox: MailboxId,
    /// The next free UID in `inbox`.
    next_uid: u32,
}

impl Fixture {
    /// Make the fixture: `me@example.com` (alias `sales@example.com`) and a
    /// second account `me@work.example`.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        core.store().add_sender_address(account, "sales@example.com", "Sales team").unwrap();
        core.store().add_account("me@work.example", "Me at work").unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        Self { _dir: dir, core, account, inbox, next_uid: 1 }
    }

    /// Store a message and prepare a reply to it.
    ///
    /// Inputs: the header lines after `Message-ID` (each ending in CRLF) and
    /// whether to reply to everyone. Returns the reply draft.
    fn reply(&mut self, headers: &str, reply_all: bool) -> Draft {
        let uid = self.next_uid;
        self.next_uid += 1;
        let raw = format!(
            "Message-ID: <{uid}@reply.test>\r\n{headers}Subject: Plan\r\n\
             Content-Type: text/plain; charset=utf-8\r\n\r\nHello\r\n"
        );
        let location = Location { mailbox: self.inbox, uid, flags: Flags::default(), modseq: None };
        let message = self.core.ingest(&location, raw.as_bytes()).unwrap();
        self.core.reply_draft(message.doc_id, reply_all).unwrap()
    }
}

/// The e-mail addresses of a recipient list, in order.
fn emails(list: &[Address]) -> Vec<String> {
    list.iter().filter_map(|address| address.email.clone()).collect()
}

#[test]
fn a_reply_to_my_own_message_goes_to_its_recipients() {
    let mut fx = Fixture::new();
    let draft = fx.reply(
        "From: Me <me@example.com>\r\nTo: Anna <anna@example.com>, bob@example.com\r\nCc: carol@example.com\r\n",
        false,
    );
    assert_eq!(emails(&draft.to), ["anna@example.com", "bob@example.com"]);
    assert!(draft.cc.is_empty(), "{:?}", draft.cc);
    assert_eq!(draft.account, fx.account);
}

#[test]
fn a_reply_to_my_own_message_matches_my_address_in_any_case_and_any_account() {
    let mut fx = Fixture::new();
    // Sent from the alias, written in capitals.
    let alias = fx.reply("From: Sales <SALES@Example.com>\r\nTo: anna@example.com\r\n", false);
    assert_eq!(emails(&alias.to), ["anna@example.com"]);
    // Sent from the other account, stored in this one, with this account among the recipients.
    let other = fx.reply("From: me@work.example\r\nTo: Me@Example.com, anna@example.com\r\n", false);
    assert_eq!(emails(&other.to), ["anna@example.com"]);
}

#[test]
fn a_reply_to_my_own_message_honours_a_reply_to_that_is_someone_else() {
    let mut fx = Fixture::new();
    let other = fx.reply("From: me@example.com\r\nReply-To: desk@example.com\r\nTo: anna@example.com\r\n", false);
    assert_eq!(emails(&other.to), ["desk@example.com"]);
    // A Reply-To that only names the user does not bring the user back.
    let own = fx.reply("From: me@example.com\r\nReply-To: sales@example.com\r\nTo: anna@example.com\r\n", false);
    assert_eq!(emails(&own.to), ["anna@example.com"]);
}

#[test]
fn reply_all_to_my_own_message_keeps_to_and_cc_without_me() {
    let mut fx = Fixture::new();
    let draft = fx.reply(
        "From: me@example.com\r\nTo: anna@example.com, Sales@example.com, bob@example.com\r\n\
         Cc: carol@example.com, ME@work.example, anna@example.com\r\n",
        true,
    );
    assert_eq!(emails(&draft.to), ["anna@example.com", "bob@example.com"]);
    assert_eq!(emails(&draft.cc), ["carol@example.com"], "no own address, nobody twice");
}

#[test]
fn reply_all_to_someone_elses_message_leaves_out_every_own_address() {
    let mut fx = Fixture::new();
    let draft = fx.reply(
        "From: Anna <anna@example.com>\r\nTo: ME@EXAMPLE.COM, bob@example.com, me@work.example\r\n\
         Cc: sales@example.com, carol@example.com, Bob <BOB@example.com>, anna@example.com\r\n",
        true,
    );
    assert_eq!(emails(&draft.to), ["anna@example.com", "bob@example.com"]);
    assert_eq!(emails(&draft.cc), ["carol@example.com"]);
    assert_eq!(draft.from.as_deref(), Some("me@example.com"), "the sending address is chosen as before");
}

#[test]
fn reply_all_honours_reply_to() {
    let mut fx = Fixture::new();
    let draft = fx.reply(
        "From: Anna <anna@example.com>\r\nReply-To: list@example.com\r\nTo: me@example.com, bob@example.com\r\n",
        true,
    );
    assert_eq!(emails(&draft.to), ["list@example.com", "bob@example.com"]);
    assert!(draft.cc.is_empty(), "{:?}", draft.cc);
}

#[test]
fn a_note_to_myself_is_still_answered_to_me() {
    let mut fx = Fixture::new();
    let headers = "From: Me <me@example.com>\r\nTo: Me <me@example.com>\r\n";
    assert_eq!(emails(&fx.reply(headers, false).to), ["me@example.com"]);
    let all = fx.reply(headers, true);
    assert_eq!(emails(&all.to), ["me@example.com"]);
    assert!(all.cc.is_empty(), "{:?}", all.cc);
}

#[test]
fn a_reply_to_someone_elses_message_is_as_before() {
    let mut fx = Fixture::new();
    let draft = fx.reply("From: Anna <anna@example.com>\r\nTo: me@example.com, bob@example.com\r\n", false);
    assert_eq!(emails(&draft.to), ["anna@example.com"]);
    assert!(draft.cc.is_empty(), "{:?}", draft.cc);
    assert_eq!(draft.from.as_deref(), Some("me@example.com"));
}
