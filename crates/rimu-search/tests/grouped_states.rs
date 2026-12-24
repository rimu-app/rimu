//! State filters inside groups, given as sets.

use std::sync::Arc;

use rimu_model::{DocId, DocSet, IndexDoc};
use rimu_search::{parse_query, GroupSets, SearchIndex, SearchOptions, StateFilter};

/// An index with a message for each subject, numbered from 1.
fn index(subjects: &[&str]) -> (tempfile::TempDir, SearchIndex) {
    let tmp = tempfile::tempdir().unwrap();
    let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
    for (i, subject) in subjects.iter().enumerate() {
        let doc = IndexDoc { doc_id: i as DocId + 1, subject: subject.to_string(), ..IndexDoc::default() };
        index.add(&doc).unwrap();
    }
    index.commit().unwrap();
    (tmp, index)
}

/// The sets of a query whose group states let these messages through, in
/// the order they are written.
fn sets(query: &str, allowed: &[&[DocId]]) -> GroupSets {
    let parsed = parse_query(query);
    let states: Vec<StateFilter> = parsed.group_states().into_iter().cloned().collect();
    assert_eq!(states.len(), allowed.len());
    let docs = allowed.iter().map(|ids| Arc::new(ids.iter().copied().collect::<DocSet>()));
    GroupSets { states: states.into_iter().zip(docs).collect(), hidden: None }
}

/// The ids found, best first.
fn found(index: &SearchIndex, query: &str, allow: Option<&DocSet>, sets: &GroupSets) -> Vec<DocId> {
    let results = index.search_grouped(&parse_query(query), allow, sets, None, &SearchOptions::default()).unwrap();
    assert_eq!(results.total, results.hits.len());
    results.hits.iter().map(|hit| hit.doc_id).collect()
}

/// Each filter's set counts where the filter is written, and the allow-list
/// for the whole query. A message with the word comes before one without.
#[test]
fn a_set_counts_where_its_filter_is_written() {
    let (_tmp, index) = index(&["budget", "lunch", "plans", "budget plans"]);
    let query = "(budget OR is:starred)";
    let starred = sets(query, &[&[2]]);
    let ids = found(&index, query, None, &starred);
    assert_eq!((ids.len(), ids[2]), (3, 2), "{ids:?}");
    let allow: DocSet = [2, 3, 4].into_iter().collect();
    assert_eq!(found(&index, query, Some(&allow), &starred), [4, 2]);

    let query = "((budget is:read) OR (plans is:starred))";
    let mut ids = found(&index, query, None, &sets(query, &[&[1], &[3]]));
    ids.sort();
    assert_eq!(ids, [1, 3]);
}

/// An alternative with nothing the index knows does not take the others
/// with it.
#[test]
fn punctuation_in_a_group_is_passed_over() {
    let (_tmp, index) = index(&["budget", "lunch"]);
    let query = "(\"!!\" OR is:starred)";
    assert_eq!(found(&index, query, None, &sets(query, &[&[2]])), [2]);
}

/// A filter in a group without its messages is an error, not a guess.
#[test]
fn a_missing_set_is_an_error() {
    let (_tmp, index) = index(&["budget"]);
    let options = SearchOptions::default();
    let error = index.search_with(&parse_query("(budget OR is:starred)"), None, None, &options).unwrap_err();
    assert!(error.to_string().contains("Starred"), "{error}");
    let in_all = parse_query("(budget OR (in:all lunch))");
    assert_eq!(index.search_with(&in_all, None, None, &options).unwrap().total, 1, "needs none");
}
