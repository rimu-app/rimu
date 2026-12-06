//! Text extraction for Office Open XML files (DOCX, XLSX, PPTX).

use crate::zipio::{self, Archive};
use crate::Limits;
use quick_xml::escape::resolve_predefined_entity;
use quick_xml::events::{BytesRef, Event};
use quick_xml::Reader;

/// Collect text from OOXML parts.
///
/// Behavior: gathers the content of every `t` element (`w:t`, `a:t`, `x:t`),
/// adds a newline after paragraphs (`p`), shared strings (`si`) and rows
/// (`row`), a space after cells (`c`), a tab for `tab` and a newline for
/// `br`/`cr`. References are resolved as [`push_reference`] does. Malformed
/// XML yields whatever was read before the error.
/// Inputs: the XML bytes. Returns the raw text (not normalized).
pub fn xml_text(xml: &[u8]) -> String {
    let mut reader = Reader::from_reader(xml);
    let mut out = String::new();
    let mut in_t = false;
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => match e.local_name().as_ref() {
                "t" => in_t = true,
                "tab" => out.push('\t'),
                "br" | "cr" => out.push('\n'),
                _ => {}
            },
            Ok(Event::Empty(e)) => match e.local_name().as_ref() {
                "tab" => out.push('\t'),
                "br" | "cr" => out.push('\n'),
                "c" => out.push(' '),
                _ => {}
            },
            Ok(Event::End(e)) => match e.local_name().as_ref() {
                "t" => in_t = false,
                "p" | "si" | "row" => out.push('\n'),
                "c" => out.push(' '),
                _ => {}
            },
            Ok(Event::Text(t)) if in_t => out.push_str(&t.xml10_content()),
            Ok(Event::GeneralRef(r)) if in_t => push_reference(&r, &mut out),
            Ok(Event::CData(t)) if in_t => out.push_str(&t),
            Ok(Event::Eof) | Err(_) => break,
            Ok(_) => {}
        }
    }
    out
}

/// Append the character a reference such as `&amp;` or `&#1055;` stands for.
///
/// Inputs: the reference and the output buffer. Character references and the
/// five predefined XML entities are resolved; any other reference adds nothing.
pub(crate) fn push_reference(reference: &BytesRef<'_>, out: &mut String) {
    if let Ok(Some(ch)) = reference.resolve_char_ref() {
        out.push(ch);
    } else if let Some(text) = resolve_predefined_entity(reference) {
        out.push_str(text);
    }
}

/// The most parts of one document that are read; later parts are ignored.
const MAX_PARTS: usize = 1000;

/// Append the text of each named part to `out`, stopping once `out` is large enough.
///
/// Behavior: all parts together may decompress at most `cap` bytes and at
/// most [`MAX_PARTS`] parts are read; once either is used up the remaining
/// parts are skipped and the text gathered so far stands.
/// Inputs: the archive, part names in desired order, the decompressed byte
/// cap for the whole document, the output byte budget and the output buffer.
/// Returns whether any part was read.
fn append_parts(archive: &mut Archive<'_>, parts: &[String], cap: usize, budget: usize, out: &mut String) -> bool {
    let mut any = false;
    let mut allowance = zipio::Budget::new(cap, MAX_PARTS);
    for name in parts {
        if out.len() > budget || allowance.is_spent() {
            break;
        }
        if let Some(xml) = zipio::read_entry_within(archive, name, &mut allowance) {
            any = true;
            out.push_str(&xml_text(&xml));
        }
    }
    any
}

/// Names of archive entries starting with `prefix` and ending with `.xml`,
/// ordered by the number embedded in the file name (slide2 before slide10).
///
/// Inputs: the archive and the name prefix. Returns the sorted names.
fn numbered_parts(archive: &Archive<'_>, prefix: &str) -> Vec<String> {
    let mut v: Vec<(u64, String)> = zipio::names(archive)
        .into_iter()
        .filter(|n| n.starts_with(prefix) && n.ends_with(".xml"))
        .map(|n| {
            let digits: String = n
                .trim_end_matches(".xml")
                .chars()
                .rev()
                .take_while(char::is_ascii_digit)
                .collect::<Vec<_>>()
                .into_iter()
                .rev()
                .collect();
            (digits.parse().unwrap_or(0), n)
        })
        .collect();
    v.sort();
    v.into_iter().map(|(_, n)| n).collect()
}

/// Extract paragraph text from a DOCX file.
///
/// Inputs: the file bytes and limits. Returns the raw text, or `None` if the
/// archive is invalid or has no `word/document.xml`.
pub fn extract_docx(data: &[u8], limits: &Limits) -> Option<String> {
    let mut ar = zipio::open(data)?;
    let mut parts = vec!["word/document.xml".to_owned()];
    parts.extend(numbered_parts(&ar, "word/footnotes"));
    let mut out = String::new();
    let main = zipio::read_entry(&mut ar, &parts[0], limits.max_input_bytes.saturating_mul(4))?;
    out.push_str(&xml_text(&main));
    Some(out)
}

/// Extract cell strings from an XLSX file (shared strings plus inline strings).
///
/// Inputs: the file bytes and limits. Returns the raw text, or `None` if the
/// archive is invalid or contains neither shared strings nor worksheets.
pub fn extract_xlsx(data: &[u8], limits: &Limits) -> Option<String> {
    let mut ar = zipio::open(data)?;
    let cap = limits.max_input_bytes.saturating_mul(4);
    let budget = limits.max_output_chars.saturating_mul(4);
    let mut parts = vec!["xl/sharedStrings.xml".to_owned()];
    parts.extend(numbered_parts(&ar, "xl/worksheets/sheet"));
    let mut out = String::new();
    append_parts(&mut ar, &parts, cap, budget, &mut out).then_some(out)
}

/// Extract slide and notes text from a PPTX file, slides in numeric order.
///
/// Inputs: the file bytes and limits. Returns the raw text, or `None` if the
/// archive is invalid or contains no slides.
pub fn extract_pptx(data: &[u8], limits: &Limits) -> Option<String> {
    let mut ar = zipio::open(data)?;
    let cap = limits.max_input_bytes.saturating_mul(4);
    let budget = limits.max_output_chars.saturating_mul(4);
    let mut parts = numbered_parts(&ar, "ppt/slides/slide");
    parts.extend(numbered_parts(&ar, "ppt/notesSlides/notesSlide"));
    let mut out = String::new();
    append_parts(&mut ar, &parts, cap, budget, &mut out).then_some(out)
}
