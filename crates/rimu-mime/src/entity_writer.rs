//! Writing MIME entities whose bytes depend on nothing but what goes in.
//!
//! Outgoing mail is written by `mail-builder`, which makes up a boundary
//! from the clock and leaves text readable. The parts written here take a
//! place inside a message that came from outside (see `unwrapped.rs`), so
//! no line of a file may look like a boundary of that message, and reading
//! the same message twice must give the same bytes and sizes.

use base64::Engine;
use mail_builder::headers::content_type::ContentType;
use mail_builder::headers::Header;

/// How many bytes of a file go on one line of base64.
const BYTES_PER_LINE: usize = 57;

/// Write one header field. Inputs: the header so far, the field's name and
/// its value, which is folded and encoded as needed.
pub(crate) fn write_field(out: &mut Vec<u8>, name: &str, value: &impl Header) {
    out.extend_from_slice(name.as_bytes());
    out.extend_from_slice(b": ");
    value.write_header(out, name.len() + 2);
}

/// Write a part that holds data.
///
/// Inputs: its content type, its disposition (none for a body), its content
/// id without angle brackets, which must be fit for a header, and the data,
/// written as base64 whatever it is. Returns the entity.
pub(crate) fn leaf(
    content_type: &ContentType<'_>,
    disposition: Option<&ContentType<'_>>,
    content_id: Option<&str>,
    data: &[u8],
) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len() / 3 * 4 + data.len() / 20 + 512);
    write_field(&mut out, "Content-Type", content_type);
    if let Some(disposition) = disposition {
        write_field(&mut out, "Content-Disposition", disposition);
    }
    if let Some(id) = content_id {
        out.extend_from_slice(format!("Content-ID: <{id}>\r\n").as_bytes());
    }
    out.extend_from_slice(b"Content-Transfer-Encoding: base64\r\n\r\n");
    let mut line = String::new();
    for bytes in data.chunks(BYTES_PER_LINE) {
        line.clear();
        base64::engine::general_purpose::STANDARD.encode_string(bytes, &mut line);
        out.extend_from_slice(line.as_bytes());
        out.extend_from_slice(b"\r\n");
    }
    out
}

/// Put entities together in a multipart.
///
/// Inputs: its subtype (`mixed`, `related`) and the entities, each made by
/// this module, in order. The boundary is a hash of them, so a multipart
/// inside another one has a different one, and no line of base64 or of a
/// header starts like it. Returns the entity.
pub(crate) fn multipart(subtype: &str, entities: &[Vec<u8>]) -> Vec<u8> {
    let mut hasher = blake3::Hasher::new();
    for entity in entities {
        hasher.update(entity);
    }
    let boundary = format!("=_rimu_{}", &hasher.finalize().to_hex()[..32]);
    let mut out = Vec::with_capacity(entities.iter().map(|entity| entity.len() + 64).sum::<usize>() + 256);
    out.extend_from_slice(format!("Content-Type: multipart/{subtype}; boundary=\"{boundary}\"\r\n\r\n").as_bytes());
    for entity in entities {
        out.extend_from_slice(format!("--{boundary}\r\n").as_bytes());
        out.extend_from_slice(entity);
        out.extend_from_slice(b"\r\n");
    }
    out.extend_from_slice(format!("--{boundary}--\r\n").as_bytes());
    out
}

#[cfg(test)]
mod tests {
    use mail_parser::MessageParser;

    use super::*;

    #[test]
    fn entities_read_back_and_are_the_same_every_time() {
        let data: Vec<u8> = (0..=255).cycle().take(1_000).collect();
        let write = || {
            let name = ContentType::new("attachment").attribute("filename", "Ä \"b\".bin");
            let file = leaf(&ContentType::new("text/plain"), Some(&name), Some("a@b"), &data);
            let empty = leaf(&ContentType::new("text/plain"), None, None, b"");
            multipart("mixed", &[multipart("related", &[file.clone(), file]), empty])
        };
        let entity = write();
        assert_eq!(entity, write());
        assert!(entity.split(|&byte| byte == b'\n').all(|line| line.len() <= 100));
        let msg = MessageParser::new().parse(&entity).unwrap();
        let parts: Vec<_> = msg.parts().filter(|part| !part.is_multipart()).collect();
        assert_eq!(parts.len(), 3);
        assert_eq!((parts[0].attachment_name(), parts[1].content_id()), (Some("Ä \"b\".bin"), Some("a@b")));
        assert_eq!((parts[1].decoded().as_ref(), parts[2].decoded().as_ref()), (&data[..], &b""[..]));
    }
}
