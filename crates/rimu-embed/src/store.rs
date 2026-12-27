//! Crash-safe on-disk vector store with int8 quantization and brute-force search.
//!
//! Layout: a single log file `vectors.seg` = header + records.
//! Header: magic `SHVEC\0\0\x01`, `dim: u32`, `model_len: u32`, model id bytes.
//! Record: `tag: u8` (1 upsert, 2 remove), `doc: u64`, `n: u32` chunks, then
//! `n * (scale: f32, dim * i8)`, then a 4-byte blake3 checksum of the record.
//! All integers are little-endian. On open the log is replayed; the first
//! torn/corrupt record ends replay and the tail is truncated, so a crash during
//! an append never damages earlier data. Compaction writes `vectors.seg.tmp`,
//! fsyncs and renames it over the log (atomic); a leftover temp is deleted on open.
//!
//! Everything is held in RAM (int8 data ~ 1 byte/dim): at 1M x 384 that is
//! ~390 MB, and a RAM scan beats page-fault-driven mmap access for brute force
//! while keeping the code simple and the log the only source of truth.

use std::collections::{BinaryHeap, HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use anyhow::{bail, Context};
use rayon::prelude::*;
use rimu_model::DocId;

/// File magic and format version.
const MAGIC: &[u8; 8] = b"SHVEC\0\0\x01";
/// Log file name inside the store directory.
const SEG_NAME: &str = "vectors.seg";
/// Temp file used for compaction and resets.
const TMP_NAME: &str = "vectors.seg.tmp";
/// Record tag: insert or replace a doc.
const TAG_UPSERT: u8 = 1;
/// Record tag: delete a doc.
const TAG_REMOVE: u8 = 2;
/// Sanity cap on chunks per doc when decoding.
const MAX_CHUNKS: usize = 4096;
/// Checksum length in bytes.
const CRC_LEN: usize = 4;
/// Compact when dead chunks exceed this percentage of all chunks.
const COMPACT_DEAD_PCT: usize = 20;
/// Docs scored per rayon task.
const SCAN_BLOCK: usize = 4096;

/// One doc's slot in the flat chunk arrays.
#[derive(Debug, Clone, Copy)]
struct Entry {
    /// Document id.
    doc: DocId,
    /// Index of its first chunk.
    start: usize,
    /// Number of chunks.
    count: usize,
    /// False once superseded or removed (awaiting compaction).
    alive: bool,
}

/// A scored candidate ordered so a `BinaryHeap` keeps the *lowest* score on top.
#[derive(Debug, Clone, Copy)]
struct Cand {
    /// Similarity.
    score: f32,
    /// Document id.
    doc: DocId,
}

impl PartialEq for Cand {
    /// Equality by score then doc (total order on floats).
    fn eq(&self, o: &Self) -> bool {
        self.cmp(o).is_eq()
    }
}
impl Eq for Cand {}
impl PartialOrd for Cand {
    /// Delegates to [`Ord::cmp`].
    fn partial_cmp(&self, o: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(o))
    }
}
impl Ord for Cand {
    /// Reverse score order (min-heap behaviour), ties broken by doc id.
    fn cmp(&self, o: &Self) -> std::cmp::Ordering {
        o.score.total_cmp(&self.score).then_with(|| o.doc.cmp(&self.doc))
    }
}

/// On-disk vector store keyed by [`DocId`]; a doc's score is the max over its chunks.
pub struct VectorStore {
    /// Directory holding the log.
    dir: PathBuf,
    /// Model id the vectors belong to.
    model_id: String,
    /// Vector dimension.
    dim: usize,
    /// Flat int8 chunk data, `dim` bytes per chunk.
    data: Vec<i8>,
    /// Per-chunk dequantization scale.
    scales: Vec<f32>,
    /// Doc slots in append order.
    entries: Vec<Entry>,
    /// Doc id to its live entry index.
    index: HashMap<DocId, usize>,
    /// Docs whose vectors were made from a text they no longer have; in
    /// memory only (see [`VectorStore::set_stale`]).
    stale: HashSet<DocId>,
    /// Chunks belonging to dead entries.
    dead_chunks: usize,
    /// Encoded records not yet written to disk; a flush that fails keeps them.
    pending: Vec<u8>,
    /// Length of the log up to its last complete flush.
    written: u64,
}

