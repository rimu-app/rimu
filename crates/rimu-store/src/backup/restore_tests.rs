//! Tests of putting backups into stores.

use std::path::{Path, PathBuf};

use super::super::fixture::{comparable, full_store, raw, receive, thread_of, NOW};
use super::super::format::{self, Header};
use super::super::omissions::LostParts;
use super::*;
use crate::{MailboxRole, OutboxState, Store, StoreProblem, MAY_HAVE_BEEN_DELIVERED};

/// Export a store to a file in a directory. Returns the file.
fn export(store: &Store, dir: &Path) -> PathBuf {
    let path = dir.join("export.rimubackup");
    store.export_backup(&path, NOW).unwrap();
    path
}

/// A backup file with the given data and no files. Returns it as read.
fn made_up(dir: &Path, data: &LocalData) -> Backup {
    let path = dir.join("made-up.rimubackup");
    let mut out = Vec::new();
    let json = serde_json::to_vec(data).unwrap();
    format::write(&mut out, &Header::default(), &json, &[], &|_| None).unwrap();
    std::fs::write(&path, out).unwrap();
    Backup::read(&path).unwrap()
}

/// The number of rows a query finds.
fn number(store: &Store, sql: &str) -> i64 {
    store.read(|conn| Ok(conn.query_row(sql, [], |row| row.get(0))?)).unwrap()
}

#[test]
fn everything_comes_back_in_an_empty_store() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let source = full_store(old.path());
    let backup = Backup::read(&export(&source, old.path())).unwrap();
    let summary = backup.summary().unwrap();
    assert_eq!(summary.accounts, ["me@example.com", "me@work.example"]);
    assert_eq!((summary.created_at, summary.files, summary.missing_files), (NOW, 5, 0));

    let store = Store::open(new.path()).unwrap();
    let report = store.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!(report.added, summary.counts);
    let one = Counts { accounts: 2, ..Counts::default() };
    let all_ones = Counts {
        signatures: 1,
        aliases: 1,
        rules: 1,
        templates: 1,
        snoozes: 1,
        saved_searches: 1,
        blocked_senders: 1,
        trusted_senders: 1,
        unsubscribe_requests: 1,
        invite_answers: 1,
        drafts: 2,
        outbox: 1,
        pgp_keys: 1,
        settings: 1,
        ..one
    };
    assert_eq!(report.added, all_ones, "the fixture has one of everything");
    assert_eq!((report.unusable, report.missing_files, report.snoozes_waiting), (0, 0, 1));
    assert_eq!((summary.omitted, summary.without), (OmittedFiles::default(), LostParts::default()), "it is whole");
    assert!(report.lost.is_empty() && report.omitted == OmittedFiles::default());
    assert_eq!(comparable(&store), comparable(&source));
    let ids = |store: &Store| store.accounts().unwrap().iter().map(|account| account.id).collect::<Vec<_>>();
    assert_eq!(ids(&store), ids(&source), "the app's settings name accounts by id");

    // Again: nothing is new.
    let again = store.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!(again.added, Counts::default());
    assert_eq!(again.already_there, all_ones);
    assert_eq!(comparable(&store), comparable(&source));
    let import = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    assert_eq!(
        (import.added.settings, import.already_there.settings),
        (0, 0),
        "a file brings none into a store in use"
    );
}

/// The mail comes back under other row ids; snoozes, drafts and rules find
/// their messages and folders again.
#[test]
fn restored_data_is_tied_to_mail_as_it_arrives() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let backup = Backup::read(&export(&full_store(old.path()), old.path())).unwrap();
    let store = Store::open(new.path()).unwrap();
    store.raise_mail_ids(backup.header.ids).unwrap();
    store.restore_backup(&backup, Origin::Own, NOW).unwrap();
    let me = store.accounts().unwrap()[0].id;
    // As sync lists them.
    let bills = store.upsert_listed_mailbox(me, "Work/Bills", None, Some('/')).unwrap();
    let inbox = store.upsert_listed_mailbox(me, "INBOX", Some(MailboxRole::Inbox), Some('/')).unwrap();
    assert_eq!(store.rules(None).unwrap()[0].actions[0].mailbox(), Some(bills));
    let two = receive(&store, inbox, 7, "two");
    let one = receive(&store, inbox, 8, "one");
    assert!(two > ID_MARGIN.message as u64, "message ids the app remembers are not given out again");
    assert_eq!(store.snooze_state(thread_of(&store, one)).unwrap(), (Some(NOW + 86_400), None));
    assert_eq!(store.snooze_state(thread_of(&store, two)).unwrap(), (None, None));
    let draft = store.drafts().unwrap()[0].id;
    assert_eq!(store.draft(draft).unwrap().in_reply_to, Some(two));
    assert_eq!(store.draft(draft).unwrap().attachments[0].data, b"the plan");
}

/// Whatever state it was in, nothing in the outbox goes out by itself.
#[test]
fn the_outbox_is_held() {
    for state in [OutboxState::Queued, OutboxState::Sending, OutboxState::Sent, OutboxState::Failed] {
        for origin in [Origin::Own, Origin::ChosenFile] {
            let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
            let source = full_store(old.path());
            source.write(|tx| Ok(tx.execute("UPDATE outbox SET state = ?1", [state.as_str()])?)).unwrap();
            let backup = Backup::read(&export(&source, old.path())).unwrap();
            let store = Store::open(new.path()).unwrap();
            store.restore_backup(&backup, origin, NOW).unwrap();
            let me = store.accounts().unwrap()[0].id;
            let far = NOW + 1_000_000_000;
            assert!(store.due_outgoing(me, far).unwrap().is_empty());
            assert!(store.outgoing_awaiting_copy(me).unwrap().is_empty());
            assert_eq!(store.next_outgoing_due(far).unwrap(), None);
            assert_eq!(store.recover_interrupted_outgoing(me).unwrap(), 0);
            let held = &store.outbox(me).unwrap()[0];
            assert_eq!(held.state, OutboxState::Failed);
            assert!(held.last_error.as_deref().unwrap().starts_with(MAY_HAVE_BEEN_DELIVERED));
            assert_eq!(store.outgoing_raw(held.id).unwrap(), raw("outgoing"));
        }
    }
}

