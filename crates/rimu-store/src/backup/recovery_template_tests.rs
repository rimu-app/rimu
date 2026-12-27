//! Tests of which template a file goes back to when one of the two tables of
//! templates is damaged.

use super::super::fixture::NOW;
use super::super::omissions::{LostFile, LostFiles, LostParts};
use super::super::recovery::tests::{places, spoil_middle, spoil_table, spoil_tables};
use super::super::recovery::{recover, RecoveryPlaces, RecoveryReport};
use crate::{SaveTemplate, Store, Template, TemplateFile, TemplateId};

/// Store a file whose bytes are its name. Returns its record.
pub(super) fn file(store: &Store, name: &str) -> TemplateFile {
    store.store_template_file(name, "text/plain", name.as_bytes()).unwrap()
}

/// Save a template with an empty subject.
///
/// Inputs: the store, the template to change if any, its name, its text and
/// its files. Returns it as stored.
pub(super) fn save(store: &Store, id: Option<TemplateId>, name: &str, text: &str, files: &[TemplateFile]) -> Template {
    match store.save_template(id, name, "", text, files).unwrap() {
        SaveTemplate::Saved(saved) => saved,
        other => panic!("{other:?}"),
    }
}

/// Damage a table and recover.
///
/// Inputs: the store, which is closed, the places and the table. Returns the
/// report and the templates: name, text and file names.
fn recovered(
    store: Store,
    places: &RecoveryPlaces,
    table: &str,
) -> (RecoveryReport, Vec<(String, String, Vec<String>)>) {
    spoil_table(store, &places.store, table);
    let report = recover(places, NOW).unwrap();
    let store = Store::open(&places.store).unwrap();
    let all = store.templates().unwrap().into_iter().map(|template| {
        for file in &template.files {
            assert_eq!(store.template_file_data(&file.key).unwrap().as_deref(), Some(file.filename.as_bytes()));
        }
        (template.name, template.markdown, template.files.into_iter().map(|file| file.filename).collect())
    });
    (report, all.collect())
}

/// A template as [`recovered`] returns it.
fn one(name: &str, text: &str, files: &[&str]) -> (String, String, Vec<String>) {
    (name.to_string(), text.to_string(), files.iter().map(|file| file.to_string()).collect())
}

/// A template was deleted, and a new one made under its name. Another has one
/// of its files, which is therefore still on this Mac. Neither file goes into
/// the new template.
#[test]
fn a_new_template_does_not_get_the_files_of_the_deleted_one_of_its_name() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = Store::open(&places.store).unwrap();
    let (shared, private) = (file(&store, "shared.txt"), file(&store, "private.txt"));
    let old = save(&store, None, "Old", "Old text", &[shared.clone(), private.clone()]);
    save(&store, None, "Keeper", "Keeper", &[shared]);
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
    store.remove_template(old.id).unwrap();
    store.collect_template_files(&[]).unwrap();
    assert_eq!(store.template_file_data(&private.key).unwrap(), None);
    save(&store, None, "Old", "Another text", &[]);

    let (report, templates) = recovered(store, &places, "template_file");
    assert_eq!(templates, [one("Keeper", "Keeper", &["shared.txt"]), one("Old", "Another text", &[])]);
    assert!(report.lost.is_empty(), "the files went with their template: {:?}", report.lost);
}

/// A template was deleted that had one file of two of another, and that one
/// lost its other file. The one that is left comes back, not the deleted one.
#[test]
fn a_deleted_template_does_not_come_back_in_place_of_one_with_its_file() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = Store::open(&places.store).unwrap();
    let (shared, private) = (file(&store, "shared.txt"), file(&store, "private.txt"));
    let deleted = save(&store, None, "Deleted", "Deleted text", std::slice::from_ref(&shared));
    let survivor = save(&store, None, "Survivor", "Survivor text", &[shared.clone(), private]);
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
    store.remove_template(deleted.id).unwrap();
    save(&store, Some(survivor.id), "Survivor", "Survivor text", &[shared]);
    store.collect_template_files(&[]).unwrap();

    let (report, templates) = recovered(store, &places, "template");
    assert_eq!(templates, [one("Survivor", "Survivor text", &["shared.txt"])]);
    assert!(report.lost.is_empty(), "{:?}", report.lost);
}

