//! The lines above a copied mail: headings and header fields as Markdown.
//!
//! Subjects, names and file names come from strangers. Each is one line, and
//! Markdown reads it as nothing but its text: no link, picture, heading or
//! new line can come out of it. A line is written as it is when it reads
//! that way, else with what has a meaning escaped. Web addresses in it are
//! always broken up, since many programs make links of them by themselves.

use pulldown_cmark::{Event, LinkType, Parser, Tag, TagEnd};

use crate::draft_markdown::{escaped, lightly_escaped};
use crate::markdown::options;

/// A part of a header line.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Part<'a> {
    /// Words from the mail or from Rimu.
    Text(String),
    /// A mail address, written `<address>`.
    Address(&'a str),
}

/// A person in a header line.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HeaderPerson<'a> {
    /// The name, empty for none.
    pub name: &'a str,
    /// The address, empty for none.
    pub address: &'a str,
}

/// A heading above a mail.
///
/// Inputs: its level, 1 or 2, and its text, not trusted. Returns the line.
pub fn header_heading(level: usize, text: &str) -> String {
    line(&format!("{} ", "#".repeat(level.clamp(1, 6))), &[Part::Text(one_line(text))])
}

/// A line of the list above a mail, such as `- Date: 5 March 2026`.
///
/// Input: its text, not trusted. Returns the line.
pub fn header_item(text: &str) -> String {
    line("- ", &[Part::Text(one_line(text))])
}

