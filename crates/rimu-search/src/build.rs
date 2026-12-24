//! Translate a [`ParsedQuery`] into a Tantivy query.
//!
//! Each word is expanded (see [`crate::expand`]) into concrete terms: the
//! word itself, same-stem variants (`lunches` → `lunch`, `lunching`; English
//! only),
//! completions of the word being typed, and typo corrections. Every expansion
//! is a BM25-scored term query on the targeted fields, boosted by field and
//! by expansion weight, so exact matches outrank corrections.

use std::collections::HashMap;
use std::ops::Bound;

use rust_stemmers::{Algorithm, Stemmer};
use tantivy::query::{
    AllQuery, BooleanQuery, BoostQuery, DisjunctionMaxQuery, EmptyQuery, Occur, PhraseQuery, Query, RangeQuery,
    TermQuery, TermSetQuery,
};
use tantivy::schema::{Field, IndexRecordOption};
use tantivy::Term;

use crate::expand::{Expander, W_PREFIX};
use crate::group_query::{GroupReader, Reading};
use crate::prefix::PrefixQuery;
use crate::query::{Clause, Filters, ParsedQuery, TextField, TextTerm};
use crate::schema::Fields;
use crate::snippet::{Highlighter, PREFIX_MARK};
use crate::typos::names_an_address;
use crate::words::{chunks, Chunk};

/// Fields and boosts for exact matches of a [`TextField`].
///
/// Returns the Tantivy fields searched for `field`, each with its boost.
fn exact_fields(f: &Fields, field: TextField) -> Vec<(Field, f32)> {
    match field {
        TextField::Any => vec![
            (f.subject, 3.0),
            (f.from, 2.0),
            (f.to, 1.0),
            (f.cc, 0.8),
            (f.body, 1.0),
            (f.att_names, 1.5),
            (f.att_text, 0.6),
        ],
        TextField::Subject => vec![(f.subject, 1.0)],
        TextField::Body => vec![(f.body, 1.0)],
        TextField::From => vec![(f.from, 1.0)],
        TextField::To => vec![(f.to, 1.0), (f.cc, 1.0)],
        TextField::Cc => vec![(f.cc, 1.0)],
        TextField::Bcc => vec![(f.bcc, 1.0)],
        TextField::Attachment => vec![(f.att_names, 1.5), (f.att_text, 1.0)],
        TextField::Filename => vec![(f.att_names, 1.0)],
    }
}

/// Field used for fuzzy/prefix matching of a [`TextField`]: the catch-all for
/// `Any`, otherwise the targeted fields themselves.
///
/// Returns the fields whose term dictionaries are expanded against.
pub(crate) fn fuzzy_fields(f: &Fields, field: TextField) -> Vec<Field> {
    match field {
        TextField::Any => vec![f.all],
        TextField::Subject
        | TextField::Body
        | TextField::From
        | TextField::To
        | TextField::Cc
        | TextField::Bcc
        | TextField::Attachment
        | TextField::Filename => exact_fields(f, field).into_iter().map(|(fld, _)| fld).collect(),
    }
}

/// Allowed edit distance for a token of `chars` characters.
///
/// Returns 0 up to three characters, 1 up to seven, 2 beyond. Words with
/// digits get none ([`crate::typos::typo_distance`]).
pub fn fuzzy_distance(chars: usize) -> u8 {
    match chars {
        0..=3 => 0,
        4..=7 => 1,
        _ => 2,
    }
}

/// Stem `token` with the English stemmer.
///
/// Only English is stemmed. A word with any letter outside ASCII (Cyrillic,
/// Greek, CJK and so on) is returned as written, so it matches by exact
/// word, prefix and typo tolerance only.
///
/// Returns the stem (possibly equal to `token`).
pub fn stem(token: &str) -> String {
    if !token.is_ascii() {
        return token.to_owned();
    }
    Stemmer::create(Algorithm::English).stem(token).into_owned()
}

/// Options for query construction.
#[derive(Debug, Clone, Copy)]
pub struct BuildOptions {
    /// Treat the last word as a prefix (search-as-you-type).
    pub prefix_last: bool,
}

