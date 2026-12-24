//! The TNEF stream itself: a signature, then attributes of the message and
//! of its attachments ([MS-OXTNEF] 2.1.1).

use super::props::{read_props, Value};
use super::reader::Reader;
use super::text::RawText;

/// The number every TNEF stream starts with.
const SIGNATURE: u32 = 0x223E_9F78;
/// The most files read from one stream, those of the messages inside it
/// included.
const MAX_FILES: usize = 1_000;
/// The most recipients read of a message.
const MAX_RECIPIENTS: usize = 500;
/// How many messages may be inside one another below the outermost one.
const MAX_NESTED_MESSAGES: usize = 3;
/// The most bytes of formatted bodies, compressed, read from the messages
/// inside a stream. One byte can stand for eight, and every such message is
/// unpacked, so together they need a limit too.
const MAX_NESTED_RTF_BYTES: usize = 8 * 1024 * 1024;
/// What an embedded object that is a message starts with (`IID_IMessage`).
const MESSAGE_OBJECT: [u8; 16] = [0x07, 0x03, 0x02, 0, 0, 0, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46];

/// The attributes this reader uses. Every other one is skipped.
mod attribute {
    /// `attSubject`: the subject.
    pub const SUBJECT: u32 = 0x0001_8004;
    /// `attBody`: the plain-text body.
    pub const BODY: u32 = 0x0002_800C;
    /// `attOemCodepage`: the code page of the strings that are not Unicode.
    pub const CODE_PAGE: u32 = 0x0006_9007;
    /// `attMAPIProps`: the message's properties.
    pub const MESSAGE_PROPS: u32 = 0x0006_9003;
    /// `attRecipTable`: a property list for each recipient.
    pub const RECIPIENTS: u32 = 0x0006_9004;
    /// `attAttachRenddata`: starts the next attachment.
    pub const FILE_START: u32 = 0x0006_9002;
    /// `attAttachData`: the attachment's bytes.
    pub const FILE_DATA: u32 = 0x0006_800F;
    /// `attAttachTitle`: the attachment's file name.
    pub const FILE_TITLE: u32 = 0x0001_8010;
    /// `attAttachTransportFilename`: the file name it was sent under.
    pub const FILE_TRANSPORT_NAME: u32 = 0x0006_9001;
    /// `attAttachment`: the attachment's properties.
    pub const FILE_PROPS: u32 = 0x0006_9005;
}

/// The HTML body, not converted yet.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum RawHtml<'a> {
    /// Bytes in a charset the message or the HTML names.
    Bytes(&'a [u8]),
    /// A string property.
    Text(RawText<'a>),
}

/// A person of a message: a name and an address in up to two forms.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(super) struct RawPerson<'a> {
    /// The display name.
    pub name: Option<RawText<'a>>,
    /// The internet address.
    pub smtp: Option<RawText<'a>>,
    /// The address in the sender's mail system, often an internet address.
    pub address: Option<RawText<'a>>,
}

/// A recipient of a message.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(super) struct RawRecipient<'a> {
    /// Who it is.
    pub person: RawPerson<'a>,
    /// 1 for To, 2 for Cc; anything else is not shown.
    pub kind: Option<u32>,
}

/// What an attachment holds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) enum Content<'a> {
    /// A file.
    Bytes(&'a [u8]),
    /// A message attached as it is in Outlook.
    Message(Box<RawMessage<'a>>),
}

/// The properties of an attachment as they are found.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(super) struct RawFile<'a> {
    /// `PidTagAttachLongFilename`.
    pub long_name: Option<RawText<'a>>,
    /// `PidTagAttachFilename`: the name cut to eight and three letters.
    pub short_name: Option<RawText<'a>>,
    /// `attAttachTransportFilename`.
    pub transport_name: Option<RawText<'a>>,
    /// `attAttachTitle`.
    pub title: Option<RawText<'a>>,
    /// `PidTagDisplayName`.
    pub display_name: Option<RawText<'a>>,
    /// `PidTagAttachMimeTag`.
    pub mime: Option<RawText<'a>>,
    /// `PidTagAttachContentId`.
    pub content_id: Option<RawText<'a>>,
    /// What it holds; `None` while nothing was found.
    pub content: Option<Content<'a>>,
}

