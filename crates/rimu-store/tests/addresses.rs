//! Integration tests for recipient autocomplete.

use rimu_model::{Address, ParsedMessage};
use rimu_store::{Flags, Location, MailboxId, MailboxRole, Store};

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

/// How often an address was received from and sent to.
fn counts(store: &Store, email: &str) -> Option<(u32, u32)> {
    store.contact(email).unwrap().map(|contact| (contact.received, contact.sent))
}

/// Ingest a message from the user's own address with certain bytes.
fn written(store: &Store, mailbox: MailboxId, uid: u32, flags: Flags, raw: &str, to: &str) {
    let parsed = ParsedMessage {
        message_id: "draft@x".into(),
        from: vec![addr("Me", "me@example.com")],
        to: vec![addr("", to)],
        date: Some(DAY),
        ..Default::default()
    };
    store.ingest(&Location { mailbox, uid, flags, modseq: None }, raw.as_bytes(), &parsed).unwrap();
}

#[test]
fn a_draft_is_counted_once_it_was_sent() {
    let (_dir, store, inbox) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let drafts = store.upsert_mailbox(account, "Drafts", Some(MailboxRole::Drafts)).unwrap();
    let sent = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    // By its flag, and by its mailbox alone.
    written(&store, inbox, 1, Flags::DRAFT, "one", "anna@example.com");
    written(&store, drafts, 1, Flags::default(), "two", "anna@example.com");
    assert_eq!(counts(&store, "anna@example.com"), None);
    assert!(store.uncounted_messages(0, 10).unwrap().is_empty());

    written(&store, sent, 1, Flags::SEEN, "two", "anna@example.com");
    written(&store, sent, 1, Flags::SEEN, "two", "anna@example.com");
    assert_eq!(counts(&store, "anna@example.com"), Some((0, 1)));
}

#[test]
fn each_recipient_is_counted_once_per_message() {
    let (_dir, store, inbox) = fixture();
    let parsed = ParsedMessage {
        message_id: "1@x".into(),
        from: vec![addr("", "me@example.com")],
        to: vec![addr("", "Anna@example.com"), addr("", "me@example.com")],
        cc: vec![addr("Anna", "anna@example.com")],
        bcc: vec![addr("", "olga@example.com")],
        ..Default::default()
    };
    store.ingest(&Location { mailbox: inbox, uid: 1, flags: Flags::SEEN, modseq: None }, b"raw", &parsed).unwrap();
    assert_eq!(counts(&store, "anna@example.com"), Some((0, 1)));
    assert_eq!(counts(&store, "olga@example.com"), Some((0, 1)));
    assert_eq!(store.contact("anna@example.com").unwrap().unwrap().name.as_deref(), Some("Anna"));
    assert_eq!(counts(&store, "me@example.com"), None);
}

#[test]
fn mail_from_an_alias_is_mail_the_user_sent() {
    let (_dir, store, inbox) = fixture();
    let account = store.accounts().unwrap()[0].id;
    store.add_sender_address(account, "sales@bücher.example", "Sales").unwrap();
    mail(&store, inbox, 1, addr("", "sales@xn--bcher-kva.example"), vec![addr("", "anna@example.com")], DAY);
    assert_eq!(counts(&store, "anna@example.com"), Some((0, 1)));
    assert_eq!(counts(&store, "sales@bücher.example"), None);
}

