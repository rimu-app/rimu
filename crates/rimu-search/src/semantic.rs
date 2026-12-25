//! Background embedding of indexed messages into the vector store.
//!
//! Embedding is the slowest part of indexing, so it runs separately from
//! keyword indexing, newest messages first, and can be interrupted.

use std::collections::HashSet;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Instant;

use anyhow::Result;
use rimu_embed::{chunks_for_message, Embedder, VectorStore};
use rimu_model::DocId;
use tantivy::schema::Value;
use tantivy::{DocAddress, Searcher, TantivyDocument};

use crate::index::SearchIndex;
use crate::schema::Fields;

/// Characters per embedded chunk (roughly fits a 192-token window).
pub const CHUNK_CHARS: usize = 700;
/// Chunks embedded per message: one (subject + start of body). Embedding is
/// the slowest part of indexing; one chunk keeps the first pass to hours.
pub const MAX_CHUNKS: usize = 1;
/// Messages per embedding batch.
const BATCH: usize = 32;
/// Flush the store after this many messages.
const FLUSH_EVERY: usize = 2048;

/// What one [`embed_step`] did and what is left.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct EmbedStep {
    /// Messages given vectors by this step.
    pub embedded: u64,
    /// Indexed messages still without vectors after the step.
    pub remaining: u64,
    /// Messages in the keyword index (with and without vectors).
    pub indexed: u64,
}

/// What an [`embed_step`] must not embed or write.
pub struct EmbedLimits<'a> {
    /// Messages the index holds an old text of: they are embedded once it
    /// has the new one, and not counted until then.
    pub stale: &'a HashSet<DocId>,
    /// Whether no message's text changed since `stale` was read. Asked under
    /// the store's lock before anything is written; when it says no, the
    /// step's work is thrown away.
    pub is_current: &'a dyn Fn() -> bool,
}

/// The indexed messages without embeddings.
struct Missing {
    /// The newest of them, newest first, at most the asked number.
    newest: Vec<(DocId, DocAddress)>,
    /// How many there are in all.
    count: usize,
    /// Live messages in the index.
    indexed: usize,
}

/// Find indexed messages without embeddings.
///
/// Inputs: the searcher, the vector store, the messages to leave out (the
/// index holds an old text of them) and how many of the newest to
/// return (`usize::MAX` for all). One whose vectors are stale counts as
/// without. Returns them newest first, with the total
/// number missing and the number of live messages.
fn missing(searcher: &Searcher, store: &VectorStore, stale: &HashSet<DocId>, limit: usize) -> Result<Missing> {
    let mut out: Vec<(i64, DocId, DocAddress)> = Vec::new();
    let mut indexed = 0usize;
    for (ord, seg) in searcher.segment_readers().iter().enumerate() {
        let ids = seg.fast_fields().u64(crate::schema::DOC_ID_FIELD)?;
        let dates = seg.fast_fields().i64(crate::schema::DATE_FIELD)?;
        for doc in seg.doc_ids_alive() {
            let Some(id) = ids.first(doc) else { continue };
            indexed += 1;
            if store.is_current(id) || stale.contains(&id) {
                continue;
            }
            out.push((dates.first(doc).unwrap_or(0), id, DocAddress::new(ord as u32, doc)));
        }
    }
    let count = out.len();
    // Newest first; ties by id so the order does not depend on segment layout.
    let newest_first = |e: &(i64, DocId, DocAddress)| (std::cmp::Reverse(e.0), std::cmp::Reverse(e.1));
    if limit < count {
        // Only the newest `limit` are needed: partition, then sort that part.
        if limit > 0 {
            out.select_nth_unstable_by_key(limit - 1, newest_first);
        }
        out.truncate(limit);
    }
    out.sort_unstable_by_key(newest_first);
    Ok(Missing { newest: out.into_iter().map(|(_, id, addr)| (id, addr)).collect(), count, indexed })
}

/// The vectors to store for one message: the embeddings of its text, or one
/// all-zero vector for a message without text. The zero vector marks the
/// message as done (it is not offered again) and scores zero against every
/// query, so it is never a match.
///
/// Inputs: the embedder and the message's chunks. Returns the vectors.
fn vectors_for(embedder: &dyn Embedder, chunks: &[String]) -> Result<Vec<Vec<f32>>> {
    if chunks.is_empty() {
        return Ok(vec![vec![0.0; embedder.dim()]]);
    }
    embedder.embed_passages(chunks)
}

/// Read the text fields of a stored document needed for embedding.
///
/// Returns `(subject, body, attachment names)`.
fn embed_input(searcher: &Searcher, f: &Fields, addr: DocAddress) -> Result<(String, String, Vec<String>)> {
    let doc: TantivyDocument = searcher.doc(addr)?;
    let get = |field| doc.get_first(field).and_then(|v| v.as_str()).unwrap_or_default().to_string();
    let names = get(f.att_names).lines().map(str::to_string).filter(|s| !s.is_empty()).collect();
    Ok((get(f.subject), get(f.body), names))
}