/// A message as the stream describes it, nothing converted yet.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(super) struct RawMessage<'a> {
    /// `attOemCodepage`.
    pub oem_code_page: Option<u32>,
    /// `PidTagMessageCodepage`.
    pub message_code_page: Option<u32>,
    /// `PidTagInternetCodepage`, the one of the HTML body.
    pub internet_code_page: Option<u32>,
    /// The HTML body.
    pub html: Option<RawHtml<'a>>,
    /// The formatted body, compressed.
    pub compressed_rtf: Option<&'a [u8]>,
    /// The plain-text body.
    pub text: Option<RawText<'a>>,
    /// The subject.
    pub subject: Option<RawText<'a>>,
    /// Who sent it.
    pub sender: RawPerson<'a>,
    /// Who it was sent for, when that is someone else.
    pub represented: RawPerson<'a>,
    /// When it was sent: 100-nanosecond steps since the year 1601.
    pub sent_at: Option<u64>,
    /// Who it was sent to.
    pub recipients: Vec<RawRecipient<'a>>,
    /// The attachments that hold something, in order.
    pub files: Vec<RawFile<'a>>,
    /// Whether everything was read: false for a damaged or cut off stream,
    /// for an attachment without its bytes (one that is only a link, say)
    /// and past the limits.
    pub complete: bool,
}

/// What may still be read from a stream, the messages inside it included.
struct Left {
    /// Files.
    files: usize,
    /// Compressed bytes of formatted bodies of the messages inside it.
    nested_rtf: usize,
}

/// Read a TNEF stream.
///
/// Input: the stream. What can be read is returned even when the stream is
/// damaged further on; [`RawMessage::complete`] says whether that is all.
/// Checksums are not compared: some programs write wrong ones around good
/// data. Returns `None` for bytes that are not a TNEF stream.
pub(super) fn read_stream(bytes: &[u8]) -> Option<RawMessage<'_>> {
    let mut left = Left { files: MAX_FILES, nested_rtf: MAX_NESTED_RTF_BYTES };
    read_message(bytes, MAX_NESTED_MESSAGES, &mut left)
}

/// Read one message's stream.
///
/// Inputs: the stream, how many levels of messages inside messages may
/// still be opened, and what may still be read, which is counted down.
/// Returns the message, or `None` without the signature.
fn read_message<'a>(bytes: &'a [u8], nesting_left: usize, left: &mut Left) -> Option<RawMessage<'a>> {
    let mut reader = Reader::new(bytes);
    if reader.u32()? != SIGNATURE {
        return None;
    }
    reader.u16()?;
    let mut message = RawMessage { complete: true, ..Default::default() };
    let mut file: Option<RawFile<'a>> = None;
    while !is_padding(reader.rest()) {
        let Some((id, data)) = next_attribute(&mut reader) else {
            message.complete = false;
            break;
        };
        if id == attribute::FILE_START {
            finish_file(&mut message, file.take());
            if left.files == 0 {
                message.complete = false;
                break;
            }
            left.files -= 1;
            file = Some(RawFile::default());
        } else if let Some(file) = &mut file {
            message.complete &= file_attribute(file, id, data, nesting_left, left).is_some();
        } else {
            message.complete &= message_attribute(&mut message, id, data).is_some();
        }
    }
    finish_file(&mut message, file);
    Some(message)
}

/// Whether the rest of a stream is only filling.
///
/// Input: the bytes after the last attribute. Returns true for none, and
/// for the zeros and line ends some gateways leave there.
fn is_padding(rest: &[u8]) -> bool {
    // An attribute starts with its level, 1 or 2, so this looks at one byte
    // for each of them.
    rest.iter().all(|byte| matches!(byte, 0 | b'\r' | b'\n'))
}

