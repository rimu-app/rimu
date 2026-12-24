//! Which typed words the search corrected, and to what.

use std::collections::HashSet;

use crate::build::{fuzzy_fields, BuildOptions};
use crate::expand::Expander;
use crate::query::{Clause, ParsedQuery, TextField, TextTerm};
use crate::schema::{tokens, Fields};
use crate::typos::names_an_address;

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
/// analysing to exactly one token. `is_last_clause` marks a word of the last required clause (it may be
/// the word being typed). Returns the correction or `None`.
fn correct_term(f: &Fields, term: &TextTerm, is_last_clause: bool, expander: &Expander<'_>) -> Option<Correction> {
    if term.field != TextField::Any || term.phrase || names_an_address(&term.text) {
        return None;
    }
    let mut toks = tokens(&term.text);
    if toks.len() != 1 {
        return None;
    }
    let token = toks.remove(0);
    let used = expander.correction(&fuzzy_fields(f, TextField::Any), &token, is_last_clause)?;
    Some(Correction { typed: term.text.clone(), used })
}

/// The corrections made to the words of `q`.
///
/// Positive terms are visited in query order (a plain term, then each
/// alternative of an `OR` group); excluded terms, operator values and quoted
/// words never get a correction. A word is the one being typed when
/// `opts.prefix_last` and it belongs to the last required clause, exactly as
/// the query builder decides. Duplicates by `typed` keep the first. Returns
/// the corrections in query order (see [`Expander::correction`] for the rule).
pub fn corrections(f: &Fields, q: &ParsedQuery, opts: BuildOptions, expander: &Expander<'_>) -> Vec<Correction> {
    let n = q.must.len();
    let mut seen: HashSet<String> = HashSet::new();
    let mut out = Vec::new();
    for (i, clause) in q.must.iter().enumerate() {
        let is_last = opts.prefix_last && i + 1 == n;
        let terms: Vec<&TextTerm> = match clause {
            Clause::Term(t) => vec![t],
            Clause::Or(ts) => ts.iter().collect(),
        };
        for term in terms {
            if let Some(c) = correct_term(f, term, is_last, expander) {
                if seen.insert(c.typed.clone()) {
                    out.push(c);
                }
            }
        }
    }
    out
}

#[cfg(test)]
#[path = "correct_tests.rs"]
mod tests;