/// What the store has wins: its names, signature, servers, answers and
/// texts stay, and the file only adds.
#[test]
fn a_chosen_file_adds_and_does_not_replace() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let backup = Backup::read(&export(&full_store(old.path()), old.path())).unwrap();
    let store = Store::open(new.path()).unwrap();
    let me = store.add_account("Me@Example.com", "Newer Me").unwrap();
    store.set_signature(me, "Newer").unwrap();
    store.set_imap_server(me, "newer.example.com", 993).unwrap();
    store.upsert_listed_mailbox(me, "INBOX", Some(MailboxRole::Inbox), Some('/')).unwrap();
    store.save_template(None, "offer", "", "A newer text", &[]).unwrap();
    let key = crate::InviteKey { account: me, uid: "event@example.org", recurrence_id: "" };
    let answer = crate::StoredInviteAnswer { sequence: 2, answer: crate::InviteAnswer::Declined, answered_at: NOW };
    store.set_invite_answer(&key, &answer).unwrap();

    let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    let account = store.account(me).unwrap();
    assert_eq!((account.display_name.as_str(), account.signature.as_str()), ("Newer Me", "Newer"));
    assert_eq!(account.label, "Private", "an empty name is filled");
    assert_eq!(account.imap.as_ref().map(|(host, _)| host.as_str()), Some("newer.example.com"));
    assert_eq!(account.smtp, None, "no server comes from a file");
    assert_eq!(store.invite_answer(&key).unwrap(), Some(answer));
    let names: Vec<String> = store.templates().unwrap().into_iter().map(|template| template.name).collect();
    assert_eq!(names, ["offer", "Offer (2)"]);
    assert_eq!(store.setting("search-encrypted-mail").unwrap(), None, "a store in use keeps its settings");
    assert_eq!(report.rules_without_folder, 1, "this account has no such folder");
    assert_eq!(store.rules(None).unwrap()[0].actions[0].mailbox(), None);

    // The account it added names its servers for the user, but has none.
    let [added] = report.accounts_to_sign_in.as_slice() else { panic!("{report:?}") };
    assert_eq!(added.email, "me@work.example");
    assert_eq!(store.account(added.id).unwrap().imap, None);

    let again = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    assert_eq!(again.added, Counts::default(), "{again:?}");
    assert!(again.accounts_to_sign_in.is_empty());
}

/// A file cannot name a server for a password to go to, whoever made it.
#[test]
fn servers_in_a_chosen_file_are_only_reported() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let backup = Backup::read(&export(&full_store(old.path()), old.path())).unwrap();
    let store = Store::open(new.path()).unwrap();
    let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    assert_eq!(report.accounts_to_sign_in[0].imap, Some(("imap.example.com".into(), 993)));
    assert_eq!(report.accounts_to_sign_in[0].imap_security, crate::ImapSecurity::StartTls);
    for account in store.accounts().unwrap() {
        assert_eq!((account.imap, account.smtp), (None, None));
    }
}

/// A rule that shares only its name is added switched off; one that differs
/// in nothing but the switch is the same rule.
#[test]
fn rules_do_not_run_twice() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let source = full_store(old.path());
    let backup = Backup::read(&export(&source, old.path())).unwrap();
    let store = Store::open(new.path()).unwrap();
    store.restore_backup(&backup, Origin::Own, NOW).unwrap();
    let rule = store.rules(None).unwrap().remove(0);
    store.set_rule_enabled(rule.id, false).unwrap();
    let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    assert_eq!((report.added.rules, report.already_there.rules), (0, 1));
    assert!(!store.rules(None).unwrap()[0].enabled, "switched off since, and stays off");

    let theirs = source.rules(None).unwrap().remove(0);
    let mut changed = RuleDraftOf(&theirs).draft();
    changed.conditions[0].text = "receipt".into();
    source.update_rule(theirs.id, &changed).unwrap();
    let backup = Backup::read(&export(&source, old.path())).unwrap();
    let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    assert_eq!((report.added.rules, report.rules_switched_off), (1, 1));
    assert!(store.rules(None).unwrap().iter().all(|rule| !rule.enabled));
}

/// Turns a stored rule into what `update_rule` takes.
struct RuleDraftOf<'a>(&'a crate::Rule);

impl RuleDraftOf<'_> {
    /// The rule as a draft.
    fn draft(&self) -> crate::RuleDraft {
        crate::RuleDraft {
            account: self.0.account,
            name: self.0.name.clone(),
            enabled: self.0.enabled,
            mode: self.0.mode,
            conditions: self.0.conditions.clone(),
            actions: self.0.actions.clone(),
        }
    }
}

/// Snoozes that are over in a chosen file do not bring old mail back.
#[test]
fn snoozes_that_are_over_are_left_out_of_an_import() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let backup = Backup::read(&export(&full_store(old.path()), old.path())).unwrap();
    let store = Store::open(new.path()).unwrap();
    let report = store.restore_backup(&backup, Origin::ChosenFile, NOW + 90_000).unwrap();
    assert_eq!((report.added.snoozes, report.already_there.snoozes), (0, 1));
    assert_eq!(number(&store, "SELECT count(*) FROM waiting_snooze"), 0);
}

