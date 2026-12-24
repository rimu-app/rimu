//! Zip archives, built in memory.

mod common;

use common::{compound_file, zip_of};
use rimu_extract::{extract_attachment, extract_text, is_supported, Extraction, Limits};
use std::io::Write;

/// The text of an archive under the default limits.
fn text_of(data: &[u8]) -> Option<String> {
    extract_text(data, "application/zip", Some("a.zip"), &Limits::default())
}

#[test]
fn names_then_the_text_of_supported_files() {
    let docx = zip_of(&[("word/document.xml", b"<w:p><w:t>Inside a docx</w:t></w:p>")]);
    let inner = zip_of(&[("deep.txt", b"too deep")]);
    let zip = zip_of(&[
        ("docs/", b""),
        ("docs/notes.txt", "Заметки".as_bytes()),
        ("docs/report.docx", &docx),
        ("photo.jpg", b"jpeg bytes"),
        ("scan.pdf", b"%PDF-1.4"),
        ("more.zip", &inner),
        ("__MACOSX/docs/._notes.txt", b"fork"),
        (".DS_Store", b"store"),
    ]);
    for (mime, name) in [("application/zip", "a.zip"), ("application/x-zip-compressed", "a"), ("", "a.ZIP")] {
        assert!(is_supported(mime, Some(name)), "{mime} {name}");
        assert_eq!(
            extract_text(&zip, mime, Some(name), &Limits::default()).unwrap(),
            "docs/notes.txt\ndocs/report.docx\nphoto.jpg\nscan.pdf\nmore.zip\nЗаметки\nInside a docx"
        );
    }
}

#[test]
fn a_document_sent_as_a_zip_stays_a_document() {
    let docx = zip_of(&[("word/document.xml", b"<w:p><w:t>Body</w:t></w:p>")]);
    let text = extract_text(&docx, "application/zip", Some("a.docx"), &Limits::default());
    assert_eq!(text.as_deref(), Some("Body"));
}

#[test]
fn pdfs_inside_are_never_parsed() {
    let zip = zip_of(&[("a.pdf", b"%PDF-1.4 junk")]);
    let got = extract_attachment(&zip, "application/zip", None, &Limits::default());
    assert_eq!(got, Extraction::Text("a.pdf".to_string()));
}

#[test]
fn names_in_utf8_without_the_flag_and_in_code_page_866() {
    // Store ASCII names, then overwrite their bytes, which keeps the UTF-8 flag off.
    for (stored, raw) in [
        ("aaaaaaaa.bin", "Счёт.bin".as_bytes().to_vec()),
        ("bbbb.bin", vec![0x91, 0xE7, 0xF1, 0xE2, b'.', b'b', b'i', b'n']),
    ] {
        let mut zip = zip_of(&[(stored, b"x")]);
        assert_eq!(raw.len(), stored.len());
        for at in 0..zip.len() - raw.len() {
            if &zip[at..at + stored.len()] == stored.as_bytes() {
                zip[at..at + raw.len()].copy_from_slice(&raw);
            }
        }
        assert_eq!(text_of(&zip).as_deref(), Some("Счёт.bin"));
    }
}

#[test]
fn encrypted_entries_are_named_only() {
    let mut buf = std::io::Cursor::new(Vec::new());
    let mut writer = zip::ZipWriter::new(&mut buf);
    let options = zip::write::SimpleFileOptions::default();
    writer.start_file("secret.txt", options).unwrap();
    writer.write_all(b"hidden words").unwrap();
    writer.finish().unwrap();
    let mut zip = buf.into_inner();
    // Set the "encrypted" bit in the local header and the central directory.
    let central = zip.windows(4).position(|w| w == b"PK\x01\x02").unwrap();
    zip[6] |= 1;
    zip[central + 8] |= 1;
    assert_eq!(text_of(&zip).as_deref(), Some("secret.txt"));
}

#[test]
fn bombs_stop_at_the_shared_budget() {
    let big = vec![b'a'; 3000];
    let names: Vec<String> = (1..=8).map(|n| format!("{n}.txt")).collect();
    let entries: Vec<(&str, &[u8])> = names.iter().map(|n| (n.as_str(), big.as_slice())).collect();
    let zip = zip_of(&entries);
    let limits = Limits { max_input_bytes: 4000, max_output_chars: 100_000 };
    assert!(zip.len() < limits.max_input_bytes);
    // 16,000 bytes in all: five files of 3000 fit.
    let text = extract_text(&zip, "application/zip", None, &limits).unwrap();
    assert_eq!(text.matches("aaa\n").count() + usize::from(text.ends_with("aaa")), 5);
    let huge = vec![b'z'; 100_000];
    let bomb = zip_of(&[("bomb.txt", &huge)]);
    assert_eq!(extract_text(&bomb, "application/zip", None, &limits).as_deref(), Some("bomb.txt"));
}

#[test]
fn entry_and_document_counts_are_capped() {
    let names: Vec<String> = (0..1500).map(|n| format!("{n}.txt")).collect();
    let entries: Vec<(&str, &[u8])> = names.iter().map(|n| (n.as_str(), b"word".as_slice())).collect();
    let text = text_of(&zip_of(&entries)).unwrap();
    assert!(text.contains("999.txt") && !text.contains("1000.txt"));
    assert_eq!(text.matches("word").count(), 100);

    let docx = zip_of(&[("word/document.xml", b"<w:p><w:t>doc</w:t></w:p>")]);
    let names: Vec<String> = (0..30).map(|n| format!("{n}.docx")).collect();
    let entries: Vec<(&str, &[u8])> = names.iter().map(|n| (n.as_str(), docx.as_slice())).collect();
    let text = text_of(&zip_of(&entries)).unwrap();
    assert_eq!(text.lines().filter(|line| *line == "doc").count(), 20);
}

#[test]
fn broken_archives_and_broken_files_inside_do_not_panic() {
    let legacy = compound_file(&[("WordDocument", &[0xEC, 0xA5, 0xC1, 0])]);
    let zip = zip_of(&[("a.doc", &legacy), ("b.docx", b"not a zip"), ("c.pages", b"PK\x03\x04")]);
    assert_eq!(text_of(&zip).as_deref(), Some("a.doc\nb.docx\nc.pages"));
    for cut in 0..zip.len() {
        let _ = text_of(&zip[..cut]);
    }
    for at in 0..zip.len() {
        let mut broken = zip.clone();
        broken[at] = 0xFF;
        let _ = text_of(&broken);
    }
    assert_eq!(text_of(&zip_of(&[])), None);
}
