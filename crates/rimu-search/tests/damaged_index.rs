//! Opening an index whose files are damaged, and one that is only not
//! available just now.

use std::path::{Path, PathBuf};

use rimu_model::IndexDoc;
use rimu_search::tantivy::directory::error::LockError;
use rimu_search::tantivy::TantivyError;
use rimu_search::SearchIndex;

/// Write an index with a few documents in more than one segment, closed.
fn build(dir: &Path) {
    let index = SearchIndex::open(dir).unwrap();
    for id in 1..=6 {
        index.add(&IndexDoc { doc_id: id, subject: format!("parcel {id}"), ..Default::default() }).unwrap();
        if id % 2 == 0 {
            index.commit().unwrap();
        }
    }
}

/// The files of an index, sorted, without the lock files.
fn files(dir: &Path) -> Vec<PathBuf> {
    let mut found: Vec<PathBuf> = std::fs::read_dir(dir).unwrap().map(|entry| entry.unwrap().path()).collect();
    found.retain(|path| path.extension().is_none_or(|extension| extension != "lock"));
    found.sort();
    found
}

/// A copy of the index in `dir` in a directory of its own.
fn copy_of(dir: &Path) -> tempfile::TempDir {
    let copy = tempfile::tempdir().unwrap();
    for path in files(dir) {
        std::fs::copy(&path, copy.path().join(path.file_name().unwrap())).unwrap();
    }
    copy
}

/// The TantivyError inside an error of opening the index.
fn cause(error: &anyhow::Error) -> &TantivyError {
    error.downcast_ref::<TantivyError>().unwrap()
}

/// Whichever file is missing, empty, cut short at any of several places,
/// blank or garbage, the index opens: with all its messages when nothing was
/// lost, and otherwise empty, saying so, and ready for the messages again.
#[test]
fn a_damaged_index_is_created_anew() {
    let dir = tempfile::tempdir().unwrap();
    build(dir.path());
    let mut names = files(dir.path());
    // The JSON files, and one segment file of each kind.
    let mut kinds = std::collections::HashSet::new();
    names.retain(|path| {
        let kind = path.extension().unwrap().to_owned();
        kind == "json" || kinds.insert(kind)
    });
    assert!(names.iter().any(|path| path.ends_with("meta.json")));
    let mut rebuilt = 0;
    for path in &names {
        let whole = std::fs::read(path).unwrap();
        let cut = |length: usize| Some(whole[..length.min(whole.len())].to_vec());
        let damages = [
            ("missing", None),
            ("empty", cut(0)),
            ("1 byte", cut(1)),
            ("half", cut(whole.len() / 2)),
            ("without its last byte", cut(whole.len() - 1)),
            ("blank", Some(vec![0; whole.len()])),
            ("garbage", Some(b"garbage garbage garbage".to_vec())),
        ];
        for (what, content) in damages {
            let copy = copy_of(dir.path());
            let name = path.file_name().unwrap();
            match content {
                None => std::fs::remove_file(copy.path().join(name)).unwrap(),
                Some(bytes) => std::fs::write(copy.path().join(name), bytes).unwrap(),
            }
            let index = SearchIndex::open(copy.path()).unwrap_or_else(|e| panic!("{name:?} {what}: {e:#}"));
            assert_eq!(index.len(), if index.is_fresh() { 0 } else { 6 }, "{name:?} {what}");
            // Tantivy writes both JSON files with a newline at the end and
            // can do without the list of files it manages.
            let harmless = path.extension().is_some_and(|extension| extension == "json")
                && (what == "without its last byte" || (what == "missing" && name == ".managed.json"));
            assert_eq!(index.is_fresh(), !harmless, "{name:?} {what}");
            rebuilt += usize::from(index.is_fresh());

            index.add(&IndexDoc { doc_id: 9, subject: "again".into(), ..Default::default() }).unwrap();
            index.commit().unwrap();
            drop(index);
            let index = SearchIndex::open(copy.path()).unwrap();
            assert!(!index.is_fresh() && index.contains(9).unwrap(), "{name:?} {what}");
        }
    }
    assert!(rebuilt > 40, "{rebuilt}");
}

/// An index another process has open is left as it is, whole or damaged.
#[test]
fn an_index_that_is_open_elsewhere_is_not_touched() {
    let dir = tempfile::tempdir().unwrap();
    build(dir.path());
    let held = SearchIndex::open(dir.path()).unwrap();
    let error = SearchIndex::open(dir.path()).err().unwrap();
    assert!(matches!(cause(&error), TantivyError::LockFailure(LockError::LockBusy, _)), "{error:#}");

    std::fs::write(dir.path().join("meta.json"), b"garbage").unwrap();
    let before = files(dir.path());
    let error = SearchIndex::open(dir.path()).err().unwrap();
    assert!(matches!(cause(&error), TantivyError::LockFailure(LockError::LockBusy, _)), "{error:#}");
    assert_eq!(files(dir.path()), before);
    drop(held);
    assert!(SearchIndex::open(dir.path()).unwrap().is_fresh());
}

/// An index that may not be read is an error, not a reason to delete it.
#[cfg(unix)]
#[test]
fn an_index_without_permission_is_not_touched() {
    use std::os::unix::fs::PermissionsExt;

    let dir = tempfile::tempdir().unwrap();
    build(dir.path());
    for extension in ["json", "term", "pos"] {
        let whole = files(dir.path());
        let path = whole.iter().rfind(|path| path.extension().is_some_and(|found| found == extension)).unwrap();
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o000)).unwrap();
        if std::fs::read(path).is_ok() {
            return; // Run by a user permissions do not apply to.
        }
        let error = SearchIndex::open(dir.path()).err().unwrap();
        assert!(format!("{error:?}").contains("PermissionDenied"), "{extension}: {error:?}");
        assert_eq!(files(dir.path()), whole, "{extension}");
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600)).unwrap();
    }
    assert_eq!(SearchIndex::open(dir.path()).unwrap().len(), 6);
}
