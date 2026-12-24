//! The word being typed matches every word that starts with it.

use rimu_model::{Address, DocId, IndexDoc};
use rimu_search::{parse_query, HighlightScope, SearchIndex, SearchResults};

/// Messages in the index, each with an order number of its own.
const ORDERS: u64 = 2_600;

/// A message dated by its id.
fn msg(id: DocId, subject: String, body: String) -> IndexDoc {
    IndexDoc {
        doc_id: id,
        account: "me@example.com".into(),
        date: Some(1_700_000_000 + id as i64 * 60),
        subject,
        from: vec![Address { name: None, email: Some("shop@example.com".into()) }],
        to: Vec::new(),
        cc: Vec::new(),
        bcc: Vec::new(),
        size: 0,
        body,
        attachments: Vec::new(),
    }
}

/// An index of [`ORDERS`] messages naming `ord<number>`, the odd ones in the
/// subject and the even ones in the body, and one with an ordinary word.
fn filled(dir: &std::path::Path) -> SearchIndex {
    let index = SearchIndex::open(dir).unwrap();
    for id in 1..=ORDERS {
        let number = format!("Ord{}", 100_000 + id);
        let (subject, body) = if id % 2 == 1 { (number, String::new()) } else { ("Shipped".into(), number) };
        index.add(&msg(id, subject, body)).unwrap();
    }
    index.add(&msg(ORDERS + 1, "Garden orchid".into(), "Ordinary mail".into())).unwrap();
    index.commit().unwrap();
    index
}

/// The first page of `query`.
fn search(index: &SearchIndex, query: &str) -> SearchResults {
    index.search(&parse_query(query), None, None, 50, 0).unwrap()
}

/// All completions are found and counted, also within one field, with a
/// second word and next to `OR`; those the ranking tells nothing about come
/// newest first, subjects before bodies.
#[test]
fn every_completion_is_found_and_counted() {
    let tmp = tempfile::tempdir().unwrap();
    let index = filled(&tmp.path().join("index"));

    let found = search(&index, "ord");
    assert_eq!(found.total, ORDERS as usize + 1, "with `ordinary`");
    let newest: Vec<DocId> = found.hits.iter().take(3).map(|hit| hit.doc_id).collect();
    assert_eq!(newest, [ORDERS - 1, ORDERS - 3, ORDERS - 5]);

    assert_eq!(search(&index, "subject:ord").total, ORDERS as usize / 2);
    assert_eq!(search(&index, "shipped ord").total, ORDERS as usize / 2);
    assert_eq!(search(&index, "orchid OR ord").total, ORDERS as usize + 1);
    assert_eq!(search(&index, "ord1000").total, 99, "100001 to 100099");
    assert_eq!(search(&index, "ord shipped").total, 0, "only the last word is completed");
    assert_eq!(search(&index, "\"ord\"").total, 0, "a quoted word is not completed");
    assert_eq!(search(&index, "ord").corrections, Vec::new());
}

/// Every completion is highlighted, in the excerpt and by the word list a
/// result list is drawn with, and nothing else is.
#[test]
fn every_completion_is_highlighted() {
    let tmp = tempfile::tempdir().unwrap();
    let index = filled(&tmp.path().join("index"));

    let found = search(&index, "shipped ord");
    for hit in &found.hits {
        assert!(hit.snippet.iter().any(|f| f.hl && f.text.starts_with("Ord")), "{:?}", hit.snippet);
    }
    let words = found.highlight.terms(HighlightScope::Subject);
    assert!(words.len() < 100, "{} words", words.len());
    let rebuilt = rimu_search::Highlighter::from_term_list(&words);
    for highlighter in [&found.highlight.highlighter(HighlightScope::Subject), &rebuilt] {
        let marked = |text: &str| -> Vec<String> {
            highlighter.mark(text).into_iter().filter(|f| f.hl).map(|f| f.text).collect()
        };
        assert_eq!(marked("Order Ord102345, record ORDINARY"), ["Order", "Ord102345", "ORDINARY"]);
        assert!(marked("A lord").is_empty());
    }
    let sender_only = search(&index, "from:ord");
    assert!(sender_only.highlight.terms(HighlightScope::Body).is_empty());
}
