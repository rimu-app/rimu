//! Turning the groups of a query ([`crate::tree`]) into Tantivy queries.
//!
//! A tree is read in two ways ([`Reading`]): for the keyword search, and for
//! what a message found by meaning must hold as well. The second leaves out
//! only what a plain word asks for: `budget is:starred OR from:anna` keeps a
//! message about money when it is starred or from Anna.

use std::collections::HashMap;
use std::sync::Arc;

use anyhow::{anyhow, Result};
use rimu_model::DocSet;
use tantivy::query::{BooleanQuery, ConstScoreQuery, EmptyQuery, Occur, Query};

use crate::allowed::AllowedQuery;
use crate::build::{combine, filter_clauses, is_restriction, term_query, BuildOptions, HighlightTerms};
use crate::expand::Expander;
use crate::query::{ParsedQuery, StateFilter};
use crate::schema::Fields;
use crate::tree::{last_with_text, Node};

/// What the store knows about the messages, for a query with groups.
#[derive(Debug, Clone, Default)]
pub struct GroupSets {
    /// The messages each filter of [`ParsedQuery::group_states`] lets
    /// through, by the filter as it is written (with its `negated`).
    /// [`StateFilter::AllMailboxes`] needs none.
    pub states: HashMap<StateFilter, Arc<DocSet>>,
    /// The messages in Trash and Junk, when they are to be hidden except for
    /// the alternatives that name a mailbox: `in:trash OR from:anna` finds
    /// all of Trash, and Anna's mail outside it. `None` when nothing is
    /// hidden, or the allow-list of the whole search hides it.
    pub hidden: Option<Arc<DocSet>>,
}

/// What the tree of a group is read for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Reading {
    /// The keyword search: every word counts.
    Words,
    /// What narrows the messages found by meaning: a plain word that must
    /// occur does not.
    Meaning,
}

/// The messages a part of a query lets through.
enum Reach {
    /// All of them.
    Everything,
    /// None.
    Nothing,
    /// Those a query finds.
    Only(Box<dyn Query>),
    /// The part has nothing the index knows (punctuation alone) and is
    /// passed over.
    Skipped,
}

/// Everything needed to read the groups of one query.
pub(crate) struct GroupReader<'a> {
    /// The index's fields.
    pub fields: &'a Fields,
    /// Its account values, as for [`filter_clauses`].
    pub accounts: &'a [String],
    /// What the store knows.
    pub sets: &'a GroupSets,
    /// Finds the variants of a word.
    pub expander: &'a Expander<'a>,
    /// Options of the whole query.
    pub opts: BuildOptions,
}

