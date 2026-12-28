//! Query execution: lexical and semantic retrieval, allow-list filtering,
//! reciprocal-rank fusion and hit construction.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::Instant;

use anyhow::Result;
use rimu_embed::{Embedder, VectorStore};
use rimu_model::{DocId, DocSet};
use tantivy::collector::sort_key::SortByStaticFastValue;
use tantivy::collector::{Collector, Count, DocSetCollector, FilterCollector, TopDocs};
use tantivy::query::{BooleanQuery, Occur, Query, TermSetQuery};
use tantivy::schema::{Field, Value};
use tantivy::{DocAddress, Order, Searcher, TantivyDocument, Term};

use crate::build::{
    build_lexical, combine, exclusion_clauses, filter_clauses, restriction_clauses, BuildOptions, HighlightScope,
    HighlightTerms,
};
use crate::correct::{corrections, Correction};
use crate::expand::Expander;
use crate::group_query::{GroupReader, GroupSets, Reading};
use crate::index::SearchIndex;
use crate::query::ParsedQuery;
use crate::schema::{DATE_FIELD, DOC_ID_FIELD};
use crate::snippet::{leading_excerpt, Fragment, Highlighter};

/// Reciprocal-rank-fusion constant.
pub const RRF_K: f32 = 60.0;
/// Semantic candidates considered per query.
const SEMANTIC_K: usize = 200;
/// Semantic hits below `best - SEMANTIC_DROP` similarity are discarded.
const SEMANTIC_DROP: f32 = 0.08;
/// When the allowed set has at most this many messages, the vector scan is
/// restricted to it; otherwise candidates are post-filtered.
const ALLOW_LIST_MAX: usize = 200_000;
/// Keyword hits of a relevance search that are ranked with everything known
/// about them: near ties by date, and their closeness in meaning.
///
/// Independent of the offset so that the order, and with it every page, is
/// stable. The hits after them are fetched only for a page that reaches that
/// far and follow in plain keyword order, which does not depend on the page
/// either.
const LEXICAL_RELEVANCE_K: usize = 2000;
/// Snippet width in bytes.
const SNIPPET_WIDTH: usize = 220;

/// An embedder and the vector store holding its embeddings.
pub type Semantic<'a> = (&'a dyn Embedder, &'a VectorStore);

/// Which retrievers run.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum SearchMode {
    /// Keyword (typo-tolerant) results fused with semantic results (RRF).
    #[default]
    Hybrid,
    /// Keyword search only.
    Lexical,
    /// Embedding similarity only (filters and the allow-list still apply).
    Semantic,
}

/// Result order.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum SortOrder {
    /// Best match first (newest first when the query has no text).
    #[default]
    Relevance,
    /// Newest first.
    Date,
    /// Oldest first.
    DateAscending,
}

impl SortOrder {
    /// Whether a search in this order also lists messages found by meaning
    /// alone.
    ///
    /// Input: how many messages match by word. By relevance they always
    /// follow the word matches. By date they would stand between them, and
    /// the closest messages in meaning can be far from the query, so they
    /// are listed only when nothing matches by word.
    pub(crate) fn lists_meaning(self, word_matches: usize) -> bool {
        match self {
            SortOrder::Relevance => true,
            SortOrder::Date | SortOrder::DateAscending => word_matches == 0,
        }
    }
}

/// Why a hit was returned.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum MatchKind {
    /// The keyword query matched.
    Lexical,
    /// The message is semantically close to the query text.
    Semantic,
}

/// Paging, mode and order of a search.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchOptions {
    /// Which retrievers run.
    pub mode: SearchMode,
    /// Result order.
    pub sort: SortOrder,
    /// Maximum hits returned.
    pub limit: usize,
    /// Hits skipped before the first returned one.
    pub offset: usize,
    /// Messages the index holds an old text of: they are not found, neither
    /// by word nor by meaning.
    pub stale: Arc<HashSet<DocId>>,
}

impl Default for SearchOptions {
    /// Hybrid, by relevance, first 50 hits.
    fn default() -> Self {
        Self { mode: SearchMode::Hybrid, sort: SortOrder::Relevance, limit: 50, offset: 0, stale: Arc::default() }
    }
}

