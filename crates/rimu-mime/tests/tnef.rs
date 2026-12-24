//! Mail whose attachments and body are inside a `winmail.dat`.

#[path = "support/tnef_writer.rs"]
mod tnef_writer;

use rimu_mime::{
    attachment_data, calendar_attachments, display_body, inline_part, invitation_calendar, no_extract, parse_message,
    signed_message, AttachmentData, DisplayBody, SignedMessage,
};
use rimu_model::ParsedAttachment;
use tnef_writer::*;

/// A PNG's first bytes.
const PNG: &[u8] = b"\x89PNG\r\n\x1a\n....";

/// The attachments a message is listed with.
fn listed(raw: &[u8]) -> Vec<ParsedAttachment> {
    parse_message(raw, &no_extract).unwrap().attachments
}

/// The names of a message's regular attachments, checked to be the same,
/// with the same type and size, when each is asked for by its position.
fn names(raw: &[u8]) -> Vec<String> {
    let listed: Vec<_> = listed(raw).into_iter().filter(|file| !file.inline).collect();
    for (index, row) in listed.iter().enumerate() {
        let file = attachment_data(raw, index).unwrap();
        assert_eq!(Some(&file.filename), row.filename.as_ref());
        assert_eq!((&file.mime, file.data.len() as u64), (&row.mime, row.size), "{}", file.filename);
    }
    assert_eq!(attachment_data(raw, listed.len()), None);
    listed.into_iter().map(|file| file.filename.unwrap()).collect()
}

/// The HTML a message shows.
fn html(raw: &[u8]) -> String {
    match display_body(raw) {
        Some(DisplayBody::Html(html)) => html,
        other @ (Some(DisplayBody::Text(_)) | None) => panic!("no HTML body: {other:?}"),
    }
}

/// The plain text a message shows, when it has no HTML.
fn text(raw: &[u8]) -> String {
    match display_body(raw) {
        Some(DisplayBody::Text(text)) => text.trim().to_string(),
        other @ (Some(DisplayBody::Html(_)) | None) => panic!("no text body: {other:?}"),
    }
}

/// Two files: one with a long Unicode name and a type, one with only an
/// old-style name in code page 1251.
fn two_files() -> Tnef {
    let report = Props::new()
        .text(SHORT_NAME, "BUDGET~1.PDF")
        .text(LONG_NAME, "Бюджет \"2027\" 報告.pdf")
        .code_page_text(MIME, b"application/pdf");
    Tnef::new().file(b"BUDGET~1.PDF", b"%PDF-1.4\n\0\xff", report).file(
        b"\xd1\xf7\xb8\xf2.txt",
        b"one\ntwo \r\n\r\n",
        Props::new(),
    )
}

#[test]
fn the_files_inside_are_the_attachments() {
    let raw = winmail_message(Some("See attached."), &two_files().finish());
    assert_eq!(names(&raw), ["Бюджет \"2027\" 報告.pdf", "Счёт.txt"]);
    let expected = AttachmentData {
        filename: "Бюджет \"2027\" 報告.pdf".into(),
        mime: "application/pdf".into(),
        data: b"%PDF-1.4\n\0\xff".to_vec(),
    };
    assert_eq!(attachment_data(&raw, 0), Some(expected));
    let second = attachment_data(&raw, 1).unwrap();
    assert_eq!((second.mime.as_str(), &second.data[..]), ("application/octet-stream", &b"one\ntwo \r\n\r\n"[..]));
    let message = parse_message(&raw, &no_extract).unwrap();
    assert_eq!((message.body_text.trim(), message.subject.as_str()), ("See attached.", "Quarterly plan"));
    assert!(!message.has_html);
}

#[test]
fn a_text_file_keeps_its_bytes() {
    for data in [&b"a\nb\r\nc \n"[..], b"\xef\xbb\xbf\xd1\n", b"", b"--b\r\nx: y\r\n\r\n--b--\r\n", b".\r\n"] {
        let props = Props::new().text(LONG_NAME, "a.txt").text(MIME, "text/plain");
        let raw = winmail_message(Some("x"), &Tnef::new().file(b"a.txt", data, props).finish());
        assert_eq!(names(&raw), ["a.txt"]);
        assert_eq!(attachment_data(&raw, 0).unwrap().data, data);
    }
}

