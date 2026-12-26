//! Tests of what a recovery makes of rules, which act on mail: none that was
//! deleted comes back, and none runs unless it is what the user left.

use super::fixture::NOW;
use super::recovery::tests::places;
use super::recovery_row_tests::{recovered, store_of, Keys};
use crate::{
    AccountId, MailboxRole, MatchMode, Rule, RuleActionKind, RuleCondition, RuleDraft, RuleField, RuleId, RuleTest,
    Store,
};

/// What is compared of a rule: its name, whether it runs, the texts of its
/// conditions and the folder it moves mail to.
type Seen = (String, bool, Vec<String>, Option<String>);

/// A rule that moves mail with all of the words in its subject to a folder,
/// which is made.
fn draft(store: &Store, account: AccountId, name: &str, words: &[&str], folder: &str) -> RuleDraft {
    let folder = store.upsert_mailbox(account, folder, None).unwrap();
    let condition = |word: &&str| RuleCondition {
        field: RuleField::Subject,
        test: RuleTest::Contains,
        text: word.to_string(),
    };
    RuleDraft {
        account,
        name: name.into(),
        enabled: true,
        mode: MatchMode::All,
        conditions: words.iter().map(condition).collect(),
        actions: vec![RuleActionKind::MoveTo.with_mailbox(Some(folder))],
    }
}

/// The rules of an account in the order they run.
fn seen(store: &Store, account: AccountId) -> Vec<Seen> {
    let folders = store.mailboxes(account).unwrap();
    let folder = |rule: &Rule| {
        let id = rule.actions[0].mailbox()?;
        Some(folders.iter().find(|folder| folder.id == id).unwrap().name.clone())
    };
    let rules = store.rules(Some(account)).unwrap();
    let words = |rule: &Rule| rule.conditions.iter().map(|condition| condition.text.clone()).collect();
    rules.iter().map(|rule| (rule.name.clone(), rule.enabled, words(rule), folder(rule))).collect()
}

/// Set the keys and revisions of the rules to nothing, as before there were any.
fn forget_keys(store: &Store) {
    store.write(|tx| Ok(tx.execute("UPDATE rule SET key = '', revision = ''", [])?)).unwrap();
}

/// What happened to a rule after the backup.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Since {
    /// Nothing.
    Nothing,
    /// It was deleted.
    Deleted,
    /// There were two that are equal, and the first was switched off.
    Twice,
    /// An equal one was made.
    Doubled,
    /// It was deleted and one that is equal made.
    Replaced,
    /// It got another name.
    Renamed,
    /// It got one more condition.
    Edited,
    /// It was given another folder.
    Refiled,
    /// It was switched off.
    SwitchedOff,
    /// Its folder got another name.
    FolderRenamed,
    /// Its folder was deleted.
    FolderGone,
}

/// Which table could not be read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Damaged {
    /// One of mail only.
    Mail,
    /// That of the rules.
    Rules,
    /// That of their conditions.
    Conditions,
    /// That of their actions.
    Actions,
    /// That of the folders.
    Folders,
}

impl Damaged {
    /// The table.
    fn table(self) -> &'static str {
        match self {
            Damaged::Mail => "mailbox_message",
            Damaged::Rules => "rule",
            Damaged::Conditions => "rule_condition",
            Damaged::Actions => "rule_action",
            Damaged::Folders => "mailbox",
        }
    }
}

impl Since {
    /// All of them.
    const ALL: [Since; 11] = [
        Since::Nothing,
        Since::Deleted,
        Since::Twice,
        Since::Doubled,
        Since::Replaced,
        Since::Renamed,
        Since::Edited,
        Since::Refiled,
        Since::SwitchedOff,
        Since::FolderRenamed,
        Since::FolderGone,
    ];

    /// How many there are of the rule before the backup.
    fn times(self) -> usize {
        match self {
            Since::Twice => 2,
            Since::Nothing
            | Since::Deleted
            | Since::Doubled
            | Since::Replaced
            | Since::Renamed
            | Since::Edited
            | Since::Refiled
            | Since::SwitchedOff
            | Since::FolderRenamed
            | Since::FolderGone => 1,
        }
    }

    /// The rule it happens to, by its own name and with a folder of its own.
    fn rule(self, store: &Store, account: AccountId) -> RuleDraft {
        let name = format!("{self:?}");
        draft(store, account, &name, &["one", "two"], &format!("Folder of {name}"))
    }