/// Templates with the same text and files, whose names are numbered as an
/// import would number them, are saved in any order. Whether or not the damage
/// has to do with templates, and with or without a backup, each is there
/// afterwards with its key and its name.
#[test]
fn equal_templates_keep_their_keys_and_names_in_any_order() {
    let names = ["Quote", "Quote (2)", "Quote (3)"];
    let keys = |store: &Store| -> Vec<(String, String)> {
        let read = |conn: &rusqlite::Connection| {
            let mut stmt = conn.prepare("SELECT name, key FROM template ORDER BY name")?;
            let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        };
        store.read(read).unwrap()
    };
    let mut wrong = Vec::new();
    for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
        for damaged in ["mailbox_message", "template", "template_file"] {
            for (has_file, has_backup) in [(false, false), (true, true)] {
                if damaged == "template" && !has_backup {
                    continue;
                }
                let dir = tempfile::tempdir().unwrap();
                let places = places(dir.path());
                let store = Store::open(&places.store).unwrap();
                let files = if has_file { vec![file(&store, "rates.txt")] } else { Vec::new() };
                for at in order {
                    save(&store, None, names[at], "Same text", &files);
                }
                let before = keys(&store);
                if has_backup {
                    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
                }
                spoil_table(store, &places.store, damaged);
                recover(&places, NOW).unwrap();
                let after = keys(&Store::open(&places.store).unwrap());
                if after != before {
                    let left: Vec<_> = after.iter().map(|(name, _)| name).collect();
                    wrong.push(format!("{order:?} {damaged}, file: {has_file}, backup: {has_backup}: {left:?}"));
                }
            }
        }
    }
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// The list in the row of a template names a file that it no longer has. The
/// table of the files decides, as far as it can be read: whole, nothing is lost.
/// With a bad page in its middle nobody can tell which of the two is right, so
/// the template has neither file, and both are told as lost.
#[test]
fn a_list_that_is_out_of_date_gives_a_template_no_file_back() {
    for is_whole in [true, false] {
        for has_backup in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let store = Store::open(&places.store).unwrap();
            let (old, new, many) = (file(&store, "old.txt"), file(&store, "new.txt"), file(&store, "many.txt"));
            let changed = save(&store, None, "A", "A", std::slice::from_ref(&old));
            save(&store, None, "B", "B", &vec![many; 300]);
            save(&store, None, "C", "C", &[old]);
            if has_backup {
                store.back_up_now(&places.backups, NOW - 90_000).unwrap();
            }
            let sql = "SELECT files FROM template WHERE name = 'A'";
            let list: String = store.read(|conn| Ok(conn.query_row(sql, [], |row| row.get(0))?)).unwrap();
            save(&store, Some(changed.id), "A", "A", &[new]);
            store.write(|tx| Ok(tx.execute("UPDATE template SET files = ?1 WHERE name = 'A'", [list])?)).unwrap();
            if is_whole {
                spoil_table(store, &places.store, "mailbox_message");
            } else {
                spoil_middle(store, &places.store, "template_file");
            }
            let report = recover(&places, NOW).unwrap();
            let store = Store::open(&places.store).unwrap();
            let files: Vec<Vec<String>> = store
                .templates()
                .unwrap()
                .into_iter()
                .map(|template| template.files.into_iter().map(|file| file.filename).collect())
                .collect();
            let (of_a, lost): (Vec<String>, &[&str]) =
                if is_whole { (vec!["new.txt".into()], &[]) } else { (vec![], &["old.txt", "new.txt"]) };
            let case = format!("whole: {is_whole}, backup: {has_backup}");
            let expected = [of_a, vec!["many.txt".to_string(); 300], vec!["old.txt".to_string()]];
            assert!(files == expected, "{case}: {files:?}");
            let lost =
                lost.iter().map(|name| LostFile::TemplateFile { template: "A".into(), filename: name.to_string() });
            assert_eq!(report.lost, LostFiles::from_iter(lost), "{case}");
            assert_eq!(report.salvaged_all, is_whole, "{case}");
        }
    }
}

