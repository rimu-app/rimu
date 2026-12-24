//! End-to-end tests: `IndexDoc`s → `SearchIndex` → search.

use std::sync::atomic::AtomicBool;

use rimu_embed::{HashEmbedder, VectorStore};
use rimu_model::{Address, DocId, DocSet, IndexAttachment, IndexDoc};
use rimu_search::{embed_missing, parse_query, Hit, MatchKind, SearchIndex, SearchMode, SearchOptions, SortOrder};

/// Parse `Name <email>` into an [`Address`].
fn addr(s: &str) -> Address {
    match s.split_once('<') {
        Some((name, rest)) => Address {
            name: Some(name.trim().to_string()).filter(|n| !n.is_empty()),
            email: Some(rest.trim_end_matches('>').to_string()),
        },
        None => Address { name: None, email: Some(s.to_string()) },
    }
}

/// Build an [`IndexDoc`] for account `work@example.com`.
fn msg(id: DocId, from: &str, subject: &str, date: i64, body: &str) -> IndexDoc {
    IndexDoc {
        doc_id: id,
        account: "work@example.com".into(),
        date: Some(date),
        subject: subject.into(),
        from: vec![addr(from)],
        to: vec![addr("me@example.com")],
        cc: Vec::new(),
        bcc: Vec::new(),
        size: 0,
        body: body.into(),
        attachments: Vec::new(),
    }
}

/// 2024-10-14T10:00:00Z.
const OCT_14_2024: i64 = 1_728_900_000;
/// One day in seconds.
const DAY: i64 = 86_400;
/// 2025-01-06T10:00:00Z.
const JAN_06_2025: i64 = 1_736_157_600;

/// Test fixture: a temp directory with an index.
struct Fixture {
    /// Keeps the directory alive.
    tmp: tempfile::TempDir,
    /// The index under test.
    index: SearchIndex,
}

impl Fixture {
    /// Create the fixture with an empty index.
    fn new() -> Self {
        let tmp = tempfile::tempdir().unwrap();
        let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
        assert!(index.is_fresh());
        Self { tmp, index }
    }

    /// Add `docs` and commit.
    fn add(&self, docs: &[IndexDoc]) {
        for d in docs {
            self.index.add(d).unwrap();
        }
        self.index.commit().unwrap();
    }

    /// Run a lexical query and return hit ids.
    fn ids(&self, query: &str) -> Vec<DocId> {
        self.run(query, None, None, SearchMode::Lexical).into_iter().map(|h| h.doc_id).collect()
    }

    /// Run a query with an optional allow-list and semantic backend.
    fn run(
        &self,
        query: &str,
        allow: Option<&DocSet>,
        sem: Option<(&HashEmbedder, &VectorStore)>,
        mode: SearchMode,
    ) -> Vec<Hit> {
        let opts = SearchOptions { mode, ..SearchOptions::default() };
        let sem = sem.map(|(e, s)| (e as &dyn rimu_embed::Embedder, s));
        self.index.search_with(&parse_query(query), allow, sem, &opts).unwrap().hits
    }
}

/// Standard corpus used by most tests.
fn corpus() -> Vec<IndexDoc> {
    let mut invoice = msg(
        1,
        "Anna Smith <anna@acme.com>",
        "Invoice 42 for October",
        OCT_14_2024,
        "Please find the invoice attached. Payment due in 30 days.",
    );
    invoice.attachments.push(IndexAttachment {
        filename: Some("invoice-42.pdf".into()),
        mime: "application/pdf".into(),
        size: 1000,
        text: Some("Total amount 1200 EUR".into()),
    });
    vec![
        invoice,
        msg(
            2,
            "Bob <bob@example.org>",
            "Lunch tomorrow?",
            OCT_14_2024 + DAY,
            "Shall we meet at the usual place for lunch?",
        ),
        msg(
            3,
            "Иван <ivan@example.ru>",
            "Договор поставки",
            OCT_14_2024 + 2 * DAY,
            "Направляю договоры на подпись до пятницы.",
        ),
        msg(
            4,
            "Carol <carol@example.com>",
            "Flight booking confirmation",
            JAN_06_2025,
            "Your itinerary: Lisbon to Tokyo, seat 14A. Quarterly report attached separately.",
        ),
        msg(5, "Spammer <s@spam.biz>", "Cheap invoice software", JAN_06_2025 - DAY, "Buy now"),
    ]
}

