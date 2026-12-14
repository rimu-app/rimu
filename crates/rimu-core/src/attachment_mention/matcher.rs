//! Finding the first word of the tables in parts of a text: whole words,
//! letter case ignored, the longest phrase at the earliest place.
//!
//! The tables are prepared once (folded to lower case and grouped by their
//! first two characters). The text is walked once; at each start of a word
//! only the few entries that begin with its first two characters are tried,
//! longest first, and each try stops at the first character that differs.
//! The work is linear in the text's length times a small constant (the
//! longest entry).

use std::collections::HashMap;
use std::ops::Range;
use std::sync::OnceLock;

use super::words::{Case, Entry, TABLES};

/// An entry prepared for matching.
#[derive(Debug)]
struct Pattern {
    /// The entry's characters: folded (see [`fold`]) for [`Case::Any`], as
    /// written for [`Case::Exact`].
    chars: Vec<char>,
    /// How the entry is compared.
    case: Case,
}

/// The folded form of a character: its Unicode lower case, with "ё" read as
/// "е".
///
/// Input: the character. Returns one character, or several when its lower
/// case is longer (as for "İ").
pub(crate) fn fold(c: char) -> impl Iterator<Item = char> {
    c.to_lowercase().map(|lower| if lower == 'ё' { 'е' } else { lower })
}

/// Prepare one entry.
///
/// Input: the table entry. Returns its pattern.
fn pattern(entry: &Entry) -> Pattern {
    let chars = match entry.case {
        Case::Any => entry.text.chars().flat_map(fold).collect(),
        Case::Exact => entry.text.chars().collect(),
    };
    Pattern { chars, case: entry.case }
}

/// The first two characters of an entry or of a place in the text, folded,
/// whitespace read as `' '` and hyphens as `'-'`; `'\0'` stands for a
/// missing second character.
type Key = (char, char);

/// The key of a run of characters.
///
/// Input: the characters. Returns their key, or `None` when there are none.
fn key_of(chars: impl Iterator<Item = char>) -> Option<Key> {
    let mut folded = chars.flat_map(fold).map(|c| {
        if c.is_whitespace() {
            ' '
        } else if is_hyphen(c) {
            '-'
        } else {
            c
        }
    });
    let first = folded.next()?;
    Some((first, folded.next().unwrap_or('\0')))
}

/// The prepared tables: patterns grouped by their first two folded
/// characters, longest first within a group. Built on first use.
///
/// Returns the shared index.
fn index() -> &'static HashMap<Key, Vec<Pattern>> {
    static INDEX: OnceLock<HashMap<Key, Vec<Pattern>>> = OnceLock::new();
    INDEX.get_or_init(|| {
        let mut index: HashMap<Key, Vec<Pattern>> = HashMap::new();
        for entry in TABLES.iter().flat_map(|table| table.iter()) {
            let prepared = pattern(entry);
            let Some(key) = key_of(entry.text.chars()) else {
                continue;
            };
            let group = index.entry(key).or_default();
            if !group.iter().any(|known| known.chars == prepared.chars && known.case == prepared.case) {
                group.push(prepared);
            }
        }
        for group in index.values_mut() {
            group.sort_by_key(|pattern| std::cmp::Reverse(pattern.chars.len()));
        }
        index
    })
}

/// Whether a character belongs to a word: a letter, a digit, `_`, or a
/// combining mark (an accent typed as its own character).
///
/// Input: the character. Returns `true` for a word character.
pub(crate) fn is_word_char(c: char) -> bool {
    c.is_alphanumeric() || c == '_' || is_combining_mark(c)
}

/// Whether a character is in one of the blocks of combining marks.
///
/// Input: the character. Returns `true` for a combining mark.
fn is_combining_mark(c: char) -> bool {
    matches!(c as u32, 0x0300..=0x036F | 0x1AB0..=0x1AFF | 0x1DC0..=0x1DFF | 0x20D0..=0x20FF | 0xFE20..=0xFE2F)
}

/// Whether a character is a hyphen of some kind (an entry's hyphen matches
/// any of them).
///
/// Input: the character. Returns `true` for a hyphen.
fn is_hyphen(c: char) -> bool {
    matches!(c, '-' | '\u{2010}' | '\u{2011}')
}

/// Whether the text before a word keeps it from being a word of its own:
/// a word character, a character of a path, address or tag (`/ \ @ = # & %
/// + ~ $`), or a dot right after a letter or digit ("file.attachment").
///
/// Inputs: the text and the byte offset where the word starts. Returns
/// `true` when the word must not match.
fn blocked_before(text: &str, start: usize) -> bool {
    let mut before = text[..start].chars().rev();
    match before.next() {
        None => false,
        Some(c) if is_word_char(c) => true,
        Some('/' | '\\' | '@' | '=' | '#' | '&' | '%' | '+' | '~' | '$') => true,
        Some('.') => before.next().is_some_and(char::is_alphanumeric),
        Some(_) => false,
    }
}

/// Whether the text after a word keeps it from being a word of its own: a
/// word character, or a character of a path or address (`/ \ @ =`).
///
/// Inputs: the text and the byte offset where the word ends. Returns `true`
/// when the word must not match.
fn blocked_after(text: &str, end: usize) -> bool {
    match text[end..].chars().next() {
        None => false,
        Some(c) => is_word_char(c) || matches!(c, '/' | '\\' | '@' | '='),
    }
}

