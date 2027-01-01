//! Drafts that change here and in another mail client, against the scripted
//! fake IMAP server.

mod fake_imap;

use std::collections::BTreeMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use fake_imap::{FakeMailbox, FakeMessage, Mailboxes};
use rimu_core::Core;
use rimu_store::{AccountId, DraftContent, DraftId, Scope};
use rimu_sync::{login, sync_account, sync_drafts, SyncReport};
use tokio::net::TcpStream;
use tokio::sync::{Barrier, Notify};

/// Password the fake server accepts.
const PASSWORD: &str = "test-password";

/// A server with the mailboxes a draft can turn up in, a core, and one
/// account synced between them.
struct Setup {
    /// The server's mailboxes.
    state: Mailboxes,
    /// Its address.
    addr: SocketAddr,
    /// The core's data directory, kept while the test runs.
    _dir: tempfile::TempDir,
    /// The core.
    core: Core,
    /// The account.
    account: AccountId,
}

/// An account on a server of its own (see [`Setup::turn_to`]).
struct Elsewhere {
    /// The server's mailboxes.
    state: Mailboxes,
    /// Its address.
    addr: SocketAddr,
    /// The account.
    account: AccountId,
}

impl Setup {
    /// Start the server and sync the empty account once.
    ///
    /// Returns the setup.
    async fn new() -> Self {
        let (state, addr) = Self::server().await;
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let setup = Setup { state, addr, _dir: dir, core, account };
        setup.sync().await;
        setup
    }

    /// Start a server with the empty mailboxes. Returns them and its address.
    async fn server() -> (Mailboxes, SocketAddr) {
        let mailbox =
            |attributes: &str| FakeMailbox { attributes: attributes.into(), uidvalidity: 1, ..Default::default() };
        let state: Mailboxes = Arc::new(Mutex::new(BTreeMap::from([
            ("INBOX".to_string(), mailbox("")),
            ("Sent".to_string(), mailbox("\\Sent")),
            ("Drafts".to_string(), mailbox("\\Drafts")),
            ("Trash".to_string(), mailbox("\\Trash")),
        ])));
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        (state, addr)
    }

    /// Turn to another account of the same core, on a server of its own:
    /// everything here then means that one, until this is called again with
    /// what it returned.
    ///
    /// Input: the account to turn to. Returns the one it was.
    fn turn_to(&mut self, other: Elsewhere) -> Elsewhere {
        Elsewhere {
            state: std::mem::replace(&mut self.state, other.state),
            addr: std::mem::replace(&mut self.addr, other.addr),
            account: std::mem::replace(&mut self.account, other.account),
        }
    }

    /// Run one sync pass. Returns its report.
    async fn sync(&self) -> SyncReport {
        let stream = TcpStream::connect(self.addr).await.unwrap();
        let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
        let report = sync_account(&self.core, self.account, &mut session).await.unwrap();
        session.logout().await.unwrap();
        report
    }

    /// Change a mailbox on the server.
    fn change(&self, mailbox: &str, change: impl FnOnce(&mut FakeMailbox)) {
        change(self.state.lock().unwrap().get_mut(mailbox).unwrap());
    }

    /// Another client files a message.
    ///
    /// Inputs: the mailbox, the message's id, its text and its date (a day
    /// of November 2026). Returns its UID.
    fn file(&self, mailbox: &str, id: &str, text: &str, date: &str) -> u32 {
        let flags = if mailbox == "Drafts" { "\\Draft \\Seen" } else { "\\Seen" };
        let raw = format!(
            "Message-ID: <{id}>\r\nFrom: me@example.com\r\nTo: anna@example.com\r\nSubject: Plan\r\n\
             Date: {date} +0000\r\n\r\n{text}\r\n"
        );
        let mut uid = 0;
        self.change(mailbox, |mailbox| {
            uid = mailbox.messages.keys().next_back().map_or(1, |last| last + 1).max(mailbox.next_uid);
            mailbox.next_uid = uid + 1;
            mailbox.messages.insert(uid, FakeMessage { flags: flags.into(), raw: raw.into_bytes(), gmail_id: None });
        });
        uid
    }

    /// Another client saves a draft, a minute after the last one there; as
    /// [`Setup::file`] into Drafts.
    fn other_client_saves(&self, id: &str, text: &str) -> u32 {
        let minute = self.state.lock().unwrap()["Drafts"].next_uid % 60;
        self.file("Drafts", id, text, &format!("Mon, 16 Nov 2026 10:{minute:02}:00"))
    }

    /// Another client deletes every message now in Drafts.
    fn other_client_clears_drafts(&self) {
        self.change("Drafts", |drafts| drafts.messages.clear());
    }

