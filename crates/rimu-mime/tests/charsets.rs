//! Mail in the charsets senders use besides UTF-8: every text a message
//! carries has to come out as it was written.

use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use encoding_rs::Encoding;
use rimu_mime::{calendar_attachments, display_body, header_list, parse_message, DisplayBody};
use rimu_model::ParsedMessage;

/// One message's texts and the charset label they are sent under.
struct Sample {
    /// The label, as in `charset=`.
    charset: &'static str,
    /// The subject.
    subject: &'static str,
    /// The sender's name.
    name: &'static str,
    /// The body.
    body: &'static str,
    /// The attachment's file name.
    file: &'static str,
}

/// A sample for every charset under test.
const SAMPLES: [Sample; 15] = [
    chinese("gb2312"),
    chinese("gbk"),
    chinese("gb18030"),
    Sample {
        charset: "big5",
        subject: "報價單與合約",
        name: "陳美玲",
        body: "您好，附件是最新的報價單，請查收。",
        file: "報價單.txt",
    },
    japanese("shift_jis"),
    japanese("iso-2022-jp"),
    japanese("euc-jp"),
    korean("euc-kr"),
    korean("ks_c_5601-1987"),
    russian("windows-1251"),
    russian("koi8-r"),
    russian("ibm866"),
    russian("utf-8"),
    western("windows-1252"),
    western("iso-8859-1"),
];

/// Simplified Chinese texts under a label.
const fn chinese(charset: &'static str) -> Sample {
    Sample {
        charset,
        subject: "报价单和合同",
        name: "王小明",
        body: "您好，附件是最新的报价单，请查收。",
        file: "报价单.txt",
    }
}

/// Japanese texts under a label.
const fn japanese(charset: &'static str) -> Sample {
    Sample {
        charset,
        subject: "見積書のご送付",
        name: "山田太郎",
        body: "お世話になっております。見積書を添付します。",
        file: "見積書.txt",
    }
}

/// Korean texts under a label.
const fn korean(charset: &'static str) -> Sample {
    Sample {
        charset,
        subject: "견적서를 보내드립니다",
        name: "김민수",
        body: "안녕하세요. 견적서를 첨부합니다.",
        file: "견적서.txt",
    }
}

/// Russian texts under a label.
const fn russian(charset: &'static str) -> Sample {
    Sample {
        charset,
        subject: "Счёт за ноябрь",
        name: "Анна Петрова",
        body: "Добрый день, счёт во вложении.",
        file: "счёт.txt",
    }
}

/// Western European texts under a label.
const fn western(charset: &'static str) -> Sample {
    Sample {
        charset,
        subject: "Déjà payé à l'hôtel",
        name: "Renée Müller",
        body: "Voilà la facture de l'hôtel, à bientôt.",
        file: "reçu.txt",
    }
}

/// How a body travels.
#[derive(Debug, Clone, Copy)]
enum Transfer {
    /// The bytes as they are.
    EightBit,
    /// Base64.
    Base64,
    /// Quoted-printable, every byte escaped.
    QuotedPrintable,
}

impl Transfer {
    /// The `Content-Transfer-Encoding` value.
    fn name(self) -> &'static str {
        match self {
            Transfer::EightBit => "8bit",
            Transfer::Base64 => "base64",
            Transfer::QuotedPrintable => "quoted-printable",
        }
    }

    /// Encode a body. Input: its bytes. Returns the bytes as sent.
    fn encode(self, bytes: &[u8]) -> Vec<u8> {
        match self {
            Transfer::EightBit => bytes.to_vec(),
            Transfer::Base64 => STANDARD.encode(bytes).into_bytes(),
            Transfer::QuotedPrintable => {
                let escaped: Vec<String> = bytes.iter().map(|byte| format!("={byte:02X}")).collect();
                escaped.chunks(20).map(|line| line.concat()).collect::<Vec<_>>().join("=\r\n").into_bytes()
            }
        }
    }
}

/// Text in a charset. Inputs: the label and the text. Returns the bytes.
fn encoded(charset: &str, text: &str) -> Vec<u8> {
    let (bytes, _, unmappable) = Encoding::for_label(charset.as_bytes()).unwrap().encode(text);
    assert!(!unmappable, "{charset}: {text}");
    bytes.into_owned()
}

/// Text as a Base64 encoded word. Inputs: the label and the text.
fn word(charset: &str, text: &str) -> String {
    format!("=?{charset}?B?{}?=", STANDARD.encode(encoded(charset, text)))
}

/// A message with a text body and a text attachment, all in one charset.
///
/// Inputs: the sample and how its bodies travel. Returns the raw message.
fn message(sample: &Sample, transfer: Transfer) -> Vec<u8> {
    let charset = sample.charset;
    let mut raw = format!(
        "From: {} <sender@example.com>\r\nSubject: {}\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n\
         --b\r\nContent-Type: text/plain; charset={charset}\r\nContent-Transfer-Encoding: {transfer}\r\n\r\n",
        word(charset, sample.name),
        word(charset, sample.subject),
        transfer = transfer.name(),
    )
    .into_bytes();
    let body = transfer.encode(&encoded(charset, sample.body));
    raw.extend_from_slice(&body);
    raw.extend_from_slice(
        format!(
            "\r\n--b\r\nContent-Type: text/plain; charset={charset}; name=\"{name}\"\r\n\
             Content-Disposition: attachment; filename=\"{name}\"\r\nContent-Transfer-Encoding: {transfer}\r\n\r\n",
            name = word(charset, sample.file),
            transfer = transfer.name(),
        )
        .as_bytes(),
    );
    raw.extend_from_slice(&body);
    raw.extend_from_slice(b"\r\n--b--\r\n");
    raw
}