/// As before, where the file that was replaced is one of many of the same
/// template and its row could be read.
#[test]
fn a_file_of_a_template_is_not_put_back_in_the_place_of_one_that_was_read() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = Store::open(&places.store).unwrap();
    let (old, many) = (file(&store, "old.txt"), file(&store, "many.txt"));
    let mut files = vec![many.clone(); 300];
    files[0] = old;
    save(&store, None, "A", "A", &files);
    let sql = "SELECT files FROM template";
    let list: String = store.read(|conn| Ok(conn.query_row(sql, [], |row| row.get(0))?)).unwrap();
    let sql = "UPDATE template_file SET filename = 'many.txt', key = ?1 WHERE position = 0";
    assert_eq!(store.write(|tx| Ok(tx.execute(sql, [&many.key])?)).unwrap(), 1);
    store.write(|tx| Ok(tx.execute("UPDATE template SET files = ?1", [list])?)).unwrap();
    spoil_middle(store, &places.store, "template_file");
    let report = recover(&places, NOW).unwrap();
    let store = Store::open(&places.store).unwrap();
    let files = &store.templates().unwrap()[0].files;
    assert!(!files.is_empty() && files.len() < 300, "{} files", files.len());
    assert!(files.iter().all(|file| file.filename == "many.txt"), "{:?}", files[0]);
    let lost = |name: &str| LostFile::TemplateFile { template: "A".into(), filename: name.into() };
    let expected = std::iter::once("old.txt").chain(vec!["many.txt"; 299 - files.len()]).map(lost);
    assert_eq!(report.lost, LostFiles::from_iter(expected));
}

/// Set the lists of files of the templates to unknown, as in a database that
/// was damaged before there were any.
fn forget_lists(store: &Store) {
    store.write(|tx| Ok(tx.execute_batch("UPDATE template SET files = NULL")?)).unwrap();
}

/// The files of a template were changed since the backup, while another
/// template still has the one it had: it has those that its own row lists.
/// Where there is no list nobody knows, so no file goes into it, and the one
/// of the backup is told as lost.
#[test]
fn a_template_has_the_files_its_row_lists() {
    for change in [&[][..], &["new.txt"], &["new.txt", "old.txt"], &["old.txt"]] {
        for has_list in [true, false] {
            let case = format!("{change:?}, list: {has_list}");
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let store = Store::open(&places.store).unwrap();
            let files = [file(&store, "old.txt"), file(&store, "new.txt")];
            let saved = save(&store, None, "Quote", "Text", &files[..1]);
            store.back_up_now(&places.backups, NOW - 90_000).unwrap();
            save(&store, None, "Newer", "Another text", &files[..1]);
            let now: Vec<TemplateFile> =
                change.iter().map(|name| files.iter().find(|file| file.filename == *name).unwrap().clone()).collect();
            save(&store, Some(saved.id), "Quote", "Text", &now);
            if !has_list {
                forget_lists(&store);
            }
            let (report, templates) = recovered(store, &places, "template_file");
            let (newer, quote, lost): (&[&str], _, _) =
                if has_list { (&["old.txt"], change, 0) } else { (&[], &[][..], 1) };
            assert_eq!(templates, [one("Newer", "Another text", newer), one("Quote", "Text", quote)], "{case}");
            assert_eq!(LostParts::of(&report.lost).template_files, lost, "{case}");
        }
    }
}

/// The row of a template names its files: they are all there without any
/// backup, and one whose bytes are nowhere is told as lost by that template.
#[test]
fn the_files_a_template_lists_need_no_backup() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = Store::open(&places.store).unwrap();
    let files = [file(&store, "b.txt"), file(&store, "gone.txt"), file(&store, "a.txt")];
    save(&store, None, "Quote", "Text", &files);
    std::fs::remove_file(crate::templates::file_path(&store.template_files, &files[1].key).unwrap()).unwrap();
    let (report, templates) = recovered(store, &places, "template_file");
    assert_eq!(templates, [one("Quote", "Text", &["b.txt", "a.txt"])]);
    let lost = LostFile::TemplateFile { template: "Quote".into(), filename: "gone.txt".into() };
    assert_eq!(report.lost, LostFiles::from_iter([lost]));
}

/// What the two templates of a [`Case`] have in common.
#[derive(Debug, Clone, Copy)]
enum Common {
    /// Nothing.
    Nothing,
    /// The one file of the first; the second has another besides.
    FileOfFirst,
    /// The one file of the second; the first has another besides.
    FileOfSecond,
    /// The only file of both.
    AllFiles,
    /// The name of a file, with other bytes.
    FileName,
    /// The text; each has a file of its own.
    Text,
    /// The text, and only the first has a file.
    TextWithoutFile,
}

/// What became of a template after the backup.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Since {
    /// Nothing.
    Same,
    /// It was removed.
    Removed,
    /// It got another name.
    Renamed,
    /// It got another text.
    Edited,
    /// Its last file was taken out.
    LostFile,
    /// It got one more file.
    GotFile,
    /// It was removed, and a new one of its name has another text.
    Replaced,
    /// It was removed, and a new one has its name and text, and no file.
    MadeAnew,
    /// As `MadeAnew`, with a new file of the same name as its first.
    MadeAnewWithFile,
}