/// Mail from an address that becomes an alias later is counted again, and
/// what was sent while it was one stays counted once it is removed.
#[test]
fn an_address_that_becomes_an_alias_leaves_the_address_book() {
    let (_dir, store, inbox) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let to_anna = || vec![addr("", "anna@example.com")];
    let from_sales = |uid: u32| {
        let parsed = ParsedMessage {
            message_id: format!("{uid}@x"),
            from: vec![addr("", "sales@example.com")],
            to: to_anna(),
            ..Default::default()
        };
        (u64::from(uid), parsed)
    };
    mail(&store, inbox, 1, addr("", "sales@example.com"), to_anna(), DAY);
    assert_eq!(counts(&store, "sales@example.com"), Some((1, 0)));

    store.add_sender_address(account, "sales@example.com", "Sales").unwrap();
    assert_eq!(counts(&store, "sales@example.com"), None);
    let waiting = store.uncounted_messages(0, 10).unwrap();
    assert_eq!(waiting.len(), 1);
    let read = vec![(waiting[0], from_sales(1).1)];
    store.count_message_people(&read).unwrap();
    store.count_message_people(&read).unwrap();
    assert_eq!(counts(&store, "anna@example.com"), Some((0, 1)), "once");

    let removed = store.remove_sender_address(account, "sales@example.com").unwrap().unwrap();
    mail(&store, inbox, 2, addr("", "sales@example.com"), to_anna(), DAY);
    assert_eq!(counts(&store, "sales@example.com"), Some((1, 0)));
    store.restore_sender_address(account, &removed).unwrap();
    let waiting = store.uncounted_messages(0, 10).unwrap();
    assert_eq!(waiting.len(), 1, "only the one that came meanwhile");
    store.count_message_people(&[(waiting[0], from_sales(2).1)]).unwrap();
    assert_eq!(counts(&store, "anna@example.com"), Some((0, 2)));
}

#[test]
fn addresses_are_counted_as_mailboxes() {
    let (_dir, store, inbox) = fixture();
    let senders = ["Rémi@example.test", "rémi@example.test", "pat@bücher.example", "pat@xn--bcher-kva.example"];
    for (uid, sender) in (1..).zip(senders) {
        mail(&store, inbox, uid, addr("", sender), Vec::new(), DAY);
    }
    assert_eq!(counts(&store, "Rémi@Example.test"), Some((1, 0)));
    assert_eq!(counts(&store, "rémi@example.test"), Some((1, 0)));
    assert_eq!(counts(&store, "pat@bücher.example"), Some((2, 0)));
    assert_eq!(counts(&store, "PAT@xn--bcher-kva.example"), Some((2, 0)));
    // Typed text finds them in any letter case, as mail has them.
    let mut found = suggest(&store, "RÉMI", DAY);
    found.sort();
    assert_eq!(found, vec!["Rémi@example.test", "rémi@example.test"]);
    assert_eq!(suggest(&store, "pat", DAY), vec!["pat@bücher.example"]);
}

/// Whichever author is listed first, mail an alias wrote with somebody else
/// is taken back from both when the alias is added.
#[test]
fn an_alias_among_several_authors_is_found() {
    for authors in [["alpha@example.test", "sales@example.test"], ["sales@example.test", "alpha@example.test"]] {
        let (_dir, store, inbox) = fixture();
        let account = store.accounts().unwrap()[0].id;
        mail(&store, inbox, 1, addr("", "alpha@example.test"), Vec::new(), DAY);
        let together = ParsedMessage {
            message_id: "2@x".into(),
            from: authors.iter().map(|author| addr("", author)).collect(),
            to: vec![addr("", "anna@example.com")],
            ..Default::default()
        };
        store
            .ingest(&Location { mailbox: inbox, uid: 2, flags: Flags::SEEN, modseq: None }, b"two", &together)
            .unwrap();
        assert_eq!(counts(&store, "alpha@example.test"), Some((2, 0)));
        assert_eq!(counts(&store, "sales@example.test"), Some((1, 0)));

        store.add_sender_address(account, "sales@example.test", "Sales").unwrap();
        let waiting = store.uncounted_messages(0, 10).unwrap();
        assert_eq!(waiting.len(), 1);
        store.count_message_people(&[(waiting[0], together)]).unwrap();
        assert_eq!(counts(&store, "alpha@example.test"), Some((1, 0)));
        assert_eq!(counts(&store, "sales@example.test"), None);
        assert_eq!(counts(&store, "anna@example.com"), Some((0, 1)));
    }
}

