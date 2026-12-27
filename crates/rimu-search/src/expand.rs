//! Expansion of query words into concrete index terms.
//!
//! Tantivy's fuzzy and prefix queries score every match the same, so a typo
//! match ranks like an exact one and field boosts are lost. Instead, each
//! word is expanded against the term dictionaries into real terms (exact,
//! same-stem variants, prefix completions, typo corrections), each with a
//! weight. The query builder then scores them with BM25 like normal terms.
//!
//! The terms are shown to the user (corrections, marked words), and a
//! dictionary also has words of messages that a search may not use: those
//! passed over, and deleted ones until their segment is merged. So a term
//! counts only when a message that may be used has it, and which of two terms
//! goes first depends on how many such messages have each.

use std::cmp::Reverse;
use std::collections::{BinaryHeap, HashMap, HashSet};

use rimu_model::DocId;
use tantivy::postings::TermInfo;
use tantivy::query::FuzzyTermQuery;
use tantivy::schema::{Field, IndexRecordOption};
use tantivy::{DocSet, InvertedIndexReader, Searcher, SegmentReader, Term, TERMINATED};

use crate::build::stem;
use crate::schema::DOC_ID_FIELD;
use crate::typos::typo_distance;

/// Weight of the word itself.
pub const W_EXACT: f32 = 1.0;
/// Weight of a morphological variant (same stem).
pub const W_STEM: f32 = 0.7;
/// Weight of a completion of the word being typed.
pub const W_PREFIX: f32 = 0.6;
/// Weight of a one-edit typo correction.
pub const W_FUZZY1: f32 = 0.45;
/// Weight of a two-edit typo correction.
pub const W_FUZZY2: f32 = 0.25;
/// Maximum expansions kept per word (besides the exact word).
pub const MAX_EXPANSIONS: usize = 24;
/// Typo corrections whose same-stem variants are also added.
const MAX_CORRECTION_STEMS: usize = 3;
/// Maximum dictionary entries scanned for one prefix to find its most
/// frequent completions.
const MAX_PREFIX_SCAN: usize = 20_000;

/// One concrete term to search for.
#[derive(Debug, Clone, PartialEq)]
pub struct Expansion {
    /// The analyzed index term.
    pub term: String,
    /// Score multiplier: one of the `W_*` weights.
    pub weight: f32,
}

/// What a word is searched as.
#[derive(Debug, Clone, PartialEq)]
pub struct Expanded {
    /// The terms searched and scored one by one, the word itself first.
    pub terms: Vec<Expansion>,
    /// The word is being typed and has more completions than are in `terms`:
    /// the rest must be matched by prefix ([`crate::prefix::PrefixQuery`]).
    pub more_completions: bool,
}

/// Terms found in the dictionaries, with their summed document frequency, which
/// also counts messages that may not be used ([`Expander::ranked`]).
struct Scan {
    /// Term → number of documents with it.
    terms: HashMap<String, u64>,
    /// Every matching term was read; false when a dictionary had more than
    /// `MAX_PREFIX_SCAN`.
    complete: bool,
}

/// A term waiting for its turn in [`Expander::ranked`]. The greatest is next.
#[derive(PartialEq, Eq, PartialOrd, Ord)]
struct Candidate<R> {
    /// What counts before the number of messages; greater is better.
    rank: R,
    /// How many messages have the term, or the most that can.
    count: u64,
    /// The term; of two alike the smaller one goes first.
    term: Reverse<String>,
    /// `count` is the most that can.
    is_estimate: bool,
}

/// Expands words against the term dictionaries of a searcher.
pub struct Expander<'a> {
    /// Searcher whose segments' term dictionaries are scanned.
    searcher: &'a Searcher,
    /// Whether each document of a segment is of a message passed over, by
    /// segment; empty when none is.
    passed_over: Vec<Vec<bool>>,
}

