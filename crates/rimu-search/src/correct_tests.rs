//! Unit tests of the correction rule against a small real index.

use rimu_model::{Address, IndexDoc};

use super::*;
use crate::build::fuzzy_fields;
use crate::index::SearchIndex;

/// Index one message per `(id, subject)` pair (empty body).
fn index_of(subjects: &[(u64, &str)]) -> (tempfile::TempDir, SearchIndex) {
    let tmp = tempfile::tempdir().unwrap();
    let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
    for &(id, subject) in subjects {
        let doc = IndexDoc {
            doc_id: id,
            account: "a@example.com".into(),
            date: Some(1_700_000_000),
            subject: subject.into(),
            from: vec![Address { name: None, email: Some("x@example.com".into()) }],
            to: Vec::new(),
            cc: Vec::new(),
            bcc: Vec::new(),
            size: 0,
            body: String::new(),
            attachments: Vec::new(),
        };
        index.add(&doc).unwrap();
    }
    index.commit().unwrap();
    (tmp, index)
}

/// The chosen word is always one of the terms the search expands to, and the
/// ties go to fewer edits, then more documents, then the smaller word.
#[test]
fn the_used_word_is_among_the_expansions_and_ties_break_deterministically() {
    // `tablet` (2 docs) and `tablat` both one edit from `tablut`...: `cable`-like noise too.
    let (_tmp, index) = index_of(&[(1, "tablet"), (2, "tablet"), (3, "tablat"), (4, "tabled"), (5, "tablets")]);
    let searcher = index.searcher();
    let expander = Expander::new(&searcher);
    let fields = fuzzy_fields(&index.fields, TextField::Any);
    // `tablex`: one edit from tablet(2 docs), tablat(1), tabled(1) -> highest df wins.
    let used = expander.correction(&fields, "tablex", false).unwrap();
    assert_eq!(used, "tablet");
    assert!(expander.expand(&fields, "tablex", false, true).terms.iter().any(|e| e.term == used));
    // Equal df: the smallest word wins (`tablat` < `tabled`).
    let used = expander.correction(&fields, "tablaz", false);
    assert_eq!(used.as_deref(), Some("tablat"));
    // Words in the index, short words, completions and same-stem words are not corrected.
    assert_eq!(expander.correction(&fields, "tablet", false), None);
    assert_eq!(expander.correction(&fields, "tbl", false), None);
    assert_eq!(expander.correction(&fields, "table", true), None, "a completion");
    // Same number of edits: a word of the typed length beats a shorter, more common one.
    assert_eq!(expander.correction(&fields, "tabletz", false), Some("tablets".into()));
    assert_eq!(expander.correction(&fields, "qqqqqq", false), None, "no candidate");
}