/// One matching message.
#[derive(Debug, Clone, PartialEq)]
pub struct Hit {
    /// Store id of the message.
    pub doc_id: DocId,
    /// Fused relevance score (higher is better; not comparable across queries).
    pub score: f32,
    /// `Date` header as Unix seconds, if known.
    pub date: Option<i64>,
    /// Excerpt of the body (or attachment text) with highlighted matches.
    pub snippet: Vec<Fragment>,
    /// Which retrievers matched this message.
    pub matched: Vec<MatchKind>,
}

impl Hit {
    /// Whether the message was found by the semantic retriever alone.
    ///
    /// Returns true when no keyword match (including typo-corrected
    /// expansions) was recorded for it, false for keyword and both-ways hits.
    pub fn is_meaning_only(&self) -> bool {
        !self.matched.contains(&MatchKind::Lexical)
    }
}

/// A page of results.
#[derive(Debug, Clone, PartialEq)]
pub struct SearchResults {
    /// Number of messages on all pages. When the keyword retriever ran, it is the
    /// number of keyword matches plus the meaning-only candidates listed (the
    /// semantic candidates are capped, so that part is an estimate); otherwise
    /// the number of candidates ranked.
    pub total: usize,
    /// The requested page.
    pub hits: Vec<Hit>,
    /// Typed words that matched nothing and the indexed word searched
    /// instead, in query order. Empty without query text or in semantic mode.
    pub corrections: Vec<Correction>,
    /// The index terms the keyword query searched for (typed words with
    /// their stems, completions and typo corrections), per place they are
    /// highlighted in. Empty when the query has no indexable text.
    pub highlight: HighlightTerms,
    /// Wall time of the search.
    pub took_ms: u64,
}

/// The highlighters a hit's excerpt is built with.
#[derive(Debug, Clone)]
struct SnippetHighlighters {
    /// Words searched in the body.
    body: Highlighter,
    /// Words searched in attachment text.
    attachment: Highlighter,
}

/// One candidate during fusion.
#[derive(Debug, Clone)]
struct Candidate {
    /// Where the message's document is.
    addr: DocAddress,
    /// Fused score.
    score: f32,
    /// Date fast-field value (`0` when unknown).
    date: i64,
    /// Retrievers that returned it.
    matched: Vec<MatchKind>,
}

/// A retrieved message: `(doc_id, address, score, date)`.
type Retrieved = (DocId, DocAddress, f32, i64);

/// Keyword scores within this ratio of the best score of a run count as the
/// same match quality; among them the newer message ranks first.
const NEAR_TIE_RATIO: f32 = 1.10;
/// Similarities within this distance of the best one of a run count as the
/// same closeness in meaning; among them the newer message ranks first.
const NEAR_TIE_SIMILARITY: f32 = 0.01;

/// How close two scores of one ranking must be to count as a near tie.
#[derive(Debug, Clone, Copy)]
enum NearTie {
    /// Keyword (BM25) scores: within [`NEAR_TIE_RATIO`] of the run's best.
    Keyword,
    /// Similarities: within [`NEAR_TIE_SIMILARITY`] of the run's best.
    Meaning,
}

impl NearTie {
    /// Whether `score` is a near tie of `best`, the best score of its run.
    ///
    /// Inputs: the run's best score and a score not above it. Returns true
    /// when they count as equally good.
    fn holds(self, best: f32, score: f32) -> bool {
        match self {
            NearTie::Keyword => best <= 0.0 || !best.is_finite() || score * NEAR_TIE_RATIO >= best,
            NearTie::Meaning => best - score <= NEAR_TIE_SIMILARITY,
        }
    }
}

/// Reorder one ranking so that, among messages that score about equally,
/// the newer one comes first.
///
/// Inputs: hits of one retriever (sorted here by score, best first) and the
/// kind of near tie. The list is cut into runs: a run starts at the best
/// remaining hit and takes every following hit that is a near tie of that
/// first score (measured from the run's best score, so a long slide of small
/// steps is not one run, and two close scores are never split by where they
/// happen to fall). Each run is sorted by date (newest first), then id. A
/// clearly better match keeps its place whatever its age.
fn prefer_recent_among_near_ties(hits: &mut [Retrieved], near: NearTie) {
    hits.sort_by(|a, b| b.2.total_cmp(&a.2));
    let mut start = 0;
    while start < hits.len() {
        let best = hits[start].2;
        let mut end = start + 1;
        while end < hits.len() && near.holds(best, hits[end].2) {
            end += 1;
        }
        hits[start..end].sort_by(|a, b| b.3.cmp(&a.3).then(b.0.cmp(&a.0)));
        start = end;
    }
}

