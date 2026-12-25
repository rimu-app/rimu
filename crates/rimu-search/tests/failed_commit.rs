//! An index whose directory cannot be written for a while.

#![cfg(unix)]

use std::os::unix::fs::PermissionsExt;

use rimu_model::IndexDoc;
use rimu_search::SearchIndex;

/// After a commit that failed the next ones store what they are given: none
/// says it did and loses the messages.
#[test]
fn a_failed_commit_does_not_lose_the_next_messages() {
    let dir = tempfile::tempdir().unwrap();
    let index = SearchIndex::open(dir.path()).unwrap();
    let writable = |mode| std::fs::set_permissions(dir.path(), std::fs::Permissions::from_mode(mode)).unwrap();
    let add = |id| index.add(&IndexDoc { doc_id: id, subject: format!("letter {id}"), ..Default::default() });
    add(1).unwrap();
    index.commit().unwrap();

    // As many failures as the writer may have threads.
    writable(0o500);
    for id in 2..20 {
        assert!(add(id).and_then(|()| index.commit()).is_err());
    }
    writable(0o700);
    for id in 2..20 {
        add(id).unwrap();
        index.commit().unwrap();
        assert!(index.contains(id).unwrap(), "message {id}");
    }
    index.delete(1).unwrap();
    index.commit().unwrap();
    assert_eq!(index.doc_ids().unwrap().len(), 18);
}