/// Who has the permanent keys.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Keys {
    /// The database and the backup.
    Both,
    /// Only the database: the backup is from before them.
    Database,
    /// Neither.
    Neither,
}

/// One way for two templates to be damaged.
#[derive(Debug, Clone, Copy)]
struct Case {
    /// What they have in common.
    common: Common,
    /// What became of each since the backup.
    since: [Since; 2],
    /// The damaged tables.
    damaged: &'static [&'static str],
    /// Who has the keys.
    keys: Keys,
    /// Whether the files nothing refers to were deleted before the damage.
    collected: bool,
    /// Whether the templates' own rows list their files.
    has_lists: bool,
}

/// Everything in [`Common`].
const COMMON: [Common; 7] = [
    Common::Nothing,
    Common::FileOfFirst,
    Common::FileOfSecond,
    Common::AllFiles,
    Common::FileName,
    Common::Text,
    Common::TextWithoutFile,
];

/// Everything in [`Since`].
const SINCE: [Since; 9] = [
    Since::Same,
    Since::Removed,
    Since::Renamed,
    Since::Edited,
    Since::LostFile,
    Since::GotFile,
    Since::Replaced,
    Since::MadeAnew,
    Since::MadeAnewWithFile,
];

/// The tables damaged together.
const DAMAGED: [&[&str]; 3] = [&["template"], &["template_file"], &["template", "template_file"]];

/// Everything in [`Keys`].
const KEYS: [Keys; 3] = [Keys::Both, Keys::Database, Keys::Neither];

/// How many cases there are.
const CASES: usize = COMMON.len() * SINCE.len() * SINCE.len() * DAMAGED.len() * KEYS.len() * 2 * 2;

impl Case {
    /// The case with a number below [`CASES`].
    fn numbered(mut number: usize) -> Self {
        let mut next = |count: usize| {
            let at = number % count;
            number /= count;
            at
        };
        Case {
            damaged: DAMAGED[next(DAMAGED.len())],
            keys: KEYS[next(KEYS.len())],
            collected: next(2) == 0,
            has_lists: next(2) == 0,
            since: [SINCE[next(SINCE.len())], SINCE[next(SINCE.len())]],
            common: COMMON[next(COMMON.len())],
        }
    }

    /// Whether a table is damaged.
    fn is_damaged(&self, table: &str) -> bool {
        self.damaged.contains(&table)
    }
}

/// A template as somebody would remember it: a new one of the same name and
/// text is another one.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
struct Remembered {
    /// Which template it is.
    who: usize,
    /// Its name.
    name: String,
    /// Its text.
    text: String,
    /// Its files, each a name and the bytes.
    files: Vec<(String, String)>,
}

/// A name, a text and files, each a name and the bytes, as they are after a
/// recovery.
type Found = (String, String, Vec<(String, String)>);

/// Set the permanent keys to nothing, as before there were any.
///
/// Input: the store. Returns the keys by template.
fn without_keys(store: &Store) -> Vec<(i64, String)> {
    let read = |conn: &rusqlite::Connection| {
        let mut stmt = conn.prepare("SELECT id, key FROM template")?;
        let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
    };
    let keys = store.read(read).unwrap();
    let clear =
        "UPDATE template SET key = ''; UPDATE template_file SET template_key = ''; DELETE FROM template_removed;";
    store.write(|tx| Ok(tx.execute_batch(clear)?)).unwrap();
    keys
}

/// Undo [`without_keys`]. Inputs: the store and what that returned.
fn with_keys(store: &Store, keys: &[(i64, String)]) {
    let write = |tx: &rusqlite::Transaction<'_>| {
        for (id, key) in keys {
            tx.execute("UPDATE template SET key = ?2 WHERE id = ?1", rusqlite::params![id, key])?;
            tx.execute(
                "UPDATE template_file SET template_key = ?2 WHERE template_id = ?1",
                rusqlite::params![id, key],
            )?;
        }
        Ok(())
    };
    store.write(write).unwrap();
}

/// The templates of a store by name.
fn found(store: &Store) -> Vec<Found> {
    let bytes = |file: &TemplateFile| {
        let bytes = store.template_file_data(&file.key).unwrap().expect("the bytes are there");
        (file.filename.clone(), String::from_utf8(bytes).unwrap())
    };
    let all = store.templates().unwrap().into_iter();
    all.map(|template| (template.name, template.markdown, template.files.iter().map(bytes).collect())).collect()
}