/// The messages a search may find, whatever its query.
#[derive(Debug, Clone)]
struct Reach {
    /// The allow-list; `None` for all messages.
    allow: Option<Arc<DocSet>>,
    /// Those left out all the same ([`SearchOptions::stale`]).
    stale: Arc<HashSet<DocId>>,
}

impl Reach {
    /// Whether the search may find a message.
    fn contains(&self, id: DocId) -> bool {
        self.allow.as_ref().is_none_or(|set| set.contains(id)) && !self.stale.contains(&id)
    }

    /// Whether it may find every message.
    fn is_everything(&self) -> bool {
        self.allow.is_none() && self.stale.is_empty()
    }
}

/// Run `collector` over `q`, keeping only documents within `reach`.
///
/// Returns the collector's fruit.
fn collect<C>(searcher: &Searcher, q: &dyn Query, collector: C, reach: &Reach) -> Result<C::Fruit>
where
    C: Collector + Send + Sync,
{
    if reach.is_everything() {
        return Ok(searcher.search(q, &collector)?);
    }
    let reach = reach.clone();
    let filtered = FilterCollector::new(DOC_ID_FIELD.to_string(), move |id: u64| reach.contains(id), collector);
    Ok(searcher.search(q, &filtered)?)
}

/// Distinct values of the `account` field across all segments.
///
/// Returns them sorted, as stored (not lower-cased).
fn indexed_accounts(searcher: &Searcher, field: Field) -> Result<Vec<String>> {
    let mut out: HashSet<String> = HashSet::new();
    for seg in searcher.segment_readers() {
        let inv = seg.inverted_index(field)?;
        let mut stream = inv.terms().stream()?;
        while stream.advance() {
            if let Ok(s) = std::str::from_utf8(stream.key()) {
                out.insert(s.to_string());
            }
        }
    }
    let mut out: Vec<String> = out.into_iter().collect();
    out.sort();
    Ok(out)
}

/// The clauses a message found by meaning must hold as well: the filters, the
/// operators and quoted phrases, and what the groups ask for besides words.
///
/// Inputs: the query and the reader of its groups. Returns the clauses, or
/// an error when a state filter in a group has no set.
fn meaning_filter(pq: &ParsedQuery, groups: &GroupReader<'_>) -> Result<Vec<(Occur, Box<dyn Query>)>> {
    let mut filter = filter_clauses(groups.fields, &pq.filters, groups.accounts);
    filter.extend(restriction_clauses(groups.fields, pq, groups.opts, groups.expander));
    filter.extend(groups.clauses(pq, Reading::Meaning, &mut HighlightTerms::new())?);
    Ok(filter)
}

impl SearchIndex {
    /// Hybrid search by relevance; see [`SearchIndex::search_with`].
    ///
    /// Returns hits `offset..offset + limit`.
    pub fn search(
        &self,
        query: &ParsedQuery,
        allow: Option<&DocSet>,
        semantic: Option<Semantic<'_>>,
        limit: usize,
        offset: usize,
    ) -> Result<SearchResults> {
        let opts = SearchOptions { limit, offset, ..SearchOptions::default() };
        self.search_with(query, allow, semantic, &opts)
    }

    /// Run a search.
    ///
    /// `query` comes from [`crate::parse_query`]; its state filters are not
    /// evaluated here (and one inside a group is an error; see
    /// [`SearchIndex::search_grouped`]). `allow`, when given, is the set of messages the caller
    /// resolved from those filters: hits outside it are dropped from both the
    /// keyword and the semantic results. `semantic` enables embedding
    /// retrieval (hybrid and semantic modes). A query without text returns
    /// matching (or all allowed) messages newest first. In a date order,
    /// messages found by meaning alone are left out when any matches by word.
    /// Returns the page selected by `opts`.
    pub fn search_with(
        &self,
        query: &ParsedQuery,
        allow: Option<&DocSet>,
        semantic: Option<Semantic<'_>>,
        opts: &SearchOptions,
    ) -> Result<SearchResults> {
        self.search_inner(query, allow, semantic, opts, LEXICAL_RELEVANCE_K)
    }

