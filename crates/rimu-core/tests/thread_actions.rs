//! Actions on a whole conversation through the core: when one message
//! fails, no message of the conversation moves and nothing is queued.

use std::path::Path;
use std::time::Duration;

use rimu_core::Core;
use rimu_store::{AccountId, ActionId, Flags, Location, MailboxId, MailboxRole, ThreadId};

/// A core with one conversation of two messages in the Inbox.
struct Fixture {
    /// Holds the data directory.
    dir: tempfile::TempDir,
    /// The core.
    core: Core,
    /// The account.
    account: AccountId,
    /// The mailbox with both messages.
    inbox: MailboxId,
    /// A folder without a role.
    folder: MailboxId,
    /// The conversation.
    thread: ThreadId,
}

/// Open the fixture. Returns it with both messages in the Inbox.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let store = core.store();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    store.upsert_mailbox(account, "Trash", Some(MailboxRole::Trash)).unwrap();
    let folder = store.upsert_mailbox(account, "Projects", None).unwrap();
    let at = |uid| Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None };
    let thread =
        core.ingest(&at(1), b"Message-ID: <a@x>\r\nFrom: a@x.org\r\nSubject: Plan\r\n\r\nOne.\r\n").unwrap().thread;
    let reply = b"Message-ID: <b@x>\r\nIn-Reply-To: <a@x>\r\nFrom: b@x.org\r\nSubject: Re: Plan\r\n\r\nTwo.\r\n";
    assert_eq!(core.ingest(&at(2), reply).unwrap().thread, thread);
    Fixture { dir, core, account, inbox, folder, thread }
}

/// Run SQL on the store's database from another connection.
///
/// Inputs: the core's data directory and the statements.
fn sql(dir: &Path, statements: &str) {
    rusqlite::Connection::open(dir.join("store").join("rimu.db")).unwrap().execute_batch(statements).unwrap();
}

/// A way to move the conversation out of the Inbox.
type Move = fn(&Fixture) -> rimu_core::Result<Vec<ActionId>>;

/// Archive, trash and an explicit folder, by name.
const MOVES: [(&str, Move); 3] = [
    ("archive", |f| f.core.move_thread_to_role(f.inbox, f.thread, MailboxRole::Archive, Duration::ZERO)),
    ("trash", |f| f.core.move_thread_to_role(f.inbox, f.thread, MailboxRole::Trash, Duration::ZERO)),
    ("folder", |f| f.core.move_thread_to(f.inbox, f.thread, f.folder, Duration::ZERO)),
];

#[test]
fn a_move_that_fails_on_the_second_message_moves_nothing() {
    for (name, act) in MOVES {
        let f = fixture();
        sql(
            f.dir.path(),
            "CREATE TRIGGER refuse_second BEFORE INSERT ON action WHEN EXISTS (SELECT 1 FROM action)
             BEGIN SELECT RAISE(ABORT, 'refused'); END",
        );
        assert!(act(&f).is_err(), "{name}");
        assert_eq!(f.core.store().thread_members_in(f.inbox, f.thread).unwrap().len(), 2, "{name}");
        assert!(f.core.store().due_actions(f.account, i64::MAX).unwrap().is_empty(), "{name}: nothing is sent");

        sql(f.dir.path(), "DROP TRIGGER refuse_second");
        let moved = act(&f).unwrap();
        assert_eq!(moved.len(), 2, "{name}: trying again moves both");
        assert!(f.core.store().thread_members_in(f.inbox, f.thread).unwrap().is_empty(), "{name}");
        for action in moved.into_iter().rev() {
            assert!(f.core.undo(action).unwrap(), "{name}");
        }
        assert_eq!(f.core.store().thread_members_in(f.inbox, f.thread).unwrap().len(), 2, "{name}: undone");
    }
}