impl<'a> Expander<'a> {
    /// Create an expander over `searcher`'s segments.
    ///
    /// Inputs: the searcher and the messages it passes over
    /// ([`crate::SearchOptions::stale`]). A segment that does not tell which
    /// messages it has counts as passed over. Returns the expander,
    /// which borrows the searcher.
    pub fn new(searcher: &'a Searcher, stale: &HashSet<DocId>) -> Self {
        let segments = if stale.is_empty() { &[] } else { searcher.segment_readers() };
        let of_segment = |segment: &SegmentReader| {
            let messages = segment.fast_fields().u64(DOC_ID_FIELD).ok();
            let message = |doc| messages.as_ref().and_then(|messages| messages.first(doc));
            (0..segment.max_doc()).map(|doc| message(doc).is_none_or(|id| stale.contains(&id))).collect()
        };
        let passed_over = segments.iter().map(of_segment).collect();
        Self { searcher, passed_over }
    }

    /// Call `f` with the index of each of `fields` in every segment, until it
    /// returns true.
    ///
    /// Returns whether it did.
    fn any_index(
        &self,
        fields: &[Field],
        mut f: impl FnMut(usize, &SegmentReader, &InvertedIndexReader) -> bool,
    ) -> bool {
        self.searcher.segment_readers().iter().enumerate().any(|(ord, segment)| {
            fields.iter().any(|&field| segment.inverted_index(field).is_ok_and(|index| f(ord, segment, &index)))
        })
    }

    /// How many messages that may be used have a term.
    ///
    /// Inputs: the segment with its number, the index of a field in it, where
    /// that has the term, and how many are enough: no more are looked for.
    /// Returns at least that many or all there are; 0 when they cannot be read.
    fn usable(
        &self,
        ord: usize,
        segment: &SegmentReader,
        index: &InvertedIndexReader,
        term: &TermInfo,
        enough: u64,
    ) -> u64 {
        let passed_over = self.passed_over.get(ord);
        if passed_over.is_none() && !segment.has_deletes() {
            return u64::from(term.doc_freq);
        }
        let Ok(mut postings) = index.read_postings_from_terminfo(term, IndexRecordOption::Basic) else { return 0 };
        let mut count = 0;
        let mut doc = postings.doc();
        while doc != TERMINATED && count < enough {
            if !segment.is_deleted(doc) && passed_over.is_none_or(|passed_over| !passed_over[doc as usize]) {
                count += 1;
            }
            doc = postings.advance();
        }
        count
    }

    /// How many messages that may be used have `term`, summed over `fields`.
    fn count(&self, fields: &[Field], term: &str) -> u64 {
        let mut count = 0;
        self.any_index(fields, |ord, segment, index| {
            if let Ok(Some(info)) = index.terms().get(term.as_bytes()) {
                count += self.usable(ord, segment, index, &info, u64::MAX);
            }
            false
        });
        count
    }