    /// Run a search whose groups may hold state filters.
    ///
    /// Inputs: as for [`SearchIndex::search_with`], with `allow` for what
    /// holds for the whole query, and `groups` with the messages each filter
    /// of [`ParsedQuery::group_states`] lets through. Returns the page
    /// selected by `opts`, or an error when a filter has no set.
    pub fn search_grouped(
        &self,
        query: &ParsedQuery,
        allow: Option<&DocSet>,
        groups: &GroupSets,
        semantic: Option<Semantic<'_>>,
        opts: &SearchOptions,
    ) -> Result<SearchResults> {
        self.search_deep(query, allow, groups, semantic, opts, LEXICAL_RELEVANCE_K)
    }

    /// [`SearchIndex::search_with`] with the keyword depth of a relevance
    /// search as a parameter (`relevance_k`, at least the page end), so tests
    /// can shrink it. Returns the page selected by `opts`.
    pub(crate) fn search_inner(
        &self,
        query: &ParsedQuery,
        allow: Option<&DocSet>,
        semantic: Option<Semantic<'_>>,
        opts: &SearchOptions,
        relevance_k: usize,
    ) -> Result<SearchResults> {
        self.search_deep(query, allow, &GroupSets::default(), semantic, opts, relevance_k)
    }

    /// The search behind every other one. Inputs as for
    /// [`SearchIndex::search_grouped`] and [`SearchIndex::search_inner`].
    /// Returns the page selected by `opts`.
    fn search_deep(
        &self,
        query: &ParsedQuery,
        allow: Option<&DocSet>,
        groups: &GroupSets,
        semantic: Option<Semantic<'_>>,
        opts: &SearchOptions,
        relevance_k: usize,
    ) -> Result<SearchResults> {
        let started = Instant::now();
        let searcher = self.searcher();
        let pq = query;
        let reach = Reach { allow: allow.map(|a| Arc::new(a.clone())), stale: Arc::clone(&opts.stale) };
        let reach = &reach;
        let want = (opts.offset + opts.limit).max(1);
        let build_opts = BuildOptions { prefix_last: true };
        let accounts = if pq.names_accounts() { indexed_accounts(&searcher, self.fields.account)? } else { Vec::new() };

        // Lexical retrieval. The query is also built in semantic mode, for
        // its highlight terms.
        let mut lexical: Vec<Retrieved> = Vec::new();
        let mut lexical_total = 0usize;
        let mut lexical_ran = false;
        let expander = Expander::new(&searcher, &opts.stale);
        let groups = GroupReader {
            fields: &self.fields,
            accounts: &accounts,
            sets: groups,
            expander: &expander,
            opts: build_opts,
        };
        let built = build_lexical(pq, &groups)?;
        let highlight = built.as_ref().map(|(_, terms)| terms.clone()).unwrap_or_default();
        let highlighters = match &built {
            Some((_, terms)) => SnippetHighlighters {
                body: terms.highlighter(HighlightScope::Body),
                attachment: terms.highlighter(HighlightScope::Attachment),
            },
            None => {
                let typed = Highlighter::new(&pq.free_text(), true);
                SnippetHighlighters { body: typed.clone(), attachment: typed }
            }
        };
        if opts.mode != SearchMode::Semantic || !pq.has_text() {
            if let Some((q, _)) = &built {
                let k = match opts.sort {
                    SortOrder::Relevance if pq.has_text() => relevance_k.max(want),
                    // The first `want` of the merged list are among the first
                    // `want` of each of its two parts.
                    SortOrder::Relevance | SortOrder::Date | SortOrder::DateAscending => want,
                };
                lexical_ran = true;
                let order = match opts.sort {
                    SortOrder::Relevance if pq.has_text() => None,
                    SortOrder::Relevance | SortOrder::Date => Some(Order::Desc),
                    SortOrder::DateAscending => Some(Order::Asc),
                };
                lexical = self.top_docs(&searcher, &**q, k, order, reach)?;
                if order.is_none() {
                    let ranked = lexical.len().min(relevance_k);
                    prefer_recent_among_near_ties(&mut lexical[..ranked], NearTie::Keyword);
                }
                lexical_total = collect(&searcher, &**q, Count, reach)?;
            }
        }

        // Semantic retrieval.
        let mut semantic_hits: Vec<Retrieved> = Vec::new();
        // Without vectors there is nothing to compare the query with, so it is
        // not embedded (which would load the model for nothing).
        let semantic = semantic.filter(|(_, store)| !store.is_empty() && opts.sort.lists_meaning(lexical_total));
        if let (Some(sem), true, true) = (semantic, opts.mode != SearchMode::Lexical, pq.has_text()) {
            semantic_hits = self.semantic_candidates(&searcher, sem, pq, meaning_filter(pq, &groups)?, reach)?;
            if opts.sort == SortOrder::Relevance {
                prefer_recent_among_near_ties(&mut semantic_hits, NearTie::Meaning);
            }
        }

        // Semantic candidates beyond the keyword list may still match the
        // keyword query: they count as keyword hits.
        let mut keyword_members: HashSet<DocId> = HashSet::new();
        if let (true, Some((q, _))) = (lexical_ran, &built) {
            let known: HashSet<DocId> = lexical.iter().map(|r| r.0).collect();
            let missing: Vec<DocId> = semantic_hits.iter().map(|r| r.0).filter(|id| !known.contains(id)).collect();
            keyword_members = self.matching_among(&searcher, &**q, &missing, reach)?;
        }

        // Fuse.
        let mut fused: HashMap<DocId, Candidate> = HashMap::new();
        // Whether a keyword hit past the ranked depth is in the list depends
        // on the page, so it must not move the messages found by meaning.
        let by_meaning: HashSet<DocId> = semantic_hits.iter().map(|r| r.0).collect();
        let mut add = |list: &[Retrieved], kind: MatchKind, rrf: bool| {
            for (rank, &(id, addr, score, date)) in list.iter().enumerate() {
                let past_depth = kind == MatchKind::Lexical && rank >= relevance_k && by_meaning.contains(&id);
                let gain = match (past_depth, rrf) {
                    (true, _) => 0.0,
                    (false, true) => 1.0 / (RRF_K + rank as f32),
                    (false, false) => score,
                };
                match fused.get_mut(&id) {
                    Some(c) => {
                        c.matched.push(kind);
                        c.score += gain;
                    }
                    None => {
                        fused.insert(id, Candidate { addr, score: gain, date, matched: vec![kind] });
                    }
                }
            }
        };
        let rrf = opts.mode == SearchMode::Hybrid;
        add(&lexical, MatchKind::Lexical, rrf);
        add(&semantic_hits, MatchKind::Semantic, rrf);
        for (id, c) in fused.iter_mut() {
            if keyword_members.contains(id) && !c.matched.contains(&MatchKind::Lexical) {
                c.matched.push(MatchKind::Lexical);
            }
        }
        let mut ranked: Vec<(DocId, Candidate)> = fused.into_iter().collect();
        let meaning_only = |c: &Candidate| !c.matched.contains(&MatchKind::Lexical);
        match opts.sort {
            SortOrder::Date => ranked.sort_by_key(|c| (std::cmp::Reverse(c.1.date), std::cmp::Reverse(c.0))),
            SortOrder::DateAscending => ranked.sort_by_key(|c| (c.1.date, c.0)),
            SortOrder::Relevance if !pq.has_text() => {
                ranked.sort_by_key(|c| (std::cmp::Reverse(c.1.date), std::cmp::Reverse(c.0)))
            }
            SortOrder::Relevance => {
                // Every keyword hit before every meaning-only hit; fused order
                // (keyword rank plus meaning rank) inside each group, so a
                // message that is also close in meaning rises among the word
                // matches. Each ranking already has the newer of near-equal
                // hits first, and equal fused scores go to the newer message.
                ranked.sort_by(|a, b| {
                    meaning_only(&a.1)
                        .cmp(&meaning_only(&b.1))
                        .then(b.1.score.total_cmp(&a.1.score))
                        .then(b.1.date.cmp(&a.1.date))
                        .then(b.0.cmp(&a.0))
                })
            }
        }
        let total = if lexical_ran {
            lexical_total + ranked.iter().filter(|(_, c)| meaning_only(c)).count()
        } else {
            ranked.len()
        };
        let corrected = if pq.has_text() && opts.mode != SearchMode::Semantic {
            corrections(&self.fields, pq, build_opts, &expander)
        } else {
            Vec::new()
        };

        let hits = ranked
            .into_iter()
            .skip(opts.offset)
            .take(opts.limit)
            .map(|(id, c)| self.make_hit(&searcher, id, &c, &highlighters))
            .collect::<Result<Vec<_>>>()?;
        Ok(SearchResults {
            total,
            hits,
            corrections: corrected,
            highlight,
            took_ms: started.elapsed().as_millis() as u64,
        })
    }

