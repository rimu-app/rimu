//! Background embedding of indexed messages into the vector store.
//!
//! Embedding is the slowest part of indexing, so it runs separately from
//! keyword indexing, newest messages first, and can be interrupted.

use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

use anyhow::Result;
use shide_embed::{chunks_for_message, Embedder, VectorStore};
use shide_model::DocId;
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

/// Find indexed messages without embeddings, newest first.
///
/// Returns the [`DocId`] and [`DocAddress`] of each missing message.
pub(crate) fn missing(searcher: &Searcher, store: &VectorStore) -> Result<Vec<(DocId, DocAddress)>> {
    let mut out: Vec<(i64, DocId, DocAddress)> = Vec::new();
    for (ord, seg) in searcher.segment_readers().iter().enumerate() {
        let ids = seg.fast_fields().u64(crate::schema::DOC_ID_FIELD)?;
        let dates = seg.fast_fields().i64(crate::schema::DATE_FIELD)?;
        for doc in seg.doc_ids_alive() {
            let Some(id) = ids.first(doc) else { continue };
            if store.contains(id) {
                continue;
            }
            out.push((dates.first(doc).unwrap_or(0), id, DocAddress::new(ord as u32, doc)));
        }
    }
    out.sort_unstable_by_key(|e| std::cmp::Reverse(e.0));
    Ok(out.into_iter().map(|(_, id, addr)| (id, addr)).collect())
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
/// deleting a message. Returns how many messages were embedded.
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
    let todo = missing(&searcher, store)?;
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
