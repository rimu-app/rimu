//! Which list items of a Markdown text are open at its end.

use pulldown_cmark::{Event, Parser, Tag};

use crate::markdown::options;

/// A list item that the next line of a text can belong to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OpenListItem {
    /// Where its marker starts, in UTF-16 units.
    pub start: usize,
    /// The column its text starts at: how far a line is indented to be in it.
    pub text_column: usize,
}

/// Further right than the text of any item, so that a line there belongs to
/// all that are open.
const PROBE_INDENT: usize = 1000;

/// Finds the list items that are open at the end of a text.
///
/// Input: Markdown whose last line is complete. Returns the items that a
/// paragraph after it is in when it is indented far enough, the outermost
/// first. The parser of outgoing mail tells it, so an item is open here
/// exactly when it is in the mail.
pub fn open_list_items(markdown: &str) -> Vec<OpenListItem> {
    let probe = markdown.len() + 2 + PROBE_INDENT;
    let text = format!("{markdown}\n\n{}x", " ".repeat(PROBE_INDENT));
    Parser::new_ext(&text, options())
        .into_offset_iter()
        .filter(|(event, range)| matches!(event, Event::Start(Tag::Item)) && range.contains(&probe))
        .map(|(_, range)| {
            // The range may begin with the item's indent.
            let indent = text[range.start..].len() - text[range.start..].trim_start_matches([' ', '\t']).len();
            let start = range.start + indent;
            OpenListItem { start: text[..start].encode_utf16().count(), text_column: text_column(&text, start) }
        })
        .collect()
}

/// The column where the text of an item starts.
///
/// Inputs: the Markdown and the byte its marker starts at. Tab stops are
/// every four columns. An item that begins with an empty line or with code
/// has its text one column after the marker.
fn text_column(text: &str, marker: usize) -> usize {
    let advance = |column: usize, character: char| if character == '\t' { (column / 4 + 1) * 4 } else { column + 1 };
    let line = text[..marker].rfind('\n').map_or(0, |newline| newline + 1);
    let rest = text[marker..].lines().next().unwrap_or_default();
    let digits = rest.len() - rest.trim_start_matches(|c: char| c.is_ascii_digit()).len();
    // The bullet, or the sign after the number.
    let marker_end = text[line..marker].chars().fold(0, advance) + digits + 1;
    let after = &rest[(digits + 1).min(rest.len())..];
    let spaces = after.len() - after.trim_start_matches([' ', '\t']).len();
    let column = after[..spaces].chars().fold(marker_end, advance);
    if spaces == after.len() || column - marker_end > 4 {
        marker_end + 1
    } else {
        column
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::markdown::markdown_to_email;

    /// The text columns of the items open at the end of a text.
    fn columns(markdown: &str) -> Vec<usize> {
        open_list_items(markdown).iter().map(|item| item.text_column).collect()
    }

    #[test]
    fn a_line_goes_on_with_the_items_open_before_it() {
        for (markdown, expected) in [
            ("", vec![]),
            ("Hello\n", vec![]),
            ("10. Outer\n", vec![4]),
            ("10. Outer", vec![4]),
            ("10.\tOuter\n", vec![4]),
            ("-\tOuter\n", vec![4]),
            ("100.\tOuter\n", vec![8]),
            ("10.     code\n", vec![4]),
            ("- Outer\n\n", vec![2]),
            ("10. Outer\n    - Inner\n", vec![4, 6]),
            ("- 1. Both\n", vec![2, 5]),
            ("10. Outer\n    More\n", vec![4]),
            ("10. Outer\nMore\n", vec![4]),
            ("10. Outer\n\n    More\n\n", vec![4]),
            ("10. Outer\n\tMore\n", vec![4]),
            ("10. Outer\n    - Inner\n\n    More\n", vec![4]),
            ("10. Outer\n    ---\n    More\n", vec![4]),
            ("10. Outer\n    ```\n- code\n", vec![2]),
            ("10. Outer\n    ```\n    - code\n", vec![4]),
        ] {
            assert_eq!(columns(markdown), expected, "{markdown:?}");
        }
    }

    #[test]
    fn a_block_at_the_margin_closes_the_items_before_it() {
        for block in
            ["\nMore", "#", "# More", "###", "***", "---", "___", "* * *", "> More", "```\n- code\n```", "~~~", "<div>"]
        {
            assert_eq!(columns(&format!("10. Outer\n{block}\n")), [0usize; 0], "{block:?}");
        }
        assert_eq!(columns("```\n- code\n"), [0usize; 0]);
    }

    #[test]
    fn a_number_inside_a_paragraph_is_no_item() {
        assert_eq!(columns("More\n10. Outer\n"), [0usize; 0]);
        assert_eq!(columns("More\n1. Outer\n"), [3]);
        assert_eq!(columns("9. Previous\n10. Outer\n"), [4]);
    }

    #[test]
    fn an_item_is_named_by_its_marker_in_utf16() {
        let items = open_list_items("Привет 😀\n\n - Outer\n   - Inner\n");
        assert_eq!(items.iter().map(|item| item.start).collect::<Vec<_>>(), [12, 23]);
    }

    #[test]
    fn a_line_at_the_text_column_is_in_the_item_in_the_mail() {
        for markdown in [
            "10. Outer",
            "10.\tOuter",
            "-\tOuter",
            "  10) Outer\nMore",
            "- Outer\n\n  More\n",
            "10.     code",
            "1.  Two",
        ] {
            let [item] = open_list_items(markdown)[..] else { panic!("{markdown:?}") };
            let nested = format!("{markdown}\n\n{}- Inner", " ".repeat(item.text_column));
            let html = markdown_to_email(&nested).html;
            assert!(html.contains("<li>Inner</li>\n</ul>\n</li>"), "{markdown:?}: {html}");
        }
    }
}