/// Read the next attribute.
///
/// Input: the reader, left after the attribute and its checksum (which may
/// be missing at the very end). Returns its id and data, or `None` when it
/// is cut off or is no attribute.
fn next_attribute<'a>(reader: &mut Reader<'a>) -> Option<(u32, &'a [u8])> {
    if !matches!(reader.u8()?, 1 | 2) {
        return None;
    }
    let id = reader.u32()?;
    let len = reader.len()?;
    let data = reader.take(len)?;
    if reader.u16().is_none() {
        *reader = Reader::new(&[]);
    }
    Some((id, data))
}

/// Add a finished attachment to its message.
///
/// Inputs: the message and the attachment, if one was begun. One that holds
/// nothing is left out, and the message is then not complete.
fn finish_file<'a>(message: &mut RawMessage<'a>, file: Option<RawFile<'a>>) {
    let Some(file) = file else { return };
    match &file.content {
        Some(Content::Bytes(_)) => {}
        Some(Content::Message(inner)) => message.complete &= inner.complete,
        None => {
            message.complete = false;
            return;
        }
    }
    message.files.push(file);
}

/// Take in one attribute of the message.
///
/// Inputs: the message, the attribute's id and its data. A property wins
/// over the older attribute with the same meaning. Returns `None` when the
/// attribute is damaged; what came before the damage is kept.
fn message_attribute<'a>(message: &mut RawMessage<'a>, id: u32, data: &'a [u8]) -> Option<()> {
    match id {
        attribute::CODE_PAGE => message.oem_code_page = Some(Reader::new(data).u32()?),
        attribute::SUBJECT => {
            message.subject.get_or_insert(RawText::CodePage(data));
        }
        attribute::BODY => {
            message.text.get_or_insert(RawText::CodePage(data));
        }
        attribute::MESSAGE_PROPS => {
            return read_props(&mut Reader::new(data), |id, value| message_property(message, id, value));
        }
        attribute::RECIPIENTS => return read_recipients(message, data),
        // Attributes are an open-ended set; the others say nothing to show.
        _ => {}
    }
    Some(())
}

/// Take in one property of the message.
///
/// Inputs: the message, the property's id and its value. A property of an
/// unexpected type is ignored.
fn message_property<'a>(message: &mut RawMessage<'a>, id: u16, value: Value<'a>) {
    match (id, value) {
        (0x0037, Value::Text(text)) => message.subject = Some(text),
        (0x0039, Value::Time(time)) => message.sent_at = Some(time),
        (0x0042, Value::Text(text)) => message.represented.name = Some(text),
        (0x0065, Value::Text(text)) => message.represented.address = Some(text),
        (0x5D02, Value::Text(text)) => message.represented.smtp = Some(text),
        (0x0C1A, Value::Text(text)) => message.sender.name = Some(text),
        (0x0C1F, Value::Text(text)) => message.sender.address = Some(text),
        (0x5D01, Value::Text(text)) => message.sender.smtp = Some(text),
        (0x1000, Value::Text(text)) => message.text = Some(text),
        (0x1009, Value::Binary(bytes)) => message.compressed_rtf = Some(bytes),
        (0x1013, Value::Binary(bytes)) => message.html = Some(RawHtml::Bytes(bytes)),
        (0x1013, Value::Text(text)) => message.html = Some(RawHtml::Text(text)),
        (0x3FDE, Value::Long(code_page)) => message.internet_code_page = Some(code_page),
        (0x3FFD, Value::Long(code_page)) => message.message_code_page = Some(code_page),
        // Properties are an open-ended set; the others are of no interest.
        _ => {}
    }
}

