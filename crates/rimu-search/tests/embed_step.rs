//! Background embedding in small steps: newest first, resumable, yielding to
//! searches, and never embedding a query when there are no vectors.

use std::collections::HashSet;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Mutex;

use rimu_embed::{Embedder, HashEmbedder, VectorStore};
use rimu_model::{DocId, IndexDoc};
use rimu_search::{embed_missing, parse_query, EmbedLimits, EmbedStep, SearchIndex, SearchOptions};

/// 2024-10-14T10:00:00Z.
const BASE_DATE: i64 = 1_728_900_000;

/// [`rimu_search::embed_step`] where no message's text changed.
fn embed_step(
    index: &SearchIndex,
    embedder: &dyn Embedder,
    store: &Mutex<VectorStore>,
    max_messages: usize,
    yield_now: &dyn Fn() -> bool,
) -> anyhow::Result<EmbedStep> {
    let limits = EmbedLimits { stale: &HashSet::new(), is_current: &|| true };
    Ok(rimu_search::embed_step(index, embedder, store, max_messages, yield_now, &limits)?.0)
}

/// Build a message of account `work@example.com` dated `day` days after [`BASE_DATE`].
fn msg(id: DocId, subject: &str, day: i64, body: &str) -> IndexDoc {
    IndexDoc {
        doc_id: id,
        account: "work@example.com".into(),
        date: Some(BASE_DATE + day * 86_400),
        subject: subject.into(),
        from: Vec::new(),
        to: Vec::new(),
        cc: Vec::new(),
        bcc: Vec::new(),
        size: 0,
        body: body.into(),
        attachments: Vec::new(),
    }
}

/// An index holding `docs`, in a directory that lives as long as the result.
fn index_of(docs: &[IndexDoc]) -> (tempfile::TempDir, SearchIndex) {
    let tmp = tempfile::tempdir().unwrap();
    let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
    for doc in docs {
        index.add(doc).unwrap();
    }
    index.commit().unwrap();
    (tmp, index)
}

/// Open the vector store of a fixture directory for the 64-bucket hash embedder.
fn vectors(tmp: &tempfile::TempDir) -> Mutex<VectorStore> {
    Mutex::new(VectorStore::open(&tmp.path().join("vectors"), "hash-64", 64).unwrap())
}

/// Five messages, ids 1..=5, each a day newer than the one before.
fn five() -> Vec<IndexDoc> {
    (1..=5).map(|i| msg(i, &format!("Report number{i}"), i as i64, "quarterly figures attached")).collect()
}

/// A hash embedder that counts the queries it is asked to embed.
struct CountingEmbedder {
    /// The embedder doing the work.
    inner: HashEmbedder,
    /// Number of `embed_query` calls.
    queries: AtomicUsize,
}

impl Embedder for CountingEmbedder {
    /// The inner dimension.
    fn dim(&self) -> usize {
        self.inner.dim()
    }

    /// Forwards to the inner embedder.
    fn embed_passages(&self, texts: &[String]) -> anyhow::Result<Vec<Vec<f32>>> {
        self.inner.embed_passages(texts)
    }

    /// Counts the call, then forwards.
    fn embed_query(&self, query: &str) -> anyhow::Result<Vec<f32>> {
        self.queries.fetch_add(1, Ordering::SeqCst);
        self.inner.embed_query(query)
    }

    /// The inner model id.
    fn model_id(&self) -> &str {
        self.inner.model_id()
    }
}

/// Each step embeds at most the asked number of messages, newest first, and
/// reports what is left; a reopened store continues where the last step stopped.
#[test]
fn steps_embed_newest_first_and_resume_after_reopening() {
    let (tmp, index) = index_of(&five());
    let embedder = HashEmbedder::new(64);
    let store = vectors(&tmp);

    let first = embed_step(&index, &embedder, &store, 2, &|| false).unwrap();
    assert_eq!(first, EmbedStep { embedded: 2, remaining: 3, indexed: 5 });
    {
        let store = store.lock().unwrap();
        assert!(store.contains(5) && store.contains(4), "the two newest come first");
        assert!(!store.contains(3));
    }

    // Quit and reopen: the vectors written so far are kept.
    drop(store);
    let store = vectors(&tmp);
    assert_eq!(store.lock().unwrap().len(), 2);
    let second = embed_step(&index, &embedder, &store, 10, &|| false).unwrap();
    assert_eq!(second, EmbedStep { embedded: 3, remaining: 0, indexed: 5 });
    let idle = embed_step(&index, &embedder, &store, 10, &|| false).unwrap();
    assert_eq!(idle, EmbedStep { embedded: 0, remaining: 0, indexed: 5 });
}

/// A step asked to yield (a search is waiting) embeds nothing and says what is left.
#[test]
fn a_step_yields_before_embedding_when_asked() {
    let (tmp, index) = index_of(&five());
    let embedder = HashEmbedder::new(64);
    let store = vectors(&tmp);
    let step = embed_step(&index, &embedder, &store, 4, &|| true).unwrap();
    assert_eq!(step, EmbedStep { embedded: 0, remaining: 5, indexed: 5 });

    // Asked to yield after the first message, it keeps that message and stops.
    let calls = AtomicUsize::new(0);
    let step = embed_step(&index, &embedder, &store, 4, &|| calls.fetch_add(1, Ordering::SeqCst) >= 1).unwrap();
    assert_eq!(step, EmbedStep { embedded: 1, remaining: 4, indexed: 5 });
    assert!(store.lock().unwrap().contains(5));
}

