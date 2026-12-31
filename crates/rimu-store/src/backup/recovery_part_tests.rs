//! Tests of what a recovery makes of the smaller things that belong to an
//! account or have parts in more than one table: what was removed or changed
//! since the backup stays so wherever its own table could be read.

use super::fixture::{comparable, full_store, NOW};
use super::recovery::tests::{places, spoil_tables};
use super::recovery::{recover, RecoveryPlaces};
use super::recovery_row_tests::recovered;
use crate::{AccountId, InviteAnswer, InviteKey, NewPgpKey, PgpKeySource, Store, StoredInviteAnswer, ThreadId};

/// The account `me@example.com`.
fn me(store: &Store) -> AccountId {
    store.accounts().unwrap().into_iter().find(|account| account.email == "me@example.com").unwrap().id
}

/// Back a store up as it is before the changes of a test.
fn back_up(store: &Store, places: &RecoveryPlaces) {
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
}

/// The list of accounts cannot be read, and that of everything they have can:
/// with the accounts from the backup there is what there was.
#[test]
fn an_account_that_cannot_be_read_has_what_it_had() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    let account = me(&store);
    store.add_sender_address(account, "old@example.com", "Old").unwrap();
    back_up(&store, &places);
    let rule = store.rules(Some(account)).unwrap().remove(0);
    store.delete_rule(rule.id).unwrap();
    store.remove_sender_address(account, "old@example.com").unwrap();
    store.add_sender_address(account, "new@example.com", "New").unwrap();
    let thread = store.read(|conn| Ok(conn.query_row("SELECT thread_id FROM snooze", [], |row| row.get(0))?)).unwrap();
    store.unsnooze_thread(ThreadId(thread)).unwrap();
    let key = InviteKey { account, uid: "new@example.org", recurrence_id: "" };
    let answer = StoredInviteAnswer { sequence: 1, answer: InviteAnswer::Declined, answered_at: NOW - 3 };
    store.set_invite_answer(&key, &answer).unwrap();
    let expected = comparable(&store);
    let (store, _) = recovered(&places, store, &["account"]);
    let found = comparable(&store);
    let (found, expected) = (&found.accounts[0], &expected.accounts[0]);
    assert_eq!(found.aliases, expected.aliases);
    assert_eq!(found.rules, expected.rules);
    assert_eq!(found.snoozes, expected.snoozes);
    assert_eq!(found.invite_answers, expected.invite_answers);
    assert_eq!(found, expected);
}

/// The default sender address stays the one the user chose last, whatever
/// else has to come from the backup.
#[test]
fn the_default_sender_stays_as_it_was_left() {
    for default in ["new@example.com", "me@example.com"] {
        for table in ["rule_condition", "saved_search", "account_address"] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let store = full_store(&places.store);
            store.add_sender_address(me(&store), "new@example.com", "New").unwrap();
            back_up(&store, &places);
            store.set_default_sender(me(&store), default).unwrap();
            let expected = comparable(&store).accounts[0].default_from.clone();
            let (store, _) = recovered(&places, store, &[table]);
            assert_eq!(comparable(&store).accounts[0].default_from, expected, "{table}");
        }
    }
}

/// A setting that cannot be read comes from the backup, also when the accounts
/// could be read, and one that was unset since stays so.
#[test]
fn a_setting_that_cannot_be_read_comes_back() {
    for (table, expected) in [("setting", 1), ("saved_search", 0)] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        back_up(&store, &places);
        store.write(|tx| Ok(tx.execute("DELETE FROM setting WHERE name = 'search-encrypted-mail'", [])?)).unwrap();
        let (store, _) = recovered(&places, store, &[table]);
        assert_eq!(comparable(&store).settings.len(), expected, "{table}");
    }
}

/// OpenPGP keys the user added are in three tables. A key or an address of one
/// that was removed since stays away if the tables that say so were read.
#[test]
fn a_removed_openpgp_key_stays_away() {
    let (kept, removed) = ("1".repeat(40), "2".repeat(40));
    let addresses = ["first@example.org", "second@example.org"];
    for table in ["pgp_key", "pgp_key_id", "pgp_key_address"] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = Store::open(&places.store).unwrap();
        for fingerprint in [&kept, &removed] {
            for email in addresses {
                let key_ids = [fingerprint[..16].to_string()];
                let source = PgpKeySource::File;
                let key =
                    NewPgpKey { fingerprint, key_ids: &key_ids, email, key: b"made-up key", source, announced_at: 5 };
                store.save_pgp_key(&key, NOW - 4, &|_| None).unwrap();
            }
        }
        back_up(&store, &places);
        let forget = format!(
            "DELETE FROM pgp_key WHERE fingerprint = '{removed}';
             DELETE FROM pgp_key_address WHERE fingerprint = '{kept}' AND email = 'second@example.org';"
        );
        store.write(|tx| Ok(tx.execute_batch(&forget)?)).unwrap();
        let mut expected = comparable(&store).pgp_keys;
        if table == "pgp_key_address" {
            // Nothing else says that one was removed.
            expected[0].emails = addresses.map(String::from).to_vec();
        }
        let (store, _) = recovered(&places, store, &[table]);
        assert_eq!(comparable(&store).pgp_keys, expected, "{table}");
    }
}

/// A conversation is snoozed by its row, and known in a backup by its
/// messages. With the mail unreadable the rows still say which are snoozed
/// and until when, so one the user ended does not go from the Inbox again.
#[test]
fn a_snooze_that_was_ended_stays_ended() {
    /// What happened since the backup.
    #[derive(Debug, Clone, Copy)]
    enum Since {
        Nothing,
        Ended,
        Moved,
        Again,
    }
    for since in [Since::Nothing, Since::Ended, Since::Moved, Since::Again] {
        for tables in [&["message"][..], &["thread"], &["message", "thread"], &["waiting_snooze_message"]] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let store = full_store(&places.store);
            back_up(&store, &places);
            let sql = "SELECT thread_id FROM snooze";
            let thread = ThreadId(store.read(|conn| Ok(conn.query_row(sql, [], |row| row.get(0))?)).unwrap());
            match since {
                Since::Nothing => {}
                Since::Ended => assert!(store.unsnooze_thread(thread).unwrap().is_some()),
                Since::Moved => assert!(store.snooze_thread(thread, NOW + 9_000).unwrap()),
                Since::Again => {
                    store.unsnooze_thread(thread).unwrap();
                    assert!(store.snooze_thread(thread, NOW + 9_000).unwrap());
                }
            }
            let mut expected = comparable(&store).accounts[0].snoozes.clone();
            if matches!(since, Since::Again) && tables != ["waiting_snooze_message"] {
                // It is another one, and nothing says of which conversation.
                expected.clear();
            }
            let (store, _) = recovered(&places, store, tables);
            assert_eq!(comparable(&store).accounts[0].snoozes, expected, "{since:?}, {tables:?}");
            // The same once more, with the snooze waiting for its mail.
            back_up(&store, &places);
            if matches!(since, Since::Nothing) {
                store.write(|tx| Ok(tx.execute("DELETE FROM waiting_snooze", [])?)).unwrap();
                expected.clear();
            }
            spoil_tables(store, &places.store, &["waiting_snooze_message"]);
            recover(&places, NOW).unwrap();
            let store = Store::open(&places.store).unwrap();
            assert_eq!(comparable(&store).accounts[0].snoozes, expected, "{since:?}, {tables:?}, waiting");
        }
    }
}
