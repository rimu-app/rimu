//! A store written by a version that compared sending addresses as text
//! can hold one mailbox as two aliases (`rémi@bücher.example` and
//! `rémi@xn--bcher-kva.example`). Opening the store makes one alias of
//! them, keeping the default and its display name; and while both rows
//! are there, an edit or a removal reaches the row it names.

use rimu_store::{AccountId, Store};

/// The alias with its domain in its own letters.
const UNICODE: &str = "rémi@bücher.example";
/// The same mailbox with its domain as A-labels.
const PUNYCODE: &str = "rémi@xn--bcher-kva.example";
/// The account's own address.
const ME: &str = "reader@rimu.example";

/// Put both spellings into a store's alias table, as an older version
/// could, with one of them (or neither) as the default.
///
/// Inputs: the store's directory, the account and the default to set.
fn seed_both(dir: &std::path::Path, account: AccountId, default: Option<&str>) {
    let db = rusqlite::Connection::open(dir.join("rimu.db")).unwrap();
    for (email, name) in [(UNICODE, "Rémi U"), (PUNYCODE, "Rémi P")] {
        db.execute(
            "INSERT INTO account_address (account_id, email, display_name) VALUES (?1, ?2, ?3)",
            rusqlite::params![account.0, email, name],
        )
        .unwrap();
    }
    db.execute("UPDATE account SET default_from = ?2 WHERE id = ?1", rusqlite::params![account.0, default]).unwrap();
}

/// The aliases of an account with their names and whether each is the default.
///
/// Inputs: the store and the account.
fn aliases(store: &Store, account: AccountId) -> Vec<(String, String, bool)> {
    let all = store.sender_addresses(account).unwrap();
    all.into_iter().filter(|a| !a.is_main).map(|a| (a.email, a.display_name, a.is_default)).collect()
}

#[test]
fn opening_a_store_with_one_mailbox_twice_keeps_the_default_and_its_name() {
    for (default, kept, name) in [
        (Some(UNICODE), UNICODE, "Rémi U"),
        (Some(PUNYCODE), PUNYCODE, "Rémi P"),
        // Neither is the default: the first by address stays.
        (None, UNICODE, "Rémi U"),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let account = {
            let store = Store::open(dir.path()).unwrap();
            store.add_account(ME, "Reader").unwrap()
        };
        seed_both(dir.path(), account, default);

        let store = Store::open(dir.path()).unwrap();
        assert_eq!(aliases(&store, account), [(kept.to_string(), name.to_string(), default.is_some())], "{default:?}");
        // Either spelling is that one alias, for sending and for edits.
        for asked in [UNICODE, PUNYCODE] {
            assert_eq!(store.sender_for(account, Some(asked)).unwrap().email, kept);
        }
        let default_now = store.sender_for(account, None).unwrap().email;
        assert_eq!(default_now, if default.is_some() { kept } else { ME });
        assert!(store.add_sender_address(account, PUNYCODE, "Renamed").unwrap());
        assert_eq!(aliases(&store, account), [(kept.to_string(), "Renamed".to_string(), default.is_some())]);
        assert!(store.remove_sender_address(account, UNICODE).unwrap().is_some());
        assert!(aliases(&store, account).is_empty());
        assert_eq!(store.sender_for(account, None).unwrap().email, ME);

        // Opening again changes nothing.
        drop(store);
        let store = Store::open(dir.path()).unwrap();
        assert!(aliases(&store, account).is_empty());
    }
}

#[test]
fn while_both_rows_are_there_an_edit_reaches_the_row_it_names() {
    // Both rows appear in a store that is open (another process wrote
    // them): nothing has made one alias of them yet.
    for default in [UNICODE, PUNYCODE] {
        let other = if default == UNICODE { PUNYCODE } else { UNICODE };
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account(ME, "Reader").unwrap();
        seed_both(dir.path(), account, Some(default));

        // Each spelling resolves to its own row.
        for asked in [UNICODE, PUNYCODE] {
            assert_eq!(store.sender_for(account, Some(asked)).unwrap().email, asked);
        }
        // A rename reaches the row it names and leaves the other.
        assert!(store.add_sender_address(account, other, "Renamed").unwrap());
        let now = aliases(&store, account);
        assert_eq!(now.iter().find(|(email, _, _)| email == other).unwrap().1, "Renamed");
        assert_ne!(now.iter().find(|(email, _, _)| email == default).unwrap().1, "Renamed");
        // Removing the one that is not the default leaves the default row and the default.
        assert!(store.remove_sender_address(account, other).unwrap().is_some());
        let now = aliases(&store, account);
        assert_eq!(now.len(), 1);
        assert_eq!((now[0].0.as_str(), now[0].2), (default, true), "the default row and the default stay");
        assert_eq!(store.sender_for(account, None).unwrap().email, default);
    }
}

#[test]
fn an_alias_that_is_the_accounts_own_address_spelled_the_other_way_goes() {
    // (is the alias the default, its name, the name the own address has afterwards)
    for (is_default, alias_name, name_after) in [
        // The default sender keeps the name mail went out under.
        (true, "Rémi P", "Rémi P"),
        // A default alias without a name: mail went out without one, and still does.
        (true, " ", ""),
        (true, "", ""),
        // An alias that was not the default: the own address was, with its name.
        (false, "Rémi P", "Rémi"),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let account = {
            let store = Store::open(dir.path()).unwrap();
            store.add_account(UNICODE, "Rémi").unwrap()
        };
        let db = rusqlite::Connection::open(dir.path().join("rimu.db")).unwrap();
        db.execute(
            "INSERT INTO account_address (account_id, email, display_name) VALUES (?1, ?2, ?3)",
            rusqlite::params![account.0, PUNYCODE, alias_name],
        )
        .unwrap();
        let default = is_default.then_some(PUNYCODE);
        db.execute("UPDATE account SET default_from = ?2 WHERE id = ?1", rusqlite::params![account.0, default])
            .unwrap();
        drop(db);

        let store = Store::open(dir.path()).unwrap();
        assert!(aliases(&store, account).is_empty());
        let sender = store.sender_for(account, None).unwrap();
        assert_eq!((sender.email.as_str(), sender.is_main, sender.is_default), (UNICODE, true, true));
        assert_eq!(sender.display_name, name_after, "default {is_default}, alias named {alias_name:?}");
        // Either spelling is that one sender now.
        assert_eq!(store.sender_for(account, Some(PUNYCODE)).unwrap().display_name, name_after);
    }
}