/// A place where matched words are shown highlighted.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum HighlightScope {
    /// The subject line.
    Subject,
    /// The sender's name and address.
    Sender,
    /// The message body.
    Body,
    /// Text extracted from attachments.
    Attachment,
    /// Attachment file names.
    AttachmentName,
}

impl HighlightScope {
    /// Every scope, for iteration in tests and callers.
    pub const ALL: [HighlightScope; 5] = [
        HighlightScope::Subject,
        HighlightScope::Sender,
        HighlightScope::Body,
        HighlightScope::Attachment,
        HighlightScope::AttachmentName,
    ];
}

/// Whether a term searched in `field` is highlighted in `scope`.
///
/// A plain word is searched everywhere, so it is highlighted everywhere; an
/// operator's word only where the operator looked (`from:anna` marks the
/// sender, never the body). Recipients are not shown highlighted anywhere. Returns true when the scope shows the term.
fn shows_in(field: TextField, scope: HighlightScope) -> bool {
    match field {
        TextField::Any => true,
        TextField::Subject => scope == HighlightScope::Subject,
        TextField::Body => scope == HighlightScope::Body,
        TextField::From => scope == HighlightScope::Sender,
        TextField::Attachment => matches!(scope, HighlightScope::Attachment | HighlightScope::AttachmentName),
        TextField::Filename => scope == HighlightScope::AttachmentName,
        TextField::To | TextField::Cc | TextField::Bcc => false,
    }
}

/// The concrete index terms a query searched for (each typed word with its
/// stems, completions and typo corrections), kept per targeted field so each
/// is highlighted only where it was looked for.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct HighlightTerms {
    /// Number of query words recorded so far (the next word's index).
    words: usize,
    /// Per targeted field: analyzed term → index of the query word it came
    /// from. A word of a script without spaces is one term here, whole.
    by_field: HashMap<TextField, HashMap<String, usize>>,
    /// Words being typed all of whose completions were searched, without
    /// listing each: targeted field, analyzed start, index of the query word.
    prefixes: Vec<(TextField, String, usize)>,
    /// Quoted phrases of two or more words, as analyzed words, with the field searched.
    phrases: Vec<(TextField, Vec<String>)>,
}

impl HighlightTerms {
    /// Create an empty set.
    ///
    /// Returns a set with no terms.
    pub fn new() -> Self {
        Self::default()
    }

    /// Reserve the index of the next query word.
    ///
    /// Returns the index to pass to [`HighlightTerms::record`].
    fn next_word(&mut self) -> usize {
        self.words += 1;
        self.words - 1
    }

    /// Record that `term` was searched in `field` for query word `word`; a
    /// term already recorded for the field keeps its first word.
    fn record(&mut self, field: TextField, term: String, word: usize) {
        self.by_field.entry(field).or_default().entry(term).or_insert(word);
    }

    /// The terms highlighted in `scope`.
    ///
    /// Returns each analyzed term with the index of the query word it came
    /// from (the lowest one when several words expand to the same term).
    pub fn for_scope(&self, scope: HighlightScope) -> HashMap<String, usize> {
        let mut out: HashMap<String, usize> = HashMap::new();
        for (field, terms) in &self.by_field {
            if !shows_in(*field, scope) {
                continue;
            }
            for (term, &word) in terms {
                let slot = out.entry(term.clone()).or_insert(word);
                *slot = (*slot).min(word);
            }
        }
        out
    }

    /// The starts of words highlighted in `scope`: every word beginning with
    /// one was searched.
    ///
    /// Returns each analyzed start with the index of its query word.
    pub fn prefixes_for_scope(&self, scope: HighlightScope) -> Vec<(String, usize)> {
        self.prefixes
            .iter()
            .filter(|(field, _, _)| shows_in(*field, scope))
            .map(|(_, start, word)| (start.clone(), *word))
            .collect()
    }

    /// The quoted phrases highlighted as a whole in `scope`.
    ///
    /// Returns each phrase as its analyzed words, in query order.
    pub fn phrases_for_scope(&self, scope: HighlightScope) -> Vec<Vec<String>> {
        self.phrases.iter().filter(|(field, _)| shows_in(*field, scope)).map(|(_, toks)| toks.clone()).collect()
    }