/// Name and last date follow the mail that is still counted, sent or received.
#[test]
fn taken_back_mail_leaves_no_name_and_no_date() {
    let (_dir, store, inbox) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let alpha = |name: &str| addr(name, "alpha@example.test");
    mail(&store, inbox, 1, alpha("Old Alpha"), Vec::new(), DAY);
    mail(
        &store,
        inbox,
        2,
        addr("Me", "me@example.com"),
        vec![alpha("Alpha Two"), addr("", "beta@example.test")],
        2 * DAY,
    );
    mail(&store, inbox, 3, addr("Me", "me@example.com"), vec![addr("", "alpha@example.test")], 3 * DAY);
    let together = ParsedMessage {
        message_id: "4@x".into(),
        from: vec![addr("", "sales@example.test"), alpha("New Alpha"), addr("Beta", "beta@example.test")],
        to: vec![addr("", "anna@example.com")],
        date: Some(9 * DAY),
        ..Default::default()
    };
    store.ingest(&Location { mailbox: inbox, uid: 4, flags: Flags::SEEN, modseq: None }, b"four", &together).unwrap();
    let known =
        |email: &str| store.contact(email).unwrap().map(|who| (who.name, who.received, who.sent, who.last_message));
    assert_eq!(known("alpha@example.test"), Some((Some("New Alpha".into()), 2, 2, Some(9 * DAY))));

    store.add_sender_address(account, "sales@example.test", "Sales").unwrap();
    assert_eq!(known("alpha@example.test"), Some((Some("Alpha Two".into()), 1, 2, Some(3 * DAY))));
    assert_eq!(known("beta@example.test"), Some((None, 0, 1, Some(2 * DAY))));
    let waiting = store.uncounted_messages(0, 10).unwrap();
    store.count_message_people(&[(waiting[0], together)]).unwrap();
    assert_eq!(known("anna@example.com"), Some((None, 0, 1, Some(9 * DAY))));
}

/// Mail that is counted but not stored any more still gives the name and the date.
#[test]
fn deleted_mail_keeps_giving_the_name_and_the_date() {
    for own_first in [false, true] {
        let (_dir, store, inbox) = fixture();
        let account = store.accounts().unwrap()[0].id;
        let own = || store.add_sender_address(account, "sales@example.test", "Sales").unwrap();
        if own_first {
            own();
        }
        mail(&store, inbox, 1, addr("Alpha One", "alpha@example.test"), Vec::new(), DAY);
        mail(&store, inbox, 2, addr("Alpha Two", "alpha@example.test"), Vec::new(), 2 * DAY);
        store.remove_copy(inbox, 2).unwrap();
        assert_eq!(store.purge_orphans(account).unwrap().len(), 1);
        let together = ParsedMessage {
            message_id: "3@x".into(),
            from: vec![addr("Alpha Three", "alpha@example.test"), addr("", "sales@example.test")],
            date: Some(3 * DAY),
            ..Default::default()
        };
        store
            .ingest(&Location { mailbox: inbox, uid: 3, flags: Flags::SEEN, modseq: None }, b"three", &together)
            .unwrap();
        if !own_first {
            own();
        }
        let who = store.contact("alpha@example.test").unwrap().unwrap();
        assert_eq!(
            (who.name.as_deref(), who.received, who.last_message),
            (Some("Alpha Two"), 2, Some(2 * DAY)),
            "own first: {own_first}"
        );
    }
}

/// The name of somebody listed twice as an author, once without it, is kept.
#[test]
fn a_name_given_the_second_time_is_kept() {
    for purged in [false, true] {
        let (_dir, store, inbox) = fixture();
        let account = store.accounts().unwrap()[0].id;
        let alpha = |name: &str| addr(name, "alpha@example.test");
        mail(&store, inbox, 1, alpha("Old Alpha"), Vec::new(), DAY);
        let author = |uid: u32, from: Vec<Address>| {
            let date = Some(i64::from(uid) * DAY);
            let parsed = ParsedMessage { message_id: format!("{uid}@x"), from, date, ..Default::default() };
            let location = Location { mailbox: inbox, uid, flags: Flags::SEEN, modseq: None };
            store.ingest(&location, format!("raw {uid}").as_bytes(), &parsed).unwrap();
        };
        author(2, vec![alpha(""), alpha("New Alpha")]);
        if purged {
            store.remove_copy(inbox, 2).unwrap();
            assert_eq!(store.purge_orphans(account).unwrap().len(), 1);
        }
        author(3, vec![alpha(""), addr("", "sales@example.test")]);
        store.add_sender_address(account, "sales@example.test", "Sales").unwrap();
        let who = store.contact("alpha@example.test").unwrap().unwrap();
        assert_eq!((who.name.as_deref(), who.received), (Some("New Alpha"), 2), "purged: {purged}");
    }
}

