//! Highlighted excerpts that understand fuzzy, prefix and stem matches.
//!
//! Tantivy's snippet generator only knows exact terms, so typo-tolerant hits
//! would show no highlight. This module re-implements matching on plain text.

use std::collections::HashMap;

use unicode_segmentation::UnicodeSegmentation;

use crate::build::{fuzzy_distance, stem};
use crate::schema::tokens;

/// A piece of snippet text; the UI renders highlighted pieces emphasised.
///
/// Snippets are fragments, not HTML, so the UI can render them as text nodes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Fragment {
    /// The text of this piece, whitespace collapsed.
    pub text: String,
    /// Whether this piece is a query match.
    pub hl: bool,
}

/// One query word, prepared for matching against text words.
#[derive(Debug, Clone)]
struct HlTerm {
    /// The analyzed query word.
    token: String,
    /// Allowed edit distance for typo matches.
    distance: usize,
    /// Prefixes that also count as matches (last-word prefix, stem).
    prefixes: Vec<String>,
}

/// Matches words of a text against the query words.
#[derive(Debug, Clone, Default)]
pub struct Highlighter {
    /// Query words matched with prefix, stem and typo tolerance.
    terms: Vec<HlTerm>,
    /// Concrete expanded terms (from the lexical query) → query word index.
    exact: HashMap<String, usize>,
}

impl Highlighter {
    /// Prepare a highlighter for the query text `free_text`; when `prefix_last`
    /// the last word also matches as a prefix.
    ///
    /// Returns a highlighter over the analyzed words of `free_text`.
    pub fn new(free_text: &str, prefix_last: bool) -> Self {
        let toks = tokens(free_text);
        let n = toks.len();
        let terms = toks
            .into_iter()
            .enumerate()
            .map(|(i, token)| {
                let mut prefixes = Vec::new();
                let chars = token.chars().count();
                if prefix_last && i + 1 == n && chars >= 2 {
                    prefixes.push(token.clone());
                }
                let s = stem(&token);
                if s.chars().count() >= 4 && s != token {
                    prefixes.push(s);
                }
                HlTerm { distance: fuzzy_distance(chars) as usize, token, prefixes }
            })
            .collect();
        Self { terms, exact: HashMap::new() }
    }

    /// Highlight exactly the given analyzed terms (the expansions the lexical
    /// query searched for), each mapped to the query word it came from.
    ///
    /// Returns a highlighter that matches only those exact terms.
    pub fn from_terms(terms: HashMap<String, usize>) -> Self {
        Self { terms: Vec::new(), exact: terms }
    }

    /// Whether there is nothing to highlight.
    ///
    /// Returns true when no query word or term was given.
    pub fn is_empty(&self) -> bool {
        self.terms.is_empty() && self.exact.is_empty()
    }

    /// Match the text word `word` against the query.
    ///
    /// Returns the index of the matched query word, or `None`.
    pub fn matches(&self, word: &str) -> Option<usize> {
        let folded = tokens(word);
        let w = folded.first()?;
        if let Some(&idx) = self.exact.get(w) {
            return Some(idx);
        }
        self.terms.iter().position(|t| {
            w == &t.token
                || t.prefixes.iter().any(|p| w.starts_with(p.as_str()))
                || (t.distance > 0
                    && w.chars().count().abs_diff(t.token.chars().count()) <= t.distance
                    && strsim::damerau_levenshtein(w, &t.token) <= t.distance)
        })
    }