/// A draft from a chosen file never takes the place of the server's version
/// or of one that was deleted, and one that was sent does not come back.
#[test]
fn an_imported_draft_is_a_draft_of_its_own() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let backup = Backup::read(&export(&full_store(old.path()), old.path())).unwrap();
    let id = backup.data().accounts[0].drafts[0].message_id.clone().unwrap();
    let store = Store::open(new.path()).unwrap();
    let me = store.add_account("me@example.com", "Me").unwrap();
    store
        .write(|tx| {
            Ok(tx.execute("INSERT INTO draft_tombstone (account_id, message_id) VALUES (?1, ?2)", params![me.0, id])?)
        })
        .unwrap();
    assert_eq!(store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap().added.drafts, 2);
    let upload = store.drafts_to_upload(me).unwrap();
    assert_eq!(upload.len(), 1);
    assert_eq!(number(&store, "SELECT count(*) FROM draft d JOIN draft_tombstone t ON t.message_id = d.message_id"), 0);

    // An id that is not one of Rimu's drafts would let a file overwrite any message.
    let mut data = backup.data().clone();
    data.accounts[0].drafts[0].message_id = Some("somebodys-mail@x.example".into());
    data.accounts[0].drafts[0].markdown = "Other text".into();
    let foreign = made_up(old.path(), &data);
    store.restore_backup(&foreign, Origin::ChosenFile, NOW).unwrap();
    assert_eq!(number(&store, "SELECT count(*) FROM draft WHERE message_id LIKE 'somebodys%'"), 0);
    assert_eq!(number(&store, "SELECT count(*) FROM draft WHERE markdown = 'Other text'"), 1);
}

/// Files with names that climb out of their directory, unknown words and
/// absurd values cost the item they are in, not the store.
#[test]
fn a_hostile_file_does_no_harm() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(&dir.path().join("store")).unwrap();
    let file = |filename: &str| TemplateFileData {
        filename: filename.into(),
        mime: "text/plain\r\nX: y".into(),
        file: "../../../../etc/passwd".into(),
        key: "../../../../etc/passwd".into(),
    };
    let rule = |kind: &str| RuleData {
        name: "r".into(),
        enabled: true,
        match_mode: "all".into(),
        conditions: vec![RuleConditionData { field: "subject".into(), test: "contains".into(), text: "x".into() }],
        actions: vec![RuleActionData { kind: kind.into(), mailbox: None }],
        ..RuleData::default()
    };
    let data = LocalData {
        accounts: vec![AccountData {
            id: i64::MAX,
            email: "me@example.com".into(),
            display_name: "Me\r\nBcc: x@y".into(),
            imap: Some(ServerData { host: "a b/../c".into(), port: 0 }),
            rules: vec![rule("run_program"), rule("mark_read")],
            outbox: vec![OutboxData {
                file: "zz".into(),
                rcpt_to: vec!["a@b.example".into()],
                ..OutboxData::default()
            }],
            ..AccountData::default()
        }],
        templates: vec![TemplateData {
            name: "T".into(),
            files: vec![file("../../evil.sh")],
            ..TemplateData::default()
        }],
        settings: vec![SettingData { name: "charset-repair".into(), value: "x".into() }],
        ..LocalData::default()
    };
    let backup = made_up(dir.path(), &data);
    let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    assert!(report.unusable > 0);
    assert!(report.added.rules <= 1);
    assert_eq!(report.added.outbox, 0);
    assert_eq!(report.added.settings, 0);
    let account = store.accounts().unwrap().remove(0);
    assert!(account.id.0 < 1_000, "ids of a file are not taken over");
    assert!(!account.display_name.contains(['\r', '\n']));
    for template in store.templates().unwrap() {
        assert!(template.files.is_empty());
    }
    let names: Vec<_> = std::fs::read_dir(dir.path()).unwrap().flatten().map(|e| e.file_name()).collect();
    assert_eq!(names.len(), 2, "nothing was written beside the store: {names:?}");
}

/// The files of a draft and of an outgoing message are gone from the disk:
/// the backup, what an import and a recovery put back, and an import where
/// the message still is all say what is missing.
#[test]
fn what_is_lost_with_a_missing_file_is_told() {
    let old = tempfile::tempdir().unwrap();
    let source = full_store(old.path());
    let (plan, outgoing) = (ContentHash::of(b"the plan"), ContentHash::of(&raw("outgoing")));
    for hash in [&plan, &outgoing] {
        source.blobs.remove(hash).unwrap();
    }
    let backup = Backup::read(&export(&source, old.path())).unwrap();
    let summary = backup.summary().unwrap();
    let omitted = OmittedFiles { unreadable: 2, ..OmittedFiles::default() };
    let lost = LostParts { draft_attachments: 1, outgoing_messages: 1, template_files: 0 };
    assert_eq!((summary.missing_files, summary.omitted, summary.without), (2, omitted, lost));

    for origin in [Origin::Own, Origin::ChosenFile] {
        let new = tempfile::tempdir().unwrap();
        let store = Store::open(new.path()).unwrap();
        let report = store.restore_backup(&backup, origin, NOW).unwrap();
        assert_eq!((report.missing_files, report.omitted, LostParts::of(&report.lost)), (2, omitted, lost));
        assert_eq!((report.added.drafts, report.added.outbox, report.added.templates), (2, 0, 1));
        let draft = store.draft(store.drafts().unwrap()[0].id).unwrap();
        assert_eq!((draft.markdown.as_str(), draft.attachments.len()), ("An unsent answer", 0));
        assert!(store.outbox(store.accounts().unwrap()[0].id).unwrap().is_empty());
        assert_eq!(store.still_lost(report.lost.clone()).unwrap(), report.lost);
    }

    // Where the draft and the message are, nothing is lost.
    let report = source.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    assert_eq!((report.already_there.drafts, report.already_there.outbox), (2, 1));
    assert!(report.lost.is_empty() && report.missing_files == 0, "{report:?}");
}

