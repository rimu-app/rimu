//! Tests of what a recovery makes of the smaller things that belong to an
//! account or have parts in more than one table: what was removed or changed
//! since the backup stays so wherever its own table could be read.

use super::fixture::{comparable, full_store, NOW};
use super::recovery::tests::places;
use super::recovery::RecoveryPlaces;
use super::recovery_row_tests::recovered;
use crate::{AccountId, Store};

/// The account `me@example.com`.
fn me(store: &Store) -> AccountId {
    store.accounts().unwrap().into_iter().find(|account| account.email == "me@example.com").unwrap().id
}

/// Back a store up as it is before the changes of a test.
fn back_up(store: &Store, places: &RecoveryPlaces) {
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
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