    /// Build an excerpt of about `width` characters around the densest cluster
    /// of matches in `text`. Returns `None` if nothing in `text` matches.
    pub fn snippet(&self, text: &str, width: usize) -> Option<Vec<Fragment>> {
        let words: Vec<(usize, &str)> =
            text.split_word_bound_indices().filter(|(_, w)| w.chars().any(char::is_alphanumeric)).collect();
        let hits: Vec<(usize, usize, usize)> =
            words.iter().filter_map(|&(start, w)| self.matches(w).map(|ti| (start, start + w.len(), ti))).collect();
        if hits.is_empty() {
            return None;
        }
        // Choose the window start (a hit) that covers the most distinct terms.
        let mut best = (0usize, 0usize, 0usize); // (distinct, count, hit index)
        for i in 0..hits.len() {
            let limit = hits[i].0 + width;
            let mut seen = Vec::new();
            let mut count = 0;
            for h in hits[i..].iter().take_while(|h| h.1 <= limit) {
                count += 1;
                if !seen.contains(&h.2) {
                    seen.push(h.2);
                }
            }
            if (seen.len(), count) > (best.0, best.1) {
                best = (seen.len(), count, i);
            }
        }
        let first = hits[best.2].0;
        let start = floor_boundary(text, first.saturating_sub(width / 5));
        // Do not start mid-word unless we are at the beginning of the text.
        let start = if start == 0 {
            0
        } else {
            // Skip past the first whitespace character, whatever its UTF-8
            // length (non-breaking and ideographic spaces are multi-byte).
            text[start..first]
                .char_indices()
                .find(|(_, c)| c.is_whitespace())
                .map_or(start, |(p, c)| start + p + c.len_utf8())
                .min(first)
        };
        let end = ceil_boundary(text, (start + width).min(text.len()));
        let end = if end < text.len() {
            text[..end].rfind(char::is_whitespace).filter(|&p| p > first).unwrap_or(end)
        } else {
            end
        };

        let mut frags = Vec::new();
        let mut cursor = start;
        if start > 0 {
            frags.push(Fragment { text: "…".into(), hl: false });
        }
        for &(hs, he, _) in hits.iter().filter(|h| h.0 >= start && h.1 <= end) {
            if hs > cursor {
                push_plain(&mut frags, &text[cursor..hs]);
            }
            frags.push(Fragment { text: text[hs..he].to_string(), hl: true });
            cursor = he;
        }
        if cursor < end {
            push_plain(&mut frags, &text[cursor..end]);
        }
        if end < text.len() {
            push_plain(&mut frags, "…");
        }
        Some(frags)
    }
}

/// Append non-highlighted `text` to `frags`, collapsing whitespace runs and
/// merging with a preceding plain fragment.
fn push_plain(frags: &mut Vec<Fragment>, text: &str) {
    let mut collapsed = String::with_capacity(text.len());
    let mut prev_ws = false;
    for c in text.chars() {
        if c.is_whitespace() {
            if !prev_ws {
                collapsed.push(' ');
            }
            prev_ws = true;
        } else {
            collapsed.push(c);
            prev_ws = false;
        }
    }
    match frags.last_mut() {
        Some(last) if !last.hl => last.text.push_str(&collapsed),
        Some(_) | None => frags.push(Fragment { text: collapsed, hl: false }),
    }
}

/// Plain excerpt of the first `width` bytes of `text` (rounded up to a char
/// boundary), whitespace collapsed.
///
/// Returns the excerpt, with a trailing `…` when `text` was cut.
pub fn leading_excerpt(text: &str, width: usize) -> Vec<Fragment> {
    let end = ceil_boundary(text, width.min(text.len()));
    let mut frags = Vec::new();
    push_plain(&mut frags, text[..end].trim());
    if end < text.len() {
        push_plain(&mut frags, "…");
    }
    frags
}

/// Largest char boundary of `s` that is `<= i`.
///
/// Returns that byte index.
fn floor_boundary(s: &str, mut i: usize) -> usize {
    while i > 0 && !s.is_char_boundary(i) {
        i -= 1;
    }
    i
}

