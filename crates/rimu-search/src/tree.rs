//! What a group in parentheses means, as a tree.
//!
//! Most queries are a list of things that must all hold, which
//! [`crate::query::ParsedQuery`] keeps in lists of their own. A group that
//! joins filters or other groups with `OR`, or excludes several things
//! together, needs a [`Node`]. Exclusions are carried down to the terms while
//! the tree is built (`-(a b)` is "without a, or without b"), so a tree has
//! no node for "not".

use crate::dates::DayClock;
use crate::lexer::{chains, Item, Token};
use crate::query::{read_term, Filters, StateFilter, Term, TextTerm};

/// A part of a query with groups.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Node {
    /// Every one of these must hold.
    All(Vec<Node>),
    /// At least one of these must hold.
    Any(Vec<Node>),
    /// A word or phrase that must occur, or with `excluded` must not.
    Text {
        /// The word or phrase.
        term: TextTerm,
        /// It must not occur.
        excluded: bool,
    },
    /// Restrictions on what never changes in a message.
    Filter(Filters),
    /// A restriction on where a message is or how it is marked.
    State(StateFilter),
}

impl Node {
    /// The words and phrases that must occur, in query order.
    ///
    /// Input: whether the query's last word is in this part and may still be
    /// being typed. Returns each term with whether it is that word (every
    /// alternative at the end is).
    pub fn positive_terms(&self, is_last: bool) -> Vec<(&TextTerm, bool)> {
        match self {
            Node::All(parts) => {
                let last = last_with_text(parts);
                let terms = parts.iter().enumerate();
                terms.flat_map(|(i, part)| part.positive_terms(is_last && Some(i) == last)).collect()
            }
            Node::Any(parts) => parts.iter().flat_map(|part| part.positive_terms(is_last)).collect(),
            Node::Text { term, excluded: false } => vec![(term, is_last)],
            Node::Text { excluded: true, .. } | Node::Filter(_) | Node::State(_) => Vec::new(),
        }
    }

    /// Whether a word or phrase in it must occur.
    pub fn has_text(&self) -> bool {
        !self.positive_terms(false).is_empty()
    }

    /// The parts of the tree without parts of their own, in query order.
    pub fn leaves(&self) -> Vec<&Node> {
        match self {
            Node::All(parts) | Node::Any(parts) => parts.iter().flat_map(Node::leaves).collect(),
            Node::Text { .. } | Node::Filter(_) | Node::State(_) => vec![self],
        }
    }
}

/// The last of several parts that has a word to be found.
///
/// Returns its index, or `None` when none has one.
pub(crate) fn last_with_text(parts: &[Node]) -> Option<usize> {
    parts.iter().rposition(Node::has_text)
}

/// Build the tree of a list of alternatives, or of their exclusion.
///
/// Inputs: the alternatives, whether to exclude them and the clock for
/// relative dates. Returns `None` when there is nothing to search for in
/// any of them (`""`).
pub(crate) fn alternatives(chain: Vec<Item>, negated: bool, clock: DayClock) -> Option<Node> {
    let parts = chain.into_iter().filter_map(|item| part(item, negated, clock)).collect();
    // Without any of them is without each of them.
    if negated {
        all(parts)
    } else {
        any(parts)
    }
}

/// Build the tree of one part of a query. Inputs and result as for
/// [`alternatives`].
fn part(item: Item, negated: bool, clock: DayClock) -> Option<Node> {
    match item {
        Item::Token(token) => leaf(Token { negated: token.negated != negated, ..token }, clock),
        Item::Group { negated: excluded, items } => {
            let negated = negated != excluded;
            let parts = chains(items).into_iter().filter_map(|chain| alternatives(chain, negated, clock)).collect();
            // Without all of them together is without at least one of them.
            if negated {
                any(parts)
            } else {
                all(parts)
            }
        }
    }
}

/// The node of a single term; `None` for an empty one.
fn leaf(token: Token, clock: DayClock) -> Option<Node> {
    let excluded = token.negated;
    Some(match read_term(&token, clock)? {
        Term::Text(term) => Node::Text { term, excluded },
        Term::Filter(filters) => Node::Filter(filters),
        Term::State(state) => Node::State(state),
    })
}

/// Join parts that must all hold.
///
/// Filters next to each other become one, as in a query without groups: of
/// two `after:` the last counts, of several `account:` any. Returns the
/// part itself when it is the only one, `None` without any.
fn all(parts: Vec<Node>) -> Option<Node> {
    let mut out: Vec<Node> = Vec::new();
    for part in parts {
        let nested = match part {
            Node::All(nested) => nested,
            Node::Any(_) | Node::Text { .. } | Node::Filter(_) | Node::State(_) => vec![part],
        };
        for part in nested {
            let known = out.iter_mut().find_map(|node| match node {
                Node::Filter(filters) => Some(filters),
                Node::All(_) | Node::Any(_) | Node::Text { .. } | Node::State(_) => None,
            });
            match (part, known) {
                (Node::Filter(filters), Some(known)) => known.add(filters),
                (part, _) => out.push(part),
            }
        }
    }
    if out.len() > 1 {
        Some(Node::All(out))
    } else {
        out.pop()
    }
}

/// Join parts of which one must hold. Returns as [`all`].
fn any(parts: Vec<Node>) -> Option<Node> {
    let mut out: Vec<Node> = Vec::new();
    for part in parts {
        match part {
            Node::Any(nested) => out.extend(nested),
            Node::All(_) | Node::Text { .. } | Node::Filter(_) | Node::State(_) => out.push(part),
        }
    }
    if out.len() > 1 {
        Some(Node::Any(out))
    } else {
        out.pop()
    }
}

#[cfg(test)]
#[path = "tree_tests.rs"]
mod tests;
