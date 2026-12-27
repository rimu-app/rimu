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
    let (searcher, stale) = (index.searcher(), HashSet::new());
    let expander = Expander::new(&searcher, &stale);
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

/// A word counts only while a message has it that is neither passed over nor
/// deleted, however many others have it: as a correction, a completion, a
/// variant, and as the word that needs no correction.
#[test]
fn words_of_messages_that_may_not_be_used_do_not_count() {
    let fields_of = |index: &SearchIndex| fuzzy_fields(&index.fields, TextField::Any);
    // Many messages passed over say `tablet`; the last one may be used, and in
    // one case two of the others.
    let subjects: Vec<(u64, &str)> = (1..=300).map(|id| (id, "tablet tablets")).chain([(301, "tables")]).collect();
    let (_tmp, index) = index_of(&subjects);
    let fields = fields_of(&index);
    let all: HashSet<u64> = (1..=300).collect();
    let but_two: HashSet<u64> = (1..=298).collect();
    let deletes = |index: &SearchIndex| {
        for id in 1..=300 {
            index.delete(id).unwrap();
        }
        index.commit().unwrap();
    };
    for (case, stale, is_used) in [
        ("none", HashSet::new(), true),
        ("all but two", but_two, true),
        ("all", all, false),
        ("deleted", HashSet::new(), false),
    ] {
        if case == "deleted" {
            deletes(&index);
        }
        let searcher = index.searcher();
        let expander = Expander::new(&searcher, &stale);
        let terms = |word: &str, is_prefix| {
            let expanded = expander.expand(&fields, word, is_prefix, true);
            expanded.terms.into_iter().skip(1).map(|e| e.term).collect::<Vec<_>>()
        };
        let names = |terms: Vec<String>| terms.iter().any(|term| term.starts_with("tablet"));
        assert_eq!(
            expander.correction(&fields, "tablez", false).as_deref(),
            Some(if is_used { "tablet" } else { "tables" }),
            "{case}"
        );
        assert_eq!(expander.correction(&fields, "tablet", false).is_none(), is_used, "{case}");
        assert_eq!(expander.correction(&fields, "tablet", true).is_none(), is_used, "{case}");
        for (word, is_prefix) in [("tablez", false), ("tab", true), ("tablet", false), ("tablett", false)] {
            assert_eq!(names(terms(word, is_prefix)), is_used, "{case}: {word}");
        }
        assert!(terms("tab", true).contains(&"tables".to_string()), "{case}");
    }
}

/// Messages that may not be used change nothing about which words are offered
/// or their order, however often they have one: all is as in an index that
/// never had them. So nobody can tell from the order what is in them.
#[test]
fn messages_that_may_not_be_used_break_no_ties() {
    // Two usable messages for each of two words, and more completions than are kept.
    let completions: Vec<String> = ('a'..='z').flat_map(|a| ["x", "y"].map(|b| format!("quo{a}{b}"))).collect();
    let mut usable: Vec<(u64, &str)> = vec![(1, "studia"), (2, "studio"), (3, "invoice"), (4, "invoicer")];
    usable.extend((5..).zip(completions.iter().map(String::as_str)));
    let hidden: Vec<(u64, &str)> = (1000..1040).map(|id| (id, "studio invoicer invoicers quozy quozx quoyy")).collect();
    let (_clean_dir, clean) = index_of(&usable);
    let both: Vec<(u64, &str)> = hidden.iter().chain(&usable).copied().collect();
    let (_dir, index) = index_of(&both);
    let fields = fuzzy_fields(&clean.fields, TextField::Any);
    let answers = |index: &SearchIndex, stale: &HashSet<u64>| {
        let searcher = index.searcher();
        let expander = Expander::new(&searcher, stale);
        let words =
            [("studii", false), ("invoica", false), ("invoicr", false), ("quo", true), ("quoz", true), ("stu", true)];
        words.map(|(word, is_prefix)| {
            (expander.correction(&fields, word, is_prefix), expander.expand(&fields, word, is_prefix, true))
        })
    };
    let expected = answers(&clean, &HashSet::new());
    assert_eq!(expected[0].0.as_deref(), Some("studia"), "the first of two alike");
    let hidden: HashSet<u64> = hidden.iter().map(|(id, _)| *id).collect();
    assert_eq!(answers(&index, &hidden), expected, "passed over");
    let half: HashSet<u64> = hidden.iter().copied().filter(|id| id % 2 == 0).collect();
    for id in hidden.difference(&half) {
        index.delete(*id).unwrap();
    }
    index.commit().unwrap();
    assert_eq!(answers(&index, &half), expected, "half of them deleted");
    for id in &half {
        index.delete(*id).unwrap();
    }
    index.commit().unwrap();
    assert_eq!(answers(&index, &HashSet::new()), expected, "deleted");
}
