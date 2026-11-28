//! Reading mail: turn a stored message into something safe to display.

use shide_mime::{display_body, inline_part, DisplayBody, InlinePart};
use shide_model::DocId;
use shide_render::{render_html, render_plain_text, ContentPolicy, RemoteContent};

use crate::error::{CoreError, Result};
use crate::Core;

/// A message body ready for the web view.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RenderedMessage {
    /// A complete HTML document: sanitized, with a Content-Security-Policy,
    /// and with `cid:` images rewritten to the `shide-cid:` scheme that
    /// [`Core::inline_image`] serves.
    pub document: String,
    /// True when the message refers to remote content that the blocking
    /// policy stops, so the UI can offer to load it.
    pub has_remote_content: bool,
}

impl Core {
    /// Render a message body for display.
    ///
    /// Inputs: the message and whether remote content (images) may load for
    /// it. HTML mail is sanitized; plain text is escaped and wrapped. Returns
    /// the document, or [`CoreError::NotAMessage`] if the stored bytes have
    /// no displayable body.
    pub fn render_message(&self, doc_id: DocId, allow_remote: bool) -> Result<RenderedMessage> {
        let raw = self.store().raw_message(doc_id)?;
        match display_body(&raw).ok_or(CoreError::NotAMessage)? {
            DisplayBody::Html(html) => {
                let remote_content = if allow_remote { RemoteContent::Allow } else { RemoteContent::Block };
                let rendered = render_html(&html, &ContentPolicy { remote_content });
                Ok(RenderedMessage { document: rendered.document, has_remote_content: rendered.has_remote_content })
            }
            DisplayBody::Text(text) => {
                Ok(RenderedMessage { document: render_plain_text(&text), has_remote_content: false })
            }
        }
    }

    /// Fetch an inline image of a message, for the `shide-cid:` scheme.
    ///
    /// Inputs: the message and the content id from the URL. Returns the
    /// part's type and bytes, or `None` when the message has no such part.
    pub fn inline_image(&self, doc_id: DocId, content_id: &str) -> Result<Option<InlinePart>> {
        let raw = self.store().raw_message(doc_id)?;
        Ok(inline_part(&raw, content_id))
    }
}