    /// Top `k` allowed documents for `q`: by score, or by date in the given
    /// order (`Desc` newest first, `Asc` oldest first), equal dates by id in
    /// the same order, so that a longer list always starts with the shorter
    /// one.
    ///
    /// Returns them with their doc ids and dates.
    fn top_docs(
        &self,
        searcher: &Searcher,
        q: &dyn Query,
        k: usize,
        by_date: Option<Order>,
        reach: &Reach,
    ) -> Result<Vec<Retrieved>> {
        let addrs: Vec<(f32, DocAddress)> = match by_date {
            Some(order) => {
                let by_date = (SortByStaticFastValue::<i64>::for_field(DATE_FIELD), order);
                let by_id = (SortByStaticFastValue::<u64>::for_field(DOC_ID_FIELD), order);
                collect(searcher, q, TopDocs::with_limit(k).order_by((by_date, by_id)), reach)?
                    .into_iter()
                    .map(|(_, a)| (0.0, a))
                    .collect()
            }
            None => collect(searcher, q, TopDocs::with_limit(k).order_by_score(), reach)?,
        };
        self.with_ids(searcher, addrs)
    }

    /// Which of some messages match `q` and are within `reach`.
    ///
    /// Returns their ids.
    fn matching_among(
        &self,
        searcher: &Searcher,
        q: &dyn Query,
        ids: &[DocId],
        reach: &Reach,
    ) -> Result<HashSet<DocId>> {
        if ids.is_empty() {
            return Ok(HashSet::new());
        }
        let terms: Vec<Term> = ids.iter().map(|&id| Term::from_field_u64(self.fields.doc_id, id)).collect();
        let check = BooleanQuery::new(vec![
            (Occur::Must, q.box_clone()),
            (Occur::Must, Box::new(TermSetQuery::new(terms)) as Box<dyn Query>),
        ]);
        let addrs = collect(searcher, &check, DocSetCollector, reach)?;
        let addrs = addrs.into_iter().map(|a| (0.0, a)).collect();
        Ok(self.with_ids(searcher, addrs)?.into_iter().map(|r| r.0).collect())
    }

