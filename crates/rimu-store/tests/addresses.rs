//! Integration tests for recipient autocomplete.

use rimu_model::{Address, ParsedMessage};
use rimu_store::{Flags, Location, MailboxId, Store};

/// Seconds per day.
const DAY: i64 = 86_400;

/// An address with an optional name.
fn addr(name: &str, email: &str) -> Address {
    Address { name: Some(name.to_string()).filter(|n| !n.is_empty()), email: Some(email.to_string()) }
}

/// A store with one account and an inbox.
fn fixture() -> (tempfile::TempDir, Store, MailboxId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", None).unwrap();
    (dir, store, inbox)
}

/// Ingest a message with the given people and date.
fn mail(store: &Store, inbox: MailboxId, uid: u32, from: Address, to: Vec<Address>, date: i64) {
    let parsed =
        ParsedMessage { message_id: format!("{uid}@x"), from: vec![from], to, date: Some(date), ..Default::default() };
    let location = Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None };
    store.ingest(&location, format!("raw {uid}").as_bytes(), &parsed).unwrap();
}

/// E-mail addresses suggested for a query.
fn suggest(store: &Store, query: &str, now: i64) -> Vec<String> {
    store.suggest_addresses(query, 5, now).unwrap().into_iter().map(|s| s.email).collect()
}

#[test]
fn people_i_write_to_outrank_people_who_write_to_me() {
    let (_dir, store, inbox) = fixture();
    let now = 1000 * DAY;
    // Anna writes to me three times; I write to Andrew once.
    for uid in 1..=3 {
        mail(&store, inbox, uid, addr("Anna Larsen", "anna@example.com"), vec![addr("", "me@example.com")], now - DAY);
    }
    mail(&store, inbox, 4, addr("Me", "ME@example.com"), vec![addr("Andrew", "andrew@work.example")], now - DAY);
    assert!(store.has_addresses().unwrap());

    assert_eq!(suggest(&store, "an", now), vec!["andrew@work.example", "anna@example.com"]);
    let anna = &store.suggest_addresses("anna", 5, now).unwrap()[0];
    assert_eq!((anna.name.as_deref(), anna.received, anna.sent), (Some("Anna Larsen"), 3, 0));
    assert!(suggest(&store, "me@", now).is_empty(), "the user's own address is never suggested");
}

#[test]
fn matching_covers_address_domain_and_any_word_of_the_name() {
    let (_dir, store, inbox) = fixture();
    mail(&store, inbox, 1, addr("Anna Larsen", "al@fjord.example"), Vec::new(), 0);
    for query in ["al", "fjord", "anna", "LARS"] {
        assert_eq!(suggest(&store, query, 0), vec!["al@fjord.example"], "query {query:?}");
    }
    assert!(suggest(&store, "rsen", 0).is_empty(), "no match in the middle of a word");
    assert!(suggest(&store, "%", 0).is_empty(), "wildcards are literal");
    assert_eq!(suggest(&store, "", 0), vec!["al@fjord.example"], "an empty query lists the best contacts");
}

#[test]
fn old_contacts_fade() {
    let (_dir, store, inbox) = fixture();
    let now = 2000 * DAY;
    // Two messages from Old long ago, one from New yesterday.
    mail(&store, inbox, 1, addr("Bo Old", "bo.old@example.com"), Vec::new(), now - 900 * DAY);
    mail(&store, inbox, 2, addr("Bo Old", "bo.old@example.com"), Vec::new(), now - 900 * DAY);
    mail(&store, inbox, 3, addr("Bo New", "bo.new@example.com"), Vec::new(), now - DAY);
    assert_eq!(suggest(&store, "bo", now), vec!["bo.new@example.com", "bo.old@example.com"]);
}

#[test]
fn a_second_copy_of_a_message_is_not_counted_twice() {
    let (_dir, store, inbox) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let other = store.upsert_mailbox(account, "Archive", None).unwrap();
    let parsed =
        ParsedMessage { message_id: "1@x".into(), from: vec![addr("Anna", "anna@example.com")], ..Default::default() };
    for (mailbox, uid) in [(inbox, 1), (other, 1)] {
        store
            .ingest(&Location { mailbox, uid, flags: Flags::default(), modseq: None }, b"same bytes", &parsed)
            .unwrap();
    }
    assert_eq!(store.suggest_addresses("anna", 5, 0).unwrap()[0].received, 1);
}

#[test]
fn a_contact_is_everything_counted_for_an_address() {
    let (_dir, store, inbox) = fixture();
    mail(&store, inbox, 1, addr("Anna Larsen", "anna@example.com"), Vec::new(), 3 * DAY);
    mail(&store, inbox, 2, addr("", "Anna@Example.com"), Vec::new(), 5 * DAY);
    mail(&store, inbox, 3, addr("Me", "me@example.com"), vec![addr("", "anna@example.com")], 4 * DAY);
    mail(&store, inbox, 4, addr("Joanna", "joanna@example.com"), Vec::new(), 9 * DAY);

    let anna = store.contact(" ANNA@example.com ").unwrap().unwrap();
    assert_eq!((anna.name.as_deref(), anna.received, anna.sent), (Some("Anna Larsen"), 2, 1));
    assert_eq!(anna.last_message, Some(5 * DAY));
    for unknown in ["ann@example.com", "me@example.com", "%", ""] {
        assert_eq!(store.contact(unknown).unwrap(), None, "{unknown:?}");
    }
}

#[test]
fn a_contact_of_two_accounts_is_counted_once_over_both() {
    let (_dir, store, inbox) = fixture();
    let work = store.add_account("me@work.example", "Me").unwrap();
    let work_inbox = store.upsert_mailbox(work, "INBOX", None).unwrap();
    mail(&store, inbox, 1, addr("Anna", "anna@example.com"), Vec::new(), 7 * DAY);
    mail(&store, work_inbox, 2, addr("Anna Larsen", "anna@example.com"), Vec::new(), 8 * DAY);
    mail(&store, work_inbox, 3, addr("Me", "me@work.example"), vec![addr("", "anna@example.com")], 2 * DAY);

    let anna = store.contact("anna@example.com").unwrap().unwrap();
    assert_eq!((anna.name.as_deref(), anna.received, anna.sent), (Some("Anna Larsen"), 2, 1));
    assert_eq!(anna.last_message, Some(8 * DAY));
}

#[test]
fn a_contact_seen_only_in_mail_without_a_date_has_no_last_message() {
    let (_dir, store, inbox) = fixture();
    let parsed =
        ParsedMessage { message_id: "1@x".into(), from: vec![addr("", "anna@example.com")], ..Default::default() };
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    store.ingest(&location, b"raw", &parsed).unwrap();
    let anna = store.contact("anna@example.com").unwrap().unwrap();
    assert_eq!((anna.name, anna.received, anna.last_message), (None, 1, None));
}
