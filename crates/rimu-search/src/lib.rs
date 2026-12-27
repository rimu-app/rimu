//! Keyword index, query language and hybrid search for Rimu.
//!
//! One Tantivy document per message, written once; mutable state (mailboxes, flags) is not in the index.
//!
//! - [`allowed`]: the messages of a set the store gives.
//! - [`prefix`]: every word that starts as typed.
//! - [`query`]: parse the user query syntax, including state filters.
//! - [`tree`]: what a group in parentheses means.
//! - [`group_query`]: turn the groups into Tantivy queries.
//! - [`build`]: turn a parsed query into Tantivy queries.
//! - [`dates`]: the dates of `after:`, `before:` and `date:`.
//! - [`sizes`]: the sizes of `larger:` and `smaller:`.
//! - [`expand`]: expand words into index terms (stems, completions, typos).
//! - [`correct`]: which typed words were corrected, and to what.
//! - [`schema`]: fields, analyzer and document conversion.
//! - [`index`]: open, write and inspect the index.
//! - [`semantic`]: background embedding of indexed messages.
//! - [`search`]: retrieval, allow-list filtering, fusion and hits.
//! - [`snippet`]: highlighted excerpts.
//! - [`typos`]: which words are searched with typo tolerance.
//! - `words`: how text is cut into words, in every script.

pub mod allowed;
pub mod build;
pub mod correct;
mod damage;
pub mod dates;
pub mod expand;
pub mod group_query;
pub mod index;
mod lexer;
pub mod prefix;
pub mod query;
pub mod schema;
pub mod search;
pub mod semantic;
pub mod sizes;
pub mod snippet;
pub mod tree;
pub mod typos;
mod words;

pub use build::{HighlightScope, HighlightTerms};
pub use correct::Correction;
pub use damage::{index_in_use, is_in_use};
pub use group_query::GroupSets;
pub use index::SearchIndex;
pub use query::{
    parse_query, parse_query_at, rewrite_label_terms, rewrite_mailbox_terms, DayClock, Flag, ParsedQuery, StateFilter,
};
pub use search::{Hit, MatchKind, SearchMode, SearchOptions, SearchResults, Semantic, SortOrder};
pub use semantic::{embed_missing, embed_step, EmbedLimits, EmbedStep};
pub use snippet::{Fragment, Highlighter};
/// Re-exported so dependents use the same Tantivy version.
pub use tantivy;
pub use tree::Node;