/// Embed every committed message missing from `store`, newest first.
///
/// `progress(done, total)` is called after each batch. Stops (after
/// flushing) when `cancel` is set or `deadline` passes, so callers can
/// interleave new mail indexing with a long first pass. Messages deleted from
/// the index are not removed from `store`; call [`VectorStore::remove`] when
/// deleting a message. A message without text gets a zero vector as a
/// marker. The store is borrowed for the whole pass; use [`embed_step`] to
/// embed beside searches. Returns how many messages were embedded.
pub fn embed_missing(
    index: &SearchIndex,
    embedder: &dyn Embedder,
    store: &mut VectorStore,
    progress: &dyn Fn(u64, u64),
    cancel: &AtomicBool,
    deadline: Option<Instant>,
) -> Result<u64> {
    let searcher = index.searcher();
    let f = &index.fields;
    let todo = missing(&searcher, store, &HashSet::new(), usize::MAX)?.newest;
    let total = todo.len() as u64;
    let mut done = 0u64;
    let mut since_flush = 0usize;
    progress(0, total);
    for batch in todo.chunks(BATCH) {
        if cancel.load(Ordering::Relaxed) || deadline.is_some_and(|d| Instant::now() >= d) {
            break;
        }
        let mut texts: Vec<String> = Vec::new();
        let mut spans: Vec<(DocId, usize, usize)> = Vec::new();
        for &(id, addr) in batch {
            let (subject, body, names) = embed_input(&searcher, f, addr)?;
            let chunks = chunks_for_message(&subject, &body, &names, CHUNK_CHARS, MAX_CHUNKS);
            if chunks.is_empty() {
                // No text: store the marker so the message is not offered again.
                store.upsert(id, &vectors_for(embedder, &chunks)?)?;
                continue;
            }
            spans.push((id, texts.len(), chunks.len()));
            texts.extend(chunks);
        }
        let vectors = embedder.embed_passages(&texts)?;
        for (id, start, len) in spans {
            store.upsert(id, &vectors[start..start + len])?;
        }
        since_flush += batch.len();
        if since_flush >= FLUSH_EVERY {
            store.flush()?;
            since_flush = 0;
        }
        done += batch.len() as u64;
        progress(done, total);
    }
    store.flush()?;
    Ok(done)
}

/// Embed up to `max_messages` of the newest messages missing from `store`.
///
/// Made for a background loop beside searches: `store` is locked only to
/// find the missing messages and to write the new vectors, never while the
/// model runs, and the model is asked for one message at a time, so a
/// search waits for at most one message. `yield_now` is asked before each
/// message; when it returns true (a search is waiting) the step stops and
/// keeps what it has. Vectors are flushed before returning, so a pass can
/// stop at any step and continue after a restart. A message deleted while
/// its step runs gets no vector: under the store's lock the step writes only
/// the vectors of messages still in the committed index. A purge commits
/// its index deletion before it removes vectors under the same lock, so a
/// vector written before that removal is removed by it, and one written
/// after it is not written at all. `limits` keeps out what was made from a
/// text that changed. Returns what was embedded (vectors
/// written) and what is left, and the messages that have new vectors on disk.
pub fn embed_step(
    index: &SearchIndex,
    embedder: &dyn Embedder,
    store: &Mutex<VectorStore>,
    max_messages: usize,
    yield_now: &dyn Fn() -> bool,
    limits: &EmbedLimits<'_>,
) -> Result<(EmbedStep, Vec<DocId>)> {
    let searcher = index.searcher();
    let todo = {
        let store = store.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        missing(&searcher, &store, limits.stale, max_messages)?
    };
    let mut embedded: Vec<(DocId, Vec<Vec<f32>>)> = Vec::with_capacity(todo.newest.len());
    for &(id, addr) in &todo.newest {
        if yield_now() {
            break;
        }
        let (subject, body, names) = embed_input(&searcher, &index.fields, addr)?;
        let chunks = chunks_for_message(&subject, &body, &names, CHUNK_CHARS, MAX_CHUNKS);
        embedded.push((id, vectors_for(embedder, &chunks)?));
    }
    let mut written = Vec::new();
    if !embedded.is_empty() {
        let mut store = store.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        if !(limits.is_current)() {
            embedded.clear();
        }
        for (id, vectors) in &embedded {
            if index.contains(*id)? {
                store.upsert(*id, vectors)?;
                written.push(*id);
            }
        }
        store.flush()?;
    }
    let remaining = (todo.count - embedded.len()) as u64;
    Ok((EmbedStep { embedded: written.len() as u64, remaining, indexed: todo.indexed as u64 }, written))
}