/// Normalize `v` and quantize to int8 with a per-vector scale.
///
/// Input: a float vector. Returns `(scale, quantized)` where value ~ q * scale.
fn quantize(v: &[f32]) -> (f32, Vec<i8>) {
    let norm = v.iter().map(|x| x * x).sum::<f32>().sqrt();
    let inv = if norm > 0.0 { 1.0 / norm } else { 0.0 };
    let max = v.iter().fold(0.0f32, |m, x| m.max((x * inv).abs()));
    if max == 0.0 {
        return (0.0, vec![0; v.len()]);
    }
    let scale = max / 127.0;
    let q = v.iter().map(|x| ((x * inv) / scale).round().clamp(-127.0, 127.0) as i8).collect();
    (scale, q)
}

/// Integer dot product of two int8 slices of equal length.
fn dot_i8(a: &[i8], b: &[i8]) -> i32 {
    a.iter().zip(b).map(|(&x, &y)| i32::from(x) * i32::from(y)).sum()
}

/// First four bytes of the blake3 hash of `bytes`.
fn crc(bytes: &[u8]) -> [u8; CRC_LEN] {
    let h = blake3::hash(bytes);
    [h.as_bytes()[0], h.as_bytes()[1], h.as_bytes()[2], h.as_bytes()[3]]
}

/// Encode the file header for `(model_id, dim)`.
fn encode_header(model_id: &str, dim: usize) -> Vec<u8> {
    let mut h = Vec::with_capacity(16 + model_id.len());
    h.extend_from_slice(MAGIC);
    h.extend_from_slice(&(dim as u32).to_le_bytes());
    h.extend_from_slice(&(model_id.len() as u32).to_le_bytes());
    h.extend_from_slice(model_id.as_bytes());
    h
}

/// Append one encoded record (with checksum) to `out`.
///
/// Inputs: tag, doc id, and quantized chunks as `(scale, bytes)`.
fn encode_record(out: &mut Vec<u8>, tag: u8, doc: DocId, chunks: &[(f32, &[i8])]) {
    let begin = out.len();
    out.push(tag);
    out.extend_from_slice(&doc.to_le_bytes());
    out.extend_from_slice(&(chunks.len() as u32).to_le_bytes());
    for (scale, q) in chunks {
        out.extend_from_slice(&scale.to_le_bytes());
        out.extend(q.iter().map(|&b| b as u8));
    }
    let c = crc(&out[begin..]);
    out.extend_from_slice(&c);
}

/// Fsync a directory so a rename is durable (best effort on non-Unix).
fn sync_dir(dir: &Path) {
    if let Ok(f) = File::open(dir) {
        let _ = f.sync_all();
    }
}

