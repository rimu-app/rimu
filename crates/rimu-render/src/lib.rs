//! Pure rendering for Rimu: no I/O.
//!
//! * [`render_html`] sanitizes incoming HTML mail into a CSP-wrapped document.
//! * [`render_plain_text`] wraps a plain-text body safely.
//! * [`sanitize_for_sending`] makes received HTML safe to send on (a forward).
//! * [`render_html_marked`] and [`render_plain_text_marked`] also mark search matches
//!   and fold quoted earlier messages ([`Quotes`]).
//! * [`render_html_translated`] and [`translate_plain_text`] also translate the text
//!   through a [`FragmentTranslator`], leaving the markup to the sender.
//! * [`Layout::Simplified`] drops the sender's layout and styles, so the mail is
//!   shown in the reader's font and colours.
//! * [`shown_html`] is received HTML without what the reader does not see.
//! * [`markdown_to_email`] and [`markdown_preview`] render outgoing Markdown.
//! * [`pasted_tables_markdown`] turns pasted HTML that holds a table into Markdown.
//! * [`html_to_markdown`] turns the HTML of a draft written elsewhere into Markdown.
//! * [`CopiedText`] turns received mail into Markdown for the clipboard, without the
//!   quoted messages the reading view folds; [`missing_quotes`] finds those a
//!   conversation does not have. [`header_heading`], [`header_people`] and
//!   [`header_item`] write the lines above it.
//! * [`TrackerList`] holds known email trackers ([`trackers`]).
//! * [`clean_link`] strips tracking parameters from a clicked link.

mod aria;
mod copied_markdown;
mod document;
mod draft_markdown;
mod header_markdown;
mod images;
mod links;
mod markdown;
mod matches;
mod open_items;
mod pasted;
mod plain_markdown;
mod quoted_text;
mod quotes;
mod remote;
mod sanitize;
mod scheme;
mod simplify;
pub mod trackers;
mod translate;
mod url;

pub use copied_markdown::{missing_quotes, CopiedText, CopyOptions, OpenQuotes, ShownMail};
pub use document::{
    csp_for, escape_html, render_plain_text, render_plain_text_marked, BASE_STYLE, CSP_ALLOW, CSP_BLOCK,
};
pub use draft_markdown::{html_to_markdown, DraftImage, DraftMarkdown};
pub use header_markdown::{header_heading, header_item, header_people, HeaderPerson};
pub use links::{clean_link, CleanedLink, TRACKING_PARAMETERS, TRACKING_PARAMETER_PREFIXES};
pub use markdown::{markdown_preview, markdown_to_email, EmailBody};
pub use matches::MatchFinder;
pub use open_items::{open_list_items, OpenListItem};
pub use pasted::pasted_tables_markdown;
pub use quotes::{Quotes, QUOTE_CLOSE, QUOTE_OPEN_PREFIX, QUOTE_OPEN_SUFFIX, QUOTE_OPEN_SUFFIX_SHOWN};

/// The labels and phrases that mark a forwarded or quoted header block
/// ("From:", "Date:", "Subject:", "Forwarded message" in several
/// languages), lower-case and without the colon. The quote folding uses them
/// on received mail; the core's missing-attachment check uses them to leave
/// such a block in a draft out of the user's own text.
pub mod header_labels {
    pub use crate::quotes::{DATE_LABELS, FORWARD_PHRASES, FROM_LABELS, SUBJECT_LABELS};
}
pub use sanitize::{
    render_html, render_html_marked, render_html_translated, sanitize_for_sending, shown_html, BlockedTracker,
    ContentPolicy, Layout, RemoteContent, RenderedHtml, SendableHtml,
};
pub use scheme::ColorSupport;
pub use trackers::{ListError, ListSource, SharedTrackerList, TrackerList};
pub use translate::{translate_plain_text, FragmentTranslator};
pub use url::CID_SCHEME;
