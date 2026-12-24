//! A query for the messages of a set of ids.
//!
//! Where a message is and how it is marked is not in the index; the store
//! gives such things as a [`DocSet`]. A set that holds for the whole search
//! filters what is collected. One that is an alternative in a group
//! (`is:starred OR from:anna`) must take part in the query, as this.

use std::sync::Arc;

use rimu_model::DocSet;
use tantivy::query::{BitSetDocSet, ConstScorer, EnableScoring, Explanation, Query, Scorer, Weight};
use tantivy::{BitSet, DocId, DocSet as _, Score, SegmentReader, TantivyError};

use crate::schema::DOC_ID_FIELD;

/// Matches the messages whose id is in a set, all with the score 1.
#[derive(Debug, Clone)]
pub struct AllowedQuery {
    /// The ids.
    set: Arc<DocSet>,
}

impl AllowedQuery {
    /// Create the query for the messages in `set`.
    pub fn new(set: Arc<DocSet>) -> Self {
        Self { set }
    }
}

impl Query for AllowedQuery {
    /// Returns the weight, which needs nothing from the searcher.
    fn weight(&self, _enable_scoring: EnableScoring<'_>) -> tantivy::Result<Box<dyn Weight>> {
        Ok(Box::new(AllowedWeight { set: Arc::clone(&self.set) }))
    }
}

/// [`AllowedQuery`] ready to run on segments.
struct AllowedWeight {
    /// The ids.
    set: Arc<DocSet>,
}

impl Weight for AllowedWeight {
    /// Look up the id of each of the segment's messages in the set.
    ///
    /// Returns a scorer over those in it that gives each the score `boost`.
    fn scorer(&self, reader: &SegmentReader, boost: Score) -> tantivy::Result<Box<dyn Scorer>> {
        let mut docs = BitSet::with_max_value(reader.max_doc());
        if !self.set.is_empty() {
            let ids = reader.fast_fields().u64(DOC_ID_FIELD)?;
            for doc in 0..reader.max_doc() {
                if ids.first(doc).is_some_and(|id| self.set.contains(id)) {
                    docs.insert(doc);
                }
            }
        }
        Ok(Box::new(ConstScorer::new(BitSetDocSet::from(docs), boost)))
    }

    /// Returns the constant score of a message in the set, an error for one
    /// that is not.
    fn explain(&self, reader: &SegmentReader, doc: DocId) -> tantivy::Result<Explanation> {
        let mut scorer = self.scorer(reader, 1.0)?;
        if scorer.doc() <= doc && scorer.seek(doc) == doc {
            Ok(Explanation::new("AllowedQuery", 1.0))
        } else {
            Err(TantivyError::InvalidArgument(format!("Document #({doc}) does not match")))
        }
    }
}