    /// Which of the given texts the messages of a server mailbox hold, one
    /// entry per message, sorted.
    fn on_server(&self, mailbox: &str, texts: &[&str]) -> Vec<String> {
        let state = self.state.lock().unwrap();
        let mut held: Vec<String> = state[mailbox]
            .messages
            .values()
            .map(|message| {
                let raw = String::from_utf8_lossy(&message.raw).into_owned();
                texts.iter().find(|text| raw.contains(**text)).map_or(raw.clone(), |text| text.to_string())
            })
            .collect();
        held.sort();
        held
    }

    /// The previews of the conversations a mailbox lists, sorted.
    fn listed(&self, mailbox: &str) -> Vec<String> {
        let mailbox = self.mailbox(mailbox);
        let mut previews: Vec<String> = self
            .core
            .store()
            .list_conversations(Scope::Mailbox(mailbox), 0, 50)
            .unwrap()
            .into_iter()
            .map(|conversation| conversation.newest.preview.trim().to_string())
            .collect();
        previews.sort();
        previews
    }

    /// The stored id of a mailbox.
    fn mailbox(&self, name: &str) -> rimu_store::MailboxId {
        self.core.store().mailboxes(self.account).unwrap().into_iter().find(|m| m.name == name).unwrap().id
    }

    /// Open the draft listed first in the Drafts mailbox, as the app does.
    ///
    /// Returns the local draft it became.
    fn open_listed(&self) -> DraftId {
        let listed = self.core.store().list_conversations(Scope::Mailbox(self.mailbox("Drafts")), 0, 1).unwrap();
        self.core.edit_draft_message(listed[0].newest.doc_id).unwrap().unwrap()
    }

    /// Save a draft, as an editor does. Inputs as [`Core::save_draft`].
    fn save(&self, id: Option<DraftId>, text: &str) -> DraftId {
        self.core.save_draft(id, &self.content(text), now()).unwrap()
    }

