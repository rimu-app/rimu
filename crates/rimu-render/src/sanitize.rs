//! Allow-list sanitizing of incoming HTML mail (hostile input).

use std::borrow::Cow;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use ammonia::Builder;

use crate::aria::{filter_aria, ARIA_ATTRS};
use crate::document::{csp_for, wrap_document, BodyText};
use crate::images::{strip_trackers, styles_are_inert, BlockedImages};
use crate::matches::{mark_body, MatchFinder};
use crate::quotes::{fold_html, Quotes};
use crate::remote::{srcset_is_remote, style_blocks_remote};
use crate::scheme::{color_support, ColorSupport};
use crate::simplify::simplify;
use crate::trackers::TrackerList;
use crate::translate::{translate_body, FragmentTranslator};
use crate::url::{cid_for_sending, cid_to_local, is_cid_url, is_data_image, is_remote_url, scheme_of};

/// Whether remote content (images from the network) may load.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RemoteContent {
    /// Only embedded (`data:`) and inline (`rimu-cid:`) images load.
    Block,
    /// Images may also load over `https:` and `http:`.
    Allow,
}

/// Rendering options for incoming mail.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ContentPolicy<'a> {
    /// Remote content policy; selects the CSP of the wrapper document.
    pub remote_content: RemoteContent,
    /// Known trackers, removed under either policy.
    pub trackers: &'a TrackerList,
    /// Whether quoted earlier messages are folded behind a button.
    pub quotes: Quotes,
    /// Whether the mail keeps the sender's layout or is simplified.
    pub layout: Layout,
}

/// How much of the sender's design a rendered mail keeps.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Layout {
    /// The mail as the sender designed it.
    AsSent,
    /// The sender's text, links, lists and pictures without the layout and
    /// styles, in the reader's font and colours (see `crate::simplify`).
    Simplified,
}

/// One kind of tracker removed from a message: who and where.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct BlockedTracker {
    /// The vendor's display name from the tracker list; `None` for a
    /// tracking pixel that matched no list entry.
    pub vendor: Option<String>,
    /// The host the tracker would have been loaded from, lower-case.
    pub host: String,
}

/// Result of rendering incoming HTML.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RenderedHtml {
    /// Complete HTML document with CSP, ready for the web view.
    pub document: String,
    /// True when the original message referenced something the Block policy
    /// stops (remote `src`/`srcset`/`background`/`poster`, remote CSS). Reported
    /// whatever policy was used; plain links and tracking pixels do not count.
    pub has_remote_content: bool,
    /// True when the document surely loads nothing from the network,
    /// whatever its policy allows. False for some mail without remote
    /// content too: whenever its CSS could hide an address (see the known
    /// limits in `remote.rs`).
    pub is_self_contained: bool,
    /// Remote images that load under [`RemoteContent::Allow`].
    pub remote_images: u32,
    /// Trackers removed from the document whatever the policy: references
    /// matching the tracker list (images, `background` attributes, CSS
    /// URLs) and tracking pixels (remote images of 1 px or hidden). Each is
    /// counted once.
    pub trackers: u32,
    /// Vendors of the trackers that matched the list, unique, in order of
    /// first appearance. Tracking pixels without a list match have no name.
    pub tracker_names: Vec<String>,
    /// Each distinct (vendor, host) among the removed trackers, list
    /// matches and tracking pixels alike, in order of first appearance.
    pub blocked_trackers: Vec<BlockedTracker>,
    /// How the mail relates to dark appearance: it declares dark support,
    /// sets no colours, or is styled for a light page only.
    pub color_support: ColorSupport,
}

/// Extra tags kept on top of ammonia's defaults (layout and legacy markup).
const EXTRA_TAGS: &[&str] = &["font", "tfoot", "big", "style", "section", "address"];

/// Attributes allowed on every element.
const GENERIC_ATTRS: &[&str] =
    &["style", "class", "id", "dir", "lang", "title", "align", "valign", "bgcolor", "width", "height"];