/// Typos, last-word prefixes and English stems match; Cyrillic words are not
/// stemmed, so only the word as written (or a typo or prefix of it) matches.
#[test]
fn typo_tolerant_prefix_and_stem_matching() {
    let fx = Fixture::new();
    fx.add(&corpus());

    assert_eq!(fx.ids("invoce -cheap"), vec![1], "one typo");
    assert_eq!(fx.ids("itinerery tokio"), vec![4], "typos in two words");
    assert_eq!(fx.ids("lunc"), vec![2], "prefix of last word");
    assert_eq!(fx.ids("lunches"), vec![2], "English stem");
    assert_eq!(fx.ids("договоры"), vec![3], "Cyrillic word as written");
    assert!(fx.ids("договорами").is_empty(), "no Russian stemming");
}

/// Hits carry highlighted fragments from the body or attachment text.
#[test]
fn snippets_are_highlighted_fragments() {
    let fx = Fixture::new();
    fx.add(&corpus());

    let hits = fx.run("invoice", None, None, SearchMode::Lexical);
    let hit = hits.iter().find(|h| h.doc_id == 1).expect("invoice message found");
    assert!(hit.snippet.iter().any(|f| f.hl && f.text == "invoice"), "{:?}", hit.snippet);
    assert_eq!(hit.matched, vec![MatchKind::Lexical]);
    assert_eq!(hit.date, Some(OCT_14_2024));

    let att = fx.run("attachment:amount", None, None, SearchMode::Lexical);
    assert_eq!(att.len(), 1);
    assert!(
        att[0].snippet.iter().any(|f| f.hl && f.text == "amount"),
        "falls back to attachment text: {:?}",
        att[0].snippet
    );
    assert_eq!(fx.ids("filename:pdf has:attachment"), vec![1]);
}

/// Field operators, phrases, exclusions, dates and accounts run in Tantivy.
#[test]
fn field_filters_phrases_negation_and_dates() {
    let fx = Fixture::new();
    fx.add(&corpus());

    assert_eq!(fx.ids("from:anna"), vec![1]);
    assert_eq!(fx.ids("from:acme"), vec![1], "matches the address domain");
    assert_eq!(fx.ids("\"quarterly report\""), vec![4]);
    assert!(fx.ids("\"report quarterly\"").is_empty(), "phrase order matters");
    assert_eq!(fx.ids("subject:lunch"), vec![2]);
    let mut dated = fx.ids("after:2024-10-15 before:2025");
    dated.sort();
    assert_eq!(dated, vec![2, 3]);
    let mut not_anna = fx.ids("after:2024 -from:anna -договор");
    not_anna.sort();
    assert_eq!(not_anna, vec![2, 4, 5]);
    assert_eq!(fx.ids("lunch OR договор").len(), 2);
    assert_eq!(fx.ids("-has:attachment invoice"), vec![5]);
    assert_eq!(fx.ids("account:work"), vec![4, 5, 3, 2, 1], "filter-only queries sort newest first");
    assert_eq!(fx.ids("account:WORK@EXAMPLE").len(), 5, "account match is a case-insensitive substring");
    assert!(fx.ids("account:gmail").is_empty());
    assert!(fx.ids("-account:work").is_empty());
    assert_eq!(fx.ids("from:(anna OR ivan)").len(), 2);
    assert_eq!(fx.ids("from:(anna smith)"), vec![1]);
    assert!(fx.ids("from:(anna bob)").is_empty(), "both words");
    assert_eq!(fx.ids("invoice NOT from:(anna OR bob)"), vec![5]);
    assert_eq!(fx.ids("NOT date:2024-10"), vec![4, 5]);
    assert_eq!(fx.ids("after:15.10.2024 before:1/6/2025"), vec![5, 3, 2]);
}