/// Match one pattern at a place in the text.
///
/// Inputs: the text, the byte offset to start at, the byte offset the match
/// must not pass, and the pattern. A space in the pattern takes one or more
/// whitespace characters, a hyphen a hyphen or whitespace. Returns the byte
/// offset where the match ends, or `None`.
fn match_at(text: &str, start: usize, limit: usize, pattern: &Pattern) -> Option<usize> {
    let mut chars = text[start..limit].char_indices().peekable();
    let mut end = start;
    let mut p = 0;
    while p < pattern.chars.len() {
        let wanted = pattern.chars[p];
        if wanted == ' ' || wanted == '-' {
            let (offset, c) = *chars.peek()?;
            if wanted == '-' && is_hyphen(c) {
                chars.next();
                end = start + offset + c.len_utf8();
            } else if c.is_whitespace() {
                while let Some(&(offset, c)) = chars.peek() {
                    if !c.is_whitespace() {
                        break;
                    }
                    chars.next();
                    end = start + offset + c.len_utf8();
                }
            } else {
                return None;
            }
            p += 1;
            continue;
        }
        let (offset, c) = chars.next()?;
        match pattern.case {
            Case::Exact => {
                if c != wanted {
                    return None;
                }
                p += 1;
            }
            Case::Any => {
                for folded in fold(c) {
                    if pattern.chars.get(p) != Some(&folded) {
                        return None;
                    }
                    p += 1;
                }
            }
        }
        end = start + offset + c.len_utf8();
    }
    Some(end)
}

/// Find the first word or phrase of the tables in parts of a text.
///
/// Inputs: the text and the byte ranges of it to search, in order and not
/// overlapping (a match lies inside one range; the characters around it are
/// read from the whole text). Returns the byte range of the earliest match,
/// the longest entry at that place; `None` when there is none.
pub(crate) fn find_first(text: &str, parts: &[Range<usize>]) -> Option<Range<usize>> {
    let index = index();
    for part in parts {
        let mut previous_is_word = text[..part.start].chars().next_back().is_some_and(is_word_char);
        for (offset, c) in text[part.clone()].char_indices() {
            let is_word = is_word_char(c);
            let starts_word = is_word && !previous_is_word;
            previous_is_word = is_word;
            if !starts_word {
                continue;
            }
            let start = part.start + offset;
            let Some((first, second)) = key_of(text[start..part.end].chars()) else {
                continue;
            };
            // An entry's space or hyphen also takes the other one in the text.
            let keys: &[Key] = match second {
                ' ' | '-' => &[(first, ' '), (first, '-'), (first, '\0')],
                _ => &[(first, second), (first, '\0')],
            };
            if keys.iter().all(|key| !index.contains_key(key)) || blocked_before(text, start) {
                continue;
            }
            // The longest entry that matches here, over the groups tried.
            let found = keys
                .iter()
                .filter_map(|key| index.get(key))
                .filter_map(|group| {
                    group.iter().find_map(|pattern| {
                        match_at(text, start, part.end, pattern)
                            .filter(|&end| !blocked_after(text, end))
                            .map(|end| (pattern.chars.len(), end))
                    })
                })
                .max_by_key(|&(length, _)| length);
            if let Some((_, end)) = found {
                return Some(start..end);
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Search a whole text.
    ///
    /// Input: the text. Returns the matched slice, or `None`.
    fn first(text: &str) -> Option<&str> {
        find_first(text, std::slice::from_ref(&(0..text.len()))).map(|range| &text[range])
    }

    #[test]
    fn folding_reads_yo_as_ye_and_lowers_case() {
        assert_eq!(fold('Ё').collect::<String>(), "е");
        assert_eq!(fold('Ä').collect::<String>(), "ä");
        assert_eq!(fold('İ').collect::<String>(), "i\u{307}");
    }

    #[test]
    fn the_longest_entry_at_the_earliest_place_wins() {
        assert_eq!(first("Voici en pièce jointe le devis"), Some("en pièce jointe"));
        assert_eq!(first("Файл во вложении."), Some("во вложении"));
        assert_eq!(first("Anbei, im Anhang"), Some("Anbei"));
    }

    #[test]
    fn spaces_and_hyphens_in_entries_take_runs_of_whitespace() {
        assert_eq!(first("im\u{a0}\u{a0}Anhang"), Some("im\u{a0}\u{a0}Anhang"));
        assert_eq!(first("ci joint"), Some("ci joint"));
        assert_eq!(first("ci\u{2011}joint"), Some("ci\u{2011}joint"));
    }

    #[test]
    fn a_match_stays_inside_its_part_and_reads_the_neighbours_from_the_text() {
        let text = "xattached attached";
        assert_eq!(find_first(text, std::slice::from_ref(&(1..9))), None);
        assert_eq!(find_first(text, std::slice::from_ref(&(10..18))), Some(10..18));
        // "во" in one part and "вложении" in the next: only the single word.
        let text = "во вложении";
        let split = "во".len();
        assert_eq!(find_first(text, &[0..split, split + 1..text.len()]), Some(split + 1..text.len()));
    }

    #[test]
    fn exact_entries_need_their_case() {
        assert_eq!(first("Voir PJ."), Some("PJ"));
        assert_eq!(first("voir pj."), None);
        assert_eq!(first("Pj"), None);
    }

    #[test]
    fn paths_addresses_and_dotted_names_block_a_word() {
        for text in ["files/attachments/1", "a\\attached", "x@attachment", "attachment@x", "file.attachment", "#attach"]
        {
            assert_eq!(first(text), None, "{text}");
        }
        assert_eq!(first("...attached"), Some("attached"));
        assert_eq!(first("see attachment.pdf"), Some("attachment"));
    }
}