/// The key of a template's file is taken over from a backup of Rimu's own
/// only, also when another template has it. A damaged file under it is
/// replaced. A key that is none, or whose file cannot be replaced, is not
/// kept.
#[test]
fn a_template_files_key_is_kept_from_a_backup_of_rimus_own() {
    let dir = tempfile::tempdir().unwrap();
    let source = Store::open(&dir.path().join("source")).unwrap();
    let file = source.store_template_file("a.txt", "text/plain", b"a").unwrap();
    source.save_template(None, "Terms", "", "Our terms", std::slice::from_ref(&file)).unwrap();
    let backup = Backup::read(&export(&source, dir.path())).unwrap();
    let keys = |store: &Store| -> Vec<String> {
        store.templates().unwrap().iter().map(|template| template.files[0].key.clone()).collect()
    };
    let bytes = |store: &Store, key: &str| store.template_file_data(key).unwrap();

    for (origin, kept) in [(Origin::Own, true), (Origin::ChosenFile, false)] {
        let store = Store::open(&dir.path().join(format!("{origin:?}"))).unwrap();
        store.restore_backup(&backup, origin, NOW).unwrap();
        assert_eq!(keys(&store)[0] == file.key, kept, "{origin:?}");
        assert_eq!(bytes(&store, &keys(&store)[0]), Some(b"a".to_vec()), "{origin:?}");
    }
    let taken = Store::open(&dir.path().join("taken")).unwrap();
    let mine = taken.store_template_file_as(&file.key, "a.txt", "text/plain", b"a").unwrap().unwrap();
    taken.save_template(None, "Mine", "", "Mine", &[mine]).unwrap();
    taken.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!(keys(&taken), [&*file.key, &*file.key], "shared, as the bytes are");

    let damaged = Store::open(&dir.path().join("damaged")).unwrap();
    damaged.store_template_file_as(&file.key, "a.txt", "text/plain", b"\0").unwrap().unwrap();
    damaged.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!((&keys(&damaged)[0], bytes(&damaged, &file.key)), (&file.key, Some(b"a".to_vec())));

    let unreadable = Store::open(&dir.path().join("unreadable")).unwrap();
    let path = crate::templates::file_path(&unreadable.template_files, &file.key).unwrap();
    std::fs::create_dir_all(path).unwrap();
    unreadable.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!(bytes(&unreadable, &keys(&unreadable)[0]), Some(b"a".to_vec()));
    assert_eq!(damaged.store_template_file_as("../a", "a.txt", "text/plain", b"a").unwrap(), None);
}

/// A template keeps its permanent key from a backup of Rimu's own and is then
/// no longer known as removed. The one that has that key is the same one,
/// also when it was edited since. From a chosen file it is a template of its
/// own.
#[test]
fn a_templates_permanent_key_is_kept_from_a_backup_of_rimus_own() {
    let dir = tempfile::tempdir().unwrap();
    let source = Store::open(&dir.path().join("source")).unwrap();
    source.save_template(None, "Terms", "", "Our terms", &[]).unwrap();
    let backup = Backup::read(&export(&source, dir.path())).unwrap();
    let key = backup.data.templates[0].key.clone();
    let with_key =
        |store: &Store, table: &str| number(store, &format!("SELECT count(*) FROM {table} WHERE key = '{key}'"));
    assert_eq!((key.len(), with_key(&source, "template")), (32, 1));

    let other = Store::open(&dir.path().join("other")).unwrap();
    other.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    assert_eq!((number(&other, "SELECT count(*) FROM template"), with_key(&other, "template")), (1, 0));

    let id = source.templates().unwrap()[0].id;
    source.remove_template(id).unwrap();
    assert_eq!(with_key(&source, "template_removed"), 1);
    source.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!((with_key(&source, "template"), with_key(&source, "template_removed")), (1, 0));

    let id = source.templates().unwrap()[0].id;
    source.save_template(Some(id), "Terms", "", "Other terms", &[]).unwrap();
    source.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!((number(&source, "SELECT count(*) FROM template"), with_key(&source, "template")), (1, 1));
    assert_eq!(source.templates().unwrap()[0].markdown, "Other terms");
}

/// Two templates may have one name: one that was read from a damaged database
/// and one that its backup has. The first keeps the name, and the other
/// gets the next free number, also when both have the same text. One that is
/// there already, by its key, is not added again.
#[test]
fn a_template_of_the_backup_leaves_its_name_to_one_that_was_read() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(&dir.path().join("store")).unwrap();
    let data = |templates: &[(&str, &str)]| {
        let templates = templates.iter().map(|(name, key)| TemplateData {
            name: name.to_string(),
            markdown: "Same text".into(),
            key: key.to_string(),
            ..TemplateData::default()
        });
        LocalData { templates: templates.collect(), ..LocalData::default() }
    };
    let restore = |data| store.restore_backup(&made_up(dir.path(), &data), Origin::Own, NOW).unwrap();
    assert_eq!(restore(data(&[("Quote (2)", "a2"), ("Quote", "a1")])).added.templates, 2);
    let report = restore(data(&[("QUOTE", "b1"), ("Quote", "a1"), ("Offer", "a2")]));
    assert_eq!((report.added.templates, report.already_there.templates), (1, 2));
    let sql = "SELECT group_concat(name || '=' || key, ', ') FROM (SELECT name, key FROM template ORDER BY name_key)";
    let all: String = store.read(|conn| Ok(conn.query_row(sql, [], |row| row.get(0))?)).unwrap();
    assert_eq!(all, "Quote=a1, Quote (2)=a2, QUOTE (3)=b1");
}

