//! Plain-text mail as Markdown.
//!
//! The text stays as it was typed: lists, quote marks and the addresses in it
//! mean the same in Markdown. Whatever else Markdown would take for markup
//! (a heading, emphasis, a table, raw HTML) is escaped, paragraph by
//! paragraph, so that no word changes. Lines between two code fences stay a
//! code block.

use pulldown_cmark::{Event, Parser, Tag, TagEnd};

use crate::draft_markdown::{escaped, lightly_escaped};
use crate::links::clean_links_in;
use crate::markdown::{destination_is_safe, options};

/// A line of a mail with its quote depth.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct QuotedLine {
    /// How many messages down it is quoted.
    pub(crate) depth: usize,
    /// The text without quote marks.
    pub(crate) text: String,
}

/// Writes the lines of a plain-text mail as Markdown.
///
/// Input: the lines. Returns the Markdown without blank lines around it.
pub(crate) fn plain_to_markdown(lines: &[QuotedLine]) -> String {
    let mut out: Vec<String> = Vec::new();
    let mut last_depth = 0;
    let mut has_gap = false;
    for run in lines.chunk_by(|one, other| one.depth == other.depth) {
        let depth = run[0].depth;
        let marks = "> ".repeat(depth);
        let texts: Vec<&str> = run.iter().map(|line| line.text.as_str()).collect();
        let written = run_markdown(&texts);
        if written.is_empty() {
            has_gap = true;
            continue;
        }
        // Without a blank line, text after a quote would still belong to it.
        if out.last().is_some_and(|line| !line.trim_end_matches(['>', ' ']).is_empty())
            && (depth != last_depth || has_gap)
        {
            out.push("> ".repeat(depth.min(last_depth)).trim_end().to_string());
        }
        out.extend(written.iter().map(|line| format!("{marks}{line}").trim_end().to_string()));
        last_depth = depth;
        has_gap = false;
    }
    out.join("\n")
}

/// Writes lines of one quote depth: code blocks as they are, and each
/// paragraph by [`paragraph`]. Returns the lines, none blank at either end
/// and no two blank ones in a row.
fn run_markdown(lines: &[&str]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut open: Vec<String> = Vec::new();
    let mut index = 0;
    let last_fence = lines.iter().rposition(|line| line.trim_end() == "```").unwrap_or(0);
    let end = |open: &mut Vec<String>, out: &mut Vec<String>| {
        if !open.is_empty() {
            out.extend(paragraph(&std::mem::take(open)));
            out.push(String::new());
        }
    };
    while index < lines.len() {
        if let Some(length) = (index < last_fence).then(|| code_block(&lines[index..])).flatten() {
            end(&mut open, &mut out);
            out.extend(lines[index..index + length].iter().map(|line| line.trim_end().to_string()));
            out.push(String::new());
            index += length;
            continue;
        }
        let line = clean_links_in(lines[index].trim_end()).replace('\u{a0}', " ").replace('\t', "    ");
        if line.trim().is_empty() {
            end(&mut open, &mut out);
        } else {
            open.push(line);
        }
        index += 1;
    }
    end(&mut open, &mut out);
    out.pop();
    out
}

/// How many lines the code block takes that starts here: from a line of
/// three backquotes, perhaps with the name of a language, to the next line of
/// just three. `None` when no such block starts here.
fn code_block(lines: &[&str]) -> Option<usize> {
    let language = lines.first()?.trim_end().strip_prefix("```")?;
    let is_name = language.chars().all(|c| c.is_ascii_alphanumeric() || "+-#".contains(c));
    if !is_name || language.len() > 20 {
        return None;
    }
    lines.iter().skip(1).position(|line| line.trim_end() == "```").map(|end| end + 2)
}

/// Writes a paragraph: as typed where Markdown reads it that way, else with
/// the lines escaped that it does not, else with all of them.
fn paragraph(lines: &[String]) -> Vec<String> {
    let indent = lines.iter().map(|line| line.len() - line.trim_start().len()).min().unwrap_or(0);
    let typed: Vec<String> = lines.iter().map(|line| line[indent..].to_string()).collect();
    if reads_as_typed(&typed) {
        return typed;
    }
    let is_plain = |line: &String| {
        let line = [line.trim_start().to_string()];
        let after = ["x".to_string(), line[0].clone()];
        reads_as_typed(&line) && reads_as_typed(&after)
    };
    let some: Vec<String> = typed
        .iter()
        .map(|line| if is_plain(line) { line.trim_start().to_string() } else { lightly_escaped(line.trim_start()) })
        .collect();
    let wanted: String = typed.concat();
    if text_of(&some).is_some_and(|text| same_words(&text, &wanted)) {
        return some;
    }
    typed.iter().map(|line| escaped(line.trim_start())).collect()
}

/// Whether two texts are the same but for white space and the brackets around
/// an address.
fn same_words(one: &str, other: &str) -> bool {
    let shown = |c: &char| !c.is_whitespace() && !matches!(c, '<' | '>');
    one.chars().filter(shown).eq(other.chars().filter(shown))
}