/// Expansion weights rank exact words above variants and exclude unrelated words.
#[test]
fn typo_corrections_outrank_unrelated_stem_and_prefix_matches() {
    let fx = Fixture::new();
    fx.add(&[
        msg(
            1,
            "Ops <ops@example.com>",
            "Function invocation limits",
            JAN_06_2025,
            "Each invocation of the lambda is billed.",
        ),
        msg(2, "Ops <ops@example.com>", "Invoice 77", JAN_06_2025, "Invoice attached."),
        msg(3, "Ops <ops@example.com>", "Invoices for Q3", JAN_06_2025, "All invoices for the quarter."),
    ]);

    let typo = fx.ids("invoce");
    assert_eq!(typo.len(), 2, "invocation is neither a typo fix nor a same-stem variant: {typo:?}");
    assert!(typo.contains(&2));

    let exact = fx.ids("invoice");
    assert_eq!(exact[0], 2, "exact word outranks the plural variant: {exact:?}");
    assert!(exact.contains(&3), "same-stem variant included: {exact:?}");
    assert!(!exact.contains(&1));
}

/// Re-adding a `doc_id` replaces its document instead of duplicating it.
#[test]
fn one_document_per_message_and_readd_replaces() {
    let fx = Fixture::new();
    fx.add(&corpus());
    assert_eq!(fx.index.len(), 5);

    // Re-adding the same doc_id replaces the document.
    let mut changed = msg(2, "Bob <bob@example.org>", "Dinner tonight?", OCT_14_2024 + DAY, "Pizza at eight?");
    fx.add(std::slice::from_ref(&changed));
    assert_eq!(fx.index.len(), 5, "still one document per message");
    assert!(fx.ids("lunch").is_empty(), "old content is gone");
    assert_eq!(fx.ids("pizza"), vec![2]);

    // Twice in one batch also leaves one document.
    changed.subject = "Dinner moved".into();
    fx.index.add(&changed).unwrap();
    fx.index.add(&changed).unwrap();
    fx.index.commit().unwrap();
    assert_eq!(fx.index.len(), 5);
    assert_eq!(fx.ids("dinner"), vec![2]);
}

/// `delete` removes a message once committed; unknown ids are a no-op.
#[test]
fn delete_removes_a_message() {
    let fx = Fixture::new();
    fx.add(&corpus());
    assert!(fx.index.contains(4).unwrap());

    fx.index.delete(4).unwrap();
    assert!(fx.index.contains(4).unwrap(), "not visible before commit");
    fx.index.commit().unwrap();
    assert!(!fx.index.contains(4).unwrap());
    assert!(fx.ids("tokyo").is_empty());
    assert_eq!(fx.index.len(), 4);
    fx.index.delete(999).unwrap();
    fx.index.commit().unwrap();
    assert_eq!(fx.index.len(), 4, "deleting an unknown id is a no-op");
}

/// Reopening an existing index keeps its documents and is not fresh.
#[test]
fn reopen_keeps_documents() {
    let fx = Fixture::new();
    fx.add(&corpus());
    let dir = fx.tmp.path().join("index");
    let Fixture { tmp, index } = fx;
    drop(index);
    let reopened = SearchIndex::open(&dir).unwrap();
    assert!(!reopened.is_fresh());
    assert_eq!(reopened.len(), 5);
    drop(tmp);
}

