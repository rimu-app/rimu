//! Writes `winmail.dat` streams and mail that carries one, for tests.
//!
//! Only what the tests need: the attributes and property lists Outlook
//! uses, with made-up content. Also used by the tests of `rimu-core`.

#![allow(dead_code)]

/// `PidTagSubject`.
pub const SUBJECT: u16 = 0x0037;
/// `PidTagClientSubmitTime`.
pub const SENT_AT: u16 = 0x0039;
/// `PidTagSenderName`.
pub const SENDER_NAME: u16 = 0x0C1A;
/// `PidTagSenderSmtpAddress`.
pub const SENDER_SMTP: u16 = 0x5D01;
/// `PidTagRecipientType`.
pub const RECIPIENT_TYPE: u16 = 0x0C15;
/// `PidTagSmtpAddress`.
pub const SMTP_ADDRESS: u16 = 0x39FE;
/// `PidTagBody`.
pub const BODY: u16 = 0x1000;
/// `PidTagRtfCompressed`.
pub const RTF: u16 = 0x1009;
/// `PidTagHtml`.
pub const HTML: u16 = 0x1013;
/// `PidTagInternetCodepage`.
pub const HTML_CODE_PAGE: u16 = 0x3FDE;
/// `PidTagDisplayName`.
pub const DISPLAY_NAME: u16 = 0x3001;
/// `PidTagAttachDataBinary` and `PidTagAttachDataObject`.
pub const DATA: u16 = 0x3701;
/// `PidTagAttachFilename`.
pub const SHORT_NAME: u16 = 0x3704;
/// `PidTagAttachLongFilename`.
pub const LONG_NAME: u16 = 0x3707;
/// `PidTagAttachMimeTag`.
pub const MIME: u16 = 0x370E;
/// `PidTagAttachContentId`.
pub const CONTENT_ID: u16 = 0x3712;

/// `IID_IMessage`: the object is a message.
pub const MESSAGE_OBJECT: [u8; 16] = [7, 3, 2, 0, 0, 0, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46];
/// `IID_IStorage`: the object is an OLE file.
pub const STORAGE_OBJECT: [u8; 16] = [0xB, 0, 0, 0, 0, 0, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46];

/// A MAPI property list being written.
#[derive(Debug, Clone, Default)]
pub struct Props {
    /// Properties so far.
    count: u32,
    /// Their bytes.
    bytes: Vec<u8>,
}

impl Props {
    /// An empty list.
    pub fn new() -> Self {
        Self::default()
    }

    /// Add a property of any type. Inputs: type, id and the value's bytes,
    /// its count and lengths included. Returns the list.
    pub fn raw(mut self, kind: u16, id: u16, value: &[u8]) -> Self {
        self.count += 1;
        self.bytes.extend(kind.to_le_bytes());
        self.bytes.extend(id.to_le_bytes());
        self.bytes.extend(value);
        self
    }

    /// Add one value that has a length, padded to four bytes.
    fn counted(self, kind: u16, id: u16, value: &[u8]) -> Self {
        let mut bytes = 1u32.to_le_bytes().to_vec();
        bytes.extend((value.len() as u32).to_le_bytes());
        bytes.extend(value);
        bytes.resize(bytes.len().next_multiple_of(4), 0);
        self.raw(kind, id, &bytes)
    }

    /// Add a Unicode string.
    pub fn text(self, id: u16, text: &str) -> Self {
        let units: Vec<u8> = text.encode_utf16().chain([0]).flat_map(u16::to_le_bytes).collect();
        self.counted(0x001F, id, &units)
    }

    /// Add a string in a code page, given as its bytes.
    pub fn code_page_text(self, id: u16, text: &[u8]) -> Self {
        self.counted(0x001E, id, &[text, b"\0"].concat())
    }

    /// Add bytes.
    pub fn binary(self, id: u16, bytes: &[u8]) -> Self {
        self.counted(0x0102, id, bytes)
    }

    /// Add an object. Inputs: its id, what it is and its content.
    pub fn object(self, id: u16, kind: [u8; 16], content: &[u8]) -> Self {
        self.counted(0x000D, id, &[&kind[..], content].concat())
    }

    /// Add a 32-bit number.
    pub fn number(self, id: u16, number: u32) -> Self {
        self.raw(0x0003, id, &number.to_le_bytes())
    }

    /// Add a time, given as Unix seconds.
    pub fn time(self, id: u16, seconds: u64) -> Self {
        self.raw(0x0040, id, &((seconds + 11_644_473_600) * 10_000_000).to_le_bytes())
    }

    /// The finished list.
    pub fn finish(self) -> Vec<u8> {
        [&self.count.to_le_bytes()[..], &self.bytes].concat()
    }
}

/// A TNEF stream being written.
#[derive(Debug, Clone)]
pub struct Tnef {
    /// The stream so far.
    bytes: Vec<u8>,
}