/// The line of the people in a header field.
///
/// Inputs: the field's name and the people, in order, not trusted. Returns
/// `- To: Anna <anna@fair.example>, bob@fair.example`.
pub fn header_people(field: &str, people: &[HeaderPerson<'_>]) -> String {
    let mut parts = vec![Part::Text(format!("{field}: "))];
    for (index, person) in people.iter().enumerate() {
        if index > 0 {
            parts.push(Part::Text(", ".to_string()));
        }
        let (name, address) = (one_line(person.name), person.address.trim());
        if name.is_empty() || name == address {
            parts.push(Part::Text(one_line(address)));
        } else if is_simple_address(address) {
            parts.extend([Part::Text(format!("{name} ")), Part::Address(address)]);
        } else if address.is_empty() {
            parts.push(Part::Text(name));
        } else {
            parts.push(Part::Text(format!("{name} <{}>", one_line(address))));
        }
    }
    line("- ", &parts)
}

/// Text on one line: white space is one space, and characters that show
/// nothing or turn the direction of the text around are left out.
///
/// Input: the text. Returns it trimmed.
pub(crate) fn one_line(text: &str) -> String {
    let shown: String = text
        .chars()
        .filter(|c| !is_deceptive(*c))
        .map(|c| if c.is_whitespace() || c.is_control() { ' ' } else { c })
        .collect();
    shown.split(' ').filter(|word| !word.is_empty()).collect::<Vec<_>>().join(" ")
}

/// Whether a character shows nothing and can make a text look like another.
fn is_deceptive(c: char) -> bool {
    matches!(c, '\u{ad}' | '\u{61c}' | '\u{200b}' | '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}'
        | '\u{2060}'..='\u{2069}' | '\u{feff}' | '\u{e0000}'..='\u{e007f}')
}

/// Whether an address can be written `<address>`: letters, digits and the
/// signs usual in one, which Markdown reads as an address and nothing else.
pub(crate) fn is_simple_address(address: &str) -> bool {
    let usual = |text: &str, signs: &str| {
        !text.is_empty() && text.chars().all(|c| c.is_ascii_alphanumeric() || signs.contains(c))
    };
    address.split_once('@').is_some_and(|(user, host)| {
        usual(user, "._+-=") && host.split('.').all(|label| usual(label, "-") && !label.starts_with('-'))
    })
}

/// Writes a line so that Markdown reads it as its parts.
///
/// Inputs: the mark the line starts with and the parts. Returns the line,
/// escaped no more than it needs.
fn line(mark: &str, parts: &[Part<'_>]) -> String {
    let written = |escape: &dyn Fn(&str) -> String| {
        let text: String = parts
            .iter()
            .map(|part| match part {
                Part::Text(text) => without_web_links(&escape(text)),
                Part::Address(address) => format!("<{address}>"),
            })
            .collect();
        format!("{mark}{text}").trim_end().to_string()
    };
    let candidates = [written(&|text| text.to_string()), written(&lightly_escaped)];
    candidates.into_iter().find(|line| reads_as(line, mark, parts)).unwrap_or_else(|| written(&escaped))
}

/// Text in Markdown whose web addresses no program makes links of.
fn without_web_links(markdown: &str) -> String {
    let mut out = markdown.replace("://", "\\://");
    for www in ["www.", "WWW.", "Www."] {
        out = out.replace(www, &format!("{}\\.", &www[..3]));
    }
    out.replace("\\\\://", "\\://")
}

/// Whether Markdown reads a line as a heading or a list item with these
/// parts: their text, a link for each address, and nothing else.
fn reads_as(line: &str, mark: &str, parts: &[Part<'_>]) -> bool {
    let mut text = String::new();
    let mut links: Vec<String> = Vec::new();
    for event in Parser::new_ext(line, options()) {
        match event {
            Event::Start(Tag::Heading { .. }) | Event::End(TagEnd::Heading(_)) if mark.starts_with('#') => {}
            Event::Start(Tag::List(None) | Tag::Item) | Event::End(TagEnd::List(_) | TagEnd::Item) if mark == "- " => {}
            Event::Start(Tag::Link { link_type: LinkType::Email, dest_url, .. }) => links.push(dest_url.to_string()),
            Event::End(TagEnd::Link) => {}
            Event::Text(part) => text.push_str(&part),
            // Whatever else the parser finds, the line is more than its parts.
            _ => return false,
        }
    }
    let wanted: String = parts
        .iter()
        .map(|part| match part {
            Part::Text(text) => text.as_str(),
            Part::Address(address) => address,
        })
        .collect();
    let addresses = parts.iter().filter_map(|part| match part {
        Part::Text(_) => None,
        Part::Address(address) => Some(address.to_string()),
    });
    text == wanted.trim_end() && addresses.eq(links)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plain_words_stay_as_they_are() {
        assert_eq!(
            header_heading(1, "Re: Q1 roadmap draft (v2) - 50% of snake_case, C++"),
            "# Re: Q1 roadmap draft (v2) - 50% of snake_case, C++"
        );
        assert_eq!(header_item("Date: 27 November 2026, 18:20"), "- Date: 27 November 2026, 18:20");
        let people = [
            HeaderPerson { name: "Tomás Ruiz", address: "tomas@ruiz.example" },
            HeaderPerson { name: "", address: "mira_c@chen.example" },
            HeaderPerson { name: "The team", address: "" },
            HeaderPerson { name: "Ünal", address: "ünal@fair.example" },
        ];
        assert_eq!(
            header_people("To", &people),
            "- To: Tomás Ruiz <tomas@ruiz.example>, mira_c@chen.example, The team, Ünal <ünal@fair.example>"
        );
    }

    /// Whatever a stranger writes in a subject, a name or a file name, it is
    /// read as text on its line.
    #[test]
    fn nothing_but_text_comes_out_of_what_strangers_wrote() {
        for text in [
            "[click](https://evil.example)",
            "![x](https://evil.example/pixel.png)",
            "<https://evil.example>",
            "<img src=x onerror=alert(1)>",
            "a\n# b\r\n- c",
            "a\u{2028}# b\u{85}c",
            "# not a heading #",
            "- item",
            "1. item",
            "> quote",
            "`code` *bold* _it_ ~~s~~ **b**",
            "a | b",
            "&lt;b&gt; &#35; &copy;",
            "back\\slash \\*x\\*",
            "[x]: https://evil.example",
            "[^1]",
            "[ ] task",
            "---",
            "===",
            "```",
            "",
            "Visit https://evil.example or www.evil.example now",
            "trailing \\",
        ] {
            let person = HeaderPerson { name: text, address: "a@fair.example" };
            let odd = HeaderPerson { name: "A", address: text };
            for line in [
                header_heading(1, text),
                header_heading(2, text),
                header_item(text),
                header_people("From", &[person, person]),
                header_people("From", &[odd]),
            ] {
                assert!(!line.contains(['\n', '\r', '\u{2028}', '\u{85}']), "{line:?}");
                let mut shown = String::new();
                let mut links = 0;
                for event in Parser::new_ext(&line, options()) {
                    match event {
                        Event::Text(part) => shown.push_str(&part),
                        Event::Start(Tag::Link { link_type: LinkType::Email, dest_url, .. }) => {
                            assert_eq!(&*dest_url, "a@fair.example", "{line}");
                            links += 1;
                        }
                        Event::Start(Tag::Heading { .. } | Tag::List(None) | Tag::Item) | Event::End(_) => {}
                        other => panic!("{other:?} in {line}"),
                    }
                }
                assert!(shown.contains(&one_line(text)), "{shown:?} for {text:?}");
                assert!(links == 0 || links == 2);
                assert!(!line.contains("https://") && !line.contains("www.evil"), "{line}");
            }
        }
    }

    #[test]
    fn text_that_hides_or_turns_around_is_plain() {
        assert_eq!(one_line(" invoice\u{202e}fdp\u{200b}.exe\t \u{7} x "), "invoicefdp.exe x");
        assert_eq!(header_item("a\u{0}b"), "- a b");
    }
}