    /// The highlighter for `scope`: its terms, and its phrases joined into one mark.
    ///
    /// Returns a highlighter that matches nothing when the scope has no terms.
    pub fn highlighter(&self, scope: HighlightScope) -> Highlighter {
        Highlighter::from_terms(self.for_scope(scope))
            .with_prefixes(self.prefixes_for_scope(scope))
            .with_phrases(self.phrases_for_scope(scope))
    }

    /// The terms highlighted in `scope`, as a list that
    /// [`Highlighter::from_term_list`] reads back.
    ///
    /// Returns the analyzed terms in lexicographic order, a phrase as its
    /// words joined by single spaces, the start of a word followed by
    /// [`PREFIX_MARK`].
    pub fn terms(&self, scope: HighlightScope) -> Vec<String> {
        let mut out: Vec<String> = self.for_scope(scope).into_keys().collect();
        out.extend(self.phrases_for_scope(scope).into_iter().map(|toks| toks.join(" ")));
        out.extend(self.prefixes_for_scope(scope).into_iter().map(|(start, _)| format!("{start}{PREFIX_MARK}")));
        out.sort();
        out.dedup();
        out
    }
}

/// Build the query for one token (a single analyzed word).
///
/// `token` is expanded with `expander` against `field`'s dictionaries
/// (completions only when `is_prefix`, typo corrections only when `typos`); every expansion is recorded in `hl`
/// under the next query-word index. Completions past the expander's limit are
/// matched by prefix, scored below every listed term. Returns a [`DisjunctionMaxQuery`] over
/// all (field, expansion) term queries, boosted by field and weight.
fn token_query(
    f: &Fields,
    field: TextField,
    token: &str,
    is_prefix: bool,
    typos: bool,
    expander: &Expander<'_>,
    hl: &mut HighlightTerms,
) -> Box<dyn Query> {
    let word_idx = hl.next_word();
    let mut alternatives: Vec<Box<dyn Query>> = Vec::new();
    let expanded = expander.expand(&fuzzy_fields(f, field), token, is_prefix, typos);
    for exp in expanded.terms {
        for (fld, boost) in exact_fields(f, field) {
            let tq = TermQuery::new(Term::from_field_text(fld, &exp.term), IndexRecordOption::WithFreqs);
            alternatives.push(Box::new(BoostQuery::new(Box::new(tq), boost * exp.weight)));
        }
        hl.record(field, exp.term, word_idx);
    }
    if expanded.more_completions {
        for (fld, boost) in exact_fields(f, field) {
            let rest = Box::new(PrefixQuery::new(fld, token));
            alternatives.push(Box::new(BoostQuery::new(rest, boost * W_PREFIX * UNLISTED_COMPLETION)));
        }
        hl.prefixes.push((field, token.to_string(), word_idx));
    }
    // Score a word by its best (field, term) match, plus a little for the
    // others, so a variant appearing in many fields cannot outweigh an exact
    // match in the subject.
    Box::new(DisjunctionMaxQuery::with_tie_breaker(alternatives, WORD_TIE_BREAKER))
}

/// Score of a completion matched only by prefix, before its field's boost and
/// the weight of a completion. Low, because a completion worth more is among
/// the most frequent ones, which are scored as terms.
const UNLISTED_COMPLETION: f32 = 0.1;

/// Share of non-best matches added to a word's score.
const WORD_TIE_BREAKER: f32 = 0.1;

