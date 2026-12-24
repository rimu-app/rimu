//! Highlighted excerpts that understand fuzzy, prefix and stem matches.
//!
//! Tantivy's snippet generator only knows exact terms, so typo-tolerant hits
//! would show no highlight. This module re-implements matching on plain text.

use std::collections::HashMap;
use std::ops::Range;

use crate::build::stem;
use crate::schema::folded;
use crate::typos::typo_distance;
use crate::words::{chunks, units, Chunk};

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

/// Ends an entry of a highlight list that stands for every word starting with
/// it (`inv*`). No analyzed word has this character in it.
pub const PREFIX_MARK: char = '*';

/// One query word, prepared for matching against text words.
#[derive(Debug, Clone)]
struct HlTerm {
    /// Index of the query word.
    word: usize,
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
    /// Words of scripts without spaces, cut into the units text is cut into,
    /// and the index of the query word: one match wherever they stand together.
    runs: Vec<(Vec<String>, usize)>,
    /// Phrases (analyzed words, cut into units) whose consecutive occurrence
    /// is one match.
    phrases: Vec<Vec<String>>,
}

/// Cut an analyzed word into the units a text is cut into: the characters of
/// one written without spaces, any other as it is.
///
/// Returns one entry for a word with edges.
fn word_units(word: &str) -> Vec<String> {
    if units(word).any(|unit| unit.unspaced) {
        units(word).map(|unit| word[unit.range].to_string()).collect()
    } else {
        vec![word.to_string()]
    }
}

/// One unit of a text being highlighted.
struct TextUnit {
    /// Where it is, in bytes.
    range: Range<usize>,
    /// Its analyzed form; empty when the index drops it.
    folded: String,
    /// The query word it matches on its own.
    word: Option<usize>,
}

/// Whether the units of `text` from `at` on are `wanted`, one for one.
///
/// Returns false when the text ends before.
fn stands_at(text: &[TextUnit], at: usize, wanted: &[String]) -> bool {
    text.get(at..at + wanted.len()).is_some_and(|here| here.iter().map(|unit| &unit.folded).eq(wanted))
}

impl Highlighter {
    /// Prepare a highlighter for the query text `free_text`; when `prefix_last`
    /// the last word also matches as a prefix.
    ///
    /// Returns a highlighter over the analyzed words of `free_text`.
    pub fn new(free_text: &str, prefix_last: bool) -> Self {
        let chunks = chunks(free_text);
        let n = chunks.len();
        let mut out = Self::default();
        for (i, chunk) in chunks.into_iter().enumerate() {
            let token = match chunk {
                Chunk::Word { term, .. } => term,
                Chunk::Run { text, .. } => {
                    out.runs.push((word_units(&text), i));
                    continue;
                }
            };
            let mut prefixes = Vec::new();
            if prefix_last && i + 1 == n && token.chars().count() >= 2 {
                prefixes.push(token.clone());
            }
            let s = stem(&token);
            if s.chars().count() >= 4 && s != token {
                prefixes.push(s);
            }
            out.terms.push(HlTerm { word: i, distance: typo_distance(&token) as usize, token, prefixes });
        }
        out
    }

    /// Highlight exactly the given analyzed terms (the expansions the lexical
    /// query searched for), each mapped to the query word it came from.
    ///
    /// Returns a highlighter that matches only those exact terms; one of a
    /// script without spaces also inside a longer text.
    pub fn from_terms(terms: HashMap<String, usize>) -> Self {
        let (runs, exact): (HashMap<String, usize>, HashMap<String, usize>) =
            terms.into_iter().partition(|(term, _)| units(term).any(|unit| unit.unspaced));
        let runs = runs.into_iter().map(|(term, word)| (word_units(&term), word)).collect();
        Self { exact, runs, ..Self::default() }
    }

    /// Also match every word that starts with one of `prefixes` (analyzed
    /// starts of words), each mapped to the query word it came from.
    ///
    /// Returns the highlighter with the prefixes added.
    pub fn with_prefixes(mut self, prefixes: Vec<(String, usize)>) -> Self {
        self.terms.extend(prefixes.into_iter().map(|(start, word)| HlTerm {
            word,
            token: start.clone(),
            distance: 0,
            prefixes: vec![start],
        }));
        self
    }