/// Smallest char boundary of `s` that is `>= i` (capped at `s.len()`).
///
/// Returns that byte index.
fn ceil_boundary(s: &str, mut i: usize) -> usize {
    while i < s.len() && !s.is_char_boundary(i) {
        i += 1;
    }
    i
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Render fragments with `[...]` around highlights.
    fn render(frags: &[Fragment]) -> String {
        frags.iter().map(|f| if f.hl { format!("[{}]", f.text) } else { f.text.clone() }).collect()
    }

    /// Exact, typo, prefix and stem matches are highlighted.
    #[test]
    fn highlights_exact_fuzzy_prefix_and_stem() {
        let h = Highlighter::new("recieve договорами invo", true);
        let text = "We will receive the invoices tomorrow according to the договору signed.";
        let s = render(&h.snippet(text, 200).unwrap());
        assert_eq!(s, "We will [receive] the [invoices] tomorrow according to the [договору] signed.");
    }

    /// The window with most distinct matches is chosen, with ellipses.
    #[test]
    fn picks_densest_window_and_adds_ellipses() {
        let filler = "lorem ipsum ".repeat(40);
        let text = format!("alpha {filler} alpha beta gamma {filler}");
        let h = Highlighter::new("alpha beta", false);
        let s = render(&h.snippet(&text, 60).unwrap());
        assert!(s.starts_with('…'), "{s}");
        assert!(s.contains("[alpha] [beta]"), "{s}");
        assert!(s.ends_with('…'), "{s}");
    }

    /// Short words need an exact match; no match gives no snippet.
    #[test]
    fn short_words_need_exact_match_and_none_when_no_hit() {
        let h = Highlighter::new("cat", false);
        assert!(h.snippet("the car is red", 100).is_none());
        assert!(h.snippet("the cat is red", 100).is_some());
    }

    /// Multi-byte whitespace before the window does not split a character.
    #[test]
    fn multibyte_whitespace_before_window_does_not_panic() {
        // Regression: a non-breaking space (2 bytes) before the window made
        // the start index land inside a character.
        let text = format!("{}\u{00A0}x{}\u{3000}y keyword tail", "a".repeat(60), "b".repeat(5));
        let h = Highlighter::new("keyword", false);
        let s = render(&h.snippet(&text, 40).unwrap());
        assert!(s.contains("[keyword]"), "{s}");
    }

    /// Arbitrary Unicode input never panics.
    #[test]
    fn never_panics_on_arbitrary_unicode() {
        // Deterministic pseudo-random texts mixing ASCII, Cyrillic, CJK,
        // emoji and assorted (multi-byte) whitespace.
        let alphabet: Vec<char> =
            "ab cd\u{00A0}ё ж\u{3000}語\u{2009}😀\u{200B}\nkey keyword keywords".chars().collect();
        let mut seed: u64 = 0x9E37_79B9_7F4A_7C15;
        let h = Highlighter::new("keyword ж", true);
        for len in 0..400 {
            let text: String = (0..len)
                .map(|_| {
                    seed ^= seed << 13;
                    seed ^= seed >> 7;
                    seed ^= seed << 17;
                    alphabet[(seed % alphabet.len() as u64) as usize]
                })
                .collect();
            for width in [1, 7, 30, 220] {
                let _ = h.snippet(&text, width);
                let _ = leading_excerpt(&text, width);
            }
        }
    }

    /// Expansion terms from the lexical query are highlighted exactly.
    #[test]
    fn highlights_exact_expansion_terms() {
        let h = Highlighter::from_terms(HashMap::from([("invoice".to_string(), 0), ("invoices".to_string(), 0)]));
        let s = render(&h.snippet("Invoices and invocation", 100).unwrap());
        assert_eq!(s, "[Invoices] and invocation");
    }

    /// Cuts land on character boundaries in Cyrillic text.
    #[test]
    fn handles_multibyte_boundaries() {
        let text = "ёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёё слово ёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёёё";
        let h = Highlighter::new("слово", false);
        let s = render(&h.snippet(text, 30).unwrap());
        assert!(s.contains("[слово]"), "{s}");
        assert_eq!(render(&leading_excerpt("ёжик в тумане", 7)), "ёжик…");
    }
}
