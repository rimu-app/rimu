//! iWork documents, built in memory.

mod common;

use common::zip_of;
use rimu_extract::{extract_text, is_supported, Limits};

/// The text of a document under the default limits.
fn text_of(data: &[u8], mime: &str, name: &str) -> Option<String> {
    extract_text(data, mime, Some(name), &Limits::default())
}

/// A base-128 number.
fn varint(mut value: u64) -> Vec<u8> {
    let mut out = Vec::new();
    while value >= 0x80 {
        out.push(value as u8 | 0x80);
        value >>= 7;
    }
    out.push(value as u8);
    out
}

/// A protocol buffer field of bytes.
fn bytes_field(number: u64, value: &[u8]) -> Vec<u8> {
    let mut out = varint(number << 3 | 2);
    out.extend(varint(value.len() as u64));
    out.extend_from_slice(value);
    out
}

/// A protocol buffer number field.
fn number_field(number: u64, value: u64) -> Vec<u8> {
    let mut out = varint(number << 3);
    out.extend(varint(value));
    out
}

/// One object of an `.iwa` file: its header and its message.
fn object(kind: u64, message: &[u8]) -> Vec<u8> {
    let mut info = number_field(1, kind);
    info.extend(number_field(3, message.len() as u64));
    let mut header = number_field(1, 7);
    header.extend(bytes_field(2, &info));
    let mut out = varint(header.len() as u64);
    out.extend(header);
    out.extend_from_slice(message);
    out
}

/// An `.iwa` file of one Snappy block holding `objects` as one literal.
fn iwa(objects: &[u8]) -> Vec<u8> {
    let mut block = varint(objects.len() as u64);
    block.push(62 << 2); // A literal with a 3-byte length.
    block.extend_from_slice(&(objects.len() as u32 - 1).to_le_bytes()[..3]);
    block.extend_from_slice(objects);
    let mut out = vec![0];
    out.extend_from_slice(&(block.len() as u32).to_le_bytes()[..3]);
    out.extend(block);
    out
}

/// A document with a text storage and a table's string list.
fn parts() -> Vec<(&'static str, Vec<u8>)> {
    let mut body = number_field(1, 0);
    body.extend(bytes_field(3, "Отчёт о продажах\u{2028}вторая строка\u{FFFC}".as_bytes()));
    let mut entry = number_field(1, 1);
    entry.extend(bytes_field(3, b"Cell value"));
    let list = bytes_field(3, &entry);
    let mut tables = object(6005, &list);
    tables.extend(object(3, &bytes_field(3, b"not text")));
    vec![
        ("Index/Tables/DataList.iwa", iwa(&tables)),
        ("Index/Document.iwa", iwa(&object(2001, &body))),
        ("Index/MasterSlide-1.iwa", iwa(&object(2001, &bytes_field(3, b"prompt")))),
        ("Metadata/x.plist", b"x".to_vec()),
    ]
}

/// Zip the parts.
fn zipped(parts: &[(&str, Vec<u8>)]) -> Vec<u8> {
    zip_of(&parts.iter().map(|(n, c)| (*n, c.as_slice())).collect::<Vec<_>>())
}

const EXPECTED: &str = "Отчёт о продажах\nвторая строка\nCell value";

#[test]
fn iwa_text_and_table_strings() {
    let file = zipped(&parts());
    for (mime, name) in [
        ("application/vnd.apple.pages", "a.pages"),
        ("application/x-iwork-numbers-sffnumbers", "a"),
        ("application/zip", "a.key"),
        ("application/octet-stream", "a.numbers"),
    ] {
        assert!(is_supported(mime, Some(name)), "{mime} {name}");
        assert_eq!(text_of(&file, mime, name).as_deref(), Some(EXPECTED), "{mime} {name}");
    }
}

#[test]
fn inner_index_zip() {
    let index = zipped(&parts());
    let file = zip_of(&[("Index.zip", &index)]);
    assert_eq!(text_of(&file, "", "a.pages").as_deref(), Some(EXPECTED));
}

#[test]
fn older_xml_documents() {
    let xml = r#"<sl:document xmlns:sf="f" xmlns:sfa="a"><sf:p>Old &amp; text</sf:p><sf:t><sf:ct sfa:s="A &quot;cell&quot;"/></sf:t></sl:document>"#;
    for part in ["index.xml", "index.apxl"] {
        let file = zip_of(&[(part, xml.as_bytes())]);
        assert_eq!(text_of(&file, "", "a.pages").as_deref(), Some("Old & text\nA \"cell\""));
    }
}

#[test]
fn files_that_are_not_iwork_give_no_text() {
    assert_eq!(text_of(b"-----BEGIN PRIVATE KEY-----", "", "server.key"), None);
    assert_eq!(text_of(&zip_of(&[("QuickLook/Preview.pdf", b"%PDF")]), "", "a.pages"), None);
}

#[test]
fn broken_iwa_does_not_panic() {
    let good = parts().swap_remove(1).1;
    let mut variants: Vec<Vec<u8>> = (0..good.len()).map(|cut| good[..cut].to_vec()).collect();
    for at in 0..good.len() {
        let mut broken = good.clone();
        broken[at] = 0xFF;
        variants.push(broken);
    }
    // Objects that claim huge header and message lengths.
    variants.push(iwa(&varint(u64::MAX)));
    let mut info = number_field(1, 2001);
    info.extend(number_field(3, u64::MAX));
    let header = bytes_field(2, &info);
    let mut objects = varint(header.len() as u64);
    objects.extend(header);
    variants.push(iwa(&objects));
    for variant in variants {
        let _ = text_of(&zip_of(&[("Index/Document.iwa", &variant)]), "", "a.pages");
    }
}

#[test]
fn snappy_bombs_stay_within_the_allowance() {
    // Each block gives 1 MiB; together they pass four times the input limit.
    let mut file = Vec::new();
    for _ in 0..50 {
        let mut block = varint(1 + 64 * 16_000);
        block.extend([0, b'a']);
        for _ in 0..16_000 {
            block.extend([(63 << 2) | 2, 1, 0]);
        }
        file.push(0);
        file.extend_from_slice(&(block.len() as u32).to_le_bytes()[..3]);
        file.extend(block);
    }
    let zip = zip_of(&[("Index/Document.iwa", &file)]);
    let limits = Limits { max_input_bytes: 1024 * 1024, ..Limits::default() };
    assert!(zip.len() < limits.max_input_bytes);
    assert_eq!(extract_text(&zip, "", Some("a.pages"), &limits), None);
}