    /// Do it. Inputs: the store, the account and the rule.
    fn happen(self, store: &Store, account: AccountId, id: RuleId) {
        let rule = self.rule(store, account);
        let folder = rule.actions[0].mailbox().unwrap();
        let change = |changed: RuleDraft| store.update_rule(id, &changed).unwrap();
        match self {
            Since::Nothing => {}
            Since::Deleted => assert!(store.delete_rule(id).unwrap()),
            Since::Doubled => {
                store.create_rule(&rule).unwrap();
            }
            Since::Replaced => {
                assert!(store.delete_rule(id).unwrap());
                store.create_rule(&rule).unwrap();
            }
            Since::Renamed => change(RuleDraft { name: "New name".into(), ..rule }),
            Since::Edited => change(draft(store, account, "Edited", &["one", "two", "three"], "Folder of Edited")),
            Since::Refiled => change(draft(store, account, "Refiled", &["one", "two"], "Other folder")),
            Since::Twice | Since::SwitchedOff => store.set_rule_enabled(id, false).unwrap(),
            Since::FolderRenamed => {
                let sql = "UPDATE mailbox SET name = 'Renamed folder' WHERE id = ?1";
                assert_eq!(store.write(|tx| Ok(tx.execute(sql, [folder.0])?)).unwrap(), 1);
            }
            Since::FolderGone => {
                let sql = "DELETE FROM mailbox WHERE id = ?1";
                assert_eq!(store.write(|tx| Ok(tx.execute(sql, [folder.0])?)).unwrap(), 1);
            }
        }
    }

    /// What a recovery makes of a rule whose table was read and one of its
    /// parts not.
    ///
    /// Inputs: which part, the backup, and the rules as they were in the
    /// backup and as they were left. Returns the rules after it.
    fn without_a_part(self, damaged: Damaged, backup: Option<Keys>, before: Vec<Seen>, now: Vec<Seen>) -> Vec<Seen> {
        // Without its folder it can be stored, without any condition or action not.
        let bare = |rules: Vec<Seen>| -> Vec<Seen> {
            let rules = rules.into_iter().filter(|_| damaged == Damaged::Folders);
            rules.map(|(name, _, words, _)| (name, false, words, None)).collect()
        };
        if self == Since::FolderGone && damaged == Damaged::Folders {
            // That its action names none any more could be read.
            return now;
        }
        let Some(keys) = backup else { return bare(now) };
        // What was not read is taken from the backup, and the rule stays off.
        let filled = |now: Vec<Seen>| -> Vec<Seen> {
            let old = before[0].clone();
            let fill = |(name, _, words, folder): Seen| match damaged {
                Damaged::Conditions => (name, false, old.2.clone(), folder),
                // The folders were read, and that one is not among them.
                Damaged::Actions if matches!(self, Since::FolderRenamed | Since::FolderGone) => {
                    (name, false, words, None)
                }
                Damaged::Actions | Damaged::Folders => (name, false, words, old.3.clone()),
                Damaged::Mail | Damaged::Rules => panic!("{damaged:?}"),
            };
            now.into_iter().map(fill).collect()
        };
        match (self, keys) {
            (Since::Nothing | Since::Deleted | Since::Twice | Since::Renamed | Since::SwitchedOff, Keys::Both) => now,
            (Since::Edited | Since::Refiled | Since::FolderRenamed | Since::FolderGone, Keys::Both) => filled(now),
            (Since::Doubled, Keys::Both) => {
                let mut rules = now;
                let new = rules.split_off(1);
                rules.extend(bare(new));
                rules
            }
            (Since::Replaced, Keys::Both) | (Since::Doubled | Since::Renamed, Keys::Database | Keys::None) => bare(now),
            (
                Since::Nothing
                | Since::Deleted
                | Since::Twice
                | Since::Replaced
                | Since::Edited
                | Since::Refiled
                | Since::SwitchedOff
                | Since::FolderRenamed
                | Since::FolderGone,
                Keys::Database | Keys::None,
            ) => filled(now),
        }
    }
}

