//! Text extraction for OpenDocument files (ODT, ODS, ODP).

use crate::zipio;
use crate::Limits;
use quick_xml::events::Event;
use quick_xml::Reader;

/// Extract text from the `content.xml` of an OpenDocument archive.
///
/// Behavior: gathers all character data, adding a newline after paragraphs
/// (`text:p`), headings (`text:h`) and table rows, a space after table cells
/// and for `text:s`, a tab for `text:tab` and a newline for `text:line-break`.
/// Malformed XML yields whatever was read before the error.
/// Inputs: the archive bytes and limits. Returns the raw text, or `None` if
/// the archive is invalid or has no `content.xml`.
pub fn extract_odf(data: &[u8], limits: &Limits) -> Option<String> {
    let mut ar = zipio::open(data)?;
    let xml = zipio::read_entry(&mut ar, "content.xml", limits.max_input_bytes.saturating_mul(4))?;
    let mut reader = Reader::from_reader(xml.as_slice());
    let mut out = String::new();
    loop {
        match reader.read_event() {
            Ok(Event::Empty(e)) | Ok(Event::Start(e)) => match e.local_name().as_ref() {
                b"s" => out.push(' '),
                b"tab" => out.push('\t'),
                b"line-break" => out.push('\n'),
                _ => {}
            },
            Ok(Event::End(e)) => match e.local_name().as_ref() {
                b"p" | b"h" | b"table-row" => out.push('\n'),
                b"table-cell" => out.push(' '),
                _ => {}
            },
            Ok(Event::Text(t)) => {
                if let Ok(s) = t.unescape() {
                    out.push_str(&s);
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            Ok(_) => {}
        }
    }
    Some(out)
}
