//! Operators and quoted phrases also hold for messages found by meaning.

use std::sync::atomic::AtomicBool;

use rimu_embed::{Embedder, VectorStore};
use rimu_model::{Address, DocId, IndexDoc};
use rimu_search::{embed_missing, parse_query, SearchIndex, SearchMode, SearchOptions, SortOrder};

/// An embedder that finds every text equally close to every other, so each
/// message is a candidate by meaning and only filters keep one out.
struct AllAlike;

impl Embedder for AllAlike {
    /// Returns the vector size, 1.
    fn dim(&self) -> usize {
        1
    }

    /// Returns the same vector for every passage.
    fn embed_passages(&self, texts: &[String]) -> anyhow::Result<Vec<Vec<f32>>> {
        Ok(texts.iter().map(|_| vec![1.0]).collect())
    }

    /// Returns the vector every passage has.
    fn embed_query(&self, _query: &str) -> anyhow::Result<Vec<f32>> {
        Ok(vec![1.0])
    }

    /// Returns a fixed name.
    fn model_id(&self) -> &str {
        "all-alike"
    }
}

/// An address without a name.
fn addr(email: &str) -> Vec<Address> {
    vec![Address { name: None, email: Some(email.into()) }]
}

/// A message with the parts the filters look at, dated by its id.
fn msg(id: DocId, from: &str, to: &str, subject: &str, body: &str) -> IndexDoc {
    IndexDoc {
        doc_id: id,
        account: "me@example.com".into(),
        date: Some(1_700_000_000 + id as i64),
        subject: subject.into(),
        from: addr(from),
        to: addr(to),
        cc: Vec::new(),
        bcc: Vec::new(),
        size: 0,
        body: body.into(),
        attachments: Vec::new(),
    }
}

/// The ids found for `query` in a mode and an order, sorted.
fn found(index: &SearchIndex, store: &VectorStore, query: &str, mode: SearchMode, sort: SortOrder) -> Vec<DocId> {
    let opts = SearchOptions { mode, sort, ..SearchOptions::default() };
    let sem = Some((&AllAlike as &dyn Embedder, store));
    let results = index.search_with(&parse_query(query), None, sem, &opts).unwrap();
    assert_eq!(results.total, results.hits.len(), "{query} {mode:?} {sort:?}");
    let mut ids: Vec<DocId> = results.hits.iter().map(|hit| hit.doc_id).collect();
    ids.sort();
    ids
}

/// Every operator on text and every quoted phrase filters the messages found
/// by meaning; plain words, and alternatives with a plain word, do not.
#[test]
fn operators_and_phrases_filter_what_is_found_by_meaning() {
    let tmp = tempfile::tempdir().unwrap();
    let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
    for doc in [
        msg(1, "anna@acme.com", "bob@example.org", "Quarterly numbers", "The annual report is ready."),
        msg(2, "carol@corp.net", "bob@example.org", "Lunch", "Report the annual costs."),
        msg(3, "anna@acme.com", "dave@corp.net", "Travel", "Seats to Lisbon."),
        msg(4, "dave@corp.net", "erin@corp.net", "Quarterly review", "Nothing else."),
    ] {
        index.add(&doc).unwrap();
    }
    index.commit().unwrap();
    let mut store = VectorStore::open(&tmp.path().join("vectors"), "all-alike", 1).unwrap();
    embed_missing(&index, &AllAlike, &mut store, &|_, _| {}, &AtomicBool::new(false), None).unwrap();

    let cases: [(&str, &[DocId]); 10] = [
        ("money", &[1, 2, 3, 4]),
        ("money from:anna", &[1, 3]),
        ("from:anna money", &[1, 3]),
        ("money to:bob", &[1, 2]),
        ("money subject:quarterly", &[1, 4]),
        ("money \"annual report\"", &[1]),
        ("money body:lisbon", &[3]),
        ("money from:anna OR from:dave", &[1, 3, 4]),
        ("from:anna OR money", &[1, 2, 3, 4]),
        ("money from:anna -subject:travel", &[1]),
    ];
    for (query, expected) in cases {
        for mode in [SearchMode::Hybrid, SearchMode::Semantic] {
            assert_eq!(found(&index, &store, query, mode, SortOrder::Relevance), expected, "{query} {mode:?}");
        }
        // By date, those found by meaning are listed when nothing matches by word.
        let by_word = found(&index, &store, query, SearchMode::Lexical, SortOrder::Date);
        let by_date = if by_word.is_empty() { expected } else { &by_word };
        assert_eq!(found(&index, &store, query, SearchMode::Hybrid, SortOrder::Date), by_date, "{query} by date");
    }
}