/// A message without any text is marked as done, so the backlog reaches zero
/// instead of offering the same message for ever.
#[test]
fn a_message_without_text_is_not_retried() {
    let mut docs = five();
    docs.push(msg(6, "", 6, ""));
    let (tmp, index) = index_of(&docs);
    let embedder = HashEmbedder::new(64);
    let store = vectors(&tmp);
    let step = embed_step(&index, &embedder, &store, 100, &|| false).unwrap();
    assert_eq!(step, EmbedStep { embedded: 6, remaining: 0, indexed: 6 });
    assert_eq!(embed_step(&index, &embedder, &store, 100, &|| false).unwrap().embedded, 0);

    // The one-pass variant marks it too.
    let (tmp, index) = index_of(&docs);
    let mut store = VectorStore::open(&tmp.path().join("vectors"), "hash-64", 64).unwrap();
    assert_eq!(embed_missing(&index, &embedder, &mut store, &|_, _| {}, &AtomicBool::new(false), None).unwrap(), 6);
    assert_eq!(embed_missing(&index, &embedder, &mut store, &|_, _| {}, &AtomicBool::new(false), None).unwrap(), 0);
}

/// With no vectors there is nothing to compare a query with, so the query is
/// not embedded (and a lazily loaded model stays unloaded).
#[test]
fn a_search_does_not_embed_the_query_while_there_are_no_vectors() {
    let (tmp, index) = index_of(&five());
    let embedder = CountingEmbedder { inner: HashEmbedder::new(64), queries: AtomicUsize::new(0) };
    let store = vectors(&tmp);
    let opts = SearchOptions::default();
    {
        let guard = store.lock().unwrap();
        let hits = index.search_with(&parse_query("report"), None, Some((&embedder, &*guard)), &opts).unwrap().hits;
        assert_eq!(hits.len(), 5, "keyword results still come");
    }
    assert_eq!(embedder.queries.load(Ordering::SeqCst), 0);

    embed_step(&index, &embedder, &store, 100, &|| false).unwrap();
    let guard = store.lock().unwrap();
    index.search_with(&parse_query("report"), None, Some((&embedder, &*guard)), &opts).unwrap();
    assert_eq!(embedder.queries.load(Ordering::SeqCst), 1, "with vectors the query is embedded");
}

/// A hash embedder that, on its first call, removes a message from the index
/// the way a purge does (deleted and committed), as if it was purged while
/// the step embedded it.
struct PurgingEmbedder<'a> {
    /// The embedder doing the work.
    inner: HashEmbedder,
    /// The index the message is removed from.
    index: &'a SearchIndex,
    /// The message to remove.
    purged: DocId,
    /// Whether it was removed already.
    done: AtomicBool,
}

impl Embedder for PurgingEmbedder<'_> {
    /// The inner dimension.
    fn dim(&self) -> usize {
        self.inner.dim()
    }

    /// Removes the message on the first call, then forwards.
    fn embed_passages(&self, texts: &[String]) -> anyhow::Result<Vec<Vec<f32>>> {
        if !self.done.swap(true, Ordering::SeqCst) {
            self.index.delete(self.purged)?;
            self.index.commit()?;
        }
        self.inner.embed_passages(texts)
    }

    /// Forwards to the inner embedder.
    fn embed_query(&self, query: &str) -> anyhow::Result<Vec<f32>> {
        self.inner.embed_query(query)
    }

    /// The inner model id.
    fn model_id(&self) -> &str {
        self.inner.model_id()
    }
}

/// A message purged while its step embedded it gets no vector: the step
/// writes only vectors of messages still in the index.
#[test]
fn a_message_purged_during_its_step_gets_no_vector() {
    let (tmp, index) = index_of(&five());
    let embedder =
        PurgingEmbedder { inner: HashEmbedder::new(64), index: &index, purged: 5, done: AtomicBool::new(false) };
    let store = vectors(&tmp);
    let step = embed_step(&index, &embedder, &store, 2, &|| false).unwrap();
    assert_eq!(step, EmbedStep { embedded: 1, remaining: 3, indexed: 5 });
    let store = store.lock().unwrap();
    assert!(!store.contains(5), "the purged message has no vector");
    assert!(store.contains(4));
}

/// A message the index holds an old text of waits, and one whose vectors are
/// of an old text gets new ones; neither is found until then. Nothing is
/// written once a text changed while the model ran.
#[test]
fn an_old_text_is_neither_embedded_nor_found() {
    let (tmp, index) = index_of(&five());
    let embedder = HashEmbedder::new(64);
    let store = vectors(&tmp);
    embed_step(&index, &embedder, &store, 100, &|| false).unwrap();
    store.lock().unwrap().set_stale([1, 2]);
    let stale = HashSet::from([1]);
    let find = || {
        let options = SearchOptions { stale: std::sync::Arc::new(stale.clone()), ..SearchOptions::default() };
        let store = store.lock().unwrap();
        index.search_with(&parse_query("figures"), None, Some((&embedder, &store)), &options).unwrap()
    };
    assert_eq!(find().total, 4, "not the one the index is behind with");
    let by_meaning = |query: &str| {
        let query = embedder.embed_query(query).unwrap();
        store.lock().unwrap().search(&query, 10, None).into_iter().map(|hit| hit.0).collect::<HashSet<_>>()
    };
    assert_eq!(by_meaning("figures"), HashSet::from([3, 4, 5]));

    for (is_current, embedded) in [(false, 0), (true, 1)] {
        let limits = EmbedLimits { stale: &stale, is_current: &|| is_current };
        let (step, written) = rimu_search::embed_step(&index, &embedder, &store, 100, &|| false, &limits).unwrap();
        assert_eq!((step.embedded, step.remaining), (embedded, 1 - embedded));
        assert_eq!(written, if is_current { vec![2] } else { vec![] });
    }
    assert_eq!(by_meaning("figures"), HashSet::from([2, 3, 4, 5]));
}
