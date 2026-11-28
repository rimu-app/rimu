//! Splitting a message into embedding-sized text chunks.

/// Fraction (in percent) of a chunk window within which a sentence boundary is
/// preferred over a plain whitespace boundary.
const SENTENCE_WINDOW_PCT: usize = 35;

/// Collapse all whitespace runs to single spaces and trim.
///
/// Input: raw text. Returns the normalized text.
fn squash_ws(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Whether `c` ends a sentence.
///
/// Input: a character. Returns true for `. ! ? …`.
fn is_sentence_end(c: char) -> bool {
    matches!(c, '.' | '!' | '?' | '…')
}

/// Choose where to cut `chars[start..]` so the piece has at most `max` chars.
///
/// Prefers the last sentence end within the final [`SENTENCE_WINDOW_PCT`] of
/// the window, then the last whitespace, then a hard cut. Returns the
/// exclusive end index (always greater than `start`).
fn cut_point(chars: &[char], start: usize, max: usize) -> usize {
    let limit = start + max;
    if limit >= chars.len() {
        return chars.len();
    }
    let window_start = start + max - max * SENTENCE_WINDOW_PCT / 100;
    // Sentence end: cut after the punctuation when followed by a space.
    for i in (window_start..limit).rev() {
        if is_sentence_end(chars[i]) && chars.get(i + 1).is_none_or(|c| c.is_whitespace()) {
            return i + 1;
        }
    }
    for i in (start + 1..=limit).rev() {
        if chars[i].is_whitespace() {
            return i;
        }
    }
    limit
}

/// Build the texts to embed for one message.
///
/// The first chunk begins with the subject and attachment names; the body
/// (whitespace-normalized, truncated to roughly `chunk_chars * max_chunks`
/// characters) follows. Text is split into at most `max_chunks` chunks of at
/// most `chunk_chars` characters on sentence/whitespace boundaries (Unicode
/// aware, so Cyrillic is safe). Returns an empty vector when there is no
/// text, or when `chunk_chars` or `max_chunks` is zero.
pub fn chunks_for_message(
    subject: &str,
    body: &str,
    attachment_names: &[String],
    chunk_chars: usize,
    max_chunks: usize,
) -> Vec<String> {
    if chunk_chars == 0 || max_chunks == 0 {
        return Vec::new();
    }
    let mut head = squash_ws(subject);
    let names: Vec<String> = attachment_names.iter().map(|n| squash_ws(n)).filter(|n| !n.is_empty()).collect();
    if !names.is_empty() {
        if !head.is_empty() {
            head.push(' ');
        }
        head.push_str("[attachments: ");
        head.push_str(&names.join(", "));
        head.push(']');
    }
    let budget = chunk_chars.saturating_mul(max_chunks);
    // Only normalize as much of the body as can possibly be used.
    let body_part: String = body.chars().take(budget.saturating_mul(2).saturating_add(64)).collect();
    let body_norm = squash_ws(&body_part);
    let mut text = head;
    if !text.is_empty() && !body_norm.is_empty() {
        text.push_str(". ");
    }
    text.push_str(&body_norm);
    let chars: Vec<char> = text.chars().take(budget).collect();

    let mut out = Vec::new();
    let mut start = 0;
    while start < chars.len() && out.len() < max_chunks {
        let end = cut_point(&chars, start, chunk_chars);
        let piece: String = chars[start..end].iter().collect();
        let piece = piece.trim();
        if !piece.is_empty() {
            out.push(piece.to_string());
        }
        start = end;
        while start < chars.len() && chars[start].is_whitespace() {
            start += 1;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Everything empty gives no chunks.
    #[test]
    fn empty_everything() {
        assert!(chunks_for_message("", "", &[], 100, 3).is_empty());
        assert!(chunks_for_message("  ", " \n ", &[], 100, 3).is_empty());
    }

    /// Zero limits give no chunks.
    #[test]
    fn zero_limits() {
        assert!(chunks_for_message("s", "b", &[], 0, 3).is_empty());
        assert!(chunks_for_message("s", "b", &[], 10, 0).is_empty());
    }

    /// Empty body still embeds the subject and attachment names.
    #[test]
    fn empty_body_keeps_subject_and_attachments() {
        let c = chunks_for_message("Quarterly report", "", &["q3.pdf".into()], 200, 2);
        assert_eq!(c.len(), 1);
        assert!(c[0].contains("Quarterly report") && c[0].contains("q3.pdf"));
    }

    /// Chunks respect size and count limits and break on whitespace.
    #[test]
    fn respects_limits_and_words() {
        let body = "word ".repeat(200);
        let c = chunks_for_message("Subj", &body, &[], 50, 4);
        assert_eq!(c.len(), 4);
        for ch in &c {
            assert!(ch.chars().count() <= 50, "{ch:?}");
            assert!(ch.split(' ').all(|w| w == "word" || w == "Subj." || w == "Subj"));
        }
        assert!(c[0].starts_with("Subj"));
    }

    /// Cyrillic text splits on char boundaries without panicking.
    #[test]
    fn cyrillic_safe() {
        let body = "Добрый день, коллеги! Отправляю отчёт за квартал. ".repeat(30);
        let c = chunks_for_message("Отчёт за квартал", &body, &["отчёт.xlsx".into()], 120, 5);
        assert_eq!(c.len(), 5);
        for ch in &c {
            assert!(ch.chars().count() <= 120);
        }
        assert!(c[0].contains("отчёт.xlsx"));
    }

    /// Long unbroken text is hard-cut at the limit.
    #[test]
    fn unbroken_text_hard_cut() {
        let body = "ж".repeat(250);
        let c = chunks_for_message("", &body, &[], 100, 10);
        assert_eq!(c.iter().map(|s| s.chars().count()).collect::<Vec<_>>(), vec![100, 100, 50]);
    }

    /// Sentence boundaries are preferred near the end of the window.
    #[test]
    fn prefers_sentence_boundary() {
        let body = "Aaaa bbbb cccc dddd eeee ffff. Gggg hhhh iiii jjjj kkkk llll mmmm.";
        let c = chunks_for_message("", body, &[], 40, 5);
        assert_eq!(c[0], "Aaaa bbbb cccc dddd eeee ffff.");
    }

    /// Text beyond the budget is dropped.
    #[test]
    fn truncates_to_budget() {
        let c = chunks_for_message("", &"a b ".repeat(10_000), &[], 100, 2);
        assert_eq!(c.len(), 2);
    }
}