/// The allow-list restricts keyword hits and the total.
#[test]
fn allow_list_restricts_keyword_hits() {
    let fx = Fixture::new();
    fx.add(&corpus());

    let allow: DocSet = [1, 2, 3].into_iter().collect();
    let hits = fx.run("invoice", Some(&allow), None, SearchMode::Lexical);
    assert_eq!(hits.iter().map(|h| h.doc_id).collect::<Vec<_>>(), vec![1], "Cheap invoice (5) is not allowed");

    let opts = SearchOptions { mode: SearchMode::Lexical, ..SearchOptions::default() };
    let res = fx.index.search_with(&parse_query("invoice"), Some(&allow), None, &opts).unwrap();
    assert_eq!(res.total, 1, "total counts allowed docs only");

    let empty = DocSet::new();
    assert!(fx.run("invoice", Some(&empty), None, SearchMode::Lexical).is_empty());
}

/// A state-filter-only query returns the allowed messages newest first.
#[test]
fn state_filter_only_query_returns_allowed_newest_first() {
    let fx = Fixture::new();
    fx.add(&corpus());

    let q = parse_query("in:inbox is:unread");
    assert!(!q.has_text() && !q.has_index_constraints());
    assert_eq!(q.state_filters.len(), 2);

    let allow: DocSet = [1, 3, 4].into_iter().collect();
    let res = fx.index.search(&q, Some(&allow), None, 50, 0).unwrap();
    assert_eq!(res.hits.iter().map(|h| h.doc_id).collect::<Vec<_>>(), vec![4, 3, 1]);
    assert_eq!(res.total, 3);
    assert!(!res.hits[0].snippet.is_empty(), "leading excerpt without highlights");

    let page = fx.index.search(&q, Some(&allow), None, 1, 1).unwrap();
    assert_eq!(page.hits.iter().map(|h| h.doc_id).collect::<Vec<_>>(), vec![3]);

    // State filters combine with immutable filters.
    let res = fx.index.search(&parse_query("in:inbox before:2025"), Some(&allow), None, 50, 0).unwrap();
    assert_eq!(res.hits.iter().map(|h| h.doc_id).collect::<Vec<_>>(), vec![3, 1]);
}

/// Semantic and hybrid retrieval honour filters, the allow-list and deletes.
#[test]
fn hybrid_and_semantic_modes_with_filters_and_allow_list() {
    let fx = Fixture::new();
    fx.add(&corpus());
    let embedder = HashEmbedder::new(64);
    let mut store = VectorStore::open(&fx.tmp.path().join("vectors"), "hash", 64).unwrap();
    let n = embed_missing(&fx.index, &embedder, &mut store, &|_, _| {}, &AtomicBool::new(false), None).unwrap();
    assert_eq!(n, 5);
    let sem = Some((&embedder, &store));

    let hits = fx.run("lisbon tokyo seat", None, sem, SearchMode::Semantic);
    assert_eq!(hits.first().map(|h| h.doc_id), Some(4));
    assert!(hits.iter().all(|h| h.matched == vec![MatchKind::Semantic]));

    let hybrid = fx.run("invoice", None, sem, SearchMode::Hybrid);
    assert_eq!(hybrid[0].doc_id, 1);
    assert!(hybrid[0].matched.contains(&MatchKind::Lexical));

    let filtered = fx.run("lisbon tokyo seat before:2025", None, sem, SearchMode::Semantic);
    assert!(filtered.iter().all(|h| h.date.unwrap() < 1_735_689_600), "{filtered:#?}");
    assert!(filtered.iter().all(|h| h.doc_id != 4));

    // The allow-list restricts semantic hits too.
    let allow: DocSet = [2, 3].into_iter().collect();
    let allowed = fx.run("lisbon tokyo seat", Some(&allow), sem, SearchMode::Semantic);
    assert!(!allowed.is_empty());
    assert!(allowed.iter().all(|h| allow.contains(h.doc_id)), "{allowed:#?}");
    let allowed = fx.run("invoice", Some(&allow), sem, SearchMode::Hybrid);
    assert!(allowed.iter().all(|h| allow.contains(h.doc_id)), "{allowed:#?}");

    // The default convenience entry point is hybrid.
    let res = fx.index.search(&parse_query("invoice"), None, Some((&embedder, &store)), 10, 0).unwrap();
    assert_eq!(res.hits[0].doc_id, 1);

    // Deleted messages drop out of semantic results even with vectors left.
    fx.index.delete(4).unwrap();
    fx.index.commit().unwrap();
    let hits = fx.run("lisbon tokyo seat", None, sem, SearchMode::Semantic);
    assert!(hits.iter().all(|h| h.doc_id != 4));

    // Second pass has nothing to do.
    assert_eq!(embed_missing(&fx.index, &embedder, &mut store, &|_, _| {}, &AtomicBool::new(false), None).unwrap(), 0);
}

