//! Parse raw RFC 5322 mail into Shide's [`ParsedMessage`].
//!
//! The heavy lifting (MIME structure, charsets, encoded words) is done by
//! `mail-parser`; this crate maps its output to the model, caps text sizes and
//! normalizes ids. It does no I/O.

mod ids;
mod parse;
mod text;

pub use ids::{normalize_message_id, synthetic_message_id};
pub use parse::{no_extract, parse_message, Extractor, MAX_ATTACHMENT_TEXT_CHARS, MAX_BODY_CHARS, PREVIEW_CHARS};
