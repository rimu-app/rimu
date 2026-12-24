//! Lists and counts over every mailbox with a role ("All inboxes", Archive,
//! Sent), across accounts, and the Snoozed list.

use rimu_model::ParsedMessage;
use rimu_store::{ConversationFilter, Flags, Location, MailboxId, MailboxRole, Scope, Store};

/// A store with two accounts, each with an Inbox; the first also has an
/// Archive and a label.
struct Fixture {
    /// Keeps the store's directory alive.
    _dir: tempfile::TempDir,
    /// The store.
    store: Store,
    /// The Inbox of the first account.
    inbox: MailboxId,
    /// The Inbox of the second account.
    other_inbox: MailboxId,
    /// The Archive of the first account.
    archive: MailboxId,
    /// A mailbox of the first account without a role.
    label: MailboxId,
}

/// Open the store with its two accounts and no mail.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let first = store.add_account("me@example.com", "Me").unwrap();
    let second = store.add_account("work@example.com", "Work").unwrap();
    let inbox = store.upsert_mailbox(first, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let archive = store.upsert_mailbox(first, "Archive", Some(MailboxRole::Archive)).unwrap();
    let label = store.upsert_mailbox(first, "Receipts", None).unwrap();
    let other_inbox = store.upsert_mailbox(second, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    Fixture { _dir: dir, store, inbox, other_inbox, archive, label }
}

impl Fixture {
    /// Store one message, a conversation of its own, with one copy.
    ///
    /// Inputs: the mailbox, the UID (also the message's date) and the
    /// copy's flags. Its subject is `mail <uid>`.
    fn mail(&self, mailbox: MailboxId, uid: u32, flags: Flags) {
        let parsed = ParsedMessage {
            message_id: format!("{uid}@x"),
            subject: format!("mail {uid}"),
            date: Some(i64::from(uid)),
            ..Default::default()
        };
        let location = Location { mailbox, uid, flags, modseq: None };
        self.store.ingest(&location, format!("raw {uid}").as_bytes(), &parsed).unwrap();
    }

    /// The subjects and mailboxes of a conversation list under filters.
    fn list(&self, scope: Scope<'_>, filter: ConversationFilter) -> Vec<(String, MailboxId)> {
        self.store
            .list_conversations_filtered(scope, filter, &[], 0, 100)
            .unwrap()
            .into_iter()
            .map(|c| (c.newest.subject, c.mailbox))
            .collect()
    }
}

/// The rows a list of these messages has: `mail <uid>` in its mailbox.
fn rows(expected: &[(u32, MailboxId)]) -> Vec<(String, MailboxId)> {
    expected.iter().map(|(uid, mailbox)| (format!("mail {uid}"), *mailbox)).collect()
}

/// A role gathers the mailboxes of every account that have it, and nothing
/// else, in the list of conversations, the list of messages and the counts.
#[test]
fn a_role_lists_its_mailboxes_of_every_account() {
    let f = fixture();
    f.mail(f.inbox, 1, Flags::default());
    f.mail(f.other_inbox, 2, Flags::SEEN);
    f.mail(f.archive, 3, Flags::default());
    f.mail(f.label, 4, Flags::default());

    let inboxes = [MailboxRole::Inbox];
    let both = [MailboxRole::Inbox, MailboxRole::Archive];
    let all = ConversationFilter::default();
    assert_eq!(f.list(Scope::Roles(&inboxes), all), rows(&[(2, f.other_inbox), (1, f.inbox)]));
    assert_eq!(f.list(Scope::Roles(&both), all), rows(&[(3, f.archive), (2, f.other_inbox), (1, f.inbox)]));
    let messages: Vec<(String, MailboxId)> =
        f.store.list_roles(&both, 0, 10).unwrap().into_iter().map(|(m, mailbox)| (m.subject, mailbox)).collect();
    assert_eq!(messages, rows(&[(3, f.archive), (2, f.other_inbox), (1, f.inbox)]));
    assert_eq!(f.store.role_counts(&inboxes).unwrap(), (2, 1), "read from the counter");
    assert_eq!(f.store.role_counts(&both).unwrap(), (3, 2), "a set without a counter");
}

/// A role no mailbox has, and no role at all, list and count nothing.
#[test]
fn a_role_without_a_mailbox_lists_nothing() {
    let f = fixture();
    f.mail(f.inbox, 1, Flags::default());
    let absent = [MailboxRole::Junk, MailboxRole::Trash];
    for roles in [&absent[..], &[]] {
        assert!(f.list(Scope::Roles(roles), ConversationFilter::default()).is_empty());
        assert!(f.store.list_roles(roles, 0, 10).unwrap().is_empty());
    }
    assert_eq!(f.store.role_counts(&absent).unwrap(), (0, 0));
}

/// Quick filters, the snoozed conversations taken out and the one back on
/// top work over the Inboxes of all accounts as over one.
#[test]
fn filters_and_snoozes_apply_to_all_inboxes() {
    let f = fixture();
    f.mail(f.inbox, 1, Flags::FLAGGED);
    f.mail(f.other_inbox, 2, Flags::SEEN);
    f.mail(f.other_inbox, 3, Flags::default());
    let inboxes = [MailboxRole::Inbox];
    let all = ConversationFilter::default();
    let unread = ConversationFilter { unread: true, ..all };
    let starred = ConversationFilter { starred: true, ..all };
    assert_eq!(f.list(Scope::Roles(&inboxes), unread), rows(&[(3, f.other_inbox), (1, f.inbox)]));
    assert_eq!(f.list(Scope::Roles(&inboxes), starred), rows(&[(1, f.inbox)]));

    let threads: Vec<_> = f
        .store
        .list_conversations(Scope::Roles(&inboxes), 0, 10)
        .unwrap()
        .into_iter()
        .map(|c| c.newest.thread)
        .collect();
    let (third, second) = (threads[0], threads[1]);
    assert!(f.store.snooze_thread(third, 100).unwrap() && f.store.snooze_thread(second, 50).unwrap());
    assert_eq!(f.list(Scope::Roles(&inboxes), all), rows(&[(1, f.inbox)]));
    assert_eq!(f.list(Scope::Snoozed, all), rows(&[(2, f.other_inbox), (3, f.other_inbox)]), "soonest back first");
    let back = f.store.return_due_snoozes(60).unwrap();
    assert_eq!(back.iter().map(|c| c.mailbox).collect::<Vec<_>>(), [f.other_inbox]);
    assert_eq!(f.list(Scope::Roles(&inboxes), all), rows(&[(2, f.other_inbox), (1, f.inbox)]), "back on top");
}