    /// Put found terms in order: the highest rank first, then the one that
    /// more messages that may be used have, then the smaller word.
    ///
    /// Inputs: the fields, and the terms with their rank and their summed
    /// document frequency. As no term is in more usable messages than that,
    /// only those that can be next are counted. Returns the terms that such a
    /// message has, with their rank and the number of those, one by one.
    fn ranked<'b, R: Ord + 'b>(
        &'b self,
        fields: &'b [Field],
        found: impl IntoIterator<Item = (String, R, u64)>,
    ) -> impl Iterator<Item = (String, R, u64)> + 'b {
        let waiting = |(term, rank, count)| Candidate { rank, count, term: Reverse(term), is_estimate: true };
        let mut candidates: BinaryHeap<Candidate<R>> = found.into_iter().map(waiting).collect();
        std::iter::from_fn(move || loop {
            let best = candidates.pop()?;
            if !best.is_estimate {
                return Some((best.term.0, best.rank, best.count));
            }
            let count = self.count(fields, &best.term.0).min(best.count);
            if count > 0 {
                candidates.push(Candidate { count, is_estimate: false, ..best });
            }
        })
    }

    /// Whether a message that may be used has `term` in one of `fields`.
    fn occurs(&self, fields: &[Field], term: &str) -> bool {
        self.any_index(fields, |ord, segment, index| {
            index
                .terms()
                .get(term.as_bytes())
                .is_ok_and(|info| info.is_some_and(|info| self.usable(ord, segment, index, &info, 1) > 0))
        })
    }

    /// Terms of `fields` starting with `prefix`, scanning at most
    /// `MAX_PREFIX_SCAN` entries per dictionary.
    ///
    /// Returns each term with its summed document frequency, and whether
    /// these are all of them.
    fn prefix_terms(&self, fields: &[Field], prefix: &str) -> Scan {
        let mut out: HashMap<String, u64> = HashMap::new();
        let mut complete = true;
        self.any_index(fields, |_, _, index| {
            let Ok(mut stream) = index.terms().range().ge(prefix.as_bytes()).into_stream() else { return false };
            let mut scanned = 0;
            while stream.advance() {
                let key = stream.key();
                if !key.starts_with(prefix.as_bytes()) {
                    break;
                }
                if scanned == MAX_PREFIX_SCAN {
                    complete = false;
                    break;
                }
                scanned += 1;
                if let Ok(s) = std::str::from_utf8(key) {
                    *out.entry(s.to_string()).or_default() += u64::from(stream.value().doc_freq);
                }
            }
            false
        });
        Scan { terms: out, complete }
    }

    /// Whether any term of `fields` that occurs in a usable message starts
    /// with `prefix`.
    ///
    /// Returns true at the first one found.
    fn has_completion(&self, fields: &[Field], prefix: &str) -> bool {
        self.any_index(fields, |ord, segment, index| {
            let Ok(mut stream) = index.terms().range().ge(prefix.as_bytes()).into_stream() else { return false };
            while stream.advance() && stream.key().starts_with(prefix.as_bytes()) {
                if self.usable(ord, segment, index, stream.value(), 1) > 0 {
                    return true;
                }
            }
            false
        })
    }

    /// Terms of `fields` within `distance` edits of `token` (transpositions
    /// count as one edit).
    ///
    /// Returns each term with its summed document frequency.
    fn fuzzy_terms(&self, fields: &[Field], token: &str, distance: u8) -> HashMap<String, u64> {
        let mut out: HashMap<String, u64> = HashMap::new();
        for &field in fields {
            let Ok(automaton) = FuzzyTermQuery::new(Term::from_field_text(field, token), distance, true).automaton()
            else {
                continue;
            };
            for seg in self.searcher.segment_readers() {
                let Ok(inv) = seg.inverted_index(field) else { continue };
                let Ok(mut stream) = inv.terms().search(&automaton).into_stream() else { continue };
                while stream.advance() {
                    if let Ok(s) = std::str::from_utf8(stream.key()) {
                        *out.entry(s.to_string()).or_default() += u64::from(stream.value().doc_freq);
                    }
                }
            }
        }
        out
    }

    /// The indexed word the search uses in place of a mistyped `token`, if any.
    ///
    /// Rule (deterministic; words that no usable message has count as not
    /// indexed): a word is corrected only when (1) the exact
    /// token does not occur in `fields`, (2) it has no same-stem
    /// variant in use: not (stem != token && stem has >= 3 chars && stem
    /// occurs), (3) when it is the word being typed (`is_prefix`) with >= 2
    /// chars, no indexed term starts with it (a completion is not a
    /// correction), and (4) the token has typo tolerance
    /// (`typo_distance(token) > 0`, i.e. 4+ chars and no digit). Then among the indexed
    /// terms within `typo_distance` edits (the same automaton [`Expander::expand`]
    /// uses), the one with the fewest Damerau-Levenshtein edits is used, then
    /// one of the same length as the typed word (swapped or mistyped letters
    /// are likelier than a dropped or extra one: `tset` is `test`, not
    /// `set`), then the one most usable messages have, then the
    /// lexicographically smallest. The result is always among the terms
    /// actually searched by [`Expander::expand`].
    ///
    /// Inputs: the fields to look in, the analyzed token and whether it is the
    /// word being typed. Returns the index term, or `None` when the word is
    /// not corrected.
    pub fn correction(&self, fields: &[Field], token: &str, is_prefix: bool) -> Option<String> {
        let chars = token.chars().count();
        if self.occurs(fields, token) {
            return None;
        }
        let stemmed = stem(token);
        if stemmed != token && stemmed.chars().count() >= 3 && self.occurs(fields, &stemmed) {
            return None;
        }
        if is_prefix && chars >= 2 && self.has_completion(fields, token) {
            return None;
        }
        let distance = typo_distance(token);
        if distance == 0 {
            return None;
        }
        let near = self.fuzzy_terms(fields, token, distance).into_iter().map(|(term, df)| {
            let edits = strsim::damerau_levenshtein(&term, token);
            let other_length = term.chars().count() != chars;
            (term, Reverse((edits, other_length)), df)
        });
        let used = self.ranked(fields, near).next();
        used.map(|(term, _, _)| term)
    }

    /// Expand one analyzed token searched in `fields`.
    ///
    /// The exact token is always included, every other term only when a
    /// message that may be used has it in one of the fields. Same-stem variants are added only
    /// when the token or its stem occurs in the index (so a typo's odd stem
    /// does not drag in unrelated words). With `is_prefix`, completions are
    /// added, most frequent first. With `typos`, typo corrections are added for
    /// tokens of four or more characters without a digit. At most [`MAX_EXPANSIONS`] extra terms are
    /// kept, preferring higher weight, then more messages that may be used.
    ///
    /// When that leaves completions out, the last ones kept are dropped too
    /// if they are no more frequent than the first one left out: nothing
    /// tells them from the rest, so all of those are matched by prefix alike.
    ///
    /// Returns the exact token first, then the extra expansions, and whether
    /// completions were left out.
    pub fn expand(&self, fields: &[Field], token: &str, is_prefix: bool, typos: bool) -> Expanded {
        let mut best: HashMap<String, (f32, u64)> = HashMap::new();
        let mut offer = |term: String, weight: f32, df: u64| {
            let e = best.entry(term).or_insert((0.0, df));
            if weight > e.0 {
                *e = (weight, df);
            }
        };

        let chars = token.chars().count();
        let stemmed = stem(token);
        if stemmed.chars().count() >= 3 && stemmed != token {
            let stem_known = self.occurs(fields, token) || self.occurs(fields, &stemmed);
            if stem_known {
                for (term, df) in self.prefix_terms(fields, &stemmed).terms {
                    if stem(&term) == stemmed {
                        offer(term, W_STEM, df);
                    }
                }
            }
        }
        let completing = is_prefix && chars >= 2;
        let mut more_completions = false;
        if completing {
            let completions = self.prefix_terms(fields, token);
            more_completions = !completions.complete;
            for (term, df) in completions.terms {
                offer(term, W_PREFIX, df);
            }
        }
        let distance = if typos { typo_distance(token) } else { 0 };
        if distance > 0 {
            let mut corrections: Vec<(String, u32, u64)> = Vec::new();
            for (term, df) in self.fuzzy_terms(fields, token, distance) {
                let d = strsim::damerau_levenshtein(&term, token);
                let w = match d {
                    0 => W_EXACT,
                    1 => W_FUZZY1,
                    _ => W_FUZZY2,
                };
                if w < W_EXACT {
                    corrections.push((term.clone(), w.to_bits(), df));
                }
                offer(term, w, df);
            }
            // Morphological variants of the most common corrections
            // (`invoce` → `invoice` → `invoices`).
            for (corr, w, _) in self.ranked(fields, corrections).take(MAX_CORRECTION_STEMS) {
                let w = f32::from_bits(w);
                let s = stem(&corr);
                if s.chars().count() < 3 {
                    continue;
                }
                for (term, df) in self.prefix_terms(fields, &s).terms {
                    if stem(&term) == s {
                        offer(term, w * 0.9, df);
                    }
                }
            }
        }
        best.remove(token);

        // The bits of a positive number sort as the number does.
        let extra = best.into_iter().map(|(term, (weight, df))| (term, weight.to_bits(), df));
        // Best first, only as many as are kept and the first one left out.
        let mut rest = self.ranked(fields, extra).map(|(term, weight, count)| (term, f32::from_bits(weight), count));
        let mut extra: Vec<(String, f32, u64)> = rest.by_ref().take(MAX_EXPANSIONS + 1).collect();
        more_completions |=
            completing && extra.iter().skip(MAX_EXPANSIONS).cloned().chain(rest).any(|e| e.0.starts_with(token));
        if let Some(first_out) = extra.get(MAX_EXPANSIONS).filter(|e| e.1 == W_PREFIX).map(|e| e.2) {
            let keep = extra.partition_point(|e| e.1 > W_PREFIX || (e.1 == W_PREFIX && e.2 > first_out));
            extra.truncate(keep);
        }
        extra.truncate(MAX_EXPANSIONS);

        let mut terms = vec![Expansion { term: token.to_string(), weight: W_EXACT }];
        terms.extend(extra.into_iter().map(|(term, weight, _)| Expansion { term, weight }));
        Expanded { terms, more_completions }
    }
}