/// Legacy layout attributes for table elements, per tag.
const TABLE_ATTRS: &[(&str, &[&str])] = &[
    ("table", &["border", "cellpadding", "cellspacing", "background", "summary"]),
    ("tr", &["background"]),
    ("td", &["colspan", "rowspan", "background", "nowrap"]),
    ("th", &["colspan", "rowspan", "background", "nowrap"]),
    ("col", &["span"]),
    ("colgroup", &["span"]),
    ("img", &["border", "hspace", "vspace", "srcset"]),
    ("font", &["color", "face", "size"]),
    ("ol", &["start", "type"]),
    ("ul", &["type"]),
    // Apple Mail and Thunderbird mark a quoted message with `type="cite"`.
    ("blockquote", &["type"]),
];

/// Sanitizes `html` and wraps it in a CSP document.
///
/// Scripts, forms, embeds, `<base>`, `<meta>`, `<link>`, event handlers and
/// unsafe URL schemes are removed (allow-list). `<style>` elements and `style`
/// attributes are kept; the CSP, not a CSS parser, stops CSS-borne loads. `cid:`
/// image sources become `rimu-cid:<id>`; links get `rel="noopener noreferrer"`.
///
/// ammonia checks schemes on the original value before the attribute filter
/// runs, so `cid` is allowed there and then rewritten (or dropped for links).
///
/// `data:` URLs survive only as `img`/`background` sources of type `image/*`;
/// `srcset` is always dropped (it is only scanned for remote content). Input:
/// raw HTML and the policy. Known trackers (from the policy's list) and
/// tracking pixels are removed under either policy, and under the blocking
/// policy every other remote image is replaced with a placeholder box naming
/// the file and its host.
/// Output: the document, whether loadable remote content was present in the
/// original (trackers aside), the counts of remote images and trackers, and
/// the vendors and hosts of the removed trackers.
pub fn render_html(html: &str, policy: &ContentPolicy<'_>) -> RenderedHtml {
    render_html_marked(html, policy, None)
}

/// [`render_html`] with search matches marked.
///
/// Inputs: as [`render_html`], plus the finder that says which parts of a
/// piece of the body's text matched the search (`None` marks nothing). Each
/// match is wrapped in `<mark class="rimu-match">`; nothing else differs.
/// Under [`Quotes::Fold`] the quoted earlier messages are then wrapped in
/// closed `<details class="rimu-quote">` elements (see `crate::quotes`).
/// Returns the rendered document and what was found.
pub fn render_html_marked(html: &str, policy: &ContentPolicy<'_>, matches: Option<&MatchFinder<'_>>) -> RenderedHtml {
    render_html_translated(html, policy, matches, None)
}

/// [`render_html_marked`] with the text translated.
///
/// Inputs: as [`render_html_marked`], plus the translator (`None`
/// translates nothing). The text is translated after sanitizing and before
/// matches are marked and quotes folded, so both work on the text that is
/// shown. Under [`Layout::Simplified`] the body is simplified right after
/// the trackers are removed, before all of that, and reports
/// [`ColorSupport::Unstyled`]; what is reported about remote content and
/// trackers is the same in both layouts; markup, images and styles are the sender's (see
/// `crate::translate` for what a translation may change). Returns the
/// rendered document and what was found.
pub fn render_html_translated(
    html: &str,
    policy: &ContentPolicy<'_>,
    matches: Option<&MatchFinder<'_>>,
    translate: Option<&FragmentTranslator<'_>>,
) -> RenderedHtml {
    let other_remote = Arc::new(AtomicBool::new(false));
    let sanitized = build_sanitizer(Arc::clone(&other_remote), CidImages::Local).clean(html).to_string();
    let (body, found) = strip_trackers(&sanitized, policy.remote_content, policy.trackers, BlockedImages::Replaced);
    // Remote CSS is looked for while the sender's styles are still there, so
    // a simplified mail reports the same remote content as the mail as sent.
    let style_remote = style_blocks_remote(&body);
    let inert_styles = styles_are_inert(&body);
    let body = match policy.layout {
        Layout::AsSent => body,
        Layout::Simplified => simplify(&body),
    };
    let body = match translate {
        Some(translate) => translate_body(&body, translate),
        None => body,
    };
    let body = match matches {
        Some(find) => mark_body(&body, find),
        None => body,
    };
    let body = match policy.quotes {
        Quotes::Keep => body,
        Quotes::Fold { is_forward } => fold_html(&body, is_forward),
    };
    let has_remote_content =
        found.images > 0 || found.other_remote || other_remote.load(Ordering::Relaxed) || style_remote;
    let mut tracker_names: Vec<String> = Vec::new();
    for vendor in found.blocked.iter().filter_map(|blocked| blocked.vendor.as_ref()) {
        if !tracker_names.contains(vendor) {
            tracker_names.push(vendor.clone());
        }
    }
    // A simplified mail has no colours of its own left: it follows the app.
    let color_support = match policy.layout {
        Layout::AsSent => color_support(html, &body),
        Layout::Simplified => ColorSupport::Unstyled,
    };
    let body_text = match (policy.layout, color_support) {
        (Layout::Simplified, _) => BodyText::Simplified,
        (Layout::AsSent, ColorSupport::Unstyled) => BodyText::Themed,
        (Layout::AsSent, ColorSupport::DeclaresDark | ColorSupport::LightOnly) => BodyText::Own,
    };
    RenderedHtml {
        document: wrap_document(&body, csp_for(policy.remote_content), body_text),
        has_remote_content,
        is_self_contained: !has_remote_content && inert_styles,
        remote_images: found.images,
        trackers: found.trackers,
        tracker_names,
        blocked_trackers: found.blocked,
        color_support,
    }
}

