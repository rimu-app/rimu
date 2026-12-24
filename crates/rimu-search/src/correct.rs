//! Which typed words the search corrected, and to what.

use std::collections::HashSet;

use crate::build::{fuzzy_fields, is_last_clause, BuildOptions};
use crate::expand::Expander;
use crate::query::{Clause, ParsedQuery, TextField, TextTerm};
use crate::schema::Fields;
use crate::tree::last_with_text;
use crate::typos::names_an_address;
use crate::words::{chunks, Chunk};

/// A typed word that matched nothing, and the indexed word searched instead.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Correction {
    /// The word exactly as typed (original case).
    pub typed: String,
    /// The index term the search used instead.
    pub used: String,
}

/// The correction of one term, if it is eligible and has one.
///
/// Eligible: plain word (no operator), not quoted, not an address or domain,
/// and exactly one word with edges once analyzed. `is_last_clause` marks a
/// word of the last required clause (it may be the word being typed). Returns the correction or `None`.
fn correct_term(f: &Fields, term: &TextTerm, is_last_clause: bool, expander: &Expander<'_>) -> Option<Correction> {
    if term.field != TextField::Any || term.phrase || names_an_address(&term.text) {
        return None;
    }
    // Text of a script without spaces is matched as written.
    let chunks = chunks(&term.text);
    let [Chunk::Word { term: token, .. }] = chunks.as_slice() else { return None };
    let used = expander.correction(&fuzzy_fields(f, TextField::Any), token, is_last_clause)?;
    Some(Correction { typed: term.text.clone(), used })
}

/// The corrections made to the words of `q`.
///
/// Positive terms are visited in query order (a plain term, then each
/// alternative of an `OR` group), those in groups last; excluded terms, operator values and quoted
/// words never get a correction. A word is the one being typed when
/// `opts.prefix_last` and it belongs to the last required clause, exactly as
/// the query builder decides. Duplicates by `typed` keep the first. Returns
/// the corrections in query order (see [`Expander::correction`] for the rule).
pub fn corrections(f: &Fields, q: &ParsedQuery, opts: BuildOptions, expander: &Expander<'_>) -> Vec<Correction> {
    let mut words: Vec<(&TextTerm, bool)> = Vec::new();
    for (i, clause) in q.must.iter().enumerate() {
        let is_last = is_last_clause(q, opts, i);
        match clause {
            Clause::Term(t) => words.push((t, is_last)),
            Clause::Or(ts) => words.extend(ts.iter().map(|t| (t, is_last))),
        }
    }
    let last = if opts.prefix_last && q.ends_in_group { last_with_text(&q.groups) } else { None };
    for (i, group) in q.groups.iter().enumerate() {
        words.extend(group.positive_terms(Some(i) == last));
    }
    let mut seen: HashSet<String> = HashSet::new();
    let mut out = Vec::new();
    for (term, is_last) in words {
        if let Some(c) = correct_term(f, term, is_last, expander) {
            if seen.insert(c.typed.clone()) {
                out.push(c);
            }
        }
    }
    out
}

#[cfg(test)]
#[path = "correct_tests.rs"]
mod tests;