/// Do what a case says and recover.
///
/// Inputs: the case and an empty directory. Returns the templates as they
/// were when the backup was made and just before the damage, those after the
/// recovery, and its report.
fn play(case: &Case, dir: &std::path::Path) -> (Vec<Remembered>, Vec<Remembered>, Vec<Found>, RecoveryReport) {
    let places = places(dir);
    let store = Store::open(&places.store).unwrap();
    let new = |name: &str, bytes: &str| store.store_template_file(name, "text/plain", bytes.as_bytes()).unwrap();
    let (shared, first, second) = (new("shared", "shared"), new("first", "first"), new("second", "second"));
    let (same, other) = (new("same", "same of A"), new("same", "same of B"));
    let (texts, files) = match case.common {
        Common::Nothing => (["Text A", "Text B"], [vec![first], vec![second]]),
        Common::FileOfFirst => (["Text A", "Text B"], [vec![shared.clone()], vec![shared, second]]),
        Common::FileOfSecond => (["Text A", "Text B"], [vec![shared.clone(), first], vec![shared]]),
        Common::AllFiles => (["Text A", "Text B"], [vec![shared.clone()], vec![shared]]),
        Common::FileName => (["Text A", "Text B"], [vec![same, first], vec![other]]),
        Common::Text => (["Text", "Text"], [vec![first], vec![second]]),
        Common::TextWithoutFile => (["Text", "Text"], [vec![first], vec![]]),
    };
    let remember = |who: usize, template: &Template| {
        let bytes = |file: &TemplateFile| {
            let bytes = store.template_file_data(&file.key).unwrap().unwrap();
            (file.filename.clone(), String::from_utf8(bytes).unwrap())
        };
        let files = template.files.iter().map(bytes).collect();
        Remembered { who, name: template.name.clone(), text: template.markdown.clone(), files }
    };
    let saved = [0, 1].map(|at| save(&store, None, ["A", "B"][at], texts[at], &files[at]));
    let before: Vec<_> = saved.iter().enumerate().map(|(who, template)| remember(who, template)).collect();
    let keys = if case.keys == Keys::Both { Vec::new() } else { without_keys(&store) };
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
    with_keys(&store, &keys);

    let mut now = Vec::new();
    for (who, template) in saved.iter().enumerate() {
        let (id, name, text, files) = (Some(template.id), &*template.name, &*template.markdown, &*template.files);
        let anew = |text: &str, files: &[TemplateFile]| {
            store.remove_template(template.id).unwrap();
            (who + 2, save(&store, None, name, text, files))
        };
        let (who, template) = match case.since[who] {
            Since::Same => (who, template.clone()),
            Since::Removed => {
                store.remove_template(template.id).unwrap();
                continue;
            }
            Since::Renamed => (who, save(&store, id, &format!("Other {name}"), text, files)),
            Since::Edited => (who, save(&store, id, name, &format!("New {name}"), files)),
            Since::LostFile => (who, save(&store, id, name, text, &files[..files.len().saturating_sub(1)])),
            Since::GotFile => {
                (who, save(&store, id, name, text, &[files, &[new(&format!("more {name}"), "more")]].concat()))
            }
            Since::Replaced => anew(&format!("New {name}"), &[]),
            Since::MadeAnew => anew(text, &[]),
            Since::MadeAnewWithFile => {
                let filename = files.first().map_or("anew", |file| &file.filename);
                anew(text, &[new(filename, &format!("anew {name}"))])
            }
        };
        now.push(remember(who, &template));
    }
    if case.collected {
        store.collect_template_files(&[]).unwrap();
    }
    if case.keys == Keys::Neither {
        without_keys(&store);
    }
    if !case.has_lists {
        forget_lists(&store);
    }
    spoil_tables(store, &places.store, case.damaged);
    let report = recover(&places, NOW).unwrap();
    let templates = found(&Store::open(&places.store).unwrap());
    (before, now, templates, report)
}