    /// Attach the `doc_id` and `date` fast-field values to scored addresses.
    ///
    /// Returns one [`Retrieved`] per input, in order.
    fn with_ids(&self, searcher: &Searcher, addrs: Vec<(f32, DocAddress)>) -> Result<Vec<Retrieved>> {
        let mut cols = HashMap::new();
        let mut out = Vec::with_capacity(addrs.len());
        for (score, addr) in addrs {
            let entry = match cols.entry(addr.segment_ord) {
                std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
                std::collections::hash_map::Entry::Vacant(v) => {
                    let seg = searcher.segment_reader(addr.segment_ord);
                    v.insert((seg.fast_fields().u64(DOC_ID_FIELD)?, seg.fast_fields().i64(DATE_FIELD)?))
                }
            };
            let id = entry.0.first(addr.doc_id).unwrap_or(0);
            let date = entry.1.first(addr.doc_id).unwrap_or(0);
            out.push((id, addr, score, date));
        }
        Ok(out)
    }

    /// Semantic candidates that satisfy the query's filters, exclusions and
    /// the allow-list.
    ///
    /// `filter` holds the clauses every result must satisfy (dates,
    /// attachments, sizes, accounts, field operators, quoted phrases and
    /// groups). The vector scan is restricted to the allowed messages when
    /// their number is at most `ALLOW_LIST_MAX`; otherwise the top candidates are
    /// post-filtered. Returns them in decreasing similarity.
    fn semantic_candidates(
        &self,
        searcher: &Searcher,
        (embedder, store): Semantic<'_>,
        pq: &ParsedQuery,
        mut filter: Vec<(Occur, Box<dyn Query>)>,
        reach: &Reach,
    ) -> Result<Vec<Retrieved>> {
        let qv = embedder.embed_query(&pq.free_text())?;
        let narrowed = !filter.is_empty();
        filter.extend(exclusion_clauses(&self.fields, pq));
        let filter_q = combine(filter);

        let scan_allow: Option<HashSet<DocId>> = if narrowed {
            if collect(searcher, &*filter_q, Count, reach)? <= ALLOW_LIST_MAX {
                let addrs = collect(searcher, &*filter_q, DocSetCollector, reach)?;
                let addrs = addrs.into_iter().map(|a| (0.0, a)).collect();
                Some(self.with_ids(searcher, addrs)?.into_iter().map(|t| t.0).collect())
            } else {
                None
            }
        } else {
            reach.allow.as_ref().filter(|set| set.len() <= ALLOW_LIST_MAX).map(|set| set.iter().collect())
        };
        let raw = store.search(&qv, SEMANTIC_K, scan_allow.as_ref());
        let Some(best) = raw.first().map(|r| r.1) else { return Ok(Vec::new()) };
        let raw: Vec<(DocId, f32)> = raw.into_iter().filter(|r| r.1 >= best - SEMANTIC_DROP).collect();

        // Resolve to indexed messages that pass the filter and the allow-list
        // (also drops vectors of deleted messages).
        let ids: Vec<Term> = raw.iter().map(|(id, _)| Term::from_field_u64(self.fields.doc_id, *id)).collect();
        let check = BooleanQuery::new(vec![
            (Occur::Must, Box::new(TermSetQuery::new(ids)) as Box<dyn Query>),
            (Occur::Must, filter_q),
        ]);
        let addrs = collect(searcher, &check, DocSetCollector, reach)?;
        let mut live: HashMap<DocId, (DocAddress, i64)> = HashMap::new();
        for (id, addr, _, date) in self.with_ids(searcher, addrs.into_iter().map(|a| (0.0, a)).collect())? {
            live.insert(id, (addr, date));
        }
        Ok(raw.into_iter().filter_map(|(id, sim)| live.get(&id).map(|&(addr, date)| (id, addr, sim, date))).collect())
    }

