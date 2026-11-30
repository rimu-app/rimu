//! Pure rendering for Shide: no I/O.
//!
//! * [`render_html`] sanitizes incoming HTML mail into a CSP-wrapped document.
//! * [`render_plain_text`] wraps a plain-text body safely.
//! * [`markdown_to_email`] and [`markdown_preview`] render outgoing Markdown.

mod document;
mod images;
mod markdown;
mod remote;
mod sanitize;
mod scheme;
mod url;

pub use document::{csp_for, render_plain_text, BASE_STYLE, CSP_ALLOW, CSP_BLOCK};
pub use markdown::{markdown_preview, markdown_to_email, EmailBody};
pub use sanitize::{render_html, ContentPolicy, RemoteContent, RenderedHtml};
pub use scheme::ColorSupport;
pub use url::CID_SCHEME;