/// Files of a template that are gone or cannot be read: the export names
/// them, and it, its summary and an import count each, also two of one
/// name. The template comes back with the files that are left.
#[test]
fn a_templates_missing_files_are_told() {
    let old = tempfile::tempdir().unwrap();
    let source = full_store(old.path());
    let file = |name: &str| source.store_template_file(name, "text/plain", name.as_bytes()).unwrap();
    let files = [file("gone.txt"), file("kept.txt"), file("broken.txt"), file("gone.txt")];
    source.save_template(None, "Terms", "", "Our terms", &files).unwrap();
    let path = |at: usize| crate::templates::file_path(&source.template_files, &files[at].key).unwrap();
    for at in [0, 2, 3] {
        std::fs::remove_file(path(at)).unwrap();
    }
    // Something is in its place that cannot be read as a file.
    std::fs::create_dir(path(2)).unwrap();

    let exported = source.export_backup(&old.path().join("x"), NOW).unwrap();
    let named: Vec<_> = exported.omitted_files.iter().map(|file| (file.name.as_str(), file.reason)).collect();
    use super::super::omissions::OmissionReason::Unreadable;
    assert_eq!(named, [("gone.txt", Unreadable), ("broken.txt", Unreadable), ("gone.txt", Unreadable)]);
    let omitted = OmittedFiles { unreadable: 3, ..OmittedFiles::default() };
    let lost = LostParts { template_files: 3, ..LostParts::default() };
    let backup = Backup::read(&old.path().join("x")).unwrap();
    let summary = backup.summary().unwrap();
    assert_eq!((summary.missing_files, summary.omitted, summary.without), (3, omitted, lost));

    for origin in [Origin::Own, Origin::ChosenFile] {
        let new = tempfile::tempdir().unwrap();
        let store = Store::open(new.path()).unwrap();
        let report = store.restore_backup(&backup, origin, NOW).unwrap();
        assert_eq!((report.missing_files, report.omitted, LostParts::of(&report.lost)), (3, omitted, lost));
        assert_eq!((report.unusable, report.added.templates), (0, 2));
        let templates = store.templates().unwrap();
        let terms = templates.iter().find(|template| template.name == "Terms").unwrap();
        let left: Vec<&str> = terms.files.iter().map(|file| file.filename.as_str()).collect();
        assert_eq!(left, ["kept.txt"]);
    }

    // The template is there, as it is in the backup, and as little whole.
    let terms = |store: &Store| store.templates().unwrap().into_iter().filter(|t| t.name.starts_with("Terms")).count();
    for _ in 0..2 {
        let report = source.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
        assert_eq!((report.already_there.templates, report.added.templates), (2, 0));
        assert_eq!((report.missing_files, LostParts::of(&report.lost)), (3, lost));
    }
    // One of its files is back: only the others are missing.
    std::fs::write(path(0), b"gone.txt").unwrap();
    let report = source.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
    assert_eq!((report.already_there.templates, report.missing_files, terms(&source)), (2, 2, 1));
    let missing = |name: &str| LostFile::TemplateFile { template: "Terms".into(), filename: name.into() };
    assert_eq!(report.lost, LostFiles::from_iter([missing("broken.txt"), missing("gone.txt")]));
}

/// A template of the same name and text whose file has another name or other
/// bytes is not the one in the backup: that one is added beside it. The bytes
/// the backup lacks are missing unless they are certainly here.
#[test]
fn a_template_with_another_file_is_not_taken_for_the_backups() {
    let dir = tempfile::tempdir().unwrap();
    let source = Store::open(&dir.path().join("source")).unwrap();
    let file = source.store_template_file("rates.txt", "text/plain", b"rates").unwrap();
    source.save_template(None, "Quote", "", "Our rates", &[file]).unwrap();
    let whole = Backup::read(&export(&source, dir.path())).unwrap().data;
    let mut unknown = whole.clone();
    unknown.templates[0].files[0].file = TemplateFileData::missing(1);

    let hash = ContentHash::of(b"rates").to_hex();
    // The backup, whether it has the bytes, the file here, and then how many
    // templates there are and how many files are missing.
    for (data, has_bytes, name, bytes, templates, missing) in [
        (&whole, true, "rates.txt", b"rates", 1, 0),
        (&whole, false, "rates.txt", b"rates", 1, 0),
        (&whole, true, "rates.txt", b"other", 2, 0),
        (&whole, false, "rates.txt", b"other", 2, 1),
        (&whole, true, "invoice.txt", b"rates", 2, 0),
        (&whole, false, "invoice.txt", b"rates", 2, 1),
        // Nobody knows what the bytes were.
        (&unknown, false, "rates.txt", b"other", 1, 1),
    ] {
        let case = format!("hash known: {}, bytes: {has_bytes}, here: {name}", std::ptr::eq(data, &whole));
        let here = tempfile::tempdir().unwrap();
        let store = Store::open(&here.path().join("store")).unwrap();
        let mine = store.store_template_file(name, "text/plain", bytes).unwrap();
        store.save_template(None, "Quote", "", "Our rates", &[mine]).unwrap();
        let mut backup = made_up(here.path(), data);
        if has_bytes {
            backup = Backup::read(&export(&source, here.path())).unwrap();
            assert!(backup.files.contains_key(&hash));
        }
        for time in ["first", "second"] {
            let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
            assert_eq!(store.templates().unwrap().len(), templates, "{case}: {time}");
            assert_eq!(
                (report.missing_files, LostParts::of(&report.lost).template_files),
                (missing, missing),
                "{case}: {time}"
            );
        }
        let names: Vec<String> = store
            .templates()
            .unwrap()
            .iter()
            .flat_map(|template| &template.files)
            .map(|file| file.filename.clone())
            .collect();
        let both = has_bytes && templates == 2;
        assert_eq!(names, if both { vec![name, "rates.txt"] } else { vec![name] }, "{case}");
    }
}

/// The backup lacks a file's bytes, and so does the template of its name
/// here. One with a number after the name has them, also when the numbers
/// before it are free: that one is the backup's, and nothing is lost.
#[test]
fn a_numbered_template_with_the_bytes_comes_before_one_without() {
    let dir = tempfile::tempdir().unwrap();
    let source = Store::open(&dir.path().join("source")).unwrap();
    let file = source.store_template_file("rates.txt", "text/plain", b"rates").unwrap();
    source.save_template(None, "Quote", "", "Our rates", &[file]).unwrap();
    let data = Backup::read(&export(&source, dir.path())).unwrap().data;
    for (copy, lost) in [("Quote (2)", 0), ("Quote (4)", 0), ("Another", 1)] {
        let here = tempfile::tempdir().unwrap();
        let store = Store::open(&here.path().join("store")).unwrap();
        for name in ["Quote", copy] {
            let file = store.store_template_file("rates.txt", "text/plain", b"rates").unwrap();
            store.save_template(None, name, "", "Our rates", std::slice::from_ref(&file)).unwrap();
            if name == "Quote" {
                std::fs::remove_file(crate::templates::file_path(&store.template_files, &file.key).unwrap()).unwrap();
            }
        }
        let backup = made_up(here.path(), &data);
        for time in ["first", "second"] {
            let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
            assert_eq!(report.already_there.templates, 1, "{copy}: {time}");
            assert_eq!(LostParts::of(&report.lost).template_files, lost, "{copy}: {time}");
            assert_eq!(store.templates().unwrap().len(), 2, "{copy}: {time}");
        }
    }
}