    /// The content of a draft with a text.
    fn content(&self, text: &str) -> DraftContent {
        DraftContent {
            account: self.account,
            from: None,
            to: vec!["anna@example.com".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Plan".into(),
            markdown: text.into(),
            in_reply_to: None,
            quoted: None,
            attachments: Vec::new(),
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        }
    }

    /// The texts of the local drafts, sorted.
    fn local(&self) -> Vec<String> {
        let mut texts: Vec<String> =
            self.core.store().drafts().unwrap().into_iter().map(|draft| draft.preview.trim().to_string()).collect();
        texts.sort();
        texts
    }

    /// The Message-ID the newest message of the server's Drafts has.
    fn newest_id(&self) -> String {
        let state = self.state.lock().unwrap();
        let raw = String::from_utf8_lossy(&state["Drafts"].messages.values().next_back().unwrap().raw).into_owned();
        let line = raw.lines().find(|line| line.to_ascii_lowercase().starts_with("message-id:")).unwrap().to_string();
        line.split_once('<').unwrap().1.trim_end_matches('>').to_string()
    }

    /// A time as the date of a message, without its zone.
    ///
    /// Input: the time in Unix seconds. Returns it in UTC.
    fn date_of(time: i64) -> String {
        let conn = rusqlite::Connection::open_in_memory().unwrap();
        let part = |format: &str| -> String {
            conn.query_row("SELECT strftime(?1, ?2, 'unixepoch')", (format, time), |row| row.get(0)).unwrap()
        };
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
        let month = months[part("%m").parse::<usize>().unwrap() - 1];
        format!("{} {month} {}", part("%d"), part("%Y %H:%M:%S"))
    }

    /// Forget which server copies are the drafts', as in a database from
    /// before the store kept them.
    fn forget_copies(&self) {
        let conn = rusqlite::Connection::open(self._dir.path().join("store").join("rimu.db")).unwrap();
        conn.execute_batch("DELETE FROM draft_copy; UPDATE draft SET copies_unrecorded = 1").unwrap();
    }

    /// Discard a draft whose text another client changed since it was opened.
    ///
    /// The server then has "first text", the draft's own, and "second text",
    /// the other client's, under one Message-ID.
    async fn discard_a_draft_changed_elsewhere(&self) {
        self.other_client_saves("d@phone", "first text");
        self.sync().await;
        let draft = self.open_listed();
        self.other_client_saves("d@phone", "second text");
        self.core.store().delete_draft(draft).unwrap();
    }

    /// Only change the server's drafts, as `sync_drafts` does. Returns how
    /// many were removed.
    async fn sync_only_drafts(&self) -> usize {
        let stream = TcpStream::connect(self.addr).await.unwrap();
        let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
        sync_drafts(&self.core, self.account, &mut session).await.unwrap().removed
    }

    /// The texts of the server's drafts not marked deleted, sorted.
    fn live_drafts(&self) -> Vec<String> {
        self.change("Drafts", |drafts| drafts.messages.retain(|_, m| !m.flags.contains("\\Deleted")));
        self.on_server("Drafts", &["first text", "second text"])
    }
}

/// Two passes that both have a draft to remove, either of them held up at
/// opening the Drafts mailbox: what the second does is not based on what was
/// known before the first removed the draft's copy.
#[tokio::test(flavor = "multi_thread")]
async fn overlapping_passes_remove_only_the_drafts_own_copy() {
    for (no_uidplus, round_is_first) in [(false, true), (false, false), (true, true), (true, false)] {
        let case = format!("no UIDPLUS: {no_uidplus}, round first: {round_is_first}");
        let setup = Setup::new().await;
        setup.change("Drafts", |drafts| drafts.no_uidplus = no_uidplus);
        setup.discard_a_draft_changed_elsewhere().await;
        let pause = Arc::new(Barrier::new(2));
        setup.change("Drafts", |drafts| drafts.select_pause = Some(pause.clone()));

        let pass = |whole_round: bool| {
            let setup = &setup;
            async move {
                if whole_round {
                    setup.sync().await.drafts_removed
                } else {
                    setup.sync_only_drafts().await
                }
            }
        };
        let second_starts = Notify::new();
        let second = async {
            second_starts.notified().await;
            pass(!round_is_first).await
        };
        let controls = async {
            pause.wait().await;
            setup.change("Drafts", |drafts| drafts.select_pause = None);
            second_starts.notify_one();
            // Long enough for the second pass to finish, if it does not wait.
            tokio::time::sleep(Duration::from_millis(700)).await;
            pause.wait().await;
        };
        let (first, second, ()) = tokio::join!(pass(round_is_first), second, controls);

        setup.sync().await;
        assert_eq!(setup.live_drafts(), ["second text"], "{case}");
        assert_eq!(first + second, 1, "{case}");
        assert!(setup.core.store().draft_tombstones(setup.account).unwrap().is_empty(), "{case}");
    }
}

/// Another process (the command-line tool beside the app) finishes a removal
/// while this one waits for the server: nothing more is deleted.
#[tokio::test(flavor = "multi_thread")]
async fn a_removal_done_by_another_process_is_not_done_again() {
    for while_comparing in [false, true] {
        let setup = Setup::new().await;
        setup.discard_a_draft_changed_elsewhere().await;
        let pause = Arc::new(Barrier::new(2));
        setup.change("Drafts", |drafts| {
            if while_comparing {
                drafts.body_fetch_pause = Some(pause.clone());
            } else {
                drafts.select_pause = Some(pause.clone());
            }
        });
        let other_process = async {
            pause.wait().await;
            setup.change("Drafts", |drafts| (drafts.select_pause, drafts.body_fetch_pause) = (None, None));
            setup.core.store().clear_draft_tombstone(setup.account, "d@phone").unwrap();
            pause.wait().await;
        };
        let (removed, ()) = tokio::join!(setup.sync_only_drafts(), other_process);
        assert_eq!((removed, setup.live_drafts()), (0, vec!["first text".into(), "second text".into()]));
    }
}

/// A draft without known copies: only one from before the store kept them
/// takes everything under its Message-ID with it.
#[tokio::test(flavor = "multi_thread")]
async fn only_an_older_draft_owns_versions_nobody_recorded() {
    for older in [true, false] {
        let setup = Setup::new().await;
        let draft = setup.save(None, "first text");
        setup.sync().await;
        let id = setup.newest_id();
        setup.forget_copies();
        if !older {
            let conn = rusqlite::Connection::open(setup._dir.path().join("store").join("rimu.db")).unwrap();
            conn.execute("UPDATE draft SET copies_unrecorded = 0", []).unwrap();
        }
        setup.other_client_saves(&id, "second text");
        setup.core.store().delete_draft(draft).unwrap();
        setup.sync().await;
        let left: &[&str] = if older { &[] } else { &["first text", "second text"] };
        assert_eq!(setup.live_drafts(), left);
        assert!(setup.core.store().draft_tombstones(setup.account).unwrap().is_empty());
    }
}

/// A draft made from a message without a `Message-ID` was uploaded by an
/// earlier version under the id it had made. Discarded now, it goes from the
/// server too when its place there is not known.
#[tokio::test(flavor = "multi_thread")]
async fn a_draft_uploaded_under_a_former_synthetic_id_is_found() {
    let setup = Setup::new().await;
    setup.other_client_saves("former-0123456789abcdef0123456789abcdef@synthetic", "first text");
    setup.other_client_saves("former-fedcba9876543210fedcba9876543210@synthetic", "second text");
    setup.sync().await;
    let listed = setup.core.store().list_conversations(Scope::Mailbox(setup.mailbox("Drafts")), 0, 5).unwrap();
    let first = listed.iter().find(|draft| draft.newest.preview.contains("first")).unwrap().newest.doc_id;
    let draft = setup.core.edit_draft_message(first).unwrap().unwrap();
    setup.forget_copies();
    setup.core.store().delete_draft(draft).unwrap();
    setup.sync().await;
    assert_eq!(setup.live_drafts(), ["second text"]);
}

/// An older draft moved to another account owns nothing there: another
/// client's version with its Message-ID stays when it is discarded, whichever
/// account is synced first, and its copies in the old account go.
#[tokio::test(flavor = "multi_thread")]
async fn an_older_draft_moved_to_another_account_owns_nothing_there() {
    for old_account_first in [false, true] {
        let mut setup = Setup::new().await;
        let draft = setup.save(None, "first text");
        setup.sync().await;
        let id = setup.newest_id();
        setup.forget_copies();
        let (state, addr) = Setup::server().await;
        let account = setup.core.store().add_account("me@work.example", "Me").unwrap();
        let old = setup.turn_to(Elsewhere { state, addr, account });
        setup.other_client_saves(&id, "second text");
        setup.save(Some(draft), "first text");
        setup.core.store().delete_draft(draft).unwrap();

        let mut other = old;
        for sync_old in [old_account_first, !old_account_first] {
            if sync_old {
                other = setup.turn_to(other);
                assert_eq!(setup.sync().await.drafts_removed, 1, "old account first: {old_account_first}");
                assert!(setup.live_drafts().is_empty(), "old account first: {old_account_first}");
                other = setup.turn_to(other);
            } else {
                assert_eq!(setup.sync().await.drafts_removed, 0, "old account first: {old_account_first}");
                assert_eq!(setup.live_drafts(), ["second text"], "old account first: {old_account_first}");
            }
        }
        for account in [setup.account, other.account] {
            assert!(setup.core.store().draft_tombstones(account).unwrap().is_empty());
        }
    }
}

/// An older draft moved away and back before either account was synced
/// owns its unrecorded copies again; once the old account removed them, a
/// version that turns up there later is not the draft's.
#[tokio::test(flavor = "multi_thread")]
async fn an_older_draft_moved_back_owns_what_it_did() {
    for synced_between in [false, true] {
        let mut setup = Setup::new().await;
        let draft = setup.save(None, "first text");
        setup.sync().await;
        let id = setup.newest_id();
        setup.forget_copies();
        let (state, addr) = Setup::server().await;
        let account = setup.core.store().add_account("me@work.example", "Me").unwrap();
        let old = setup.turn_to(Elsewhere { state, addr, account });
        setup.save(Some(draft), "first text");
        setup.turn_to(old);
        if synced_between {
            assert_eq!(setup.sync().await.drafts_removed, 1);
            setup.other_client_saves(&id, "second text");
        }
        setup.save(Some(draft), "first text");
        setup.core.store().delete_draft(draft).unwrap();
        setup.sync().await;
        let left: &[&str] = if synced_between { &["second text"] } else { &[] };
        assert_eq!(setup.live_drafts(), left, "synced between: {synced_between}");
    }
}

/// The current time in Unix seconds.
fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// A date after every save the tests make. A message dated this far ahead is
/// taken to be as new as its arrival; see `received` of [`FakeMailbox`].
const LATER: &str = "Fri, 01 Jan 2100 10:00:00";

#[tokio::test(flavor = "multi_thread")]
async fn a_newer_version_from_another_client_replaces_an_unchanged_draft() {
    for old_copy_stays in [false, true] {
        let setup = Setup::new().await;
        setup.other_client_saves("d@phone", "first text");
        setup.sync().await;
        setup.open_listed();
        assert_eq!((setup.local(), setup.listed("Drafts")), (vec!["first text".to_string()], vec![]));

        if !old_copy_stays {
            setup.other_client_clears_drafts();
        }
        setup.other_client_saves("d@phone", "second text");
        setup.sync().await;
        assert!(setup.local().is_empty(), "{:?}", setup.local());
        assert!(setup.listed("Drafts").contains(&"second text".to_string()), "{:?}", setup.listed("Drafts"));
        assert!(setup.on_server("Drafts", &["second text"]).contains(&"second text".to_string()));
        if !old_copy_stays {
            let opened = setup.open_listed();
            assert_eq!(setup.core.draft(opened).unwrap().markdown.trim(), "second text");
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_draft_written_here_and_changed_elsewhere_shows_the_newer_version() {
    let setup = Setup::new().await;
    setup.save(None, "written here");
    setup.sync().await;
    let id = setup.newest_id();
    setup.other_client_clears_drafts();
    setup.other_client_saves(&id, "changed on the phone");
    setup.sync().await;
    assert!(setup.local().is_empty());
    assert_eq!(setup.listed("Drafts"), ["changed on the phone"]);
    let opened = setup.open_listed();
    setup.save(Some(opened), "changed here again");
    setup.sync().await;
    assert_eq!(setup.on_server("Drafts", &["changed here again"]), ["changed here again"], "one copy, the newest");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_draft_changed_on_both_sides_is_kept_twice() {
    for old_copy_stays in [false, true] {
        let setup = Setup::new().await;
        setup.other_client_saves("d@phone", "first text");
        setup.sync().await;
        let draft = setup.open_listed();
        setup.save(Some(draft), "changed here");
        if !old_copy_stays {
            setup.other_client_clears_drafts();
        }
        setup.other_client_saves("d@phone", "changed on the phone");

        for _ in 0..3 {
            setup.sync().await;
            let texts = ["changed here", "changed on the phone", "first text"];
            assert_eq!(setup.on_server("Drafts", &texts), ["changed here", "changed on the phone"]);
            assert_eq!(setup.local(), ["changed here"]);
            assert_eq!(setup.listed("Drafts"), ["changed on the phone"]);
        }
        // The other version opens as a draft of its own, and both go on.
        let other = setup.open_listed();
        assert_ne!(other, draft);
        setup.save(Some(other), "phone text, changed here");
        setup.save(Some(draft), "changed here twice");
        setup.sync().await;
        let texts = ["phone text, changed here", "changed here twice"];
        assert_eq!(setup.on_server("Drafts", &texts), ["changed here twice", "phone text, changed here"]);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_draft_sent_from_another_client_shows_in_sent() {
    let setup = Setup::new().await;
    setup.save(None, "written here");
    setup.sync().await;
    let id = setup.newest_id();
    setup.other_client_clears_drafts();
    setup.change("Sent", |sent| sent.received = Some("01-Jan-2100 10:00:00 +0000"));
    setup.file("Sent", &id, "sent from the phone", LATER);
    setup.sync().await;
    assert_eq!(setup.listed("Sent"), ["sent from the phone"]);
    assert!(setup.local().is_empty());
    assert!(setup.on_server("Drafts", &[]).is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_draft_sent_elsewhere_and_changed_here_stays_beside_the_sent_mail() {
    let setup = Setup::new().await;
    let draft = setup.save(None, "written here");
    setup.sync().await;
    let id = setup.newest_id();
    setup.file("Sent", &id, "sent from the phone", "Mon, 16 Nov 2026 10:00:00");
    setup.save(Some(draft), "changed here");
    for _ in 0..3 {
        setup.sync().await;
        assert_eq!(setup.listed("Sent"), ["sent from the phone"]);
        assert_eq!(setup.local(), ["changed here"]);
    }
    assert_eq!(setup.on_server("Drafts", &["changed here", "written here"]), ["changed here"]);
    assert_ne!(setup.newest_id(), id, "it is another message now");
}

/// The change was made before the message was sent, but the client that
/// sent it never saw the change.
#[tokio::test(flavor = "multi_thread")]
async fn a_change_uploaded_after_the_draft_was_sent_elsewhere_is_kept() {
    let setup = Setup::new().await;
    let draft = setup.save(None, "written here");
    setup.sync().await;
    let id = setup.newest_id();
    setup.core.save_draft(Some(draft), &setup.content("changed here"), now() - 7200).unwrap();
    setup.other_client_clears_drafts();
    setup.file("Sent", &id, "sent from the phone", &Setup::date_of(now() - 3600));
    for _ in 0..3 {
        setup.sync().await;
        assert_eq!(
            (setup.local(), setup.listed("Sent")),
            (vec!["changed here".into()], vec!["sent from the phone".into()])
        );
    }
    assert_eq!(setup.on_server("Drafts", &["changed here"]), ["changed here"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_draft_deleted_elsewhere_goes_here_unless_it_was_changed() {
    let setup = Setup::new().await;
    setup.save(None, "written here");
    setup.sync().await;
    setup.other_client_clears_drafts();
    setup.sync().await;
    assert!(setup.local().is_empty() && setup.listed("Drafts").is_empty());

    let draft = setup.save(None, "another one");
    setup.sync().await;
    setup.other_client_clears_drafts();
    setup.save(Some(draft), "changed here");
    for _ in 0..2 {
        setup.sync().await;
        assert_eq!(setup.local(), ["changed here"]);
        assert_eq!(setup.on_server("Drafts", &["changed here"]), ["changed here"]);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_client_that_renames_every_version_leaves_only_the_new_one() {
    for changed_here in [false, true] {
        let setup = Setup::new().await;
        setup.other_client_saves("one@phone", "first text");
        setup.sync().await;
        let draft = setup.open_listed();
        if changed_here {
            setup.save(Some(draft), "changed here");
        }
        setup.other_client_clears_drafts();
        setup.other_client_saves("two@phone", "second text");
        setup.sync().await;
        setup.sync().await;
        assert_eq!(setup.listed("Drafts"), ["second text"]);
        assert_eq!(setup.local(), if changed_here { vec!["changed here"] } else { vec![] });
    }
}

/// With and without UIDPLUS, and on a server that stores a changed message.
#[tokio::test(flavor = "multi_thread")]
async fn versions_uploaded_from_here_are_never_taken_for_foreign() {
    for (no_uidplus, rewrites) in [(false, false), (false, true), (true, false), (true, true)] {
        let habits = format!("no UIDPLUS: {no_uidplus}, rewrites: {rewrites}");
        let setup = Setup::new().await;
        setup.change("Drafts", |drafts| (drafts.no_uidplus, drafts.rewrites_appended) = (no_uidplus, rewrites));
        let draft = setup.save(None, "version 0");
        for version in 1..4 {
            setup.sync().await;
            assert_eq!(setup.sync().await.drafts_uploaded, 0, "{habits}");
            assert_eq!(setup.local(), [format!("version {}", version - 1)], "{habits}");
            assert!(setup.listed("Drafts").is_empty(), "{habits}: {:?}", setup.listed("Drafts"));
            setup.save(Some(draft), &format!("version {version}"));
        }
        setup.sync().await;
        setup.change("Drafts", |drafts| drafts.messages.retain(|_, m| !m.flags.contains("\\Deleted")));
        assert_eq!(setup.on_server("Drafts", &["version 3"]), ["version 3"], "{habits}");

        setup.core.store().delete_draft(draft).unwrap();
        assert_eq!(setup.sync().await.drafts_removed, 1, "{habits}");
        setup.change("Drafts", |drafts| drafts.messages.retain(|_, m| !m.flags.contains("\\Deleted")));
        assert!(setup.on_server("Drafts", &[]).is_empty(), "{habits}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_uploaded_draft_whose_copy_could_not_be_downloaded_stays() {
    let setup = Setup::new().await;
    setup.save(None, "written here");
    setup.change("Drafts", |drafts| drafts.refuse_body_fetch = true);
    setup.sync().await;
    setup.sync().await;
    assert_eq!(setup.local(), ["written here"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_renumbered_drafts_mailbox_keeps_the_local_draft() {
    let setup = Setup::new().await;
    let draft = setup.save(None, "written here");
    setup.sync().await;
    setup.change("Drafts", |drafts| {
        let copy = drafts.messages.pop_first().unwrap().1;
        drafts.messages.insert(40, copy);
        (drafts.uidvalidity, drafts.next_uid) = (2, 41);
    });
    for _ in 0..2 {
        setup.sync().await;
        assert_eq!((setup.local(), setup.listed("Drafts")), (vec!["written here".to_string()], vec![]));
    }
    setup.save(Some(draft), "changed here");
    setup.sync().await;
    assert_eq!(setup.on_server("Drafts", &["changed here", "written here"]), ["changed here"]);
}

/// A window can hold a draft that a sync replaces: what is typed in it
/// after that is saved, beside the newer version.
#[tokio::test(flavor = "multi_thread")]
async fn a_replaced_draft_open_in_a_window_can_still_be_saved() {
    let setup = Setup::new().await;
    setup.other_client_saves("d@phone", "first text");
    setup.sync().await;
    let open = setup.open_listed();
    setup.other_client_clears_drafts();
    setup.other_client_saves("d@phone", "second text");
    setup.sync().await;
    assert!(setup.local().is_empty());

    assert_eq!(setup.save(Some(open), "typed in the window"), open, "under the id the window knows");
    setup.sync().await;
    let texts = ["second text", "typed in the window"];
    assert_eq!(setup.on_server("Drafts", &texts), texts);
    assert_eq!((setup.local(), setup.listed("Drafts")), (vec![texts[1].to_string()], vec![texts[0].to_string()]));

    // Once it is discarded (or sent) a late save does not bring it back.
    setup.core.store().delete_draft(open).unwrap();
    assert!(setup.core.save_draft(Some(open), &setup.content("late"), now()).is_err());
    setup.sync().await;
    assert_eq!(setup.on_server("Drafts", &texts), ["second text"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn discarding_a_replaced_draft_ends_it() {
    let setup = Setup::new().await;
    let open = setup.save(None, "written here");
    setup.sync().await;
    setup.other_client_clears_drafts();
    setup.sync().await;
    assert!(setup.local().is_empty());
    setup.core.store().delete_draft(open).unwrap();
    assert!(setup.core.save_draft(Some(open), &setup.content("late"), now()).is_err());
}

#[tokio::test(flavor = "multi_thread")]
async fn discarding_a_draft_leaves_a_version_it_was_not_based_on() {
    let setup = Setup::new().await;
    setup.other_client_saves("d@phone", "first text");
    setup.sync().await;
    let draft = setup.open_listed();
    setup.other_client_saves("d@phone", "second text");
    setup.core.store().delete_draft(draft).unwrap();
    setup.sync().await;
    assert_eq!(setup.on_server("Drafts", &["first text", "second text"]), ["second text"]);
    assert_eq!(setup.listed("Drafts"), ["second text"]);
}

/// Drafts from before the store knew their server copies: a copy that says
/// what the draft says is taken for its own, any other is kept beside it.
#[tokio::test(flavor = "multi_thread")]
async fn older_drafts_recognise_their_copy_by_its_text() {
    let setup = Setup::new().await;
    setup.save(None, "written **here**\n\n- one\n- two");
    setup.sync().await;
    setup.forget_copies();
    setup.sync().await;
    assert_eq!((setup.local().len(), setup.listed("Drafts").len()), (1, 0));
    assert_eq!(setup.on_server("Drafts", &[]).len(), 1);

    let setup = Setup::new().await;
    setup.save(None, "written here");
    setup.sync().await;
    let id = setup.newest_id();
    setup.other_client_clears_drafts();
    setup.other_client_saves(&id, "changed on the phone");
    setup.forget_copies();
    for _ in 0..3 {
        setup.sync().await;
    }
    assert_eq!(
        (setup.local(), setup.listed("Drafts")),
        (vec!["written here".into()], vec!["changed on the phone".into()])
    );
    let texts = ["changed on the phone", "written here"];
    assert_eq!(setup.on_server("Drafts", &texts), texts);
}

/// A draft that was saved from the account's default address stays one draft
/// when the default changes, and keeps the address it was saved from.
#[tokio::test(flavor = "multi_thread")]
async fn an_older_draft_stays_one_after_the_default_address_changed() {
    let setup = Setup::new().await;
    let store = setup.core.store();
    store.add_sender_address(setup.account, "second@example.com", "Second").unwrap();
    let draft = setup.save(None, "written here");
    setup.sync().await;
    setup.forget_copies();
    store.set_default_sender(setup.account, "second@example.com").unwrap();
    for _ in 0..3 {
        setup.sync().await;
    }
    assert_eq!((setup.local().len(), setup.listed("Drafts").len()), (1, 0));
    assert_eq!(setup.on_server("Drafts", &["written here"]), ["written here"]);
    assert_eq!(store.draft(draft).unwrap().from.as_deref(), Some("me@example.com"));
}

/// Of two copies that differ in the sender only, the draft has the one from
/// its own sender, and discarding it leaves the other. When the other is the
/// newer one, it is listed instead of the draft, as any newer version is.
#[tokio::test(flavor = "multi_thread")]
async fn a_copy_from_another_address_is_never_taken_for_an_older_drafts_own() {
    for (explicit, other_is_newer) in [(false, false), (true, false), (false, true), (true, true)] {
        let name = format!("explicit: {explicit}, the other is newer: {other_is_newer}");
        let setup = Setup::new().await;
        setup.core.store().add_sender_address(setup.account, "second@example.com", "Second").unwrap();
        let from = explicit.then(|| "me@example.com".to_string());
        let content = DraftContent { from: from.clone(), ..setup.content("written here") };
        let draft = setup.core.save_draft(None, &content, now()).unwrap();
        setup.sync().await;
        setup.change("Drafts", |drafts| {
            let own = drafts.messages.pop_first().unwrap().1;
            let raw = String::from_utf8(own.raw.clone()).unwrap();
            assert!(raw.contains("me@example.com"), "{raw}");
            let other = FakeMessage { raw: raw.replace("me@example.com", "second@example.com").into(), ..own.clone() };
            let copies = if other_is_newer { [own, other] } else { [other, own] };
            for copy in copies {
                drafts.messages.insert(drafts.next_uid, copy);
                drafts.next_uid += 1;
            }
        });
        setup.forget_copies();
        for _ in 0..3 {
            setup.sync().await;
        }
        let senders = ["me@example.com", "second@example.com"];
        assert_eq!(setup.on_server("Drafts", &senders), senders, "{name}");
        if other_is_newer {
            assert!(setup.local().is_empty(), "{name}");
            continue;
        }
        assert_eq!(setup.core.store().draft(draft).unwrap().from, from, "{name}");
        assert_eq!(setup.listed("Drafts").len(), 1, "{name}");
        setup.core.store().delete_draft(draft).unwrap();
        setup.sync().await;
        assert_eq!(setup.on_server("Drafts", &senders), ["second@example.com"], "{name}");
        assert_eq!(setup.listed("Drafts").len(), 1, "{name}");
    }
}

/// A copy that only sends from another of the user's addresses is a version
/// of its own.
#[tokio::test(flavor = "multi_thread")]
async fn an_older_drafts_copy_from_another_address_is_kept_beside_it() {
    for changed in [false, true] {
        let setup = Setup::new().await;
        setup.core.store().add_sender_address(setup.account, "second@example.com", "Second").unwrap();
        let content = DraftContent { from: Some("me@example.com".into()), ..setup.content("written here") };
        setup.core.save_draft(None, &content, now()).unwrap();
        setup.sync().await;
        let id = setup.newest_id();
        setup.other_client_clears_drafts();
        setup.other_client_saves(&id, "written here");
        if changed {
            setup.change("Drafts", |drafts| {
                for message in drafts.messages.values_mut() {
                    let raw = String::from_utf8(message.raw.clone()).unwrap();
                    message.raw = raw.replace("From: me@", "From: second@").into_bytes();
                }
            });
        }
        setup.forget_copies();
        for _ in 0..3 {
            setup.sync().await;
        }
        assert_eq!(setup.local(), ["written here"], "changed: {changed}");
        assert_eq!(setup.listed("Drafts").len(), usize::from(changed), "changed: {changed}");
    }
}

/// A version from another Mac that differs only in whether it is to go
/// encrypted is a version of its own: discarding the older draft leaves it.
#[tokio::test(flavor = "multi_thread")]
async fn an_older_drafts_copy_with_the_lock_changed_is_kept_beside_it() {
    let key = rimu_core::generate_pgp_key("Me", "me@example.com").unwrap();
    for (here, there) in [(false, true), (true, false), (false, false), (true, true)] {
        let name = format!("locked here: {here}, there: {there}");
        let setup = Setup::new().await;
        assert!(setup.core.set_pgp_secret_key(setup.account, Some(&key.secret)));
        let content = DraftContent { encrypt: here, ..setup.content("written here") };
        let draft = setup.core.save_draft(None, &content, now()).unwrap();
        setup.sync().await;
        let id = setup.newest_id();

        let dir = tempfile::tempdir().unwrap();
        let other = Core::open(dir.path()).unwrap();
        let account = other.store().add_account("me@example.com", "Me").unwrap();
        assert!(other.set_pgp_secret_key(account, Some(&key.secret)));
        let content = DraftContent { account, encrypt: there, ..setup.content("written here") };
        let saved = other.save_draft(None, &content, now()).unwrap();
        let (raw, _) = other.saved_draft_message(saved, account, &id).unwrap().unwrap();
        setup.other_client_clears_drafts();
        setup.change("Drafts", |drafts| {
            drafts.messages.insert(drafts.next_uid, FakeMessage { flags: "\\Draft".into(), raw, gmail_id: None });
            drafts.next_uid += 1;
        });
        setup.forget_copies();
        for _ in 0..3 {
            setup.sync().await;
        }
        let changed = usize::from(here != there);
        assert_eq!((setup.local().len(), setup.listed("Drafts").len()), (1, changed), "{name}");
        setup.core.store().delete_draft(draft).unwrap();
        setup.sync().await;
        let locked = |raw: &str| raw.contains("-----BEGIN PGP MESSAGE-----");
        let left: Vec<bool> = setup.on_server("Drafts", &[]).iter().map(|raw| locked(raw)).collect();
        assert_eq!(left, vec![there; changed], "{name}");
    }
}

/// Gmail keeps every version in All Mail (and old ones in Trash): those
/// uploaded from here stay hidden there.
#[tokio::test(flavor = "multi_thread")]
async fn older_versions_kept_in_all_mail_stay_hidden() {
    let setup = Setup::new().await;
    setup
        .state
        .lock()
        .unwrap()
        .insert("All Mail".into(), FakeMailbox { attributes: "\\All".into(), uidvalidity: 1, ..Default::default() });
    let copy_to_all_mail = || {
        let copies: Vec<FakeMessage> = setup.state.lock().unwrap()["Drafts"].messages.values().cloned().collect();
        setup.change("All Mail", |all| {
            for copy in copies {
                let uid = all.messages.len() as u32 + 1;
                all.messages.insert(uid, FakeMessage { flags: "\\Seen".into(), ..copy });
            }
        });
    };
    let draft = setup.save(None, "version 1");
    setup.sync().await;
    copy_to_all_mail();
    setup.save(Some(draft), "version 2");
    setup.sync().await;
    copy_to_all_mail();
    setup.sync().await;
    assert_eq!(setup.state.lock().unwrap()["All Mail"].messages.len(), 2);
    assert!(setup.listed("All Mail").is_empty(), "{:?}", setup.listed("All Mail"));
    assert_eq!(setup.local(), ["version 2"]);
}