#[test]
fn the_text_of_the_files_is_extracted() {
    let raw = winmail_message(Some("x"), &two_files().finish());
    let extract = |data: &[u8], _: &str, name: Option<&str>| Some(format!("{} {}", name.unwrap(), data.len()));
    let texts: Vec<_> =
        parse_message(&raw, &extract).unwrap().attachments.into_iter().map(|file| file.text.unwrap()).collect();
    assert_eq!(texts, ["Бюджет \"2027\" 報告.pdf 11", "Счёт.txt 12"]);
}

#[test]
fn other_attachments_keep_their_place() {
    let file = |name: &str| {
        format!("--b\r\nContent-Type: text/csv\r\nContent-Disposition: attachment; filename=\"{name}\"\r\n\r\n1,2\r\n")
    };
    let raw = format!(
        "{HEADER}Content-Type: multipart/mixed; boundary=\"b\"\r\n\r\n--b\r\n\r\nHi\r\n{}--b\r\n{}\r\n{}--b--\r\n",
        file("before.csv"),
        winmail_part(&two_files().finish()),
        file("after.csv")
    );
    assert_eq!(names(raw.as_bytes()), ["before.csv", "Бюджет \"2027\" 報告.pdf", "Счёт.txt", "after.csv"]);
    assert_eq!(text(raw.as_bytes()), "Hi");
}

#[test]
fn a_generic_type_or_no_multipart_is_no_obstacle() {
    let stream = two_files().finish();
    let generic = String::from_utf8(winmail_message(Some("x"), &stream)).unwrap();
    let generic = generic.replace("application/ms-tnef", "application/octet-stream").replace("winmail", "WinMail");
    assert_eq!(names(generic.as_bytes()).len(), 2);
    let nameless = generic.replace("WinMail.dat", "ATT00001.bin");
    assert_eq!(names(nameless.as_bytes()), ["ATT00001.bin"], "nothing says what it is");

    let html = Tnef::new().message(Props::new().binary(HTML, b"<p>Hello</p>"));
    let alone = format!("{HEADER}{}\r\n", winmail_part(&html.file(b"a.txt", b"a", Props::new()).finish()));
    let message = parse_message(alone.as_bytes(), &no_extract).unwrap();
    assert_eq!((message.message_id.as_str(), message.preview.as_str()), ("tnef@example.com", "Hello"));
    assert_eq!(names(alone.as_bytes()), ["a.txt"]);
}

/// Lists compare the stored rows with the message read again, so the same
/// bytes must give the same files every time.
#[test]
fn reading_twice_gives_the_same_files() {
    let raw = winmail_message(Some("x"), &Tnef::new().attached_message("Inner", two_files()).finish());
    let first = attachment_data(&raw, 0).unwrap();
    assert!((0..20).all(|_| attachment_data(&raw, 0).as_ref() == Some(&first)));
    assert_eq!(listed(&raw), listed(&raw));
}

/// A message without a `Message-ID` keeps the id its copies and threads go
/// by, which is made from the bytes that came.
#[test]
fn a_made_up_message_id_stays() {
    let raw = String::from_utf8(winmail_message(Some("x"), &two_files().finish())).unwrap();
    let raw = raw.replace("Message-ID: <tnef@example.com>\r\n", "");
    let id = parse_message(raw.as_bytes(), &no_extract).unwrap().message_id;
    assert_eq!(id, rimu_mime::synthetic_message_id(raw.as_bytes()));
}

#[test]
fn the_body_inside_is_shown_when_there_is_no_other() {
    let page = "<html><body><p>Привет</p><img src=\"cid:Logo@01DB\"></body></html>";
    let (cp1251, _, _) = encoding_rs::WINDOWS_1251.encode(page);
    let logo = Props::new().text(LONG_NAME, "logo.png").text(MIME, "image/png").text(CONTENT_ID, "<logo@01DB>");
    let photo = Props::new().text(LONG_NAME, "photo.png").text(MIME, "image/png").text(CONTENT_ID, "photo@01DB");
    let stream = Tnef::new()
        .message(Props::new().number(HTML_CODE_PAGE, 1251).binary(HTML, &cp1251).text(BODY, "Plain"))
        .file(b"logo.png", PNG, logo)
        .file(b"photo.png", b"\xff\xd8\xff", photo)
        .finish();

    for own in [None, Some(""), Some(" \r\n \r\n")] {
        let raw = winmail_message(own, &stream);
        assert_eq!(html(&raw), page, "{own:?}");
        let message = parse_message(&raw, &no_extract).unwrap();
        assert!(message.has_html);
        assert_eq!(message.preview, "Привет");
        assert_eq!(names(&raw), ["photo.png"], "a picture the page does not show is a file");
        let picture = inline_part(&raw, "Logo@01DB").unwrap();
        assert_eq!((picture.mime.as_str(), &picture.data[..]), ("image/png", PNG));
        assert_eq!(message.attachments.iter().filter(|file| file.inline).count(), 1);
    }

    let raw = winmail_message(Some("Own text"), &stream);
    assert_eq!(text(&raw), "Own text");
    assert_eq!(names(&raw), ["logo.png", "photo.png"]);
}

