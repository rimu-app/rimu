//! Cutting text into words, for the index, the query and the highlighting.
//!
//! Most text is cut at spaces and punctuation. Chinese, Japanese, Korean,
//! Thai, Lao, Khmer and Burmese put words together without spaces (Korean:
//! particles and compounds), so a word there has no visible edges. Their
//! characters are indexed one by one and in overlapping pairs: "請求書" is
//! 請, 請求, 求, 求書, 書. A query for it looks for 請求 followed by 求書, which
//! finds it inside any sentence, without a dictionary.
//!
//! Russian ё is written as е here: people type either for the same word.

use std::iter::Peekable;
use std::ops::Range;

use tantivy::tokenizer::{Token, TokenStream, Tokenizer};

use crate::schema::folded;

/// Whether `c` belongs to a script written without spaces between words.
///
/// Digits of these scripts are not included: numbers have edges. Returns
/// true for the letters and the marks that go with them.
fn is_unspaced(c: char) -> bool {
    // Nothing before Thai: most text is decided here.
    c >= '\u{0E01}'
        && matches!(c,
            // Thai, Lao.
            '\u{0E01}'..='\u{0E3A}' | '\u{0E40}'..='\u{0E4E}' | '\u{0E81}'..='\u{0ECE}'
            // Burmese, Khmer.
            | '\u{1000}'..='\u{103F}' | '\u{1050}'..='\u{108F}' | '\u{1780}'..='\u{17D3}'
            // Hangul: letters, syllables.
            | '\u{1100}'..='\u{11FF}' | '\u{3131}'..='\u{318E}' | '\u{AC00}'..='\u{D7A3}'
            // Hiragana, Katakana (with ー and the half-width forms).
            | '\u{3041}'..='\u{3096}' | '\u{3099}'..='\u{309A}' | '\u{309D}'..='\u{309F}'
            | '\u{30A1}'..='\u{30FA}' | '\u{30FC}'..='\u{30FF}' | '\u{31F0}'..='\u{31FF}'
            | '\u{FF66}'..='\u{FF9F}'
            // Han, with 々 and 〇.
            | '\u{3005}' | '\u{3007}' | '\u{3400}'..='\u{4DBF}' | '\u{4E00}'..='\u{9FFF}'
            | '\u{F900}'..='\u{FAFF}' | '\u{20000}'..='\u{323AF}')
}

/// The smallest piece text is cut into: a word with edges, or one character
/// of a script without spaces.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Unit {
    /// Where it is, in bytes.
    pub(crate) range: Range<usize>,
    /// It is a character of a script without spaces.
    pub(crate) unspaced: bool,
    /// It follows the unit before it with nothing in between.
    pub(crate) joined: bool,
}

/// Iterator over the [`Unit`]s of a text, in order.
#[derive(Debug, Clone)]
pub(crate) struct Units<'a> {
    /// The whole text.
    text: &'a str,
    /// Where to go on, in bytes.
    at: usize,
}

/// Cut `text` into units; everything that is neither a letter nor a digit is
/// left out.
///
/// Returns the iterator.
pub(crate) fn units(text: &str) -> Units<'_> {
    Units { text, at: 0 }
}

impl Iterator for Units<'_> {
    type Item = Unit;

    /// Returns the next unit, or `None` at the end of the text.
    fn next(&mut self) -> Option<Unit> {
        let rest = &self.text[self.at..];
        let (skipped, first) = rest.char_indices().find(|&(_, c)| c.is_alphanumeric() || is_unspaced(c))?;
        let start = self.at + skipped;
        let unspaced = is_unspaced(first);
        let end = if unspaced {
            start + first.len_utf8()
        } else {
            self.text[start..]
                .char_indices()
                .find(|&(_, c)| !c.is_alphanumeric() || is_unspaced(c))
                .map_or(self.text.len(), |(length, _)| start + length)
        };
        let joined = skipped == 0 && start > 0;
        self.at = end;
        Some(Unit { range: start..end, unspaced, joined })
    }
}