    /// Build the [`Hit`] for message `id` from its fused candidate `c`,
    /// highlighting with `hl`.
    ///
    /// Returns the hit with a snippet from the body, else the attachment
    /// text, else the start of the body.
    fn make_hit(&self, searcher: &Searcher, id: DocId, c: &Candidate, hl: &SnippetHighlighters) -> Result<Hit> {
        let f = &self.fields;
        let doc: TantivyDocument = searcher.doc(c.addr)?;
        let get = |field| doc.get_first(field).and_then(|v| v.as_str()).unwrap_or_default().to_string();
        let body = get(f.body);
        let from_body = if hl.body.is_empty() { None } else { hl.body.snippet(&body, SNIPPET_WIDTH) };
        let snippet = from_body
            .or_else(|| {
                if hl.attachment.is_empty() {
                    None
                } else {
                    hl.attachment.snippet(&get(f.att_text), SNIPPET_WIDTH)
                }
            })
            .unwrap_or_else(|| leading_excerpt(&body, SNIPPET_WIDTH));
        let date = Some(c.date).filter(|&d| d != 0);
        Ok(Hit { doc_id: id, score: c.score, date, snippet, matched: c.matched.clone() })
    }
}

#[path = "search_among.rs"]
mod among;

#[cfg(test)]
#[path = "search_k_tests.rs"]
mod k_tests;