    /// Also treat each of `phrases` (analyzed words, two or more) as one
    /// match where its words follow each other, so [`Highlighter::ranges`]
    /// returns the phrase as a single range, the gaps included.
    ///
    /// Returns the highlighter with the phrases added.
    pub fn with_phrases(mut self, phrases: Vec<Vec<String>>) -> Self {
        self.phrases.extend(
            phrases.into_iter().filter(|p| p.len() > 1).map(|p| p.iter().flat_map(|word| word_units(word)).collect()),
        );
        self
    }

    /// Rebuild a highlighter from the list [`crate::HighlightTerms::terms`]
    /// gave out: one analyzed term per entry, a phrase as words joined by
    /// spaces, a start of words with [`PREFIX_MARK`] after it.
    ///
    /// Returns the highlighter; an empty list matches nothing.
    pub fn from_term_list(terms: &[String]) -> Self {
        let mut exact: HashMap<String, usize> = HashMap::new();
        let mut phrases = Vec::new();
        let mut prefixes = Vec::new();
        for (i, entry) in terms.iter().enumerate() {
            if let Some(start) = entry.strip_suffix(PREFIX_MARK).filter(|start| !start.is_empty()) {
                prefixes.push((start.to_string(), i));
                continue;
            }
            let words: Vec<String> = entry.split_whitespace().map(str::to_string).collect();
            for word in &words {
                exact.entry(word.clone()).or_insert(i);
            }
            if words.len() > 1 {
                phrases.push(words);
            }
        }
        Self::from_terms(exact).with_prefixes(prefixes).with_phrases(phrases)
    }

    /// Whether there is nothing to highlight.
    ///
    /// Returns true when no query word or term was given.
    pub fn is_empty(&self) -> bool {
        self.terms.is_empty() && self.exact.is_empty() && self.runs.is_empty()
    }

    /// Match one analyzed word of a text against the query words with edges.
    ///
    /// Returns the index of the matched query word, or `None`.
    fn matches(&self, w: &str) -> Option<usize> {
        if let Some(&idx) = self.exact.get(w) {
            return Some(idx);
        }
        let hit = self.terms.iter().find(|t| {
            w == t.token
                || t.prefixes.iter().any(|p| w.starts_with(p.as_str()))
                || (t.distance > 0
                    && w.chars().count().abs_diff(t.token.chars().count()) <= t.distance
                    && strsim::damerau_levenshtein(w, &t.token) <= t.distance)
        });
        hit.map(|t| t.word)
    }

    /// Cut `text` the way the index cuts it (so `anna.lee@example.com` is
    /// four words, as searched) and match every piece.
    ///
    /// Returns the pieces in order.
    fn text_units(&self, text: &str) -> Vec<TextUnit> {
        units(text)
            .map(|unit| {
                let written = &text[unit.range.clone()];
                // A character of a script without spaces is its own term, and
                // only matches as part of a run.
                let (folded, word) = if unit.unspaced {
                    (written.to_string(), None)
                } else {
                    let folded = folded(written).unwrap_or_default();
                    let word = if folded.is_empty() { None } else { self.matches(&folded) };
                    (folded, word)
                };
                TextUnit { range: unit.range, folded, word }
            })
            .collect()
    }

    /// Find the matches in `text`: words, words of scripts without spaces
    /// wherever they stand, and with `phrases` whole phrases as one match.
    /// Matches that overlap become one.
    ///
    /// Returns the byte range of each with the index of its query word, in
    /// order.
    fn hits(&self, text: &str, phrases: bool) -> Vec<(Range<usize>, usize)> {
        if self.is_empty() {
            return Vec::new();
        }
        let found = self.text_units(text);
        // Per unit: the last unit of the longest match that starts there, and its query word.
        let mut spans: Vec<Option<(usize, usize)>> =
            found.iter().enumerate().map(|(i, unit)| unit.word.map(|word| (i, word))).collect();
        let mut span = |wanted: &[String], word: Option<usize>| {
            for (i, slot) in spans.iter_mut().enumerate() {
                if stands_at(&found, i, wanted) {
                    let (last, first_word) = slot.unwrap_or((i, word.unwrap_or(0)));
                    *slot = Some((last.max(i + wanted.len() - 1), first_word));
                }
            }
        };
        for (run, word) in &self.runs {
            span(run, Some(*word));
        }
        for phrase in self.phrases.iter().filter(|_| phrases) {
            span(phrase, None);
        }
        let mut out = Vec::new();
        let mut i = 0;
        while i < found.len() {
            let Some((mut last, word)) = spans[i] else {
                i += 1;
                continue;
            };
            // Only matches longer than one unit can reach into another.
            let mut k = i + 1;
            while k <= last {
                last = last.max(spans[k].map_or(k, |(end, _)| end));
                k += 1;
            }
            out.push((found[i].range.start..found[last].range.end, word));
            i = last + 1;
        }
        out
    }