#[test]
fn a_formatted_body_is_shown_as_its_html_or_as_text() {
    let body = |rtf: &str| Tnef::new().message(Props::new().binary(RTF, &stored_rtf(rtf))).finish();
    let html_rtf = "{\\rtf1\\ansi\\ansicpg1251\\fromhtml1 {\\*\\htmltag64 <p>}\\'cf\\'f0\\htmlrtf\\par\\htmlrtf0}";
    assert_eq!(html(&winmail_message(None, &body(html_rtf))), "<p>Пр");
    let raw = winmail_message(None, &body("{\\rtf1\\ansi\\ansicpg1251 \\b\\'cf\\'f0\\b0\\par ok}"));
    assert_eq!(text(&raw).replace("\r\n", "\n"), "Пр\nok");
    assert!(names(&raw).is_empty(), "nothing is left to list");
}

#[test]
fn an_attached_message_is_an_eml_file() {
    let deepest = Tnef::new().message(Props::new().text(SUBJECT, "Third").text(BODY, "deep words"));
    let person = |name: &str, email: &str, kind| {
        Props::new().number(RECIPIENT_TYPE, kind).text(DISPLAY_NAME, name).text(SMTP_ADDRESS, email)
    };
    let inner = Tnef::new()
        .message(
            Props::new()
                .text(SUBJECT, "Über the plan")
                .text(SENDER_NAME, "Борис")
                .text(SENDER_SMTP, "boris@example.com")
                .time(SENT_AT, 1_794_823_200)
                .binary(HTML, b"<p>inner words</p>"),
        )
        .recipients(vec![person("Anna", "anna@example.com", 1), person("Carol", "carol@example.com", 2)])
        .file(b"notes.txt", b"notes", Props::new())
        .attached_message("Third", deepest);
    let raw = winmail_message(Some("x"), &Tnef::new().attached_message("Über the plan", inner).finish());

    assert_eq!(names(&raw), ["Über the plan.eml"]);
    let row = listed(&raw).remove(0);
    assert_eq!(row.mime, "message/rfc822");
    assert!(row.text.unwrap().contains("inner words"));

    let eml = attachment_data(&raw, 0).unwrap().data;
    let message = parse_message(&eml, &no_extract).unwrap();
    assert_eq!((message.subject.as_str(), message.date), ("Über the plan", Some(1_794_823_200)));
    assert_eq!(message.from[0].name.as_deref(), Some("Борис"));
    assert_eq!(message.from[0].email.as_deref(), Some("boris@example.com"));
    assert_eq!(message.to[0].email.as_deref(), Some("anna@example.com"));
    assert_eq!(message.cc[0].email.as_deref(), Some("carol@example.com"));
    assert_eq!(html(&eml), "<p>inner words</p>");
    assert_eq!(names(&eml), ["notes.txt", "Third.eml"]);
    assert_eq!(text(&attachment_data(&eml, 1).unwrap().data), "deep words");
}

#[test]
fn messages_nested_too_deep_leave_the_winmail_file() {
    let mut stream = Tnef::new().message(Props::new().text(BODY, "bottom")).file(b"a.txt", b"a", Props::new());
    for _ in 0..200 {
        stream = Tnef::new().file(b"b.txt", b"b", Props::new()).attached_message("Next", stream);
    }
    let raw = winmail_message(Some("x"), &stream.finish());
    assert_eq!(names(&raw), ["b.txt", "Next.eml", "winmail.dat"]);
}

#[test]
fn an_ole_object_is_listed_with_its_bytes() {
    let props = Props::new().text(DISPLAY_NAME, "Drawing").object(DATA, STORAGE_OBJECT, b"\xd0\xcf\x11\xe0");
    let stream = Tnef::new().start_file().attribute(2, 0x0006_9005, &props.finish()).finish();
    let raw = winmail_message(Some("x"), &stream);
    assert_eq!(names(&raw), ["Drawing"]);
    assert_eq!(attachment_data(&raw, 0).unwrap().data, b"\xd0\xcf\x11\xe0");
}

