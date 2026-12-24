//! Keyword index, query language and hybrid search for Rimu.
//!
//! One Tantivy document per message, written once; mutable state (mailboxes, flags) is not in the index.
//!
//! - [`prefix`]: every word that starts as typed.
//! - [`query`]: parse the user query syntax, including state filters.
//! - [`build`]: turn a parsed query into Tantivy queries.
//! - [`dates`]: the dates of `after:`, `before:` and `date:`.
//! - [`expand`]: expand words into index terms (stems, completions, typos).
//! - [`correct`]: which typed words were corrected, and to what.
//! - [`schema`]: fields, analyzer and document conversion.
//! - [`index`]: open, write and inspect the index.
//! - [`semantic`]: background embedding of indexed messages.
//! - [`search`]: retrieval, allow-list filtering, fusion and hits.
//! - [`snippet`]: highlighted excerpts.
//! - [`typos`]: which words are searched with typo tolerance.
//! - `words`: how text is cut into words, in every script.

pub mod build;
pub mod correct;
mod damage;
pub mod dates;
pub mod expand;
pub mod index;
mod lexer;
pub mod prefix;
pub mod query;
pub mod schema;
pub mod search;
pub mod semantic;
pub mod snippet;
pub mod typos;
mod words;

pub use build::{HighlightScope, HighlightTerms};
pub use correct::Correction;
pub use damage::{index_in_use, is_in_use};
pub use index::SearchIndex;
pub use query::{parse_query, parse_query_at, rewrite_mailbox_terms, DayClock, Flag, ParsedQuery, StateFilter};
pub use search::{Hit, MatchKind, SearchMode, SearchOptions, SearchResults, Semantic, SortOrder};
pub use semantic::{embed_missing, embed_step, EmbedStep};
pub use snippet::{Fragment, Highlighter};
/// Re-exported so dependents use the same Tantivy version.
pub use tantivy;