impl GroupReader<'_> {
    /// The clauses for all groups of a query.
    ///
    /// Inputs: the query, how to read it, and where to record the terms to
    /// highlight. Returns clauses that must all hold, among them the one
    /// that hides Trash and Junk where no alternative asks for a mailbox. An
    /// error when a state filter has no set.
    pub(crate) fn clauses(
        &self,
        q: &ParsedQuery,
        reading: Reading,
        hl: &mut HighlightTerms,
    ) -> Result<Vec<(Occur, Box<dyn Query>)>> {
        let mut out = Vec::new();
        let last = if self.opts.prefix_last && q.ends_in_group { last_with_text(&q.groups) } else { None };
        for (i, group) in q.groups.iter().enumerate() {
            if let Some(query) = self.reach(group, reading, Some(i) == last, hl)?.into_query() {
                out.push((Occur::Must, query));
            }
        }
        if let Some(hidden) = &self.sets.hidden {
            let shown = combine(vec![(Occur::MustNot, Box::new(AllowedQuery::new(Arc::clone(hidden))) as _)]);
            let mut ways = vec![Reach::Only(shown)];
            for group in &q.groups {
                ways.push(self.by_mailbox(group, reading)?);
            }
            if let Some(query) = any(ways).into_query() {
                out.push((Occur::Must, Box::new(ConstScoreQuery::new(query, 0.0))));
            }
        }
        Ok(out)
    }

    /// The messages a part of the tree lets through.
    ///
    /// Inputs: the part, how to read it, whether it has the query's last
    /// word, and where to record the terms to highlight. Only words give a
    /// message a score. Returns an error when a state filter has no set.
    fn reach(&self, node: &Node, reading: Reading, is_last: bool, hl: &mut HighlightTerms) -> Result<Reach> {
        Ok(match node {
            Node::All(parts) => {
                let last = last_with_text(parts);
                let mut each = Vec::with_capacity(parts.len());
                for (i, part) in parts.iter().enumerate() {
                    each.push(self.reach(part, reading, is_last && Some(i) == last, hl)?);
                }
                all(each)
            }
            Node::Any(parts) => {
                any(parts.iter().map(|part| self.reach(part, reading, is_last, hl)).collect::<Result<_>>()?)
            }
            Node::Text { term, excluded: false } => {
                if reading == Reading::Meaning && !is_restriction(term) {
                    return Ok(Reach::Everything);
                }
                term_query(self.fields, term, is_last, Some(self.expander), hl).map_or(Reach::Skipped, Reach::Only)
            }
            Node::Text { term, excluded: true } => {
                match term_query(self.fields, term, false, None, &mut HighlightTerms::new()) {
                    Some(query) => unscored(combine(vec![(Occur::MustNot, query)])),
                    None => Reach::Skipped,
                }
            }
            Node::Filter(filters) => unscored(combine(filter_clauses(self.fields, filters, self.accounts))),
            Node::State(StateFilter::AllMailboxes) => Reach::Everything,
            Node::State(state) => {
                let set = self.sets.states.get(state);
                let set = set.ok_or_else(|| anyhow!("no messages given for the filter {state:?} in a group"))?;
                unscored(Box::new(AllowedQuery::new(Arc::clone(set))))
            }
        })
    }

    /// The messages a part of the tree lets through by an alternative that
    /// names a mailbox (or `in:all`), Trash and Junk included.
    ///
    /// Inputs: the part and how to read it. Returns as [`GroupReader::reach`].
    fn by_mailbox(&self, node: &Node, reading: Reading) -> Result<Reach> {
        let each = |parts: &[Node]| -> Result<Vec<Reach>> {
            parts.iter().map(|part| self.by_mailbox(part, reading)).collect()
        };
        Ok(match node {
            Node::All(parts) => match any(each(parts)?) {
                Reach::Nothing => Reach::Nothing,
                named => all(vec![self.reach(node, reading, false, &mut HighlightTerms::new())?, named]),
            },
            Node::Any(parts) => any(each(parts)?),
            Node::State(StateFilter::AllMailboxes) => Reach::Everything,
            Node::State(state) if state.names_mailbox() => {
                self.reach(node, reading, false, &mut HighlightTerms::new())?
            }
            Node::State(_) | Node::Text { .. } | Node::Filter(_) => Reach::Nothing,
        })
    }
}

impl Reach {
    /// The query that must hold, `None` when there is nothing to require.
    fn into_query(self) -> Option<Box<dyn Query>> {
        match self {
            Reach::Everything | Reach::Skipped => None,
            Reach::Nothing => Some(Box::new(EmptyQuery)),
            Reach::Only(query) => Some(query),
        }
    }
}

/// A restriction as a part of a query: it lets messages through without
/// making any a better match.
fn unscored(query: Box<dyn Query>) -> Reach {
    Reach::Only(Box::new(ConstScoreQuery::new(query, 0.0)))
}

/// What several parts let through together.
fn all(parts: Vec<Reach>) -> Reach {
    let mut everything = false;
    let mut queries: Vec<(Occur, Box<dyn Query>)> = Vec::new();
    for part in parts {
        match part {
            Reach::Everything => everything = true,
            Reach::Nothing => return Reach::Nothing,
            Reach::Only(query) => queries.push((Occur::Must, query)),
            Reach::Skipped => {}
        }
    }
    match (queries.is_empty(), everything) {
        (false, _) => Reach::Only(Box::new(BooleanQuery::new(queries))),
        (true, true) => Reach::Everything,
        (true, false) => Reach::Skipped,
    }
}

/// What at least one of several parts lets through.
fn any(parts: Vec<Reach>) -> Reach {
    let mut everything = false;
    let mut nothing = false;
    let mut queries: Vec<(Occur, Box<dyn Query>)> = Vec::new();
    for part in parts {
        match part {
            Reach::Everything => everything = true,
            Reach::Nothing => nothing = true,
            Reach::Only(query) => queries.push((Occur::Should, query)),
            Reach::Skipped => {}
        }
    }
    match (everything, queries.is_empty(), nothing) {
        (true, _, _) => Reach::Everything,
        (false, false, _) => Reach::Only(Box::new(BooleanQuery::new(queries))),
        (false, true, true) => Reach::Nothing,
        (false, true, false) => Reach::Skipped,
    }
}