#[test]
fn names_cannot_mislead_or_break_the_message() {
    let file = |name: &str| Tnef::new().file(b"x", b"x", Props::new().text(LONG_NAME, name)).finish();
    for (name, expected) in [
        ("invoice\u{202E}fdp.exe", "invoicefdp.exe"),
        ("a\"\r\nContent-Type: text/html\r\n\r\n.txt", "a\"Content-Type: text/html.txt"),
        ("back\\slash;x=\"y\".txt", "back\\slash;x=\"y\".txt"),
        ("%41*0*='.txt", "%41*0*='.txt"),
        ("\u{1}\u{2}", "x"),
    ] {
        assert_eq!(names(&winmail_message(Some("x"), &file(name))), [expected], "{name:?}");
    }
    let long = names(&winmail_message(Some("x"), &file(&format!("{}.pdf", "ж".repeat(5_000)))));
    assert_eq!((long[0].chars().count(), long[0].ends_with(".pdf")), (255, true));
}

#[test]
fn a_calendar_file_inside_counts_like_any_other() {
    let ics = b"BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n";
    let stream = Tnef::new().file(b"a.txt", b"a", Props::new()).file(b"invite.ics", ics, Props::new()).finish();
    let raw = winmail_message(Some("x"), &stream);
    assert_eq!(invitation_calendar(&raw).unwrap(), ics);
    assert_eq!(calendar_attachments(&raw)[0].index, 1);
}

#[test]
fn a_stream_with_nothing_to_show_stays_a_file() {
    let rtf_only = Tnef::new().message(Props::new().binary(RTF, &stored_rtf("{\\rtf1 Hi}"))).finish();
    for stream in [&b""[..], b"not a stream", b"\x78\x9f\x3e\x22", &Tnef::new().finish(), &rtf_only] {
        let raw = winmail_message(Some("Own text"), stream);
        assert_eq!(names(&raw), ["winmail.dat"]);
        assert_eq!(attachment_data(&raw, 0).unwrap().data, stream);
        assert_eq!(text(&raw), "Own text");
    }
}

#[test]
fn what_cannot_be_shown_keeps_the_winmail_file_next_to_the_rest() {
    // An attachment that is only a link has no bytes.
    let link = Props::new().text(LONG_NAME, "shared.docx").number(0x3705, 2);
    let stream = two_files().start_file().attribute(2, 0x0006_9005, &link.finish()).finish();
    let raw = winmail_message(Some("x"), &stream);
    assert_eq!(names(&raw), ["Бюджет \"2027\" 報告.pdf", "Счёт.txt", "winmail.dat"]);
    assert_eq!(attachment_data(&raw, 2).unwrap().data, stream);

    let damaged_body = Tnef::new().message(Props::new().binary(RTF, b"junk")).file(b"a.txt", b"a", Props::new());
    assert_eq!(names(&winmail_message(None, &damaged_body.finish())), ["a.txt", "winmail.dat"]);
}

/// Wherever a stream is cut, the files in front of the cut are listed, no
/// file is listed cut short, and the whole stream stays at hand.
#[test]
fn a_cut_off_stream_gives_the_files_before_the_cut() {
    let stream = two_files().attached_message("Inner", two_files()).finish();
    let whole = names(&winmail_message(Some("x"), &stream));
    assert_eq!(whole.len(), 3);
    for len in 0..stream.len() - 2 {
        let raw = winmail_message(Some("x"), &stream[..len]);
        let mut found = names(&raw);
        if found.last().is_some_and(|name| name == "winmail.dat") {
            found.pop();
        } else {
            assert!(!found.is_empty() && found.len() < 3, "cut after {len} bytes: {found:?}");
        }
        for (index, _) in found.iter().enumerate().take(2) {
            let expected = attachment_data(&winmail_message(Some("x"), &stream), index).unwrap().data;
            assert_eq!(attachment_data(&raw, index).unwrap().data, expected, "cut after {len} bytes");
        }
    }
}