/// Whether Markdown reads lines as they were typed: as text, addresses and
/// the items of lists.
fn reads_as_typed(lines: &[String]) -> bool {
    let is_item = |line: &str| {
        let line = line.trim_start();
        let digits = line.chars().take_while(char::is_ascii_digit).count();
        let mark = if digits > 0 { digits } else { 0 };
        let signs: &[char] = if digits > 0 { &['.', ')'] } else { &['-', '*', '+'] };
        line[mark..].starts_with(signs).then(|| line[mark + 1..].to_string())
    };
    let markdown = lines.join("\n");
    let mut text = String::new();
    let mut items = 0;
    for event in Parser::new_ext(&markdown, options()) {
        match event {
            Event::Start(Tag::Item) => items += 1,
            Event::Start(Tag::Paragraph | Tag::List(_)) | Event::End(_) | Event::SoftBreak => {}
            Event::Start(Tag::Link { dest_url, .. }) if is_shown(&markdown, &dest_url) => {}
            Event::Text(part) => text.push_str(&part),
            // Any other event means Markdown reads more than text.
            _ => return false,
        }
    }
    let marked: Vec<Option<String>> = lines.iter().map(|line| is_item(line)).collect();
    let all_items = items == marked.iter().flatten().count();
    if items > 0 && !all_items {
        return false;
    }
    let wanted: String = lines
        .iter()
        .zip(marked)
        .map(|(line, item)| if items > 0 { item.unwrap_or_else(|| line.clone()) } else { line.clone() })
        .collect();
    same_words(&text, &wanted)
}

/// Whether a link is an address in angle brackets that is safe to follow:
/// one that goes where it says.
fn is_shown(markdown: &str, destination: &str) -> bool {
    markdown.contains(&format!("<{destination}>")) && destination_is_safe(destination, false)
}

/// The text of escaped lines; `None` when they are more than text and
/// addresses.
fn text_of(lines: &[String]) -> Option<String> {
    let markdown = lines.join("\n");
    let mut text = String::new();
    for event in Parser::new_ext(&markdown, options()) {
        match event {
            Event::Start(Tag::Paragraph) | Event::End(TagEnd::Paragraph | TagEnd::Link) | Event::SoftBreak => {}
            Event::Start(Tag::Link { dest_url, .. }) if is_shown(&markdown, &dest_url) => {}
            Event::Text(part) => text.push_str(&part),
            // Any other event means Markdown reads more than text.
            _ => return None,
        }
    }
    Some(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A plain text without quotes as Markdown.
    fn markdown(text: &str) -> String {
        let lines: Vec<QuotedLine> = text.lines().map(|line| QuotedLine { depth: 0, text: line.to_string() }).collect();
        plain_to_markdown(&lines)
    }

    #[test]
    fn what_was_typed_stays() {
        for text in [
            "Hi Anna,\nsee you at 5 * 3 = 15 and snake_case.\n\nBest,\nTomás",
            "- one\n- two\n  more\n    - deep\n\n1. first\n2. second",
            "See <https://x.example/a_b_c> and https://x.example/a_b_c or <a@fair.example>.",
            "```rust\nlet a = *b;\n\n# c\n```\n\nDone",
            "R&D and AT&T, [1] (see below)",
        ] {
            assert_eq!(markdown(text), text);
        }
    }

    #[test]
    fn what_markdown_would_change_is_escaped() {
        assert_eq!(markdown("# no heading\ntext"), "\\# no heading\ntext");
        assert_eq!(markdown("*not* bold\nplain"), "\\*not\\* bold\nplain");
        assert_eq!(markdown("    indented"), "indented");
        assert_eq!(markdown("Title\n====="), "Title\n\\=====");
        assert_eq!(markdown("[x](javascript:y)"), "\\[x\\](javascript:y)");
        assert_eq!(markdown("<javascript:y> <b>x</b>"), "\\<javascript:y> \\<b>x\\</b>");
        assert_eq!(markdown("![x](https://x.example/a.png)"), "!\\[x\\](https://x.example/a.png)");
        assert_eq!(markdown("[x]: https://x.example"), "\\[x\\]: https://x.example");
        assert_eq!(markdown("```\nopen"), "\\`\\`\\`\nopen");
    }

    #[test]
    fn addresses_lose_their_tracking_parameters() {
        assert_eq!(
            markdown("Go to https://x.example/?utm_source=a&b=1 (or <https://x.example/?fbclid=1>)"),
            "Go to https://x.example/?b=1 (or <https://x.example/>)"
        );
    }

    /// The blank line between two quotes ends the paragraph of the first.
    #[test]
    fn a_blank_line_between_quotes_stays() {
        let line = |depth: usize, text: &str| QuotedLine { depth, text: text.to_string() };
        assert_eq!(plain_to_markdown(&[line(1, "one"), line(0, ""), line(1, "-")]), "> one\n>\n> -");
    }

    #[test]
    fn a_quote_keeps_its_marks_and_ends() {
        let line = |depth: usize, text: &str| QuotedLine { depth, text: text.to_string() };
        let lines = [
            line(0, "He wrote:"),
            line(1, "one"),
            line(1, ""),
            line(1, "# two"),
            line(2, "deep"),
            line(1, "three"),
            line(0, "My answer"),
        ];
        assert_eq!(plain_to_markdown(&lines), "He wrote:\n\n> one\n>\n> \\# two\n>\n> > deep\n>\n> three\n\nMy answer");
    }
}
