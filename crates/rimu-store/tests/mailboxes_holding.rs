//! Which mailboxes hold a copy of a message, as search results show it.

use std::collections::HashMap;

use rimu_model::{DocId, ParsedMessage};
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole, Store};

/// A store with one account and its Inbox. Returns it with both ids.
fn fixture() -> (tempfile::TempDir, Store, AccountId, MailboxId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    (dir, store, account, inbox)
}

/// Store a message with a copy at `uid` in each mailbox. Returns its id.
fn ingest(store: &Store, name: &str, mailboxes: &[MailboxId], uid: u32) -> DocId {
    let parsed = ParsedMessage { message_id: format!("{name}@x"), ..Default::default() };
    let at = |mailbox| Location { mailbox, uid, flags: Flags::default(), modseq: None };
    let ids: Vec<DocId> =
        mailboxes.iter().map(|m| store.ingest(&at(*m), name.as_bytes(), &parsed).unwrap().doc_id).collect();
    assert!(ids.iter().all(|id| *id == ids[0]), "one message");
    ids[0]
}

/// A moved message is where it was moved to before the server confirmed it,
/// and back where it was once the move is undone.
#[test]
fn a_move_counts_before_the_server_confirms_it() {
    let (_dir, store, account, inbox) = fixture();
    let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    let invoice = ingest(&store, "invoice", &[inbox], 5);
    let action = store.enqueue_move(inbox, invoice, archive, 0, 0).unwrap();
    assert!(store.mailboxes_of(invoice).unwrap().is_empty(), "no confirmed copy");
    assert_eq!(store.mailboxes_holding(&[invoice]).unwrap(), HashMap::from([(invoice, vec![archive])]));
    assert!(store.undo_action(action).unwrap());
    assert_eq!(store.mailboxes_holding(&[invoice]).unwrap(), HashMap::from([(invoice, vec![inbox])]));
}

/// Several messages are read at once, each with all of its mailboxes; one
/// without a copy, or that was not asked for, is not in the answer.
#[test]
fn each_message_has_all_of_its_mailboxes() {
    let (_dir, store, account, inbox) = fixture();
    let all = store.upsert_mailbox(account, "[Gmail]/All Mail", Some(MailboxRole::All)).unwrap();
    let label = store.upsert_mailbox(account, "Clients/Acme", None).unwrap();
    let both = ingest(&store, "both", &[inbox, all, label], 1);
    let archived = ingest(&store, "archived", &[all], 2);
    let other = ingest(&store, "other", &[inbox], 3);
    let holding = store.mailboxes_holding(&[both, archived, other + 100]).unwrap();
    assert_eq!(holding, HashMap::from([(both, vec![inbox, all, label]), (archived, vec![all])]));
    assert!(store.mailboxes_holding(&[]).unwrap().is_empty());
}