impl VectorStore {
    /// Open or create the store at `dir` for `(model_id, dim)`.
    ///
    /// A different stored model id or dimension, or an unreadable header,
    /// discards old data and starts empty. A torn tail is truncated and a stale
    /// temp file removed. Returns the loaded store.
    pub fn open(dir: &Path, model_id: &str, dim: usize) -> anyhow::Result<Self> {
        if dim == 0 {
            bail!("dim must be positive");
        }
        fs::create_dir_all(dir).with_context(|| format!("creating {}", dir.display()))?;
        let _ = fs::remove_file(dir.join(TMP_NAME));
        let mut s = Self {
            dir: dir.to_path_buf(),
            model_id: model_id.to_string(),
            dim,
            data: Vec::new(),
            scales: Vec::new(),
            entries: Vec::new(),
            index: HashMap::new(),
            stale: HashSet::new(),
            dead_chunks: 0,
            pending: Vec::new(),
            written: 0,
        };
        let path = dir.join(SEG_NAME);
        let header = encode_header(model_id, dim);
        // Only a missing file means "empty": any other read error must not
        // cause the existing vectors to be overwritten.
        let bytes = match fs::read(&path) {
            Ok(b) => b,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Vec::new(),
            Err(e) => return Err(e).with_context(|| format!("reading {}", path.display())),
        };
        if bytes.len() < header.len() || bytes[..header.len()] != header[..] {
            s.write_fresh()?;
            return Ok(s);
        }
        let valid = s.replay(&bytes, header.len());
        if valid < bytes.len() {
            let f = OpenOptions::new().write(true).open(&path)?;
            f.set_len(valid as u64)?;
            f.sync_all()?;
        }
        s.written = valid as u64;
        Ok(s)
    }

    /// Replay records from `bytes[from..]`; returns the length of the valid prefix.
    fn replay(&mut self, bytes: &[u8], from: usize) -> usize {
        let mut pos = from;
        let chunk_len = 4 + self.dim;
        while pos + 13 <= bytes.len() {
            let tag = bytes[pos];
            let doc = u64::from_le_bytes(bytes[pos + 1..pos + 9].try_into().unwrap());
            let n = u32::from_le_bytes(bytes[pos + 9..pos + 13].try_into().unwrap()) as usize;
            if (tag != TAG_UPSERT && tag != TAG_REMOVE) || n > MAX_CHUNKS {
                break;
            }
            let body_end = pos + 13 + n * chunk_len;
            if body_end + CRC_LEN > bytes.len() || crc(&bytes[pos..body_end]) != bytes[body_end..body_end + CRC_LEN] {
                break;
            }
            if tag == TAG_UPSERT {
                let mut chunks = Vec::with_capacity(n);
                for c in 0..n {
                    let o = pos + 13 + c * chunk_len;
                    let scale = f32::from_le_bytes(bytes[o..o + 4].try_into().unwrap());
                    let q: Vec<i8> = bytes[o + 4..o + chunk_len].iter().map(|&b| b as i8).collect();
                    chunks.push((scale, q));
                }
                self.apply_upsert(doc, chunks);
            } else {
                self.apply_remove(doc);
            }
            pos = body_end + CRC_LEN;
        }
        pos
    }

    /// Atomically write a header-only log (temp + rename), discarding old data.
    fn write_fresh(&mut self) -> anyhow::Result<()> {
        self.write_snapshot(false)
    }

    /// Write header (+ all live records when `with_data`) to the temp file,
    /// fsync, and rename it over the log. Clears `pending`.
    fn write_snapshot(&mut self, with_data: bool) -> anyhow::Result<()> {
        let tmp = self.dir.join(TMP_NAME);
        let mut buf = encode_header(&self.model_id, self.dim);
        if with_data {
            for e in self.entries.iter().filter(|e| e.alive) {
                let chunks: Vec<(f32, &[i8])> = (e.start..e.start + e.count)
                    .map(|c| (self.scales[c], &self.data[c * self.dim..(c + 1) * self.dim]))
                    .collect();
                encode_record(&mut buf, TAG_UPSERT, e.doc, &chunks);
            }
        }
        {
            let mut f = File::create(&tmp)?;
            f.write_all(&buf)?;
            f.sync_all()?;
        }
        fs::rename(&tmp, self.dir.join(SEG_NAME))?;
        sync_dir(&self.dir);
        self.written = buf.len() as u64;
        self.pending.clear();
        if with_data {
            self.compact_memory();
        }
        Ok(())
    }