/// Build the query for terms that stand together: a quoted phrase, or a
/// word of a script without spaces. They match by position on the fields
/// that store positions (subject, body, attachment text); on the others all
/// of them must occur.
///
/// `terms` are the analyzed terms with their positions in the phrase, at
/// least one. Returns a boolean `Should` query over the targeted fields.
fn phrase_query(f: &Fields, field: TextField, terms: &[(usize, String)]) -> Box<dyn Query> {
    let mut should: Vec<(Occur, Box<dyn Query>)> = Vec::new();
    for (fld, boost) in exact_fields(f, field) {
        let positional = fld == f.subject || fld == f.body || fld == f.att_text;
        let q: Box<dyn Query> = if positional && terms.len() > 1 {
            let terms = terms.iter().map(|(at, t)| (*at, Term::from_field_text(fld, t))).collect();
            Box::new(PhraseQuery::new_with_offset(terms))
        } else {
            let all: Vec<(Occur, Box<dyn Query>)> = terms
                .iter()
                .map(|(_, t)| {
                    let tq: Box<dyn Query> =
                        Box::new(TermQuery::new(Term::from_field_text(fld, t), IndexRecordOption::WithFreqs));
                    (Occur::Must, tq)
                })
                .collect();
            Box::new(BooleanQuery::new(all))
        };
        should.push((Occur::Should, Box::new(BoostQuery::new(q, boost))));
    }
    Box::new(BooleanQuery::new(should))
}

/// Build the query for one text term.
///
/// `is_last` marks the last query word (prefix-matched); without an
/// `expander`, words match exactly (used for exclusions). A word of a script
/// without spaces is never expanded: it matches inside any longer text, so
/// completions are found anyway. Highlight terms are recorded in `hl`.
/// Returns `None` if the term has no indexable words.
pub(crate) fn term_query(
    f: &Fields,
    term: &TextTerm,
    is_last: bool,
    expander: Option<&Expander<'_>>,
    hl: &mut HighlightTerms,
) -> Option<Box<dyn Query>> {
    let chunks = chunks(&term.text);
    if chunks.is_empty() {
        return None;
    }
    if term.phrase && chunks.len() > 1 {
        for chunk in &chunks {
            record_exact(hl, term.field, chunk);
        }
        hl.phrases.push((term.field, chunks.iter().map(|chunk| chunk.text().to_string()).collect()));
        let terms: Vec<(usize, String)> = chunks.iter().flat_map(Chunk::terms).collect();
        return Some(phrase_query(f, term.field, &terms));
    }
    let expander = expander.filter(|_| !term.phrase);
    let typos = !names_an_address(&term.text);
    let n = chunks.len();
    let must: Vec<(Occur, Box<dyn Query>)> = chunks
        .iter()
        .enumerate()
        .map(|(i, chunk)| {
            let query = match (chunk, expander) {
                (Chunk::Word { term: word, .. }, Some(expander)) => {
                    token_query(f, term.field, word, is_last && i + 1 == n, typos, expander, hl)
                }
                (Chunk::Word { term: word, .. }, None) => {
                    record_exact(hl, term.field, chunk);
                    exact_word(f, term.field, word)
                }
                (Chunk::Run { terms, .. }, _) => {
                    record_exact(hl, term.field, chunk);
                    phrase_query(f, term.field, terms)
                }
            };
            (Occur::Must, query)
        })
        .collect();
    Some(Box::new(BooleanQuery::new(must)))
}

/// Record a chunk searched exactly as typed in `field` (part of a phrase, a
/// quoted word, a word of a script without spaces) as one query word.
fn record_exact(hl: &mut HighlightTerms, field: TextField, chunk: &Chunk) {
    let word = hl.next_word();
    hl.record(field, chunk.text().to_string(), word);
}

/// `word` must occur exactly in one of the field's fields.
///
/// Returns a boolean query with one `Should` clause per field.
fn exact_word(f: &Fields, field: TextField, word: &str) -> Box<dyn Query> {
    let should: Vec<(Occur, Box<dyn Query>)> = exact_fields(f, field)
        .into_iter()
        .map(|(fld, _)| {
            let tq: Box<dyn Query> =
                Box::new(TermQuery::new(Term::from_field_text(fld, word), IndexRecordOption::WithFreqs));
            (Occur::Should, tq)
        })
        .collect();
    Box::new(BooleanQuery::new(should))
}