/// The part of received HTML that the reader sees.
///
/// Input: the raw HTML. Returns a safe fragment without what never shows:
/// scripts, styles, the title, and the text the sender hid, such as preview
/// text for a message list (see `crate::simplify` for what counts as hidden).
/// The sender's layout is dropped too. Made for reading the text, not for
/// showing: images keep their addresses.
pub fn shown_html(html: &str) -> String {
    let sanitized = build_sanitizer(Arc::new(AtomicBool::new(false)), CidImages::Local).clean(html).to_string();
    simplify(&sanitized)
}

/// HTML made safe to send on inside another message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SendableHtml {
    /// The sanitized fragment (no document wrapper, no CSP).
    pub html: String,
    /// The content ids of the inline images it refers to as `cid:`, decoded,
    /// once each, in order of first appearance.
    pub content_ids: Vec<String>,
}

/// Sanitizes received HTML so it can be sent on unchanged in look (a forward).
///
/// Inputs: the raw HTML and the known-tracker list. The allow-list is the
/// one [`render_html`] uses (scripts, forms, embeds, event handlers and
/// unsafe URL schemes go; layout, `style` attributes and `<style>` blocks
/// stay). Known trackers and tracking pixels are removed; every other remote
/// image stays as it is, with no placeholder. `cid:` image sources stay
/// `cid:` (normalised and percent-encoded like the `rimu-cid:` ones), so the
/// recipient's mail program resolves them against the inline parts sent
/// along. Returns the fragment and the content ids it refers to.
pub fn sanitize_for_sending(html: &str, trackers: &TrackerList) -> SendableHtml {
    let content_ids = Arc::new(Mutex::new(Vec::new()));
    let sanitized = build_sanitizer(Arc::new(AtomicBool::new(false)), CidImages::Keep(Arc::clone(&content_ids)))
        .clean(html)
        .to_string();
    let (html, _) = strip_trackers(&sanitized, RemoteContent::Allow, trackers, BlockedImages::Replaced);
    let content_ids = content_ids.lock().map(|ids| ids.clone()).unwrap_or_default();
    SendableHtml { html, content_ids }
}

/// Sanitizes received HTML for copying it as it is shown.
///
/// Inputs: the raw HTML, whether its remote images are shown, and the
/// known-tracker list. Returns the body [`render_html`] starts from, with two
/// differences that change nothing about the text: `cid:` sources stay as
/// they are, and an image that is blocked follows its placeholder.
pub(crate) fn body_for_copying(html: &str, remote_content: RemoteContent, trackers: &TrackerList) -> String {
    let content_ids = Arc::new(Mutex::new(Vec::new()));
    let sanitized =
        build_sanitizer(Arc::new(AtomicBool::new(false)), CidImages::Keep(content_ids)).clean(html).to_string();
    strip_trackers(&sanitized, remote_content, trackers, BlockedImages::Kept).0
}

/// What the sanitizer does with `cid:` image sources.
#[derive(Debug, Clone)]
enum CidImages {
    /// For display: rewrite to the app's `rimu-cid:` scheme.
    Local,
    /// For sending and copying: keep `cid:` and note each content id in the list.
    Keep(Arc<Mutex<Vec<String>>>),
}

