//! The original message a draft carries along unchanged (a forward).

use serde::{Deserialize, Serialize};

/// A message quoted in a draft apart from the text the user writes.
///
/// A forward keeps its original this way, so an HTML message stays HTML
/// instead of being rewritten as Markdown. Both parts already start with the
/// "Forwarded message" header block; when the draft is sent they follow the
/// user's own text, `html` in the HTML part and `text` in the plain-text part.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
pub struct QuotedOriginal {
    /// HTML fragment, already safe to send: sanitized, known trackers
    /// removed, inline images referred to as `cid:<id>`.
    pub html: String,
    /// The same content as plain text.
    pub text: String,
}