/// A template whose file is gone still says what the file is called: with
/// another name it is not the backup's, which is added beside it once. What
/// the backup lacks is told each time.
#[test]
fn a_missing_file_of_another_name_makes_another_template() {
    let dir = tempfile::tempdir().unwrap();
    let source = Store::open(&dir.path().join("source")).unwrap();
    let files =
        ["rates.txt", "terms.txt"].map(|name| source.store_template_file(name, "text/plain", name.as_bytes()).unwrap());
    source.save_template(None, "Quote", "", "Our rates", &files).unwrap();
    let whole = Backup::read(&export(&source, dir.path())).unwrap().data;
    let mut unknown = whole.clone();
    for (row, file) in unknown.templates[0].files.iter_mut().enumerate() {
        file.file = TemplateFileData::missing(row as i64 + 1);
    }
    // The files the template here has, all gone, and how many templates there
    // are then.
    for (here, templates) in [
        (&["invoice.txt"][..], 2),
        (&["invoice.txt", "terms.txt"], 2),
        (&["terms.txt", "rates.txt"], 2),
        (&["rates.txt", "terms.txt", "invoice.txt"], 2),
        (&["rates.txt", "terms.txt"], 1),
        // Put back from a backup that lacked the other one.
        (&["terms.txt"], 1),
        (&[], 1),
    ] {
        for data in [&whole, &unknown] {
            let case = format!("hashes known: {}, here: {here:?}", std::ptr::eq(data, &whole));
            let place = tempfile::tempdir().unwrap();
            let store = Store::open(&place.path().join("store")).unwrap();
            let mine: Vec<_> =
                here.iter().map(|name| store.store_template_file(name, "text/plain", b"mine").unwrap()).collect();
            store.save_template(None, "Quote", "", "Our rates", &mine).unwrap();
            for file in &mine {
                std::fs::remove_file(crate::templates::file_path(&store.template_files, &file.key).unwrap()).unwrap();
            }
            let backup = made_up(place.path(), data);
            for time in ["first", "second", "third"] {
                let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
                assert_eq!(store.templates().unwrap().len(), templates, "{case}: {time}");
                let lost = LostParts::of(&report.lost).template_files;
                assert_eq!((report.missing_files, lost), (2, 2), "{case}: {time}");
            }
        }
    }
}

/// Of what one restore lost, a later one that has the files makes good the
/// drafts and the outbox.
#[test]
fn what_a_later_restore_brought_is_not_lost() {
    let dir = tempfile::tempdir().unwrap();
    let store = full_store(dir.path());
    let file = |bytes: &[u8]| ContentHash::of(bytes).to_hex();
    let draft = store.drafts().unwrap()[0].id;
    let attachment = |draft, file| LostFile::DraftAttachment { draft: Some(draft), filename: "plan.txt".into(), file };
    let [me, work] = [0, 1].map(|at| store.accounts().unwrap()[at].id);
    let message = |account, file| LostFile::OutgoingMessage { account, queued_at: NOW - 5, file };
    let there = [attachment(draft, file(b"the plan")), message(me, file(&raw("outgoing")))];
    let gone = [
        attachment(draft, file(b"another plan")),
        attachment(crate::DraftId(draft.0 + 1), file(b"the plan")),
        message(me, file(b"another message")),
        message(work, file(&raw("outgoing"))),
        LostFile::TemplateFile { template: "Offer".into(), filename: "price.pdf".into() },
    ];
    let lost = there.into_iter().chain(gone.clone()).collect();
    assert_eq!(store.still_lost(lost).unwrap(), LostFiles::from_iter(gone));
}

/// Things that share a file are counted one by one, in the summary of the
/// backup as on import: a message queued in two accounts and twice in one,
/// a file two drafts of one subject have and one of them twice, and two
/// files of one name in a template.
#[test]
fn each_thing_lost_with_a_shared_file_is_counted() {
    let dir = tempfile::tempdir().unwrap();
    let source = full_store(&dir.path().join("store"));
    let mut data = Backup::read(&export(&source, dir.path())).unwrap().data;
    let message = data.accounts[0].outbox[0].clone();
    let elsewhere = OutboxData { rcpt_to: vec!["other@example.org".into()], ..message.clone() };
    data.accounts[1].outbox.push(elsewhere);
    data.accounts[0].outbox.push(message);
    let mut draft = data.accounts[0].drafts[0].clone();
    draft.message_id = None;
    draft.attachments.push(draft.attachments[0].clone());
    data.accounts[0].drafts[0].message_id = None;
    draft.markdown = "Another answer".into();
    data.accounts[0].drafts.push(draft);
    let mut file = data.templates[0].files[0].clone();
    file.file = ContentHash::of(b"other prices").to_hex();
    data.templates[0].files.push(file);

    let backup = made_up(dir.path(), &data);
    let summary = backup.summary().unwrap();
    let lost = LostParts { draft_attachments: 4, outgoing_messages: 3, template_files: 2 };
    assert_eq!((summary.missing_files, summary.without), (6, lost));
    for origin in [Origin::Own, Origin::ChosenFile] {
        let new = tempfile::tempdir().unwrap();
        let store = Store::open(new.path()).unwrap();
        let report = store.restore_backup(&backup, origin, NOW).unwrap();
        assert_eq!((report.missing_files, LostParts::of(&report.lost)), (6, lost), "{origin:?}");
        assert_eq!(LostParts::of(&store.still_lost(report.lost).unwrap()), lost, "{origin:?}");
    }
}