    /// Drop dead entries and their chunk data from RAM.
    fn compact_memory(&mut self) {
        let mut data = Vec::with_capacity(self.data.len());
        let mut scales = Vec::with_capacity(self.scales.len());
        let mut entries = Vec::with_capacity(self.index.len());
        let mut index = HashMap::with_capacity(self.index.len());
        for e in self.entries.iter().filter(|e| e.alive) {
            let start = scales.len();
            data.extend_from_slice(&self.data[e.start * self.dim..(e.start + e.count) * self.dim]);
            scales.extend_from_slice(&self.scales[e.start..e.start + e.count]);
            index.insert(e.doc, entries.len());
            entries.push(Entry { doc: e.doc, start, count: e.count, alive: true });
        }
        self.data = data;
        self.scales = scales;
        self.entries = entries;
        self.index = index;
        self.dead_chunks = 0;
    }

    /// Insert/replace `doc` in RAM, marking any previous entry dead.
    fn apply_upsert(&mut self, doc: DocId, chunks: Vec<(f32, Vec<i8>)>) {
        self.apply_remove(doc);
        let start = self.scales.len();
        let count = chunks.len();
        for (scale, q) in chunks {
            self.scales.push(scale);
            self.data.extend_from_slice(&q);
        }
        self.index.insert(doc, self.entries.len());
        self.entries.push(Entry { doc, start, count, alive: true });
    }

    /// Mark `doc` dead in RAM if present.
    fn apply_remove(&mut self, doc: DocId) {
        self.stale.remove(&doc);
        if let Some(i) = self.index.remove(&doc) {
            self.entries[i].alive = false;
            self.dead_chunks += self.entries[i].count;
        }
    }

    /// Say which docs have vectors of a text they no longer have.
    ///
    /// Input: their ids, which replace those given before. Searches pass
    /// over them and [`VectorStore::is_current`] is false for them, until
    /// they are removed or replaced.
    pub fn set_stale(&mut self, docs: impl IntoIterator<Item = DocId>) {
        self.stale = docs.into_iter().filter(|doc| self.index.contains_key(doc)).collect();
    }

    /// Whether `doc` has vectors that were made from the text it has now.
    pub fn is_current(&self, doc: DocId) -> bool {
        self.contains(doc) && !self.stale.contains(&doc)
    }

    /// Whether `doc` has vectors stored, stale ones included.
    pub fn contains(&self, doc: DocId) -> bool {
        self.index.contains_key(&doc)
    }