/// Every byte changed to a few others: nothing panics and the message is
/// still read.
#[test]
fn a_changed_byte_does_no_harm() {
    let html = Props::new().binary(HTML, b"<p>x</p>").binary(RTF, &stored_rtf("{\\rtf1\\fromhtml1 {\\*\\htmltag x}y}"));
    let stream = Tnef::new().message(html).attached_message("Inner", two_files()).finish();
    for at in 0..stream.len() {
        for byte in [0, 1, 0x7F, 0xFF, stream[at] ^ 0x10] {
            let mut changed = stream.clone();
            changed[at] = byte;
            let raw = winmail_message(None, &changed);
            let message = parse_message(&raw, &no_extract).unwrap();
            assert_eq!(message.subject, "Quarterly plan");
            names(&raw);
            display_body(&raw);
        }
    }
}

#[test]
fn wrong_checksums_and_filling_at_the_end_are_accepted() {
    let mut stream = Tnef::new().file(b"a.txt", b"abc", Props::new()).finish();
    stream.truncate(stream.len() - 2);
    for ending in [&b""[..], b"\xff", b"\xff\xff", b"\0\0\0\0\0\0", b"\0\0\r\n\r\n"] {
        let raw = winmail_message(Some("x"), &[&stream[..], ending].concat());
        assert_eq!(names(&raw), ["a.txt"], "{ending:?}");
    }
}

#[test]
fn the_number_of_files_is_limited() {
    let mut stream = Tnef::new();
    for _ in 0..1_500 {
        stream = stream.file(b"a.txt", b"a", Props::new());
    }
    let names = names_quickly(&winmail_message(Some("x"), &stream.finish()));
    assert_eq!((names.len(), names.last().map(String::as_str)), (1_001, Some("winmail.dat")));
}

/// The formatted bodies of attached messages share a limit, so many of them
/// cannot fill the memory; the messages past it stay in the `winmail.dat`.
#[test]
fn the_formatted_bodies_of_attached_messages_are_limited() {
    let rtf = stored_rtf(&format!("{{\\rtf1 words {}}}", " ".repeat(3 << 20)));
    let stream = (0..4).fold(Tnef::new(), |stream, _| {
        stream.attached_message("Inner", Tnef::new().message(Props::new().binary(RTF, &rtf)))
    });
    let raw = winmail_message(Some("x"), &stream.finish());
    assert_eq!(names_quickly(&raw), ["Inner.eml", "Inner.eml", "Inner.eml", "Inner.eml", "winmail.dat"]);
    assert_eq!(text(&attachment_data(&raw, 0).unwrap().data), "words");
    assert_eq!(text(&attachment_data(&raw, 3).unwrap().data), "");
}

/// The names a message is listed with, without asking for each file.
fn names_quickly(raw: &[u8]) -> Vec<String> {
    listed(raw).into_iter().map(|file| file.filename.unwrap()).collect()
}

/// A signature is checked over the bytes that were sent, and the files are
/// listed all the same.
#[test]
fn the_signed_bytes_stay_as_they_came() {
    let part = winmail_part(&two_files().finish());
    let raw = format!(
        "{HEADER}Content-Type: multipart/signed; protocol=\"application/pkcs7-signature\"; boundary=\"s\"\r\n\r\n\
         --s\r\n{part}\r\n--s\r\nContent-Type: application/pkcs7-signature; name=\"smime.p7s\"\r\n\r\nAAAA\r\n--s--\r\n"
    );
    let Some(SignedMessage::Detached { content, .. }) = signed_message(raw.as_bytes()) else { panic!("not signed") };
    assert_eq!(content, part.as_bytes());
    assert_eq!(names(raw.as_bytes()), ["Бюджет \"2027\" 報告.pdf", "Счёт.txt"]);
}

/// A message attached to this one is a file: it is saved as it came.
#[test]
fn an_attached_messages_own_winmail_file_is_left_alone() {
    let inner = String::from_utf8(winmail_message(Some("inner"), &two_files().finish())).unwrap();
    let inner = inner.replace("\"b\"", "\"i\"").replace("--b", "--i");
    let raw = format!(
        "{HEADER}Content-Type: multipart/mixed; boundary=\"b\"\r\n\r\n--b\r\n\r\nx\r\n--b\r\n\
         Content-Type: message/rfc822\r\n\r\n{inner}\r\n--b--\r\n"
    );
    let file = attachment_data(raw.as_bytes(), 0).unwrap();
    assert_eq!(file.data, inner.as_bytes());
    assert_eq!(names(&file.data).len(), 2, "opened by itself it shows its files");
}