/// Rules with each of their tables unreadable, with and without a backup, with
/// keys and from before them, after everything that can have become of them
/// since the backup.
#[test]
fn rules_come_back_as_they_were_left_or_switched_off() {
    let mut wrong = Vec::new();
    for damaged in [Damaged::Mail, Damaged::Rules, Damaged::Conditions, Damaged::Actions, Damaged::Folders] {
        for backup in [None, Some(Keys::Both), Some(Keys::Database), Some(Keys::None)] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let (store, [me, _]) = store_of(&places);
            let rules = Since::ALL.map(|since| {
                let rule = since.rule(&store, me);
                let ids = (0..since.times()).map(|_| store.create_rule(&rule).unwrap());
                (since, ids.collect::<Vec<RuleId>>())
            });
            let keys = "SELECT group_concat(id || ':' || key || ':' || revision) FROM rule";
            let keys: String = store.read(|conn| Ok(conn.query_row(keys, [], |row| row.get(0))?)).unwrap();
            let of = |since: Since, rules: &[Seen]| -> Vec<Seen> {
                let name = if since == Since::Renamed { "New name".to_string() } else { format!("{since:?}") };
                rules.iter().filter(|rule| rule.0 == name || rule.0 == format!("{since:?}")).cloned().collect()
            };
            let before = seen(&store, me);
            if let Some(having) = backup {
                if having != Keys::Both {
                    forget_keys(&store);
                }
                store.back_up_now(&places.backups, NOW - 40).unwrap();
                if having == Keys::Database {
                    for row in keys.split(',') {
                        let row: Vec<&str> = row.split(':').collect();
                        let sql = "UPDATE rule SET key = ?2, revision = ?3 WHERE id = ?1";
                        store.write(|tx| Ok(tx.execute(sql, [row[0], row[1], row[2]])?)).unwrap();
                    }
                }
            }
            rules.iter().for_each(|(since, ids)| since.happen(&store, me, ids[0]));
            if backup == Some(Keys::None) {
                forget_keys(&store);
            }
            let now = seen(&store, me);
            // In the order they run, which is that of the rows.
            let expected = |since: Since| {
                let (before, now) = (of(since, &before), of(since, &now));
                match damaged {
                    Damaged::Mail => now,
                    Damaged::Rules if backup.is_none() => Vec::new(),
                    // As the backup has it, but never into another folder.
                    Damaged::Rules => match since {
                        Since::FolderRenamed | Since::FolderGone => {
                            before.into_iter().map(|(name, _, words, _)| (name, false, words, None)).collect()
                        }
                        Since::Nothing
                        | Since::Deleted
                        | Since::Twice
                        | Since::Doubled
                        | Since::Replaced
                        | Since::Renamed
                        | Since::Edited
                        | Since::Refiled
                        | Since::SwitchedOff => before,
                    },
                    Damaged::Conditions | Damaged::Actions | Damaged::Folders => {
                        since.without_a_part(damaged, backup, before, now)
                    }
                }
            };
            let expected = Since::ALL.map(|since| (since, expected(since)));
            let (store, _) = recovered(&places, store, &[damaged.table()]);
            let found = seen(&store, me);
            for (since, expected) in expected {
                let found = of(since, &found);
                if found != expected {
                    let case = format!("{damaged:?}, {backup:?}, {since:?}");
                    wrong.push(format!("{case}:\n  found    {found:?}\n  expected {expected:?}"));
                }
            }
        }
    }
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// A rule deleted since the backup stays away, whichever of its parts cannot
/// be read, and so does one of an account whose own row cannot be read.
#[test]
fn a_deleted_rule_stays_away() {
    for table in ["rule_condition", "rule_action", "mailbox", "account"] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let (store, [me, work]) = store_of(&places);
        for account in [me, work] {
            store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
            store.create_rule(&draft(&store, account, "Deleted", &["one"], "Bills")).unwrap();
        }
        store.create_rule(&draft(&store, me, "Kept", &["one"], "Bills")).unwrap();
        store.back_up_now(&places.backups, NOW - 40).unwrap();
        for account in [me, work] {
            assert!(store.delete_rule(store.rules(Some(account)).unwrap()[0].id).unwrap());
        }
        let now = seen(&store, me);
        let (store, _) = recovered(&places, store, &[table]);
        assert_eq!(seen(&store, me), now, "{table}");
        assert_eq!(seen(&store, work), [], "{table}");
    }
}

