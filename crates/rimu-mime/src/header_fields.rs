//! Reading the values of one header field straight from a raw message.
//!
//! `mail-parser` decodes and merges headers for display; a few checks need
//! the fields exactly as received, every occurrence and in order (the
//! `Authentication-Results` the provider wrote, the `List-Unsubscribe`
//! links). This module unfolds the header block and returns the raw values
//! of the fields with one name. It does no decoding of encoded words.

/// The largest header block searched, in bytes. Real header blocks are a few
/// kilobytes; this only bounds the work on a hostile message.
pub(crate) const MAX_HEADER_BYTES: usize = 1 << 20;

/// The values of every field with a name, top first.
///
/// Inputs: the raw message and the field name (compared ignoring ASCII
/// case; spaces between the name and the colon are tolerated). Only the
/// header block (up to the first empty line, and at most the first
/// megabyte) is read; folded lines are joined with a space. Values that are
/// not valid UTF-8 are read lossily. Returns the unfolded values, trimmed,
/// in the order they appear; an empty list when there are none.
pub(crate) fn header_values(raw: &[u8], name: &str) -> Vec<String> {
    let block = &raw[..raw.len().min(MAX_HEADER_BYTES)];
    let mut fields: Vec<Vec<u8>> = Vec::new();
    let mut current: Option<Vec<u8>> = None;
    for line in block.split(|&byte| byte == b'\n') {
        let line = line.strip_suffix(b"\r").unwrap_or(line);
        if line.is_empty() {
            break;
        }
        if line[0] == b' ' || line[0] == b'\t' {
            if let Some(field) = current.as_mut() {
                field.push(b' ');
                field.extend_from_slice(line);
            }
            continue;
        }
        fields.extend(current.take());
        current = Some(line.to_vec());
    }
    fields.extend(current);
    fields
        .into_iter()
        .filter_map(|field| {
            let colon = field.iter().position(|&byte| byte == b':')?;
            if !field[..colon].trim_ascii().eq_ignore_ascii_case(name.as_bytes()) {
                return None;
            }
            Some(String::from_utf8_lossy(field[colon + 1..].trim_ascii()).into_owned())
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_every_occurrence_in_the_header_block_only() {
        let raw =
            b"List-Unsubscribe: <a>\r\nSubject: x\r\nlist-unsubscribe : <b>,\r\n\t<c>\r\n\r\nList-Unsubscribe: <d>";
        assert_eq!(header_values(raw, "List-Unsubscribe"), vec!["<a>".to_string(), "<b>, \t<c>".to_string()]);
        assert!(header_values(raw, "List-Unsubscribe-Post").is_empty());
        assert!(header_values(b"", "X").is_empty());
    }
}
