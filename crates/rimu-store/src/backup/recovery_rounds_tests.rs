//! Tests of a store that is damaged and recovered several times, each time
//! with the same automatic backup.

use std::collections::{BTreeMap, BTreeSet};

use super::super::fixture::NOW;
use super::super::omissions::LostParts;
use super::super::recovery::recover;
use super::super::recovery::tests::{places, spoil_tables};
use super::tests::{file, save};
use crate::{Store, Template, TemplateId};

/// What happens to the templates before a damage.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Step {
    /// Nothing.
    Nothing,
    /// One is added, with the text and the files of the first.
    Adds,
    /// The first gets another name and another text.
    Renames,
    /// The first is removed.
    Removes,
    /// The first is removed, and one is made with its name and text.
    MakesAnew,
    /// The first is removed, and the last gets its name.
    TakesName,
}

/// Everything in [`Step`].
const STEPS: [Step; 6] = [Step::Nothing, Step::Adds, Step::Renames, Step::Removes, Step::MakesAnew, Step::TakesName];

/// The tables damaged together. The first is none of the templates' own.
const DAMAGED: [&[&str]; 4] = [&["mailbox_message"], &["template"], &["template_file"], &["template", "template_file"]];

/// How often a store is damaged.
const ROUNDS: usize = 3;

/// How many cases there are.
const CASES: usize = (STEPS.len() * DAMAGED.len()).pow(ROUNDS as u32);

/// A template without its key: its name, its text and the names of its files,
/// which are their bytes too.
type Content = (String, String, Vec<String>);

/// The templates of a store by permanent key.
type Contents = BTreeMap<String, Content>;

/// The steps and damages of the case with a number below [`CASES`].
fn numbered(mut number: usize) -> [(Step, &'static [&'static str]); ROUNDS] {
    let mut next = |count: usize| {
        let at = number % count;
        number /= count;
        at
    };
    std::array::from_fn(|_| (STEPS[next(STEPS.len())], DAMAGED[next(DAMAGED.len())]))
}

/// The templates of a store. Input: the store. Fails when a file's bytes are
/// not there or are another's.
fn contents(store: &Store) -> Contents {
    let key = |template: &Template| -> String {
        let sql = "SELECT key FROM template WHERE id = ?1";
        store.read(|conn| Ok(conn.query_row(sql, [template.id.0], |row| row.get(0))?)).unwrap()
    };
    let all = store.templates().unwrap().into_iter().map(|template| {
        for file in &template.files {
            assert_eq!(store.template_file_data(&file.key).unwrap().as_deref(), Some(file.filename.as_bytes()));
        }
        let files = template.files.iter().map(|file| file.filename.clone()).collect();
        (key(&template), (template.name, template.markdown, files))
    });
    all.collect()
}

/// Do what a step says. Inputs: the store, the step and which round it is.
fn take(store: &Store, step: Step, round: usize) {
    let templates = store.templates().unwrap();
    let (Some(first), Some(last)) = (templates.first(), templates.last()) else { return };
    let remove = |id: TemplateId| assert!(store.remove_template(id).unwrap().is_some());
    match step {
        Step::Nothing => {}
        Step::Adds => {
            save(store, None, &format!("Added {round}"), &first.markdown, &first.files);
        }
        Step::Renames => {
            let (name, text) = (format!("Renamed {round}"), format!("Text {round}"));
            save(store, Some(first.id), &name, &text, &first.files);
        }
        Step::Removes => remove(first.id),
        Step::MakesAnew => {
            remove(first.id);
            save(store, None, &first.name, &first.markdown, &[]);
        }
        Step::TakesName => {
            remove(first.id);
            if last.id != first.id {
                save(store, Some(last.id), &first.name, &last.markdown, &last.files);
            }
        }
    }
    store.collect_template_files(&[]).unwrap();
}

/// What a recovery should leave, and how many files it should tell as lost.
///
/// Inputs: the damaged tables, the templates before the damage, those in the
/// backup and the keys of the removed ones. The list of templates says what
/// there is and which files each has; without it, the backup does, but for
/// what was removed, and the list of files says which they are.
fn expected(damaged: &[&str], before: &Contents, backup: &Contents, removed: &BTreeSet<String>) -> (Contents, usize) {
    let (list, files) = (damaged.contains(&"template"), damaged.contains(&"template_file"));
    let mut left: Contents = if list { backup.clone() } else { before.clone() };
    left.retain(|key, _| !removed.contains(key));
    for (key, content) in &mut left {
        let source = if list && files { backup } else { before };
        content.2 = source.get(key).map(|one| one.2.clone()).unwrap_or_default();
    }
    let nobodys = before.iter().filter(|(key, _)| list && !files && !left.contains_key(*key));
    let lost = nobodys.map(|(_, content)| content.2.len()).sum();
    (left, lost)
}

/// Play the case with a number. Returns what is wrong, a line for each round.
fn wrongs(number: usize) -> Vec<String> {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = Store::open(&places.store).unwrap();
    let shared = file(&store, "shared");
    for name in ["A", "B"] {
        save(
            &store,
            None,
            name,
            &format!("Text of {name}"),
            &[file(&store, &format!("file of {name}")), shared.clone()],
        );
    }
    save(&store, None, "C", "Text of C", &[]);
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
    let backup = contents(&store);
    let mut removed = BTreeSet::new();
    let mut wrong = Vec::new();
    let mut open = Some(store);
    for (round, (step, damaged)) in numbered(number).into_iter().enumerate() {
        let store = open.take().unwrap();
        let start = contents(&store);
        take(&store, step, round);
        let before = contents(&store);
        removed.extend(start.into_keys().filter(|key| !before.contains_key(key)));
        spoil_tables(store, &places.store, damaged);
        let report = recover(&places, NOW).unwrap();
        let store = open.insert(Store::open(&places.store).unwrap());
        let (left, lost) = expected(damaged, &before, &backup, &removed);
        let found = contents(store);
        if found != left {
            wrong.push(format!("round {round}: {found:?} instead of {left:?}"));
        }
        let told = LostParts::of(&report.lost).template_files;
        if told != lost {
            wrong.push(format!("round {round}: {told} files told as lost instead of {lost}: {:?}", report.lost));
        }
    }
    wrong
}

/// Play cases and expect nothing wrong in any.
///
/// Inputs: how many, the number of the first and the step to the next.
fn check(count: usize, start: usize, step: usize) {
    let mut failed = Vec::new();
    for number in (0..count).map(|at| (start + at * step) % CASES) {
        let wrong = wrongs(number);
        if !wrong.is_empty() {
            failed.push(format!("{number} {:?}: {wrong:?}", numbered(number)));
        }
    }
    println!("{count} of {CASES} cases, {} wrong", failed.len());
    assert!(failed.is_empty(), "{} of {count}:\n{}", failed.len(), failed[..failed.len().min(20)].join("\n"));
}

/// A store is damaged three times, with the templates changed before each
/// time and no newer backup. What the user removed never comes back, and
/// every other template has its name, text, files and key. A part of all cases.
#[test]
fn removed_templates_stay_removed_through_every_recovery() {
    check(24, 0, 1_013);
}

/// As above, every case. Slow; `TEMPLATE_CASES` and `TEMPLATE_START` say how
/// many and where to start.
#[test]
#[ignore = "takes many minutes"]
fn removed_templates_stay_removed_in_any_case() {
    let number = |name: &str| std::env::var(name).ok().and_then(|text| text.parse().ok());
    check(number("TEMPLATE_CASES").unwrap_or(CASES), number("TEMPLATE_START").unwrap_or(0), 1_013);
}