/// Take in the recipients of a message, at most [`MAX_RECIPIENTS`].
///
/// Inputs: the message and the table. Returns `None` when it is damaged;
/// the recipients before the damage are kept.
fn read_recipients<'a>(message: &mut RawMessage<'a>, data: &'a [u8]) -> Option<()> {
    let mut reader = Reader::new(data);
    let count = reader.len()?;
    for _ in 0..count.min(MAX_RECIPIENTS) {
        let mut recipient = RawRecipient::default();
        read_props(&mut reader, |id, value| match (id, value) {
            (0x3001, Value::Text(text)) => recipient.person.name = Some(text),
            (0x3003, Value::Text(text)) => recipient.person.address = Some(text),
            (0x39FE, Value::Text(text)) => recipient.person.smtp = Some(text),
            (0x0C15, Value::Long(kind)) => recipient.kind = Some(kind),
            // Properties are an open-ended set; the others are of no interest.
            _ => {}
        })?;
        message.recipients.push(recipient);
    }
    Some(())
}

/// Take in one attribute of an attachment.
///
/// Inputs: the attachment, the attribute's id and data, and what is left of
/// the limits (see [`read_message`]). Returns `None` when the attribute
/// is damaged or holds a message that cannot be opened.
fn file_attribute<'a>(
    file: &mut RawFile<'a>,
    id: u32,
    data: &'a [u8],
    nesting_left: usize,
    left: &mut Left,
) -> Option<()> {
    match id {
        attribute::FILE_DATA => match file.content {
            Some(Content::Message(_)) => {}
            Some(Content::Bytes(_)) | None => file.content = Some(Content::Bytes(data)),
        },
        attribute::FILE_TITLE => file.title = Some(RawText::CodePage(data)),
        attribute::FILE_TRANSPORT_NAME => file.transport_name = Some(RawText::CodePage(data)),
        attribute::FILE_PROPS => {
            let mut object = None;
            let whole = read_props(&mut Reader::new(data), |id, value| match (id, value) {
                (0x3701, Value::Object(bytes)) => object = Some(bytes),
                (id, value) => file_property(file, id, value),
            });
            if let Some(object) = object {
                file.content = Some(object_content(object, nesting_left, left)?);
            }
            return whole;
        }
        // Attributes are an open-ended set; the others say nothing to show.
        _ => {}
    }
    Some(())
}

/// Take in one property of an attachment.
///
/// Inputs: the attachment, the property's id and its value. Bytes from
/// `attAttachData` stay unless there were none. A property of an unexpected
/// type is ignored.
fn file_property<'a>(file: &mut RawFile<'a>, id: u16, value: Value<'a>) {
    match (id, value) {
        (0x3001, Value::Text(text)) => file.display_name = Some(text),
        (0x3701, Value::Binary(bytes)) => match file.content {
            None | Some(Content::Bytes(&[])) => file.content = Some(Content::Bytes(bytes)),
            Some(Content::Bytes(_) | Content::Message(_)) => {}
        },
        (0x3704, Value::Text(text)) => file.short_name = Some(text),
        (0x3707, Value::Text(text)) => file.long_name = Some(text),
        (0x370E, Value::Text(text)) => file.mime = Some(text),
        (0x3712, Value::Text(text)) => file.content_id = Some(text),
        // Properties are an open-ended set; the others are of no interest.
        _ => {}
    }
}

/// What an embedded object holds.
///
/// Inputs: the object and what is left of the limits (see
/// [`read_message`]). A message is opened; any other object (a drawing kept
/// as an OLE file, say) is given as its bytes. Returns `None` for an object
/// cut off and for a message that is damaged at its start or too deep.
fn object_content<'a>(object: &'a [u8], nesting_left: usize, left: &mut Left) -> Option<Content<'a>> {
    let mut reader = Reader::new(object);
    let kind = reader.take(MESSAGE_OBJECT.len())?;
    if kind != MESSAGE_OBJECT {
        return Some(Content::Bytes(reader.rest()));
    }
    let mut message = read_message(reader.rest(), nesting_left.checked_sub(1)?, left)?;
    match left.nested_rtf.checked_sub(message.compressed_rtf.map_or(0, <[u8]>::len)) {
        Some(rest) => left.nested_rtf = rest,
        None => {
            message.compressed_rtf = None;
            message.complete = false;
        }
    }
    Some(Content::Message(Box::new(message)))
}