/// Build the filter-only part (dates, attachments, sizes, accounts).
///
/// `accounts` are the distinct account values present in the index; the
/// `account:` substrings are resolved against them (case-insensitively) into
/// exact terms. Returns clauses to AND with the text query.
pub fn filter_clauses(f: &Fields, filters: &Filters, accounts: &[String]) -> Vec<(Occur, Box<dyn Query>)> {
    let mut out: Vec<(Occur, Box<dyn Query>)> = Vec::new();
    if filters.after.is_some() || filters.before.is_some() {
        let lo = filters.after.map_or(Bound::Unbounded, |v| Bound::Included(Term::from_field_i64(f.date, v)));
        let hi = filters.before.map_or(Bound::Unbounded, |v| Bound::Excluded(Term::from_field_i64(f.date, v)));
        out.push((Occur::Must, Box::new(RangeQuery::new(lo, hi))));
    }
    for &(start, end) in &filters.not_within {
        let lo = Bound::Included(Term::from_field_i64(f.date, start));
        let hi = Bound::Excluded(Term::from_field_i64(f.date, end));
        out.push((Occur::MustNot, Box::new(RangeQuery::new(lo, hi))));
    }
    if let Some(has) = filters.has_attachment {
        let tq = TermQuery::new(Term::from_field_u64(f.has_att, 1), IndexRecordOption::Basic);
        out.push((if has { Occur::Must } else { Occur::MustNot }, Box::new(tq)));
    }
    if filters.min_size.is_some() || filters.below_size.is_some() {
        let lo = filters.min_size.map_or(Bound::Unbounded, |v| Bound::Included(Term::from_field_u64(f.size, v)));
        let hi = filters.below_size.map_or(Bound::Unbounded, |v| Bound::Excluded(Term::from_field_u64(f.size, v)));
        out.push((Occur::Must, Box::new(RangeQuery::new(lo, hi))));
    }
    let keyset = |needles: &[String]| -> Box<dyn Query> {
        let terms: Vec<Term> = accounts
            .iter()
            .filter(|a| {
                let hay = a.to_lowercase();
                needles.iter().any(|n| hay.contains(n.as_str()))
            })
            .map(|a| Term::from_field_text(f.account, a))
            .collect();
        if terms.is_empty() {
            Box::new(EmptyQuery)
        } else {
            Box::new(TermSetQuery::new(terms))
        }
    };
    if !filters.accounts.is_empty() {
        out.push((Occur::Must, keyset(&filters.accounts)));
    }
    if !filters.not_accounts.is_empty() {
        out.push((Occur::MustNot, keyset(&filters.not_accounts)));
    }
    out
}

/// Wrap clauses into a boolean query; a query of only `MustNot` clauses (or
/// none) gets an `AllQuery` so it matches something.
///
/// Returns the combined query.
pub fn combine(mut clauses: Vec<(Occur, Box<dyn Query>)>) -> Box<dyn Query> {
    if !clauses.iter().any(|(o, _)| matches!(o, Occur::Must | Occur::Should)) {
        clauses.push((Occur::Must, Box::new(AllQuery)));
    }
    Box::new(BooleanQuery::new(clauses))
}

/// Build the query for one required clause.
///
/// `is_last` marks the last clause of the query (its last word is
/// prefix-matched); highlight terms are recorded in `hl`. Returns `None` if
/// the clause has no indexable words.
fn clause_query(
    f: &Fields,
    clause: &Clause,
    is_last: bool,
    expander: &Expander<'_>,
    hl: &mut HighlightTerms,
) -> Option<Box<dyn Query>> {
    match clause {
        Clause::Term(t) => term_query(f, t, is_last, Some(expander), hl),
        Clause::Or(ts) => {
            let alts: Vec<(Occur, Box<dyn Query>)> = ts
                .iter()
                .filter_map(|t| term_query(f, t, is_last, Some(expander), hl))
                .map(|q| (Occur::Should, q))
                .collect();
            (!alts.is_empty()).then(|| Box::new(BooleanQuery::new(alts)) as Box<dyn Query>)
        }
    }
}

/// Whether a term restricts the results instead of describing what they are
/// about: a word looked for in one field (`from:anna`) or a quoted phrase.
///
/// Returns false for a plain word, which a message may match by meaning.
pub(crate) fn is_restriction(term: &TextTerm) -> bool {
    term.phrase
        || match term.field {
            TextField::Any => false,
            TextField::Subject
            | TextField::Body
            | TextField::From
            | TextField::To
            | TextField::Cc
            | TextField::Bcc
            | TextField::Attachment
            | TextField::Filename => true,
        }
}

