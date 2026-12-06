//! End-to-end tests for the public `rimu-extract` API with in-memory fixtures.

use rimu_extract::{extract_text, is_supported, Limits};
use std::io::Write;

/// Build a zip archive in memory from `(name, content)` pairs.
fn make_zip(entries: &[(&str, &str)]) -> Vec<u8> {
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut zw = zip::ZipWriter::new(&mut buf);
        let opts = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        for (name, content) in entries {
            zw.start_file(*name, opts).unwrap();
            zw.write_all(content.as_bytes()).unwrap();
        }
        zw.finish().unwrap();
    }
    buf.into_inner()
}

/// Build a minimal single-page PDF whose page shows `text` (ASCII only).
fn make_pdf(text: &str) -> Vec<u8> {
    let stream = format!("BT /F1 18 Tf 20 100 Td ({text}) Tj ET");
    let objs = [
        "<< /Type /Catalog /Pages 2 0 R >>".to_string(),
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>".to_string(),
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R \
         /Resources << /Font << /F1 5 0 R >> >> >>"
            .to_string(),
        format!("<< /Length {} >>\nstream\n{stream}\nendstream", stream.len()),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".to_string(),
    ];
    let mut out = b"%PDF-1.4\n".to_vec();
    let mut offsets = Vec::new();
    for (i, o) in objs.iter().enumerate() {
        offsets.push(out.len());
        out.extend_from_slice(format!("{} 0 obj\n{o}\nendobj\n", i + 1).as_bytes());
    }
    let xref = out.len();
    out.extend_from_slice(format!("xref\n0 {}\n0000000000 65535 f \n", objs.len() + 1).as_bytes());
    for off in offsets {
        out.extend_from_slice(format!("{off:010} 00000 n \n").as_bytes());
    }
    out.extend_from_slice(
        format!("trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n", objs.len() + 1).as_bytes(),
    );
    out
}

#[test]
fn plain_text_utf8_and_cyrillic() {
    let l = Limits::default();
    let t = extract_text("Привет, мир!\n\n\n\nВторая   строка".as_bytes(), "text/plain", None, &l);
    assert_eq!(t.as_deref(), Some("Привет, мир!\n\nВторая строка"));
}

#[test]
fn plain_text_windows_1251() {
    let (bytes, _, _) = encoding_rs::WINDOWS_1251.encode("Договор на поставку");
    let t = extract_text(&bytes, "text/plain", None, &Limits::default());
    assert_eq!(t.as_deref(), Some("Договор на поставку"));
}

#[test]
fn octet_stream_falls_back_to_extension() {
    let l = Limits::default();
    assert!(is_supported("application/octet-stream", Some("notes.TXT")));
    assert!(!is_supported("application/octet-stream", Some("movie.mp4")));
    assert!(!is_supported("application/octet-stream", None));
    assert_eq!(extract_text(b"a,b\n1,2", "application/octet-stream", Some("t.csv"), &l).as_deref(), Some("a,b\n1,2"));
}

#[test]
fn unsupported_media_types() {
    for (m, f) in [
        ("image/png", "a.png"),
        ("audio/mpeg", "a.mp3"),
        ("video/mp4", "a.mp4"),
        ("application/zip", "a.zip"),
        ("application/x-gzip", "a.gz"),
    ] {
        assert!(!is_supported(m, Some(f)), "{m}");
        assert_eq!(extract_text(b"hello", m, Some(f), &Limits::default()), None);
    }
}

#[test]
fn html_strips_tags_scripts_and_decodes_entities() {
    let html = "<html><head><title>T</title><style>p{color:red}</style></head><body>\
        <script>var x = 1;</script><p>Tom &amp; Jerry &lt;3 &#1055;&#x440;&nbsp;ok</p><div>Next</div></body></html>";
    let t = extract_text(html.as_bytes(), "text/html", None, &Limits::default()).unwrap();
    assert!(t.contains("Tom & Jerry <3 Пр ok"), "{t:?}");
    assert!(t.contains("Next"));
    assert!(!t.contains("color:red") && !t.contains("var x"));
    assert!(!t.contains('<'.to_string().as_str()) || t.contains("<3"));
}

#[test]
fn json_markdown_and_ics() {
    let l = Limits::default();
    assert!(is_supported("application/json", None));
    assert!(is_supported("text/markdown", Some("a.md")));
    let ics = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:Planning\r\n meeting\r\nLOCATION:Room 5\r\nDESCRIPTION:Line1\\nLine2\\, ok\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
    let t = extract_text(ics.as_bytes(), "text/calendar", None, &l).unwrap();
    assert!(t.contains("Planningmeeting"), "{t:?}");
    assert!(t.contains("Room 5"));
    assert!(t.contains("Line1\nLine2, ok"));
    assert!(!t.contains("BEGIN:"));
}