/// Parse a message with the real attachment text extractor.
fn parsed(raw: &[u8]) -> ParsedMessage {
    let extract = |data: &[u8], mime: &str, name: Option<&str>| {
        rimu_extract::extract_text(data, mime, name, &rimu_extract::Limits::default())
    };
    parse_message(raw, &extract).unwrap()
}

#[test]
fn every_text_of_a_message_is_read_in_its_charset() {
    for sample in &SAMPLES {
        for transfer in [Transfer::EightBit, Transfer::Base64, Transfer::QuotedPrintable] {
            let what = format!("{} {transfer:?}", sample.charset);
            let raw = message(sample, transfer);
            let msg = parsed(&raw);
            assert_eq!(msg.subject, sample.subject, "{what}");
            assert_eq!(msg.from[0].name.as_deref(), Some(sample.name), "{what}");
            assert_eq!(msg.from[0].email.as_deref(), Some("sender@example.com"), "{what}");
            assert_eq!(msg.body_text.trim_end(), sample.body, "{what}");
            assert_eq!(msg.preview, sample.body, "{what}");
            assert_eq!(msg.attachments[0].filename.as_deref(), Some(sample.file), "{what}");
            assert_eq!(display_body(&raw), Some(DisplayBody::Text(msg.body_text.clone())), "{what}");
            let headers = header_list(&raw);
            assert_eq!(headers[0].value, format!("{} <sender@example.com>", sample.name), "{what}");
            assert_eq!(headers[1].value, sample.subject, "{what}");
        }
    }
}

#[test]
fn a_text_attachment_is_searched_in_its_declared_charset() {
    for sample in &SAMPLES {
        let msg = parsed(&message(sample, Transfer::Base64));
        assert_eq!(msg.attachments[0].text.as_deref(), Some(sample.body), "{}", sample.charset);
    }
}

#[test]
fn a_text_attachment_with_a_wrong_or_empty_declaration_is_still_guessed() {
    let attached = |charset: &str, bytes: &[u8]| {
        let raw = format!(
            "Subject: x\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\n\r\nhi\r\n\
             --b\r\nContent-Type: text/plain; charset={charset}\r\nContent-Disposition: attachment; filename=a.txt\r\n\
             Content-Transfer-Encoding: base64\r\n\r\n{}\r\n--b--\r\n",
            STANDARD.encode(bytes)
        );
        parsed(raw.as_bytes()).attachments[0].text.clone()
    };
    let text = "Счёт во вложении";
    assert_eq!(attached("us-ascii", &encoded("windows-1251", text)).as_deref(), Some(text));
    assert_eq!(attached("gb2312", text.as_bytes()).as_deref(), Some(text));
}

#[test]
fn an_extended_file_name_is_read_in_its_charset() {
    for sample in &SAMPLES {
        let percent: String =
            encoded(sample.charset, sample.file).iter().map(|byte| format!("%{byte:02X}")).collect::<String>();
        let raw = format!(
            "Subject: x\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\n\r\nhi\r\n--b\r\n\
             Content-Type: application/octet-stream\r\n\
             Content-Disposition: attachment; filename*={}''{percent}\r\n\r\nx\r\n--b--\r\n",
            sample.charset
        );
        assert_eq!(parsed(raw.as_bytes()).attachments[0].filename.as_deref(), Some(sample.file), "{}", sample.charset);
    }
}

#[test]
fn an_html_body_is_read_in_the_declared_charset_or_the_one_it_names() {
    for sample in &SAMPLES {
        let html = format!(
            "<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset={}\"></head>\
             <body><p>{}</p></body></html>",
            sample.charset, sample.body
        );
        for content_type in [format!("text/html; charset={}", sample.charset), "text/html".to_string()] {
            let what = format!("{} as {content_type}", sample.charset);
            let raw = format!(
                "Subject: x\r\nContent-Type: {content_type}\r\nContent-Transfer-Encoding: base64\r\n\r\n{}\r\n",
                STANDARD.encode(encoded(sample.charset, &html))
            );
            let msg = parsed(raw.as_bytes());
            assert_eq!(msg.preview, sample.body, "{what}");
            assert!(msg.has_html, "{what}");
            assert_eq!(display_body(raw.as_bytes()), Some(DisplayBody::Html(html.clone())), "{what}");
        }
    }
}

#[test]
fn a_calendar_part_is_read_in_its_charset() {
    for sample in &SAMPLES {
        let ics =
            format!("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:{}\r\nEND:VEVENT\r\nEND:VCALENDAR", sample.subject);
        let raw = format!(
            "Subject: x\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\n\r\nhi\r\n--b\r\n\
             Content-Type: text/calendar; charset={}; name=a.ics\r\nContent-Disposition: attachment; filename=a.ics\r\n\
             Content-Transfer-Encoding: base64\r\n\r\n{}\r\n--b--\r\n",
            sample.charset,
            STANDARD.encode(encoded(sample.charset, &ics))
        );
        let calendars = calendar_attachments(raw.as_bytes());
        assert_eq!(calendars.len(), 1, "{}", sample.charset);
        assert_eq!(String::from_utf8_lossy(&calendars[0].data).trim_end(), ics, "{}", sample.charset);
    }
}

#[test]
fn text_in_a_charset_that_is_not_converted_keeps_its_latin_letters() {
    let raw = b"Subject: x\r\nContent-Type: text/plain; charset=iso-2022-kr\r\n\r\n\
                \x1b$)CSee https://example.com/a \x0e0!\x0f\r\n";
    assert!(parsed(raw).preview.contains("https://example.com/a"));
    let Some(DisplayBody::Text(text)) = display_body(raw) else { panic!("no text body") };
    assert!(text.contains("https://example.com/a"));
}