/// The tokenizer of every text field: one token per unit, and for two
/// characters of a script without spaces that stand together a token of both
/// at the position of the first.
#[derive(Debug, Clone, Default)]
pub(crate) struct WordTokenizer {
    /// The current token, kept for its buffer.
    token: Token,
}

impl Tokenizer for WordTokenizer {
    type TokenStream<'a> = WordStream<'a>;

    /// Returns the stream of tokens of `text`.
    fn token_stream<'a>(&'a mut self, text: &'a str) -> WordStream<'a> {
        self.token.reset();
        WordStream { text, units: units(text).peekable(), single: None, token: &mut self.token }
    }
}

/// The tokens [`WordTokenizer`] cuts a text into.
pub(crate) struct WordStream<'a> {
    /// The whole text.
    text: &'a str,
    /// The units not yet read.
    units: Peekable<Units<'a>>,
    /// Start of the single character the last token was, whose pair with the
    /// next character comes next.
    single: Option<usize>,
    /// The current token.
    token: &'a mut Token,
}

impl WordStream<'_> {
    /// Make the text at `range` the current token, ё written as е.
    fn set(&mut self, range: Range<usize>) {
        self.token.text.clear();
        self.token.text.extend(self.text[range.clone()].chars().map(|c| match c {
            'ё' => 'е',
            'Ё' => 'Е',
            // Every other character stays as it is.
            _ => c,
        }));
        self.token.offset_from = range.start;
        self.token.offset_to = range.end;
    }
}

impl TokenStream for WordStream<'_> {
    /// Move to the next token. Returns false when there is none.
    fn advance(&mut self) -> bool {
        if let Some(start) = self.single.take() {
            let next = self.units.peek().filter(|next| next.unspaced && next.joined).map(|next| next.range.end);
            if let Some(end) = next {
                self.set(start..end);
                return true;
            }
        }
        let Some(unit) = self.units.next() else { return false };
        self.single = unit.unspaced.then_some(unit.range.start);
        // The first token's position is 0: a reset token has the largest number.
        self.token.position = self.token.position.wrapping_add(1);
        self.set(unit.range);
        true
    }

    /// Returns the current token.
    fn token(&self) -> &Token {
        self.token
    }

    /// Returns the current token, for the filters after this one.
    fn token_mut(&mut self) -> &mut Token {
        self.token
    }
}

/// A stretch of query text without a gap, as it is searched.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Chunk {
    /// A word with edges: one index term, which may be expanded.
    Word {
        /// The term.
        term: String,
        /// Its position in the text, counted in units.
        position: usize,
    },
    /// Text with characters of a script without spaces ("請求書", "3月"). It
    /// has no edges, so it is matched wherever its terms stand together.
    Run {
        /// The text, folded as its terms are.
        text: String,
        /// The terms to look for, with their positions in the text: pairs of
        /// neighbours, a single character only when it has none.
        terms: Vec<(usize, String)>,
    },
}

impl Chunk {
    /// The terms of the chunk with their positions, for a phrase.
    ///
    /// Returns them in order.
    pub(crate) fn terms(&self) -> Vec<(usize, String)> {
        match self {
            Chunk::Word { term, position } => vec![(*position, term.clone())],
            Chunk::Run { terms, .. } => terms.clone(),
        }
    }

    /// The chunk as one entry of a highlight list.
    ///
    /// Returns the folded text.
    pub(crate) fn text(&self) -> &str {
        match self {
            Chunk::Word { term, .. } => term,
            Chunk::Run { text, .. } => text,
        }
    }
}

/// Cut query text into chunks.
///
/// Words the index drops (over 40 bytes) are left out. Returns the chunks in
/// order.
pub(crate) fn chunks(text: &str) -> Vec<Chunk> {
    let mut out = Vec::new();
    let mut stretch: Vec<(usize, Unit)> = Vec::new();
    for (position, unit) in units(text).enumerate() {
        if !unit.joined {
            out.extend(chunk(text, &stretch));
            stretch.clear();
        }
        stretch.push((position, unit));
    }
    out.extend(chunk(text, &stretch));
    out
}