impl Tnef {
    /// A stream with its signature, version and code page (Cyrillic, 1251).
    pub fn new() -> Self {
        let bytes = [&0x223E_9F78u32.to_le_bytes()[..], &[1, 0]].concat();
        Self { bytes }.attribute(1, 0x0008_9006, &0x0001_0000u32.to_le_bytes()).attribute(
            1,
            0x0006_9007,
            &[1251u32.to_le_bytes(), [0; 4]].concat(),
        )
    }

    /// Add an attribute. Inputs: 1 for the message or 2 for an attachment,
    /// the attribute's id and its data. Returns the stream.
    pub fn attribute(mut self, level: u8, id: u32, data: &[u8]) -> Self {
        let sum = data.iter().fold(0u16, |sum, &byte| sum.wrapping_add(byte.into()));
        self.bytes.push(level);
        self.bytes.extend(id.to_le_bytes());
        self.bytes.extend((data.len() as u32).to_le_bytes());
        self.bytes.extend(data);
        self.bytes.extend(sum.to_le_bytes());
        self
    }

    /// Add the message's properties.
    pub fn message(self, props: Props) -> Self {
        self.attribute(1, 0x0006_9003, &props.finish())
    }

    /// Add the recipients, a property list each.
    pub fn recipients(self, rows: Vec<Props>) -> Self {
        let mut table = (rows.len() as u32).to_le_bytes().to_vec();
        rows.into_iter().for_each(|row| table.extend(row.finish()));
        self.attribute(1, 0x0006_9004, &table)
    }

    /// Start an attachment, which every attribute of one follows.
    pub fn start_file(self) -> Self {
        self.attribute(2, 0x0006_9002, &[0; 14])
    }

    /// Add an attachment as Outlook does. Inputs: its old-style name in
    /// code page 1251, its bytes and its properties. Returns the stream.
    pub fn file(self, title: &[u8], data: &[u8], props: Props) -> Self {
        self.start_file().attribute(2, 0x0001_8010, &[title, b"\0"].concat()).attribute(2, 0x0006_800F, data).attribute(
            2,
            0x0006_9005,
            &props.finish(),
        )
    }

    /// Add an attached message. Inputs: its name and its own stream.
    pub fn attached_message(self, name: &str, message: Tnef) -> Self {
        let props = Props::new().text(DISPLAY_NAME, name).object(DATA, MESSAGE_OBJECT, &message.finish());
        self.start_file().attribute(2, 0x0006_9005, &props.finish())
    }

    /// The finished stream.
    pub fn finish(self) -> Vec<u8> {
        self.bytes
    }
}

/// An RTF body as the property holds it, stored without compression.
pub fn stored_rtf(rtf: &str) -> Vec<u8> {
    let size = rtf.len() as u32;
    [&(size + 12).to_le_bytes()[..], &size.to_le_bytes(), b"MELA\0\0\0\0", rtf.as_bytes()].concat()
}

/// Base64 in lines of 76 characters.
fn base64_lines(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for (index, chunk) in bytes.chunks(3).enumerate() {
        if index > 0 && index % 19 == 0 {
            out.push_str("\r\n");
        }
        let group = chunk.iter().chain([&0; 2]).take(3).fold(0u32, |group, &byte| group << 8 | u32::from(byte));
        for place in 0..4 {
            let is_filled = place <= chunk.len();
            out.push(if is_filled { ALPHABET[(group >> (18 - 6 * place) & 63) as usize] as char } else { '=' });
        }
    }
    out
}

/// A `winmail.dat` part, without the line in front of it.
pub fn winmail_part(stream: &[u8]) -> String {
    format!(
        "Content-Type: application/ms-tnef; name=\"winmail.dat\"\r\n\
         Content-Disposition: attachment; filename=\"winmail.dat\"\r\n\
         Content-Transfer-Encoding: base64\r\n\r\n{}",
        base64_lines(stream)
    )
}

/// The header fields of the test mail, without those about its content.
pub const HEADER: &str = "Message-ID: <tnef@example.com>\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\n\
From: Anna <anna@example.com>\r\nTo: me@example.com\r\nSubject: Quarterly plan\r\nMIME-Version: 1.0\r\n";

/// A message as Exchange sends it. Inputs: its plain text, if it has a text
/// part, and the stream in its `winmail.dat`. Returns the raw message.
pub fn winmail_message(text: Option<&str>, stream: &[u8]) -> Vec<u8> {
    let text = text
        .map(|text| format!("--b\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n{text}\r\n"))
        .unwrap_or_default();
    format!(
        "{HEADER}Content-Type: multipart/mixed; boundary=\"b\"\r\n\r\n{text}--b\r\n{}\r\n--b--\r\n",
        winmail_part(stream)
    )
    .into_bytes()
}