#[test]
fn rtf_text_extraction() {
    let bs = '\\';
    let rtf = format!(
        "{{{bs}rtf1{bs}ansi{bs}ansicpg1252{{{bs}fonttbl{{{bs}f0 Arial;}}}}{{{bs}*{bs}generator X;}}{bs}f0 Hello {bs}b World{bs}b0{bs}par Caf{bs}'e9 {bs}u1055?{bs}u1088?{bs}par}}"
    );
    let t = extract_text(rtf.as_bytes(), "application/rtf", None, &Limits::default()).unwrap();
    assert!(t.contains("Hello World"), "{t:?}");
    assert!(t.contains("Café Пр"), "{t:?}");
    assert!(!t.contains("Arial") && !t.contains("generator"));
}

#[test]
fn docx_paragraphs() {
    let doc = r#"<?xml version="1.0"?><w:document xmlns:w="w"><w:body>
        <w:p><w:r><w:t>Первый</w:t></w:r><w:r><w:t xml:space="preserve"> абзац</w:t></w:r></w:p>
        <w:p><w:r><w:t>Second &amp; last</w:t></w:r></w:p></w:body></w:document>"#;
    let z = make_zip(&[("word/document.xml", doc)]);
    let mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
    assert!(is_supported(mime, None));
    let t = extract_text(&z, mime, Some("a.docx"), &Limits::default()).unwrap();
    assert_eq!(t, "Первый абзац\nSecond & last");
}

#[test]
fn xml_references_are_resolved() {
    let doc = r#"<w:document xmlns:w="w"><w:body><w:p><w:t>A&#1055;&#x41F;&amp;&lt;&gt;&quot;&apos;B</w:t></w:p><w:p><w:t>kept &unknown; text</w:t></w:p></w:body></w:document>"#;
    let z = make_zip(&[("word/document.xml", doc)]);
    let t = extract_text(&z, "", Some("a.docx"), &Limits::default()).unwrap();
    assert_eq!(t, "AПП&<>\"'B\nkept text");
    let c = r#"<office:document-content xmlns:office="o" xmlns:text="t"><text:p>x&#65;&amp;y</text:p></office:document-content>"#;
    let z = make_zip(&[("content.xml", c)]);
    assert_eq!(extract_text(&z, "", Some("a.odt"), &Limits::default()).unwrap(), "xA&y");
}

#[test]
fn xlsx_shared_and_inline_strings() {
    let ss = r#"<sst xmlns="x"><si><t>Alpha</t></si><si><r><t>Be</t></r><r><t>ta</t></r></si></sst>"#;
    let sheet = r#"<worksheet><sheetData><row><c t="s"><v>0</v></c><c t="inlineStr"><is><t>Inline</t></is></c></row></sheetData></worksheet>"#;
    let z = make_zip(&[("xl/sharedStrings.xml", ss), ("xl/worksheets/sheet1.xml", sheet)]);
    let t = extract_text(&z, "application/octet-stream", Some("b.xlsx"), &Limits::default()).unwrap();
    for w in ["Alpha", "Beta", "Inline"] {
        assert!(t.contains(w), "{w} in {t:?}");
    }
    assert!(!t.contains('0'));
}