/// Date order sorts matches newest first.
#[test]
fn sort_by_date_and_lexical_without_semantic() {
    let fx = Fixture::new();
    fx.add(&corpus());
    let opts = SearchOptions { sort: SortOrder::Date, ..SearchOptions::default() };
    let res = fx.index.search_with(&parse_query("invoice"), None, None, &opts).unwrap();
    assert_eq!(res.hits.iter().map(|h| h.doc_id).collect::<Vec<_>>(), vec![5, 1]);
}

/// Of two messages that match about equally, the newer one comes first by
/// relevance; a clearly better match still wins whatever its age.
#[test]
fn near_equal_matches_prefer_the_newer_message() {
    let fx = Fixture::new();
    let body = "Your visa application at the VFS centre was received.";
    fx.add(&[
        // The older copy has the higher id, which used to win the tie.
        msg(20, "VFS <info@vfs.example>", "Application update", OCT_14_2024, body),
        msg(10, "VFS <info@vfs.example>", "Application update", OCT_14_2024 + 700 * DAY, body),
        msg(11, "VFS <info@vfs.example>", "Application update", OCT_14_2024 + 300 * DAY, body),
        // Much older, but a far better match: the word is in the subject and all over the body.
        msg(30, "VFS <info@vfs.example>", "VFS", OCT_14_2024 - 900 * DAY, "VFS VFS VFS"),
        msg(40, "Bob <bob@example.org>", "Lunch", OCT_14_2024 + 800 * DAY, "Nothing about visas here."),
    ]);
    for mode in [SearchMode::Hybrid, SearchMode::Lexical] {
        let ids: Vec<DocId> = fx.run("vfs", None, None, mode).into_iter().map(|h| h.doc_id).collect();
        assert_eq!(ids, vec![30, 10, 11, 20], "{mode:?}");
    }
}

/// The searched terms are reported per place: a plain word everywhere with
/// its typo correction and stems, an operator's word only where it looked.
#[test]
fn highlight_terms_follow_the_field_searched() {
    use rimu_search::HighlightScope;
    let fx = Fixture::new();
    fx.add(&[
        msg(1, "Anna Lee <anna@example.com>", "Invoices for October", OCT_14_2024, "The invoice is attached, Anna."),
        msg(2, "Bob <bob@example.com>", "Lunch", OCT_14_2024 + DAY, "Anna sent the annual report."),
    ]);
    let found = fx.index.search(&parse_query("invoce from:anna \"annual report\""), None, None, 10, 0).unwrap();
    let body = found.highlight.terms(HighlightScope::Body);
    assert!(body.contains(&"invoice".to_string()) && body.contains(&"invoices".to_string()), "{body:?}");
    assert!(body.contains(&"annual report".to_string()), "{body:?}");
    assert!(!body.contains(&"anna".to_string()), "{body:?}");
    let sender = found.highlight.terms(HighlightScope::Sender);
    assert!(sender.contains(&"anna".to_string()) && sender.contains(&"invoice".to_string()), "{sender:?}");

    // `from:` words are not highlighted in the body excerpt.
    let by_sender = fx.index.search(&parse_query("from:anna"), None, None, 10, 0).unwrap();
    assert!(by_sender.hits.iter().all(|hit| hit.snippet.iter().all(|f| !f.hl)));
    assert!(by_sender.highlight.terms(HighlightScope::Subject).is_empty());
    for scope in HighlightScope::ALL {
        let _ = by_sender.highlight.highlighter(scope);
    }
}