    /// The ids of the docs stored, in no set order.
    pub fn doc_ids(&self) -> impl Iterator<Item = DocId> + '_ {
        self.index.keys().copied()
    }

    /// Number of docs stored.
    pub fn len(&self) -> usize {
        self.index.len()
    }

    /// Whether the store holds no docs.
    pub fn is_empty(&self) -> bool {
        self.index.is_empty()
    }

    /// Insert or replace `doc` with one or more chunk vectors (normalized and
    /// quantized internally). Errors on empty input or a wrong dimension.
    /// Durable only after [`VectorStore::flush`].
    pub fn upsert(&mut self, doc: DocId, vectors: &[Vec<f32>]) -> anyhow::Result<()> {
        if vectors.is_empty() || vectors.len() > MAX_CHUNKS {
            bail!("a doc needs 1..={MAX_CHUNKS} vectors, got {}", vectors.len());
        }
        if let Some(v) = vectors.iter().find(|v| v.len() != self.dim) {
            bail!("vector dim {} != store dim {}", v.len(), self.dim);
        }
        let chunks: Vec<(f32, Vec<i8>)> = vectors.iter().map(|v| quantize(v)).collect();
        let refs: Vec<(f32, &[i8])> = chunks.iter().map(|(s, q)| (*s, q.as_slice())).collect();
        encode_record(&mut self.pending, TAG_UPSERT, doc, &refs);
        self.apply_upsert(doc, chunks);
        Ok(())
    }

    /// Remove `doc` if present (no-op otherwise). Durable after flush.
    pub fn remove(&mut self, doc: DocId) -> anyhow::Result<()> {
        if self.index.contains_key(&doc) {
            encode_record(&mut self.pending, TAG_REMOVE, doc, &[]);
            self.apply_remove(doc);
        }
        Ok(())
    }

    /// Top-`k` docs by max cosine similarity to `query`, best first, optionally
    /// restricted to `allow`, without stale docs. A wrong-length query returns nothing.
    pub fn search(&self, query: &[f32], k: usize, allow: Option<&HashSet<DocId>>) -> Vec<(DocId, f32)> {
        if k == 0 || query.len() != self.dim || self.index.is_empty() {
            return Vec::new();
        }
        let (qs, qq) = quantize(query);
        if qs == 0.0 {
            return Vec::new();
        }
        let score_entry = |e: &Entry| -> Cand {
            let best = (e.start..e.start + e.count)
                .map(|c| dot_i8(&qq, &self.data[c * self.dim..(c + 1) * self.dim]) as f32 * self.scales[c])
                .fold(f32::NEG_INFINITY, f32::max);
            Cand { score: best * qs, doc: e.doc }
        };
        let is_searched = |doc: &DocId| self.stale.is_empty() || !self.stale.contains(doc);
        let merge = |mut a: BinaryHeap<Cand>, b: BinaryHeap<Cand>| {
            for c in b {
                push_top(&mut a, c, k);
            }
            a
        };
        let heap = match allow {
            Some(set) => {
                let ids: Vec<&Entry> = set
                    .iter()
                    .filter(|d| is_searched(d))
                    .filter_map(|d| self.index.get(d))
                    .map(|&i| &self.entries[i])
                    .collect();
                ids.par_chunks(SCAN_BLOCK)
                    .map(|blk| {
                        let mut h = BinaryHeap::new();
                        blk.iter().for_each(|e| push_top(&mut h, score_entry(e), k));
                        h
                    })
                    .reduce(BinaryHeap::new, merge)
            }
            None => self
                .entries
                .par_chunks(SCAN_BLOCK)
                .map(|blk| {
                    let mut h = BinaryHeap::new();
                    blk.iter()
                        .filter(|e| e.alive && is_searched(&e.doc))
                        .for_each(|e| push_top(&mut h, score_entry(e), k));
                    h
                })
                .reduce(BinaryHeap::new, merge),
        };
        let mut v: Vec<Cand> = heap.into_vec();
        v.sort_by(|a, b| b.score.total_cmp(&a.score).then(a.doc.cmp(&b.doc)));
        v.into_iter().map(|c| (c.doc, c.score)).collect()
    }

    /// Persist pending changes durably.
    ///
    /// Compacts (atomic temp-file rewrite) when dead chunks exceed 20% of all
    /// chunks; otherwise appends pending records and fsyncs. A crash mid-append
    /// leaves a torn tail that the next open discards. After an error the
    /// changes are still pending: the next call writes all of them, over
    /// whatever part this one wrote.
    pub fn flush(&mut self) -> anyhow::Result<()> {
        let total = self.scales.len();
        if total > 0 && self.dead_chunks * 100 > total * COMPACT_DEAD_PCT {
            return self.write_snapshot(true);
        }
        if self.pending.is_empty() {
            return Ok(());
        }
        let mut f = OpenOptions::new().append(true).open(self.dir.join(SEG_NAME))?;
        if f.metadata()?.len() > self.written {
            // Part of a flush that failed: a reader would stop there.
            f.set_len(self.written)?;
        }
        f.write_all(&self.pending)?;
        f.sync_data()?;
        self.written += self.pending.len() as u64;
        self.pending.clear();
        Ok(())
    }
}

/// Keep `h` as the best `k` candidates (min-heap on score).
fn push_top(h: &mut BinaryHeap<Cand>, c: Cand, k: usize) {
    if h.len() < k {
        h.push(c);
    } else if let Some(top) = h.peek() {
        if c < *top {
            h.pop();
            h.push(c);
        }
    }
}