/// Builds the ammonia sanitizer; `remote` is set when a remote reference other
/// than an image source is seen, and `cids` says how `cid:` images are written.
fn build_sanitizer(remote: Arc<AtomicBool>, cids: CidImages) -> Builder<'static> {
    let mut b = Builder::default();
    b.add_tags(EXTRA_TAGS.iter().copied());
    // Keep <style> text; drop <title> text so it does not leak into the body.
    b.rm_clean_content_tags(["style"]);
    b.add_clean_content_tags(["title"]);
    b.add_generic_attributes(GENERIC_ATTRS.iter().copied());
    // `role` and four `aria-*` names, each value-checked by `filter_aria`.
    b.add_generic_attributes(ARIA_ATTRS.iter().copied());
    for (tag, attrs) in TABLE_ATTRS {
        b.add_tag_attributes(*tag, attrs.iter().copied());
    }
    b.url_schemes(["http", "https", "mailto", "data", "cid", "rimu-cid"].into_iter().collect());
    b.attribute_filter(move |element, attribute, value| filter_attribute(element, attribute, value, &remote, &cids));
    b
}

/// Per-attribute policy applied to every attribute before the allow-list.
///
/// Records remote references that are dropped here (`srcset`, `poster`,
/// protocol-relative sources) in `remote`, rewrites `cid:` sources as `cids`
/// says and enforces URL schemes for the attributes ammonia does not scheme-check
/// itself, and value-checks `role` and the kept `aria-*` attributes (see
/// [`crate::aria`]). Kept `style` and `background` values are checked later, by
/// `strip_trackers`, once known trackers are out of them.
/// Returns the (possibly rewritten) value, or `None` to drop the attribute.
fn filter_attribute<'a>(
    element: &str,
    attribute: &str,
    value: &'a str,
    remote: &AtomicBool,
    cids: &CidImages,
) -> Option<Cow<'a, str>> {
    let flag = |is_remote: bool| {
        if is_remote {
            remote.store(true, Ordering::Relaxed);
        }
    };
    // Attribute names are an open set: the final arm is a deliberate
    // pass-through for everything this filter has no opinion about.
    match attribute {
        "srcset" => {
            flag(srcset_is_remote(value));
            None
        }
        "poster" => {
            flag(is_remote_url(value));
            None
        }
        // Remote image sources are counted afterwards, by `strip_trackers`,
        // which can tell an image from a tracking pixel.
        "src" if element == "img" => {
            let kept = filter_image_source(value, cids);
            // A protocol-relative source is dropped here, so it is reported here.
            flag(kept.is_none() && is_remote_url(value));
            kept
        }
        "background" => {
            let kept = filter_image_source(value, cids);
            flag(kept.is_none() && is_remote_url(value));
            kept
        }
        "href" => match scheme_of(value).as_deref() {
            None | Some("http") | Some("https") | Some("mailto") => Some(Cow::Borrowed(value)),
            Some(_) => None,
        },
        "role" | "aria-hidden" | "aria-label" | "aria-level" => filter_aria(element, attribute, value),
        _ => Some(Cow::Borrowed(value)),
    }
}

/// Keeps an image source only if it is relative-free and safe.
///
/// `cid:` is rewritten to `rimu-cid:` for display or normalised and noted
/// for sending (`cids`), `http(s)` and `data:image/*` are kept, anything else
/// (including protocol-relative and `javascript:`) is dropped.
fn filter_image_source<'a>(value: &'a str, cids: &CidImages) -> Option<Cow<'a, str>> {
    if is_cid_url(value) {
        return Some(Cow::Owned(match cids {
            CidImages::Local => cid_to_local(value),
            CidImages::Keep(seen) => {
                let (url, id) = cid_for_sending(value);
                if let Ok(mut seen) = seen.lock() {
                    if !seen.contains(&id) {
                        seen.push(id);
                    }
                }
                url
            }
        }));
    }
    match scheme_of(value).as_deref() {
        Some("http") | Some("https") => Some(Cow::Borrowed(value)),
        Some("data") if is_data_image(value) => Some(Cow::Borrowed(value)),
        Some(_) => None,
        None => None,
    }
}