    /// Find the matched words of `text`, cut into words the way the index
    /// cuts them (so `anna.lee@example.com` is four words, as searched).
    ///
    /// Returns the byte ranges of the matches, in order, never overlapping,
    /// each on character boundaries. Empty when nothing matches.
    pub fn ranges(&self, text: &str) -> Vec<Range<usize>> {
        self.hits(text, true).into_iter().map(|(range, _)| range).collect()
    }

    /// Cut the whole of `text` into matched and unmatched pieces, verbatim
    /// (nothing collapsed or shortened, unlike [`Highlighter::snippet`]).
    ///
    /// Returns the pieces in order, or an empty list when nothing matches, so
    /// the caller shows the plain text.
    pub fn mark(&self, text: &str) -> Vec<Fragment> {
        let ranges = self.ranges(text);
        if ranges.is_empty() {
            return Vec::new();
        }
        let mut frags = Vec::with_capacity(ranges.len() * 2 + 1);
        let mut cursor = 0;
        for range in ranges {
            if range.start > cursor {
                frags.push(Fragment { text: text[cursor..range.start].to_string(), hl: false });
            }
            frags.push(Fragment { text: text[range.clone()].to_string(), hl: true });
            cursor = range.end;
        }
        if cursor < text.len() {
            frags.push(Fragment { text: text[cursor..].to_string(), hl: false });
        }
        frags
    }

    /// Build an excerpt of about `width` characters around the densest cluster
    /// of matches in `text`. Returns `None` if nothing in `text` matches.
    pub fn snippet(&self, text: &str, width: usize) -> Option<Vec<Fragment>> {
        let hits: Vec<(usize, usize, usize)> =
            self.hits(text, false).into_iter().map(|(range, word)| (range.start, range.end, word)).collect();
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
        let h = Highlighter::new("recieve signing договорами invo", true);
        let text = "We will receive the invoices tomorrow according to the договору signed.";
        let s = render(&h.snippet(text, 200).unwrap());
        assert_eq!(s, "We will [receive] the [invoices] tomorrow according to the договору [signed].");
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

    /// Whole-text marking cuts words as the index does and keeps the text verbatim.
    #[test]
    fn mark_keeps_text_and_cuts_words_like_the_index() {
        let h = Highlighter::from_terms(HashMap::from([("anna".to_string(), 0), ("resume".to_string(), 1)]));
        let text = "Anna  Lee <anna.lee@example.com>: Résumé, annam";
        let frags = h.mark(text);
        assert_eq!(frags.iter().map(|f| f.text.as_str()).collect::<String>(), text);
        assert_eq!(render(&frags), "[Anna]  Lee <[anna].lee@example.com>: [Résumé], annam");
        assert_eq!(h.ranges(text), vec![0..4, 11..15, 34..42]);
    }

    /// A phrase is one mark across its words; the term list round-trips.
    #[test]
    fn phrase_is_one_range_and_term_list_round_trips() {
        let h = Highlighter::from_term_list(&["annual report".to_string(), "invoice".to_string()]);
        assert_eq!(
            render(&h.mark("The Annual  Report, an invoice and a report")),
            "The [Annual  Report], an [invoice] and a [report]"
        );
    }

    /// No match, or nothing to look for, gives no pieces.
    #[test]
    fn mark_is_empty_without_a_match() {
        let h = Highlighter::from_terms(HashMap::from([("invoice".to_string(), 0)]));
        assert!(h.mark("Lunch on Friday").is_empty());
        assert!(Highlighter::default().mark("invoice").is_empty());
        assert!(h.mark("").is_empty());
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
