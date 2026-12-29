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
/// Input: Markdown whose last line is complete. Returns the items that the
/// line right after it is in when it is indented far enough, the outermost
/// first. The parser of outgoing mail tells it, so an item is open here
/// exactly when it is in the mail.
pub fn open_list_items(markdown: &str) -> Vec<OpenListItem> {
    let newline = if markdown.is_empty() || markdown.ends_with('\n') { "" } else { "\n" };
    let text = format!("{markdown}{newline}{}x", " ".repeat(PROBE_INDENT));
    let probe = text.len() - 1;
    Parser::new_ext(&text, options())
        .into_offset_iter()
        .filter(|(event, range)| matches!(event, Event::Start(Tag::Item)) && range.contains(&probe))
        .map(|(_, range)| {
            // The range may begin with the item's indent, or with the end of the line before.
            let indent = text[range.start..].len() - text[range.start..].trim_start().len();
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
    use pulldown_cmark::TagEnd;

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
            ("- Outer\n\t- Inner\n", vec![2, 6]),
            ("- Outer\n    - Inner\n", vec![2, 6]),
            ("- A longer outer line\n\t- Inner\n", vec![2, 6]),
            ("10. \n", vec![4]),
            ("10.\n", vec![4]),
            ("10. \n\n", vec![]),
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

    /// Where the markers of the items around the last one of a text start.
    fn items_around_the_last(markdown: &str) -> Vec<usize> {
        let mut open: Vec<usize> = Vec::new();
        let mut around: Vec<usize> = Vec::new();
        for (event, range) in Parser::new_ext(markdown, options()).into_offset_iter() {
            match event {
                Event::Start(Tag::Item) => {
                    around.clone_from(&open);
                    open.push(range.start + markdown[range.start..].len() - markdown[range.start..].trim_start().len());
                }
                Event::End(TagEnd::Item) => {
                    open.pop();
                }
                // Nothing else holds an item's place.
                _ => {}
            }
        }
        around
    }

    #[test]
    fn a_bullet_after_any_three_lines_is_in_the_item_it_is_indented_to() {
        let lines = [
            "",
            "More",
            "    More",
            "\tMore",
            "- One",
            "10. Ten",
            "10.\tTen",
            "\t- Tab",
            "    - Four",
            "  - Two",
            "-",
            "10. ",
            "- 1. Both",
            "-     code",
            "#",
            "    # In",
            "***",
            "> Quote",
            "1. A",
            "      1. Six",
        ];
        let mut checked = 0;
        for first in lines {
            for second in lines {
                for third in lines {
                    let markdown = format!("{first}\n{second}\n{third}\n");
                    let items = open_list_items(&markdown);
                    for (depth, item) in items.iter().enumerate() {
                        let nested = format!("{markdown}{}- Last", " ".repeat(item.text_column));
                        let expected: Vec<usize> = items[..=depth].iter().map(|item| item.start).collect();
                        assert_eq!(items_around_the_last(&nested), expected, "{nested:?}");
                        checked += 1;
                    }
                }
            }
        }
        assert!(checked > 5000, "{checked}");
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