/// The order in which rules run decides where mail goes: rules that come from
/// the backup, as their own rows could not be read, stand where they stood.
#[test]
fn rules_from_a_backup_keep_their_place() {
    use super::data::{AccountData, LocalData, RuleData};
    let rule = |key: char| RuleData { name: key.into(), key: key.to_string().repeat(32), ..RuleData::default() };
    let data = |keys: &str| LocalData {
        accounts: vec![AccountData { rules: keys.chars().map(rule).collect(), ..AccountData::default() }],
        ..LocalData::default()
    };
    let cases = [("bd", "abcde", "abcde"), ("", "ab", "ab"), ("dbf", "abcde", "adebcf"), ("ab", "b", "ab")];
    for (read, old, merged) in cases {
        let (mut read, mut old) = (data(read), data(old));
        super::recovery_rules::settle(&mut read, &mut old, &["rule".to_string()].into());
        let names: String = read.accounts[0].rules.iter().map(|rule| rule.name.as_str()).collect();
        assert_eq!(names, merged);
        assert!(old.accounts[0].rules.is_empty());
    }
}

/// An earlier version was stopped after it had read the damaged database. It
/// had passed over a rule of which a condition was missing: that one comes from
/// the backup, and none of them runs.
#[test]
fn rules_an_earlier_version_read_are_in_doubt() {
    use super::data::{AccountData, LocalData, RuleData};
    let rule = |name: &str| RuleData { name: name.into(), enabled: true, ..RuleData::default() };
    let data = |names: &[&str]| LocalData {
        accounts: vec![AccountData { rules: names.iter().map(|name| rule(name)).collect(), ..AccountData::default() }],
        ..LocalData::default()
    };
    for (table, expected) in [("rule_condition", vec![("a", true), ("b", true)]), ("draft", vec![("b", false)])] {
        let (mut read, mut old) = (data(&["b"]), data(&["a", "b"]));
        let mut incomplete = [table.to_string()].into();
        super::recovery_rules::doubt_all(&mut read, &mut old, &mut incomplete);
        super::recovery_rules::settle(&mut read, &mut old, &incomplete);
        let found: Vec<_> = read.accounts[0].rules.iter().map(|rule| (rule.name.as_str(), rule.is_partial)).collect();
        assert_eq!(found, expected, "{table}");
    }
}

/// One page of the conditions is bad, so some rules lack one in the middle or
/// at their end, and every second one got one more since the backup. Whatever
/// runs is what the user left; without a backup nothing says so of any.
#[test]
fn a_rule_that_lacks_one_condition_does_not_run() {
    const RULES: usize = 40;
    let word = |rule: usize, at: usize| format!("rule-{rule}-word-{at}-{}", "x".repeat(400));
    for has_backup in [true, false] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let (store, [me, _]) = store_of(&places);
        let words = |rule: usize, count: usize| (0..count).map(|at| word(rule, at)).collect::<Vec<_>>();
        let made = |rule: usize, count: usize| {
            let words = words(rule, count);
            let words: Vec<&str> = words.iter().map(String::as_str).collect();
            draft(&store, me, &format!("rule {rule:02}"), &words, "Bills")
        };
        let ids: Vec<RuleId> = (0..RULES).map(|rule| store.create_rule(&made(rule, 3)).unwrap()).collect();
        if has_backup {
            store.back_up_now(&places.backups, NOW - 40).unwrap();
        }
        for rule in (0..RULES).step_by(2) {
            store.update_rule(ids[rule], &made(rule, 4)).unwrap();
        }
        let now = seen(&store, me);
        store.close().unwrap();
        let path = places.store.join("rimu.db");
        let mut bytes = std::fs::read(&path).unwrap();
        let size = usize::from(u16::from_be_bytes([bytes[16], bytes[17]]));
        let marker = word(20, 1);
        // Old versions of the row may be left on other pages.
        let pages: Vec<usize> = bytes
            .windows(marker.len())
            .enumerate()
            .filter_map(|(at, found)| (found == marker.as_bytes()).then_some(at / size))
            .collect();
        assert!(!pages.is_empty());
        pages.iter().for_each(|page| bytes[page * size..(page + 1) * size].fill(0xAA));
        std::fs::write(&path, bytes).unwrap();
        super::recovery::recover(&places, NOW).unwrap();
        let store = Store::open(&places.store).unwrap();
        let found = seen(&store, me);
        let running: Vec<&Seen> = found.iter().filter(|rule| rule.1).collect();
        assert!(running.iter().all(|rule| now.contains(rule)), "backup: {has_backup}");
        if has_backup {
            assert_eq!(found.len(), RULES);
            assert_eq!(running.len(), RULES / 2, "those that were not edited");
        } else {
            assert!(running.is_empty() && found.len() > RULES / 2, "{}", found.len());
        }
    }
}
