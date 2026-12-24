//! Numbers and addresses are searched as typed, words with typo tolerance.

use rimu_model::{Address, DocId, IndexDoc};
use rimu_search::{parse_query, SearchIndex};

/// A message from `from` with a subject and a body.
fn msg(id: DocId, from: &str, subject: &str, body: &str) -> IndexDoc {
    IndexDoc {
        doc_id: id,
        account: "me@example.com".into(),
        date: Some(1_700_000_000 + id as i64),
        subject: subject.into(),
        from: vec![Address { name: None, email: Some(from.into()) }],
        to: Vec::new(),
        cc: Vec::new(),
        bcc: Vec::new(),
        size: 0,
        body: body.into(),
        attachments: Vec::new(),
    }
}

/// The ids found for `query`, sorted, and the corrections it reports as
/// `typed>used`.
fn found(index: &SearchIndex, query: &str) -> (Vec<DocId>, Vec<String>) {
    let results = index.search(&parse_query(query), None, None, 50, 0).unwrap();
    let mut ids: Vec<DocId> = results.hits.iter().map(|hit| hit.doc_id).collect();
    ids.sort();
    (ids, results.corrections.iter().map(|c| format!("{}>{}", c.typed, c.used)).collect())
}

/// A word with a digit, an e-mail address and a domain match only as typed
/// (or as the start of what is being typed); other words keep their typo
/// tolerance.
#[test]
fn numbers_and_addresses_are_not_corrected() {
    let tmp = tempfile::tempdir().unwrap();
    let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
    for doc in [
        msg(1, "anna@acmecorp.com", "Order 10234567", "Shipped."),
        msg(2, "anne@acmecarp.com", "Order 10234568", "Shipped with invoice."),
        msg(3, "dan@example.org", "Flight BA2490", "Seat 14A."),
        msg(4, "dan@example.org", "Flight BA2491", "Seat 14B."),
    ] {
        index.add(&doc).unwrap();
    }
    index.commit().unwrap();

    let cases: [(&str, &[DocId], &[&str]); 13] = [
        ("10234567", &[1], &[]),
        ("10234567 order", &[1], &[]),
        ("10234569", &[], &[]),
        ("1023456", &[1, 2], &[]),
        ("BA2490 flight", &[3], &[]),
        ("BA2499", &[], &[]),
        ("from:anna@acmecorp.com", &[1], &[]),
        ("anna@acmecorp.com order", &[1], &[]),
        ("acmecorp.com order", &[1], &[]),
        ("https://acmecorp.com/ order", &[], &[]),
        ("anna@acmecorq.com", &[], &[]),
        ("invoce", &[2], &["invoce>invoice"]),
        ("from:acmecorq", &[1, 2], &[]),
    ];
    for (query, ids, corrections) in cases {
        assert_eq!(
            found(&index, query),
            (ids.to_vec(), corrections.iter().map(|c| c.to_string()).collect()),
            "{query}"
        );
    }
}