/// The newest name counts, in whichever order the mail is downloaded.
#[test]
fn the_newest_name_is_shown_whatever_came_first() {
    let mails = [(1, "Old Alpha"), (2, "New Alpha"), (3, "")];
    for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
        let (_dir, store, inbox) = fixture();
        for index in order {
            let (day, name) = mails[index];
            mail(&store, inbox, day, addr(name, "alpha@example.test"), Vec::new(), i64::from(day) * DAY);
        }
        let who = store.contact("alpha@example.test").unwrap().unwrap();
        assert_eq!((who.name.as_deref(), who.last_message), (Some("New Alpha"), Some(3 * DAY)), "{order:?}");
    }
}

/// The newest name counts whichever account it came to.
#[test]
fn the_newest_name_is_shown_across_accounts() {
    let (_dir, store, inbox) = fixture();
    let other = store.add_account("me@work.example", "Me").unwrap();
    let work = store.upsert_mailbox(other, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let alpha = |name: &str| addr(name, "alpha@example.test");
    mail(&store, inbox, 1, alpha("Old Alpha"), Vec::new(), DAY);
    mail(&store, work, 2, alpha("New Alpha"), Vec::new(), 2 * DAY);
    mail(&store, inbox, 3, alpha(""), Vec::new(), 3 * DAY);
    let who = store.contact("alpha@example.test").unwrap().unwrap();
    assert_eq!((who.name.as_deref(), who.received, who.last_message), (Some("New Alpha"), 3, Some(3 * DAY)));
    for typed in ["alpha", "old"] {
        let suggested = store.suggest_addresses(typed, 5, 4 * DAY).unwrap();
        assert_eq!(suggested.len(), 1);
        assert_eq!(suggested[0].name.as_deref(), Some("New Alpha"), "typed {typed}");
    }
}

/// Two copies of a sent message may name different people. Everybody counts
/// once, in whichever order the copies are downloaded.
#[test]
fn everybody_any_copy_names_counts_once() {
    let person = |email: &str| addr("", email);
    for to in ["me@example.com", "anna@example.com"] {
        for bcc_first in [false, true] {
            let (_dir, store, inbox) = fixture();
            let copy = |uid: u32, bcc: Vec<Address>| {
                let parsed = ParsedMessage {
                    message_id: "1@me".into(),
                    from: vec![person("me@example.com")],
                    to: vec![person(to)],
                    bcc,
                    date: Some(DAY),
                    ..Default::default()
                };
                let location = Location { mailbox: inbox, uid, flags: Flags::SEEN, modseq: None };
                store.ingest(&location, format!("raw {uid}").as_bytes(), &parsed).unwrap();
            };
            let olga = || vec![person("olga@example.com")];
            copy(1, if bcc_first { olga() } else { Vec::new() });
            copy(2, if bcc_first { Vec::new() } else { olga() });
            let sent = |email: &str| store.contact(email).unwrap().map_or(0, |who| who.sent);
            let anna = u32::from(to == "anna@example.com");
            let name = format!("to {to}, Bcc first: {bcc_first}");
            assert_eq!((sent("anna@example.com"), sent("olga@example.com")), (anna, 1), "{name}");
            assert_eq!(store.contact("me@example.com").unwrap(), None, "{name}");

            // Either copy may be deleted and come back.
            let account = store.accounts().unwrap()[0].id;
            for (gone, bcc) in [(1, bcc_first), (2, !bcc_first), (1, bcc_first)] {
                store.remove_copy(inbox, gone).unwrap();
                assert_eq!(store.purge_orphans(account).unwrap().len(), 1, "{name}");
                assert_eq!((sent("anna@example.com"), sent("olga@example.com")), (anna, 1), "{name}: {gone} gone");
                copy(gone, if bcc { olga() } else { Vec::new() });
                assert_eq!((sent("anna@example.com"), sent("olga@example.com")), (anna, 1), "{name}: {gone} back");
            }
        }
    }
}
