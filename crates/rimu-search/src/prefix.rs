//! A query for every message with a word that starts as typed.
//!
//! Only a limited number of completions are searched as terms of their own
//! with a score each (see [`crate::expand`]); this query matches the rest of
//! them. It walks the sorted term dictionary from the prefix on, so it costs
//! only the terms that match and their posting lists.

use tantivy::query::{BitSetDocSet, ConstScorer, EnableScoring, Explanation, Query, Scorer, Weight};
use tantivy::schema::{Field, IndexRecordOption};
use tantivy::{BitSet, DocId, DocSet, Score, SegmentReader, TantivyError};

/// Matches the messages in which any term of `field` starts with `prefix`,
/// all with the score 1.
#[derive(Debug, Clone)]
pub struct PrefixQuery {
    /// Field whose terms are looked at.
    field: Field,
    /// The analyzed start of the word.
    prefix: String,
}

impl PrefixQuery {
    /// Create the query.
    ///
    /// Inputs: the field and the start of the word, analyzed as the index
    /// analyzes words. Returns the query.
    pub fn new(field: Field, prefix: &str) -> Self {
        Self { field, prefix: prefix.to_string() }
    }
}

impl Query for PrefixQuery {
    /// Returns the weight, which needs nothing from the searcher.
    fn weight(&self, _enable_scoring: EnableScoring<'_>) -> tantivy::Result<Box<dyn Weight>> {
        Ok(Box::new(PrefixWeight { field: self.field, prefix: self.prefix.clone() }))
    }
}

/// [`PrefixQuery`] ready to run on segments.
struct PrefixWeight {
    /// Field whose terms are looked at.
    field: Field,
    /// The analyzed start of the word.
    prefix: String,
}

impl Weight for PrefixWeight {
    /// Collect the segment's messages with a matching term.
    ///
    /// Returns a scorer over them that gives each the score `boost`.
    fn scorer(&self, reader: &SegmentReader, boost: Score) -> tantivy::Result<Box<dyn Scorer>> {
        let mut docs = BitSet::with_max_value(reader.max_doc());
        let inverted = reader.inverted_index(self.field)?;
        let mut terms = inverted.terms().range().ge(self.prefix.as_bytes()).into_stream()?;
        while terms.advance() && terms.key().starts_with(self.prefix.as_bytes()) {
            let mut postings = inverted.read_block_postings_from_terminfo(terms.value(), IndexRecordOption::Basic)?;
            while !postings.docs().is_empty() {
                for &doc in postings.docs() {
                    docs.insert(doc);
                }
                postings.advance();
            }
        }
        Ok(Box::new(ConstScorer::new(BitSetDocSet::from(docs), boost)))
    }

    /// Returns the constant score of a matching message, an error for one
    /// that does not match.
    fn explain(&self, reader: &SegmentReader, doc: DocId) -> tantivy::Result<Explanation> {
        let mut scorer = self.scorer(reader, 1.0)?;
        if scorer.doc() <= doc && scorer.seek(doc) == doc {
            Ok(Explanation::new("PrefixQuery", 1.0))
        } else {
            Err(TantivyError::InvalidArgument(format!("Document #({doc}) does not match")))
        }
    }
}