/// Two accounts lost the same bytes, and a second backup has them for one of
/// them only: the other's message is still lost, and counted once although
/// both backups lack it.
#[test]
fn one_accounts_message_does_not_stand_for_anothers() {
    let dir = tempfile::tempdir().unwrap();
    let source = full_store(&dir.path().join("store"));
    let mut backup = Backup::read(&export(&source, dir.path())).unwrap();
    let mut data = backup.data.clone();
    let message = data.accounts[0].outbox[0].clone();
    data.accounts[1].outbox.push(message);
    let new = tempfile::tempdir().unwrap();
    let store = Store::open(new.path()).unwrap();
    let first = store.restore_backup(&made_up(dir.path(), &data), Origin::Own, NOW).unwrap();
    assert_eq!(LostParts::of(&first.lost).outgoing_messages, 2);

    backup.data_mut().accounts.truncate(1);
    let second = store.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!((second.added.outbox, second.lost.is_empty()), (1, true));
    let mut lost = first.lost.clone();
    lost.join(&first.lost);
    lost.join(&second.lost);
    let lost = store.still_lost(lost).unwrap();
    assert_eq!(LostParts::of(&lost).outgoing_messages, 1);
}

/// A disk that fills up in the middle leaves the store as it was.
#[test]
fn a_full_disk_leaves_the_store_as_it_was() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let source = full_store(old.path());
    source.set_signature(source.accounts().unwrap()[0].id, &"long ".repeat(20_000)).unwrap();
    let backup = Backup::read(&export(&source, old.path())).unwrap();
    let store = Store::open(new.path()).unwrap();
    let pages = number(&store, "PRAGMA page_count");
    let limit = |pages: i64| {
        store.write(|tx| Ok(tx.query_row(&format!("PRAGMA max_page_count = {pages}"), [], |_| Ok(()))?)).unwrap();
    };
    limit(pages + 2);
    let error = store.restore_backup(&backup, Origin::Own, NOW).unwrap_err();
    let BackupError::Store(error) = error else { panic!("{error:?}") };
    assert_eq!(error.problem(), Some(StoreProblem::DiskFull));
    assert_eq!(comparable(&store), LocalData::default());
    assert!(store.blobs.stored_hashes().unwrap().is_empty(), "the files are gone again");
    limit(1_000_000);
    store.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!(comparable(&store), comparable(&source));
}

/// A backup of the first format version, written once and never again.
const VERSION_1: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/backup-v1.rimubackup");

/// Files of the first format version can be read for good. If this fails
/// after a change of the types in `data.rs`, that change needs a new format
/// version and a step in `format::STEPS`; the file itself never changes.
#[test]
fn a_backup_of_the_first_format_version_is_still_read() {
    let dir = tempfile::tempdir().unwrap();
    let backup = Backup::read(Path::new(VERSION_1)).unwrap();
    let store = Store::open(dir.path()).unwrap();
    let report = store.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!(report.added, backup.summary().unwrap().counts);
    assert_eq!((report.unusable, report.missing_files), (0, 0));
    let fresh = tempfile::tempdir().unwrap();
    let mut expected = comparable(&full_store(fresh.path()));
    let mut found = comparable(&store);
    // Rimu gives each draft an id of its own.
    for data in [&mut expected, &mut found] {
        assert!(data.accounts[0].drafts[0].message_id.take().is_some());
    }
    // The file is older than this field, and what it does not name is TLS.
    expected.accounts[0].imap_security = Some("tls".into());
    // It is older than drafts without an account, too.
    expected.left_drafts.clear();
    // And than the files as they were attached.
    expected.accounts[0].outbox[0].files.clear();
    // And than encrypted mail.
    expected.accounts[0].outbox[0].encrypt = None;
    expected.accounts[0].drafts[0].encrypts = false;
    expected.accounts[0].drafts[0].may_hold_original = false;
    assert_eq!(found, expected);
}

/// A message whose picture as attached is not in the backup comes back with
/// the smaller copy it has: the file is counted, and nothing is called lost.
#[test]
fn a_message_comes_back_without_the_original_of_its_picture() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let source = full_store(old.path());
    source.blobs.remove(&ContentHash::of(b"the whole photo")).unwrap();
    let backup = Backup::read(&export(&source, old.path())).unwrap();
    let summary = backup.summary().unwrap();
    assert_eq!((summary.missing_files, summary.without), (1, LostParts::default()));
    let store = Store::open(new.path()).unwrap();
    let report = store.restore_backup(&backup, Origin::Own, NOW).unwrap();
    assert_eq!((report.added.outbox, report.missing_files, report.lost.is_empty()), (1, 1, true));
    let me = store.accounts().unwrap()[0].id;
    let message = store.outbox(me).unwrap()[0].id;
    assert_eq!(store.outgoing_raw(message).unwrap(), raw("outgoing"));
    assert!(store.outgoing_files(message).unwrap().is_empty());
}

/// Writes the file above. Not to be run again.
#[test]
#[ignore = "wrote the frozen file once"]
fn write_the_backup_of_the_first_format_version() {
    let path = Path::new(VERSION_1);
    assert!(!path.exists(), "the file is frozen");
    let dir = tempfile::tempdir().unwrap();
    full_store(dir.path()).export_backup(path, NOW).unwrap();
}

/// A draft without an account comes back without one, whichever backup it is
/// in, and not again once the user has it, also when an account has it by then.
#[test]
fn a_draft_without_an_account_comes_back_once() {
    for origin in [Origin::Own, Origin::ChosenFile] {
        let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        let source = full_store(old.path());
        let backup = Backup::read(&export(&source, old.path())).unwrap();
        let store = Store::open(new.path()).unwrap();
        store.restore_backup(&backup, origin, NOW).unwrap();
        let mut left = store.left_drafts().unwrap();
        assert_eq!(left.len(), 1, "{origin:?}");
        assert_eq!(left[0].content, source.left_drafts().unwrap()[0].content, "{origin:?}");
        assert!(store.drafts().unwrap().iter().all(|draft| draft.id != left[0].id), "{origin:?}");

        let account = store.accounts().unwrap()[1].id;
        let draft = left.remove(0);
        store.save_draft(Some(draft.id), &crate::DraftContent { account, ..draft.content }, NOW).unwrap();
        let again = store.restore_backup(&backup, origin, NOW).unwrap();
        assert_eq!((again.added.drafts, store.left_drafts().unwrap().len()), (0, 0), "{origin:?}");
    }
}

