//! Finding the tags of an HTML document, for changing one place of it and
//! keeping every other byte.

use std::ops::Range;

/// Elements whose content is text, whatever it looks like.
const RAW_TEXT: [&str; 8] = ["style", "script", "title", "textarea", "xmp", "iframe", "noembed", "noframes"];

/// A tag of an HTML document.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Tag<'h> {
    /// Where it stands, from its `<` to after its `>`.
    pub(crate) range: Range<usize>,
    /// The element's name, as written.
    name: &'h str,
    /// Whether it ends the element.
    pub(crate) closes: bool,
    /// The value of its `class` attribute, as written.
    class: Option<&'h str>,
}

impl Tag<'_> {
    /// Whether this is a tag of an element, in any case.
    ///
    /// Input: the element's name.
    pub(crate) fn is(&self, name: &str) -> bool {
        self.name.eq_ignore_ascii_case(name)
    }

    /// Whether the element is of a class.
    ///
    /// Input: the class.
    pub(crate) fn has_class(&self, class: &str) -> bool {
        self.class.is_some_and(|classes| classes.split_ascii_whitespace().any(|one| one.eq_ignore_ascii_case(class)))
    }
}

/// The tags of an HTML document, in order.
///
/// Input: the document. Comments, declarations, quoted attribute values and
/// the content of elements that hold only text (a style sheet) are passed
/// over, so nothing in them is taken for a tag. A tag without its end stops
/// the walk.
pub(crate) fn tags(html: &str) -> impl Iterator<Item = Tag<'_>> {
    let mut at = 0;
    std::iter::from_fn(move || loop {
        let start = at + html.get(at..)?.find('<')?;
        let rest = &html[start + 1..];
        if let Some(comment) = rest.strip_prefix("!--") {
            at = start + 4 + comment.find("-->")? + 3;
            continue;
        }
        if rest.starts_with(['!', '?']) {
            at = start + 1 + rest.find('>')? + 1;
            continue;
        }
        let closes = rest.starts_with('/');
        let name_start = start + 1 + usize::from(closes);
        if !html[name_start..].starts_with(|c: char| c.is_ascii_alphabetic()) {
            at = start + 1;
            continue;
        }
        let tag = tag_at(html, start, name_start, closes)?;
        at = tag.range.end;
        if !closes && RAW_TEXT.iter().any(|name| tag.is(name)) {
            at = raw_text_end(html, at, tag.name);
        }
        return Some(tag);
    })
}

/// Read one tag.
///
/// Inputs: the document, where the tag and its name start and whether it
/// ends an element. Returns the tag, or `None` when its `>` is missing.
fn tag_at(html: &str, start: usize, name_start: usize, closes: bool) -> Option<Tag<'_>> {
    let bytes = html.as_bytes();
    let until = |from: usize, stop: &dyn Fn(u8) -> bool| {
        bytes.get(from..)?.iter().position(|&byte| stop(byte)).map(|length| from + length)
    };
    let name_end = until(name_start, &|byte| byte.is_ascii_whitespace() || matches!(byte, b'/' | b'>'))?;
    let mut class = None;
    let mut at = name_end;
    loop {
        at = until(at, &|byte| !byte.is_ascii_whitespace() && byte != b'/')?;
        if bytes[at] == b'>' {
            let range = start..at + 1;
            return Some(Tag { range, name: &html[name_start..name_end], closes, class });
        }
        // A name may start with "=", which then belongs to it.
        let end = until(at + 1, &|byte| byte.is_ascii_whitespace() || matches!(byte, b'/' | b'>' | b'='))?;
        let attribute = &html[at..end];
        at = until(end, &|byte| !byte.is_ascii_whitespace())?;
        if bytes[at] != b'=' {
            continue;
        }
        at = until(at + 1, &|byte| !byte.is_ascii_whitespace())?;
        let (value, after) = match bytes[at] {
            quote @ (b'"' | b'\'') => {
                let close = until(at + 1, &|byte| byte == quote)?;
                (at + 1..close, close + 1)
            }
            _ => {
                let close = until(at, &|byte| byte.is_ascii_whitespace() || byte == b'>')?;
                (at..close, close)
            }
        };
        if class.is_none() && attribute.eq_ignore_ascii_case("class") {
            class = Some(&html[value]);
        }
        at = after;
    }
}

/// Where the content of an element that holds only text ends.
///
/// Inputs: the document, where the content starts and the element's name.
/// Returns where its end tag starts, or the end of the document.
fn raw_text_end(html: &str, from: usize, name: &str) -> usize {
    let content = &html.as_bytes()[from..];
    let ends = |rest: &[u8]| {
        rest.strip_prefix(b"</").is_some_and(|rest| {
            rest.get(..name.len()).is_some_and(|found| found.eq_ignore_ascii_case(name.as_bytes()))
                && rest.get(name.len()).is_none_or(|after| after.is_ascii_whitespace() || matches!(after, b'/' | b'>'))
        })
    };
    (0..content.len()).find(|&at| ends(&content[at..])).map_or(html.len(), |at| from + at)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The tags of a document as they are written.
    fn written(html: &str) -> Vec<&str> {
        tags(html).map(|tag| &html[tag.range]).collect()
    }

    #[test]
    fn what_only_looks_like_a_tag_is_passed_over() {
        assert_eq!(written("a < b <p title='a > b'>x</p> 1<2"), ["<p title='a > b'>", "</p>"]);
        assert_eq!(written("<!DOCTYPE html><!-- <b> > --><i>x"), ["<i>"]);
        assert_eq!(written("<style>a>b{} </p> <div></style ><div>"), ["<style>", "</style >", "<div>"]);
        assert_eq!(written("<title>a <b></title><br/>"), ["<title>", "</title>", "<br/>"]);
        assert_eq!(written("<style>never ended <b>"), ["<style>"]);
        assert_eq!(written("<b><p title=\"never ended>x</p>"), ["<b>"]);
        assert_eq!(written("<a href=x/y>é</a><"), ["<a href=x/y>", "</a>"]);
    }

    #[test]
    fn the_class_is_read_from_the_attribute_of_that_name() {
        let html = "<div data-class=\"one\" CLASS = 'two Three' class=four title=\"class='five'\">";
        let tag = tags(html).next().unwrap();
        assert!(tag.is("DIV") && !tag.closes && tag.has_class("two") && tag.has_class("three"));
        assert!(["one", "four", "five", "tw"].iter().all(|class| !tag.has_class(class)));
        assert!(tags("<div class=two>").next().unwrap().has_class("two"));
        assert!(!tags("<div class>").next().unwrap().has_class("two"));
    }
}
