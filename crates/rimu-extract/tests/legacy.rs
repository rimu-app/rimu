//! Legacy Office files: `.doc`, `.xls` and `.ppt`, built in memory.

mod common;

use common::{compound_file, utf16};
use rimu_extract::{extract_text, is_supported, Limits};

/// The text of a file under the default limits.
fn text_of(data: &[u8], mime: &str, name: &str) -> Option<String> {
    extract_text(data, mime, Some(name), &Limits::default())
}

/// A Word 97 document of two pieces, one of 16-bit and one of 8-bit text,
/// with `extra` set in its flags.
fn word(first: &str, second: &[u8], extra: u16) -> Vec<u8> {
    let mut document = vec![0u8; 0x200];
    document[0..4].copy_from_slice(&[0xEC, 0xA5, 0xC1, 0x00]);
    document[0x0A..0x0C].copy_from_slice(&(0x0200 | extra).to_le_bytes());
    let first_at = document.len() as u32;
    document.extend(utf16(first));
    let second_at = document.len() as u32;
    document.extend_from_slice(second);
    let wide = first.encode_utf16().count() as u32;
    let total = wide + second.len() as u32;
    let mut plc = Vec::new();
    for cp in [0, wide, total] {
        plc.extend_from_slice(&cp.to_le_bytes());
    }
    for position in [first_at, (second_at * 2) | 0x4000_0000] {
        plc.extend_from_slice(&[0, 0]);
        plc.extend_from_slice(&position.to_le_bytes());
        plc.extend_from_slice(&[0, 0]);
    }
    // A formatting run before the piece table, to be stepped over.
    let mut table = vec![0x01, 2, 0, 9, 9, 0x02];
    table.extend_from_slice(&(plc.len() as u32).to_le_bytes());
    table.extend(plc);
    document[0x1A6..0x1AA].copy_from_slice(&(table.len() as u32).to_le_bytes());
    compound_file(&[("WordDocument", &document), ("1Table", &table)])
}

/// One BIFF record.
fn record(kind: u16, body: &[u8]) -> Vec<u8> {
    let mut out = kind.to_le_bytes().to_vec();
    out.extend_from_slice(&(body.len() as u16).to_le_bytes());
    out.extend_from_slice(body);
    out
}

/// A workbook with one sheet name, a shared string split over a
/// continuation, an inline string and a formula result.
fn workbook(encrypted: bool) -> Vec<u8> {
    let mut book = record(0x0809, &[0x00, 0x06, 0x05, 0x00]);
    if encrypted {
        book.extend(record(0x002F, &[1, 0]));
    }
    let mut sheet = vec![0, 0, 0, 0, 0, 0, 6, 1];
    sheet.extend(utf16("Бюджет"));
    book.extend(record(0x0085, &sheet));
    // Two strings; the second starts 8-bit and continues 16-bit.
    let mut table = vec![2, 0, 0, 0, 2, 0, 0, 0];
    table.extend_from_slice(&[5, 0, 0x08, 1, 0]);
    table.extend_from_slice(b"Alpha");
    table.extend_from_slice(&[0, 0, 0, 0]);
    table.extend_from_slice(&[7, 0, 0x00]);
    table.extend_from_slice(b"Con");
    book.extend(record(0x00FC, &table));
    let mut rest = vec![1];
    rest.extend(utf16("tЖnu"));
    book.extend(record(0x003C, &rest));
    let mut label = vec![0, 0, 0, 0, 0, 0, 6, 0, 0];
    label.extend_from_slice(b"Inline");
    book.extend(record(0x0204, &label));
    let mut result = vec![6, 0, 0];
    result.extend_from_slice(b"Result");
    book.extend(record(0x0207, &result));
    compound_file(&[("Workbook", &book)])
}

/// One PowerPoint record.
fn atom(version: u16, kind: u16, body: &[u8]) -> Vec<u8> {
    let mut out = version.to_le_bytes().to_vec();
    out.extend_from_slice(&kind.to_le_bytes());
    out.extend_from_slice(&(body.len() as u32).to_le_bytes());
    out.extend_from_slice(body);
    out
}