#[test]
fn pptx_slides_in_order() {
    let s = |t: &str| format!(r#"<p:sld xmlns:p="p" xmlns:a="a"><a:p><a:r><a:t>{t}</a:t></a:r></a:p></p:sld>"#);
    let (s1, s2, s10) = (s("One"), s(" Two"), s("Ten"));
    let z =
        make_zip(&[("ppt/slides/slide10.xml", &s10), ("ppt/slides/slide2.xml", &s2), ("ppt/slides/slide1.xml", &s1)]);
    let t = extract_text(&z, "", Some("c.pptx"), &Limits::default()).unwrap();
    assert_eq!(t, "One\nTwo\nTen");
}

#[test]
fn odt_content_xml() {
    let c = r#"<office:document-content xmlns:office="o" xmlns:text="t"><office:body><office:text>
        <text:h>Заголовок</text:h><text:p>Hello<text:s/>world<text:line-break/>again</text:p>
        </office:text></office:body></office:document-content>"#;
    let z = make_zip(&[("content.xml", c)]);
    let t = extract_text(&z, "application/vnd.oasis.opendocument.text", None, &Limits::default()).unwrap();
    assert_eq!(t, "Заголовок\nHello world\nagain");
}

#[test]
fn pdf_text_is_extracted() {
    let pdf = make_pdf("Hello PDF World");
    let t = extract_text(&pdf, "application/pdf", Some("a.pdf"), &Limits::default()).unwrap();
    assert!(t.contains("Hello PDF World"), "{t:?}");
}

#[test]
fn garbage_pdf_returns_none_without_panicking() {
    let garbage: Vec<u8> = (0..4096u32).map(|i| (i.wrapping_mul(2654435761) >> 13) as u8).collect();
    assert_eq!(extract_text(&garbage, "application/pdf", None, &Limits::default()), None);
    assert_eq!(extract_text(b"%PDF-1.7\n1 0 obj << /Foo", "application/pdf", None, &Limits::default()), None);
    let mut truncated = make_pdf("Hi");
    truncated.truncate(truncated.len() / 2);
    let _ = extract_text(&truncated, "application/pdf", None, &Limits::default());
}

#[test]
fn corrupt_zip_formats_return_none() {
    let l = Limits::default();
    assert_eq!(extract_text(b"not a zip", "", Some("a.docx"), &l), None);
    assert_eq!(extract_text(b"not a zip", "application/vnd.oasis.opendocument.text", None, &l), None);
    let empty = make_zip(&[("other.txt", "x")]);
    assert_eq!(extract_text(&empty, "", Some("a.docx"), &l), None);
}

#[test]
fn input_size_limit_enforced() {
    let l = Limits { max_input_bytes: 10, max_output_chars: 100 };
    assert_eq!(extract_text(b"0123456789ab", "text/plain", None, &l), None);
    assert!(extract_text(b"0123456789", "text/plain", None, &l).is_some());
}

#[test]
fn zip_bomb_entry_is_rejected() {
    let big = "<w:p><w:t>a</w:t></w:p>".repeat(20_000);
    let doc = format!("<w:document xmlns:w=\"w\">{big}</w:document>");
    let z = make_zip(&[("word/document.xml", &doc)]);
    let l = Limits { max_input_bytes: z.len().max(1000), max_output_chars: 1_000_000 };
    assert!(doc.len() > l.max_input_bytes * 4);
    assert_eq!(extract_text(&z, "", Some("a.docx"), &l), None);
}

#[test]
fn ooxml_members_share_one_decompression_budget() {
    let filler = format!("<worksheet>{}</worksheet>", " ".repeat(10_000));
    let last = r#"<worksheet><sheetData><row><c t="inlineStr"><is><t>Late</t></is></c></row></sheetData></worksheet>"#;
    let first =
        r#"<worksheet><sheetData><row><c t="inlineStr"><is><t>Early</t></is></c></row></sheetData></worksheet>"#;
    let names: Vec<String> = (1..=60).map(|i| format!("xl/worksheets/sheet{i}.xml")).collect();
    let mut entries: Vec<(&str, &str)> = vec![(names[0].as_str(), first)];
    entries.extend(names[1..59].iter().map(|n| (n.as_str(), filler.as_str())));
    entries.push((names[59].as_str(), last));
    let z = make_zip(&entries);
    // Each member fits the per-entry cap, but all of them together do not.
    let l = Limits { max_input_bytes: z.len(), max_output_chars: 1_000_000 };
    assert!(filler.len() < l.max_input_bytes * 4);
    assert!(filler.len() * 58 > l.max_input_bytes * 4);
    let t = extract_text(&z, "", Some("a.xlsx"), &l).unwrap();
    assert!(t.contains("Early"), "{t:?}");
    assert!(!t.contains("Late"), "{t:?}");
}

#[test]
fn ooxml_member_count_is_capped() {
    let s = |t: &str| format!(r#"<p:sld xmlns:p="p" xmlns:a="a"><a:p><a:r><a:t>{t}</a:t></a:r></a:p></p:sld>"#);
    let (first, empty, last) = (s("First"), s(""), s("Last"));
    let names: Vec<String> = (1..=3000).map(|i| format!("ppt/slides/slide{i}.xml")).collect();
    let mut entries: Vec<(&str, &str)> = vec![(names[0].as_str(), first.as_str())];
    entries.extend(names[1..2999].iter().map(|n| (n.as_str(), empty.as_str())));
    entries.push((names[2999].as_str(), last.as_str()));
    let z = make_zip(&entries);
    let l = Limits { max_input_bytes: z.len() * 10, max_output_chars: 1_000_000 };
    let t = extract_text(&z, "", Some("a.pptx"), &l).unwrap();
    assert!(t.contains("First"), "{t:?}");
    assert!(!t.contains("Last"), "{t:?}");
}

#[test]
fn output_truncated_on_char_boundary() {
    let l = Limits { max_input_bytes: 1 << 20, max_output_chars: 6 };
    let t = extract_text("ёжик в тумане".as_bytes(), "text/plain", None, &l).unwrap();
    assert_eq!(t, "ёжик в");
    assert_eq!(t.chars().count(), 6);
}

#[test]
fn whitespace_only_is_none() {
    assert_eq!(extract_text(b"  \n\t \n ", "text/plain", None, &Limits::default()), None);
}

#[test]
fn default_limits() {
    let l = Limits::default();
    assert_eq!(l.max_input_bytes, 30 * 1024 * 1024);
    assert_eq!(l.max_output_chars, 200_000);
}
