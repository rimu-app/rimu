//! Text extraction for Pages, Numbers and Keynote documents, all zip files.
//!
//! Documents since 2013 hold `.iwa` files under `Index/`, directly or in an
//! inner `Index.zip`; older ones hold `index.xml` (Keynote: `index.apxl`).
//! The `QuickLook/Preview.pdf` some carry is not read: the text is there
//! without it, and every PDF parse takes the one PDF parser.

use crate::legacy::Sink;
use crate::zipio::{self, Archive, Budget};
use crate::{iwa, Limits};
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;

/// The most zip entries of one document that are read.
const MAX_PARTS: usize = 1000;
/// The XML files of the old formats.
const OLD_PARTS: [&str; 2] = ["index.xml", "index.apxl"];

/// Extract the text of an iWork document.
///
/// Behavior: everything read from the zip shares one budget of four times
/// the input limit, and so does everything unpacked from Snappy.
/// Inputs: the file bytes and limits. Returns the raw text, or `None` if the
/// file is not a zip or holds none of the parts above (also when encrypted).
pub(crate) fn extract(data: &[u8], limits: &Limits) -> Option<String> {
    let mut archive = zipio::open(data)?;
    let cap = limits.max_input_bytes.saturating_mul(4);
    let mut budget = Budget::new(cap, MAX_PARTS);
    let mut sink = Sink::new(limits);
    let inner = zipio::read_entry_within(&mut archive, "Index.zip", &mut budget);
    let found = match &inner {
        Some(bytes) => modern(&mut zipio::open(bytes)?, &mut budget, cap, &mut sink),
        None => modern(&mut archive, &mut budget, cap, &mut sink),
    };
    if !found {
        let name = OLD_PARTS.into_iter().find(|name| zipio::names(&archive).iter().any(|n| n == name))?;
        xml(&zipio::read_entry_within(&mut archive, name, &mut budget)?, &mut sink);
    }
    Some(sink.text)
}

/// Read the `.iwa` files of a document, the main one first, leaving out the
/// theme's slide layouts.
///
/// Inputs: the archive that holds `Index/`, the zip budget, the Snappy
/// allowance and the output. Returns whether there was any such file.
fn modern(archive: &mut Archive<'_>, budget: &mut Budget, mut allowance: usize, sink: &mut Sink) -> bool {
    let mut names: Vec<String> =
        zipio::names(archive).into_iter().filter(|n| n.starts_with("Index/") && n.ends_with(".iwa")).collect();
    let found = !names.is_empty();
    names.retain(|n| !n.starts_with("Index/MasterSlide") && !n.starts_with("Index/TemplateSlide"));
    names.sort_by_key(|n| (n != "Index/Document.iwa", n.clone()));
    for name in names {
        if sink.is_full() || budget.is_spent() || allowance == 0 {
            break;
        }
        if let Some(bytes) = zipio::read_entry_within(archive, &name, budget) {
            iwa::read(&bytes, &mut allowance, sink);
        }
    }
    found
}

/// Append the text of an old-format XML part: its character data and the
/// strings of table cells, which are attributes (`<sf:ct sfa:s="…"/>`).
///
/// Inputs: the XML and the output. Broken XML gives what was read before.
fn xml(xml: &[u8], sink: &mut Sink) {
    let mut reader = Reader::from_reader(xml);
    while !sink.is_full() {
        match reader.read_event() {
            Ok(Event::Start(e) | Event::Empty(e)) => match e.local_name().as_ref() {
                "ct" => cell(&e, sink),
                "tab" => sink.push('\t'),
                "br" | "lnbr" => sink.push('\n'),
                _ => {}
            },
            Ok(Event::End(e)) if e.local_name().as_ref() == "p" => sink.push('\n'),
            Ok(Event::Text(t)) => t.xml10_content().chars().for_each(|c| sink.push(c)),
            Ok(Event::GeneralRef(r)) => {
                let mut resolved = String::new();
                crate::ooxml::push_reference(&r, &mut resolved);
                resolved.chars().for_each(|c| sink.push(c));
            }
            Ok(Event::Eof) | Err(_) => break,
            Ok(_) => {}
        }
    }
}

/// Append the string of a table cell.
///
/// Inputs: the cell's element and the output.
fn cell(element: &BytesStart<'_>, sink: &mut Sink) {
    for attribute in element.attributes().flatten() {
        if attribute.key.local_name().as_ref() == "s" {
            if let Ok(value) = quick_xml::escape::unescape(&attribute.value) {
                sink.line(&value);
            }
        }
    }
}