/// What is wrong after a case was played: a file or a text at a template that
/// never had it, or something gone that nobody was told of.
///
/// Input: the case. Returns a line for each, and how many files were told as
/// lost.
fn wrongs(case: &Case) -> (Vec<String>, usize) {
    let dir = tempfile::tempdir().unwrap();
    let (before, now, found, report) = play(case, dir.path());
    let mut wrong = Vec::new();
    let by_key = case.keys == Keys::Both;
    let (templates, files) = (case.is_damaged("template"), case.is_damaged("template_file"));
    let of = |list: &[Remembered], who: usize| list.iter().find(|one| one.who == who).cloned();
    // The list of templates says what there is; without it, the backup does.
    let known = if templates { &before } else { &now };
    let mut there = Vec::new();
    for (name, text, has) in &found {
        let Some(one) = known.iter().find(|one| one.name == *name && one.text == *text) else {
            wrong.push(format!("{name} with {text} is nobody's"));
            continue;
        };
        let had = [of(&before, one.who), of(&now, one.who)].into_iter().flatten().flat_map(|one| one.files);
        let had: Vec<_> = had.collect();
        wrong.extend(has.iter().filter(|file| !had.contains(file)).map(|file| format!("{name} got {file:?}")));
        if by_key || !templates {
            let expected = match (templates, files) {
                // Without both tables the backup says what the files were.
                (true, true) => of(&before, one.who),
                (true, false) | (false, false) => of(&now, one.who),
                (false, true) => of(&now, one.who).filter(|_| case.has_lists),
            };
            let expected = expected.map(|one| one.files).unwrap_or_default();
            if *has != expected {
                wrong.push(format!("{name} has {has:?} and not {expected:?}"));
            }
            if of(&now, one.who).is_none() {
                wrong.push(format!("{name} was removed"));
            }
        }
        there.push((one.who, has));
    }
    let mut untold = Vec::new();
    for one in &now {
        let old = of(&before, one.who);
        let has = there.iter().find(|(who, _)| *who == one.who).map(|(_, has)| *has);
        if has.is_none() && (!templates || old.is_some()) {
            wrong.push(format!("{} is gone", one.name));
        }
        // Without any list of the files nobody knows of one added since.
        let is_listed = !files || (case.has_lists && !templates);
        let is_known = |file: &&(String, String)| is_listed || old.iter().any(|old| old.files.contains(file));
        let gone = one.files.iter().filter(is_known).filter(|file| !has.is_some_and(|has| has.contains(file)));
        untold.extend(gone.map(|(filename, _)| filename.clone()));
    }
    let told = LostParts::of(&report.lost).template_files;
    let names = format!("{:?}", report.lost);
    // Without lists it is not known either that a file was taken out.
    let is_certain = if files && !templates { case.has_lists } else { by_key };
    if told < untold.len() || (is_certain && told != untold.len()) {
        wrong.push(format!("lost {untold:?}, told {names}"));
    }
    wrong.extend(
        untold.iter().filter(|name| !names.contains(&format!("{name:?}"))).map(|name| format!("{name} untold")),
    );
    if report.salvaged_all || report.from_backup.is_none() {
        wrong.push("the report does not say that something came from a backup".into());
    }
    (wrong, told)
}

/// Play cases and expect nothing wrong in any.
///
/// Inputs: how many, the number of the first and the step to the next.
fn check(count: usize, start: usize, step: usize) {
    let (mut failed, mut told) = (Vec::new(), 0);
    for number in (0..count).map(|at| (start + at * step) % CASES) {
        let case = Case::numbered(number);
        let (wrong, lost) = wrongs(&case);
        told += usize::from(lost > 0);
        if !wrong.is_empty() {
            failed.push(format!("{number} {case:?}: {wrong:?}"));
        }
    }
    println!("{count} of {CASES} cases, {told} with files told as lost, {} wrong", failed.len());
    assert!(failed.is_empty(), "{} of {count}:\n{}", failed.len(), failed[..failed.len().min(20)].join("\n"));
}

/// Two templates that have files, names or texts in common, whatever became
/// of each since the backup, whichever table is damaged, with and without the
/// permanent keys: no file and no text ends at a template it was not of, and
/// what is lost is told. A part of all cases.
#[test]
fn nothing_ends_at_another_template_and_losses_are_told() {
    check(40, 0, 1_013);
}

/// As above, every case. Slow; `TEMPLATE_CASES` and `TEMPLATE_START` say how
/// many and where to start.
#[test]
#[ignore = "takes many minutes"]
fn nothing_ends_at_another_template_in_any_case() {
    let number = |name: &str| std::env::var(name).ok().and_then(|text| text.parse().ok());
    check(number("TEMPLATE_CASES").unwrap_or(CASES), number("TEMPLATE_START").unwrap_or(0), 1);
}