/// `Must` clauses for the text a message found by meaning must hold too:
/// words behind a field operator and quoted phrases, matched exactly as the
/// keyword query matches them.
///
/// Alternatives joined with `OR` count only when each of them is such a
/// restriction: `from:anna OR budget` is also met by a message about the
/// budget. The groups are not among them ([`crate::group_query`]). `opts` and
/// `expander` are those of [`build_lexical`]. Returns one clause per
/// restriction with indexable words.
pub fn restriction_clauses(
    f: &Fields,
    q: &ParsedQuery,
    opts: BuildOptions,
    expander: &Expander<'_>,
) -> Vec<(Occur, Box<dyn Query>)> {
    let mut ignored = HighlightTerms::new();
    q.must
        .iter()
        .enumerate()
        .filter(|(_, clause)| match clause {
            Clause::Term(t) => is_restriction(t),
            Clause::Or(ts) => ts.iter().all(is_restriction),
        })
        .filter_map(|(i, clause)| clause_query(f, clause, is_last_clause(q, opts, i), expander, &mut ignored))
        .map(|sub| (Occur::Must, sub))
        .collect()
}

/// Whether a required clause holds the last word to be found, the one that
/// may still be being typed.
///
/// Inputs: the query, the options and the clause's index in `q.must`.
/// Returns false for every clause when that word is in a group.
pub(crate) fn is_last_clause(q: &ParsedQuery, opts: BuildOptions, i: usize) -> bool {
    opts.prefix_last && !q.ends_in_group && i + 1 == q.must.len()
}

/// Build the full lexical query (text + filters) and the expanded terms to
/// highlight.
///
/// `groups` reads the query's groups and holds what the rest needs too: the
/// indexed account values (see [`filter_clauses`]), the options and the
/// expander for the current searcher. Returns `None` when the query has text
/// but none of it is indexable (for example only punctuation), meaning "no
/// lexical results", and an error when a group cannot be read.
pub(crate) fn build_lexical(
    q: &ParsedQuery,
    groups: &GroupReader<'_>,
) -> anyhow::Result<Option<(Box<dyn Query>, HighlightTerms)>> {
    let f = groups.fields;
    let mut hl = HighlightTerms::new();
    let mut clauses = Vec::new();
    for (i, clause) in q.must.iter().enumerate() {
        if let Some(sub) = clause_query(f, clause, is_last_clause(q, groups.opts, i), groups.expander, &mut hl) {
            clauses.push((Occur::Must, sub));
        }
    }
    let has_words = !clauses.is_empty();
    clauses.extend(groups.clauses(q, Reading::Words, &mut hl)?);
    // Words that are all in groups may leave alternatives without any.
    let has_groups = q.must.is_empty() && !clauses.is_empty();
    if q.has_text() && !has_words && !has_groups {
        return Ok(None);
    }
    clauses.extend(exclusion_clauses(f, q));
    clauses.extend(filter_clauses(f, &q.filters, groups.accounts));
    Ok(Some((combine(clauses), hl)))
}

/// `MustNot` clauses for the query's exclusions (exact words only).
///
/// Returns one clause per indexable excluded term.
pub fn exclusion_clauses(f: &Fields, q: &ParsedQuery) -> Vec<(Occur, Box<dyn Query>)> {
    let mut ignored = HighlightTerms::new();
    q.must_not
        .iter()
        .filter_map(|t| term_query(f, t, false, None, &mut ignored))
        .map(|sub| (Occur::MustNot, sub))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Edit distance grows with word length.
    #[test]
    fn distance_grows_with_length() {
        assert_eq!(fuzzy_distance(3), 0);
        assert_eq!(fuzzy_distance(5), 1);
        assert_eq!(fuzzy_distance(9), 2);
    }

    /// English words are stemmed; Cyrillic words are returned as written.
    #[test]
    fn stems_english_only() {
        assert_eq!(stem("invoices"), "invoic");
        assert_eq!(stem("договорами"), "договорами");
    }
}
