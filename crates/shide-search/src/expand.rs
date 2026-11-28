//! Expansion of query words into concrete index terms.
//!
//! Tantivy's fuzzy and prefix queries score every match the same, so a typo
//! match ranks like an exact one and field boosts are lost. Instead, each
//! word is expanded against the term dictionaries into real terms (exact,
//! same-stem variants, prefix completions, typo corrections), each with a
//! weight. The query builder then scores them with BM25 like normal terms.

use std::collections::HashMap;

use tantivy::query::FuzzyTermQuery;
use tantivy::schema::Field;
use tantivy::termdict::TermDictionary;
use tantivy::{Searcher, Term};

use crate::build::{fuzzy_distance, stem};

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
/// Maximum dictionary entries scanned for one prefix.
const MAX_PREFIX_SCAN: usize = 20_000;

/// One concrete term to search for.
#[derive(Debug, Clone, PartialEq)]
pub struct Expansion {
    /// The analyzed index term.
    pub term: String,
    /// Score multiplier: one of the `W_*` weights.
    pub weight: f32,
}

/// Expands words against the term dictionaries of a searcher.
pub struct Expander<'a> {
    /// Searcher whose segments' term dictionaries are scanned.
    searcher: &'a Searcher,
}

impl<'a> Expander<'a> {
    /// Create an expander over `searcher`'s segments.
    ///
    /// Returns the expander borrowing `searcher`.
    pub fn new(searcher: &'a Searcher) -> Self {
        Self { searcher }
    }

    /// Call `f` with every term dictionary of `fields` in every segment.
    fn each_dict(&self, fields: &[Field], mut f: impl FnMut(&TermDictionary)) {
        for seg in self.searcher.segment_readers() {
            for &field in fields {
                if let Ok(inv) = seg.inverted_index(field) {
                    f(inv.terms());
                }
            }
        }
    }

    /// Total document frequency of `term` across `fields` and segments.
    ///
    /// Returns 0 when the term does not occur.
    pub fn doc_freq(&self, fields: &[Field], term: &str) -> u64 {
        let mut df = 0u64;
        self.each_dict(fields, |d| {
            if let Ok(Some(info)) = d.get(term.as_bytes()) {
                df += u64::from(info.doc_freq);
            }
        });
        df
    }

    /// Terms of `fields` starting with `prefix`, scanning at most
    /// `MAX_PREFIX_SCAN` entries per dictionary.
    ///
    /// Returns each term with its summed document frequency.
    fn prefix_terms(&self, fields: &[Field], prefix: &str) -> HashMap<String, u64> {
        let mut out: HashMap<String, u64> = HashMap::new();
        self.each_dict(fields, |d| {
            let Ok(mut stream) = d.range().ge(prefix.as_bytes()).into_stream() else { return };
            let mut scanned = 0;
            while stream.advance() && scanned < MAX_PREFIX_SCAN {
                scanned += 1;
                let key = stream.key();
                if !key.starts_with(prefix.as_bytes()) {
                    break;
                }
                if let Ok(s) = std::str::from_utf8(key) {
                    *out.entry(s.to_string()).or_default() += u64::from(stream.value().doc_freq);
                }
            }
        });
        out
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

    /// Expand one analyzed token searched in `fields`.
    ///
    /// The exact token is always included. Same-stem variants are added only
    /// when the token or its stem occurs in the index (so a typo's odd stem
    /// does not drag in unrelated words). With `is_prefix`, completions are
    /// added, most frequent first. Typo corrections are added for tokens of
    /// four or more characters. At most [`MAX_EXPANSIONS`] extra terms are
    /// kept, preferring higher weight, then higher document frequency.
    ///
    /// Returns the exact token first, then the extra expansions.
    pub fn expand(&self, fields: &[Field], token: &str, is_prefix: bool) -> Vec<Expansion> {
        let mut best: HashMap<String, (f32, u64)> = HashMap::new();
        let mut offer = |term: String, weight: f32, df: u64| {
            let e = best.entry(term).or_insert((0.0, df));
            if weight > e.0 {
                *e = (weight, df);
            }
        };

        let chars = token.chars().count();
        let token_df = self.doc_freq(fields, token);
        let stemmed = stem(token);
        if stemmed.chars().count() >= 3 && stemmed != token {
            let stem_known = token_df > 0 || self.doc_freq(fields, &stemmed) > 0;
            if stem_known {
                for (term, df) in self.prefix_terms(fields, &stemmed) {
                    if stem(&term) == stemmed {
                        offer(term, W_STEM, df);
                    }
                }
            }
        }
        if is_prefix && chars >= 2 {
            for (term, df) in self.prefix_terms(fields, token) {
                offer(term, W_PREFIX, df);
            }
        }
        let distance = fuzzy_distance(chars);
        if distance > 0 {
            let mut corrections: Vec<(String, f32, u64)> = Vec::new();
            for (term, df) in self.fuzzy_terms(fields, token, distance) {
                let d = strsim::damerau_levenshtein(&term, token);
                let w = match d {
                    0 => W_EXACT,
                    1 => W_FUZZY1,
                    _ => W_FUZZY2,
                };
                corrections.push((term.clone(), w, df));
                offer(term, w, df);
            }
            // Morphological variants of the most common corrections
            // (`invoce` → `invoice` → `invoices`).
            corrections.sort_by(|a, b| b.1.total_cmp(&a.1).then(b.2.cmp(&a.2)));
            for (corr, w, _) in corrections.into_iter().filter(|c| c.1 < W_EXACT).take(MAX_CORRECTION_STEMS) {
                let s = stem(&corr);
                if s.chars().count() < 3 {
                    continue;
                }
                for (term, df) in self.prefix_terms(fields, &s) {
                    if stem(&term) == s {
                        offer(term, w * 0.9, df);
                    }
                }
            }
        }
        best.remove(token);

        let mut extra: Vec<(String, f32, u64)> = best.into_iter().map(|(t, (w, df))| (t, w, df)).collect();
        extra.sort_by(|a, b| b.1.total_cmp(&a.1).then(b.2.cmp(&a.2)).then(a.0.cmp(&b.0)));
        extra.truncate(MAX_EXPANSIONS);

        let mut out = vec![Expansion { term: token.to_string(), weight: W_EXACT }];
        out.extend(extra.into_iter().map(|(term, weight, _)| Expansion { term, weight }));
        out
    }
}