/// Make a chunk of units that stand together.
///
/// Inputs: the text and the units with their positions. Returns `None` when
/// there are none, or none that the index keeps.
fn chunk(text: &str, stretch: &[(usize, Unit)]) -> Option<Chunk> {
    let fold = |range: Range<usize>| folded(&text[range]);
    if let [(position, unit)] = stretch {
        if !unit.unspaced {
            return Some(Chunk::Word { term: fold(unit.range.clone())?, position: *position });
        }
    }
    let mut terms = Vec::new();
    for (i, (position, unit)) in stretch.iter().enumerate() {
        let before = i.checked_sub(1).is_some_and(|before| stretch[before].1.unspaced);
        let after = stretch.get(i + 1).filter(|(_, next)| next.unspaced);
        let term = match (unit.unspaced, after) {
            (true, Some((_, next))) => fold(unit.range.start..next.range.end),
            // The pair before holds it already.
            (true, None) if before => None,
            (true, None) | (false, _) => fold(unit.range.clone()),
        };
        terms.extend(term.map(|term| (*position, term)));
    }
    let whole = stretch.iter().filter_map(|(_, unit)| fold(unit.range.clone())).collect();
    (!terms.is_empty()).then_some(Chunk::Run { text: whole, terms })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::schema::analyzer;

    /// The tokens of `text` as `position:term`, joined by spaces.
    fn indexed(text: &str) -> String {
        let mut analyzer = analyzer();
        let mut stream = analyzer.token_stream(text);
        let mut out = Vec::new();
        while stream.advance() {
            let token = stream.token();
            assert!(text.is_char_boundary(token.offset_from) && text.is_char_boundary(token.offset_to));
            out.push(format!("{}:{}", token.position, token.text));
        }
        out.join(" ")
    }

    /// The terms a query for `text` looks for, written the same way.
    fn searched(text: &str) -> String {
        let terms = chunks(text).into_iter().flat_map(|chunk| chunk.terms());
        terms.map(|(position, term)| format!("{position}:{term}")).collect::<Vec<_>>().join(" ")
    }

    /// Characters without spaces between them are indexed alone and in
    /// pairs, at the position of the first; other words as they are.
    #[test]
    fn text_without_spaces_is_indexed_in_pairs() {
        assert_eq!(indexed("請求書"), "0:請 0:請求 1:求 1:求書 2:書");
        assert_eq!(indexed("A社の Ёлка, 猫"), "0:a 1:社 1:社の 2:の 3:елка 4:猫");
        assert_eq!(indexed("2026年3月"), "0:2026 1:年 2:3 3:月");
        assert_eq!(indexed("don't stop"), "0:don 1:t 2:stop");
        assert_eq!(indexed(" .,"), "");
    }

    /// A query looks for the pairs, for a single character only when it
    /// stands alone, at the positions the index has.
    #[test]
    fn a_query_looks_for_pairs() {
        assert_eq!(searched("請求書"), "0:請求 1:求書");
        assert_eq!(searched("猫"), "0:猫");
        assert_eq!(searched("第3四半期 report"), "0:第 1:3 2:四半 3:半期 5:report");
        assert_eq!(chunks("Ещё 3月").iter().map(Chunk::text).collect::<Vec<_>>(), ["еще", "3月"]);
        assert_eq!(chunks(&"x".repeat(41)), Vec::new());
    }

    /// Every script written without spaces is cut into its characters.
    #[test]
    fn every_unspaced_script_is_recognised() {
        for text in ["会议", "々〇", "ひらがな", "サーバー", "ｻｰﾊﾞｰ", "회의", "เที่ยว", "ສະບາຍ", "မြန်မာ", "ខ្មែរ", "𠮷野"]
        {
            assert_eq!(units(text).count(), text.chars().count(), "{text}");
            assert!(units(text).all(|unit| unit.unspaced), "{text}");
        }
        for text in ["договор", "résumé", "Ελλάδα", "עברית", "العربية", "๑๒๓", "123"] {
            assert_eq!(units(text).map(|unit| unit.unspaced).collect::<Vec<_>>(), [false], "{text}");
        }
    }
}