/// A presentation with a master slide, a slide and encryption token.
fn slides(token: u32) -> Vec<u8> {
    let mut stream = atom(0x0F, 0x03F8, &atom(0, 0x0FA0, &utf16("Click to edit")));
    let mut slide = atom(0, 0x0FA0, &utf16("Квартальный отчёт\rВыручка"));
    slide.extend(atom(0, 0x0FA8, b"Speaker caf\xe9"));
    stream.extend(atom(0x0F, 0x03EE, &atom(0x0F, 0xF00D, &slide)));
    let mut user = vec![0u8; 12];
    user.extend_from_slice(&token.to_le_bytes());
    compound_file(&[("PowerPoint Document", &stream), ("Current User", &user)])
}

#[test]
fn doc_pieces_and_fields() {
    let file = word("Договор\r\u{13} HYPERLINK \"x\" \u{14}ссылка\u{15}\r", b"caf\xe9\x07end", 0);
    assert!(is_supported("application/msword", None));
    let text = text_of(&file, "application/msword", "a.doc").unwrap();
    assert_eq!(text, "Договор\nссылка\ncafé end");
}

#[test]
fn doc_large_stream_outside_the_mini_stream() {
    let long = "слово ".repeat(2000);
    let text = text_of(&word(&long, b"tail", 0), "application/octet-stream", "a.DOC").unwrap();
    assert!(text.starts_with("слово слово") && text.ends_with("tail"));
}

#[test]
fn xls_strings_and_sheet_names() {
    let text = text_of(&workbook(false), "application/vnd.ms-excel", "a.xls").unwrap();
    assert_eq!(text, "Бюджет\nAlpha\nContЖnu\nInline\nResult");
}

#[test]
fn ppt_slide_text_without_master_prompts() {
    let text = text_of(&slides(0xE391_C05F), "application/vnd.ms-powerpoint", "a.ppt").unwrap();
    assert_eq!(text, "Квартальный отчёт\nВыручка\nSpeaker café");
}

#[test]
fn encrypted_files_give_no_text() {
    assert_eq!(text_of(&word("secret", b"x", 0x0100), "application/msword", "a.doc"), None);
    assert_eq!(text_of(&workbook(true), "application/vnd.ms-excel", "a.xls"), None);
    assert_eq!(text_of(&slides(0xF3D1_C4DF), "application/vnd.ms-powerpoint", "a.ppt"), None);
}

#[test]
fn mislabelled_files_are_still_read() {
    let csv = text_of(b"a,b", "application/vnd.ms-excel", "t.csv");
    assert_eq!(csv.as_deref(), Some("a,b"));
    let rtf = text_of(b"{\\rtf1 Hello}", "application/msword", "t.doc");
    assert_eq!(rtf.as_deref(), Some("Hello"));
    assert_eq!(text_of(b"junk", "application/msword", "t.doc"), None);
}

#[test]
fn cyclic_chains_end_without_text() {
    let file = word(&"a".repeat(6000), b"x", 0);
    let fat_start = u32::from_le_bytes(file[0x4C..0x50].try_into().unwrap()) as usize;
    let table = (fat_start + 1) * 512;
    let mut cyclic = file.clone();
    // Every used sector points back to the first.
    for index in 0..fat_start {
        cyclic[table + index * 4..table + index * 4 + 4].copy_from_slice(&0u32.to_le_bytes());
    }
    assert_eq!(text_of(&cyclic, "application/msword", "a.doc"), None);
}

#[test]
fn huge_lengths_and_truncations_do_not_panic() {
    for file in [word("Hello", b"world", 0), workbook(false), slides(0)] {
        for cut in (0..file.len()).step_by(37) {
            let _ = text_of(&file[..cut], "application/msword", "a.doc");
        }
        // Every 32-bit word in turn claims to be huge.
        for at in (8..file.len() - 4).step_by(4) {
            let mut broken = file.clone();
            broken[at..at + 4].copy_from_slice(&[0xFF, 0xFF, 0xFF, 0x7F]);
            let _ = text_of(&broken, "application/msword", "a.doc");
        }
    }
}

#[test]
fn pieces_pointing_at_the_same_bytes_are_bounded() {
    let limits = Limits { max_output_chars: 100, ..Limits::default() };
    let text = extract_text(&word(&"z".repeat(50_000), b"y", 0), "application/msword", None, &limits).unwrap();
    assert_eq!(text.len(), 100);
}