/// Rimu's own backup brings drafts and unsent messages back under their
/// permanent keys, so that a later recovery knows them again. A chosen file
/// has no say in them.
#[test]
fn permanent_keys_come_back_from_a_backup_of_rimus_own() {
    let keys = |store: &Store| -> Vec<String> {
        let sql = "SELECT key FROM draft UNION ALL SELECT key FROM left_draft UNION ALL SELECT key FROM outbox";
        store
            .read(|conn| Ok(conn.prepare(sql)?.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?))
            .unwrap()
    };
    let old = tempfile::tempdir().unwrap();
    let source = full_store(old.path());
    let backup = Backup::read(&export(&source, old.path())).unwrap();
    for origin in [Origin::Own, Origin::ChosenFile] {
        let new = tempfile::tempdir().unwrap();
        let store = Store::open(new.path()).unwrap();
        store.restore_backup(&backup, origin, NOW).unwrap();
        let (there, known) = (keys(&store), keys(&source));
        assert!(there.len() == 3 && there.iter().all(|key| key.len() == 32), "{origin:?}: {there:?}");
        match origin {
            Origin::Own => assert_eq!(there, known),
            Origin::ChosenFile => assert!(!there.iter().any(|key| known.contains(key)), "{there:?}"),
        }
    }
}

/// Two drafts or messages of a chosen file that are equal, or differ in their
/// files or in whom they are for only, are two, in either order; and imported
/// again they are the same two. What the store had already is not doubled.
#[test]
fn equal_entries_of_one_file_are_not_merged() {
    let old = tempfile::tempdir().unwrap();
    let source = full_store(old.path());
    let data = Backup::read(&export(&source, old.path())).unwrap().data;
    for changed in ["nothing", "the files", "whom it is for"] {
        for swapped in [false, true] {
            let case = format!("{changed}, swapped: {swapped}");
            let mut data = data.clone();
            let mut message = data.accounts[0].outbox[0].clone();
            let mut saved = data.accounts[0].drafts[0].clone();
            let mut left = data.left_drafts[0].clone();
            saved.message_id = None;
            match changed {
                "nothing" => {}
                "the files" => [&mut saved, &mut left].into_iter().for_each(|draft| draft.attachments.clear()),
                "whom it is for" => {
                    message.rcpt_to = vec!["other@example.org".into()];
                    [&mut saved, &mut left].into_iter().for_each(|draft| draft.to = vec!["other@example.org".into()]);
                }
                other => panic!("{other}"),
            }
            data.accounts[0].outbox.push(message);
            data.accounts[0].drafts.push(saved);
            data.left_drafts.push(left);
            if swapped {
                data.accounts[0].outbox.reverse();
                data.accounts[0].drafts.reverse();
                data.left_drafts.reverse();
            }
            // With the bytes of every file, as an export has them.
            let mut backup = Backup::read(&export(&source, old.path())).unwrap();
            *backup.data_mut() = data;
            for is_there in [false, true] {
                let new = tempfile::tempdir().unwrap();
                let store = Store::open(new.path()).unwrap();
                let known = if is_there {
                    let first = Backup::read(&export(&source, old.path())).unwrap();
                    store.restore_backup(&first, Origin::ChosenFile, NOW).unwrap().added
                } else {
                    Counts::default()
                };
                let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
                let (drafts, messages) = (known.drafts + report.added.drafts, known.outbox + report.added.outbox);
                assert_eq!((drafts, messages), (4, 2), "{case}, there: {is_there}");
                let files =
                    "SELECT (SELECT count(*) FROM draft_attachment) + (SELECT count(*) FROM left_draft_attachment)";
                let expected = if changed == "the files" { 2 } else { 4 };
                assert_eq!(number(&store, files), expected, "{case}, there: {is_there}");
                let again = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
                assert_eq!((again.added.drafts, again.added.outbox), (0, 0), "{case}, there: {is_there}");
            }
        }
    }
}

/// Two drafts of a file that claim one `Message-ID` would replace each other
/// on the server: the second gets one of its own.
#[test]
fn no_two_drafts_get_one_message_id() {
    for origin in [Origin::Own, Origin::ChosenFile] {
        let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        let mut backup = Backup::read(&export(&full_store(old.path()), old.path())).unwrap();
        let mut second = backup.data.accounts[0].drafts[0].clone();
        second.markdown = "Another text".into();
        backup.data_mut().accounts[0].drafts.push(second);
        let store = Store::open(new.path()).unwrap();
        assert_eq!(store.restore_backup(&backup, origin, NOW).unwrap().added.drafts, 3, "{origin:?}");
        assert_eq!(number(&store, "SELECT count(DISTINCT message_id) FROM draft"), 2, "{origin:?}");
        assert_eq!(number(&store, "SELECT count(DISTINCT key) FROM draft WHERE length(key) = 32"), 2, "{origin:?}");
    }
}

/// Two rules of a chosen file that are equal are two and run as they did; and
/// imported again they are the same two.
#[test]
fn equal_rules_of_one_file_are_not_merged() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let mut backup = Backup::read(&export(&full_store(old.path()), old.path())).unwrap();
    let mut second = backup.data.accounts[0].rules[0].clone();
    second.enabled = false;
    backup.data_mut().accounts[0].rules.push(second);
    let store = Store::open(new.path()).unwrap();
    for added in [2, 0] {
        let report = store.restore_backup(&backup, Origin::ChosenFile, NOW).unwrap();
        assert_eq!((report.added.rules, report.already_there.rules), (added, 2 - added));
        let rules = store.rules(None).unwrap();
        assert_eq!(rules.iter().map(|rule| rule.enabled).collect::<Vec<_>>(), [true, false]);
    }
}
