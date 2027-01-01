//! What an encrypted draft says about the original in it.
//!
//! A draft that answers encrypted mail can hold text, a subject and files
//! that were inside that mail. The writer has to check those before the
//! draft becomes readable, so the draft has to say so wherever it is kept as
//! a message: in the Drafts mailbox and in the outbox. It says it in a field
//! of its own, which is only ever inside the encryption
//! ([`crate::encrypted_pgp_message`]) and is taken out of what is sent.

use crate::header_fields::header_values;
use crate::protect::with_header_field;
use crate::signed::{copy_fields, starts_field};

/// The name of the field, with its colon, in lower case.
const FIELD: &[u8] = b"x-rimu-original:";

/// Where the original is in an encrypted draft.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DraftOriginal {
    /// There is none.
    None,
    /// After the text, where the reader can cut it off again.
    Apart,
    /// Parts of it may be among what the writer added.
    Mixed,
}

impl DraftOriginal {
    /// The word the field has for it.
    fn as_str(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::Apart => "apart",
            Self::Mixed => "mixed",
        }
    }

    /// Put this into a draft's message, in place of what it said before.
    ///
    /// Input: the raw message, not encrypted. Returns it with the field.
    pub fn written_in(self, raw: &[u8]) -> Vec<u8> {
        with_header_field(raw, &format!("X-Rimu-Original: {}\r\n", self.as_str()))
    }

    /// Read it from a draft's message.
    ///
    /// Input: the raw message, decrypted. Returns what it says; a message
    /// that says nothing known, as one another mail program wrote, is
    /// [`DraftOriginal::Mixed`].
    pub fn read(raw: &[u8]) -> Self {
        match header_values(raw, "X-Rimu-Original").as_slice() {
            [word] if word == Self::None.as_str() => Self::None,
            [word] if word == Self::Apart.as_str() => Self::Apart,
            // Deliberate fallback: the field is text that anybody could write.
            _ => Self::Mixed,
        }
    }

    /// Whether the writer must check the draft before it becomes readable.
    ///
    /// Input: whether an original was cut off from its text. Returns true
    /// also when there should have been one to cut off.
    pub fn needs_check(self, was_cut_off: bool) -> bool {
        match self {
            Self::None => false,
            Self::Apart => !was_cut_off,
            Self::Mixed => true,
        }
    }
}

/// Whether a header line starts the field.
///
/// Input: a field's first line. Returns whether it is this one.
pub(crate) fn is_original_field(line: &[u8]) -> bool {
    starts_field(line, FIELD)
}

/// Take the field out of a message that is to be sent.
///
/// Input: the raw message. Returns it without the field; everything else
/// keeps its bytes.
pub fn without_draft_original(raw: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(raw.len());
    let body = copy_fields(raw, &mut out, |line| !is_original_field(line));
    out.extend_from_slice(b"\r\n");
    out.extend_from_slice(body);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const RAW: &[u8] =
        b"From: a@x.io\r\nSubject: Hi\r\nContent-Type: text/plain\r\n\r\nX-Rimu-Original: in the text\r\n";

    #[test]
    fn a_draft_says_where_its_original_is_until_it_is_sent() {
        for original in [DraftOriginal::None, DraftOriginal::Apart, DraftOriginal::Mixed] {
            let said = original.written_in(&DraftOriginal::Mixed.written_in(RAW));
            assert_eq!(DraftOriginal::read(&said), original);
            assert_eq!(without_draft_original(&said), RAW, "{original:?}");
        }
        assert_eq!(without_draft_original(RAW), RAW);
    }

    #[test]
    fn what_is_not_said_has_to_be_checked() {
        assert_eq!(DraftOriginal::read(RAW), DraftOriginal::Mixed);
        let unknown = [b"X-Rimu-Original: nowhere\r\n", RAW].concat();
        assert_eq!(DraftOriginal::read(&unknown), DraftOriginal::Mixed);
        let twice = [b"X-Rimu-Original: none\r\nX-Rimu-Original: none\r\n", RAW].concat();
        assert_eq!(DraftOriginal::read(&twice), DraftOriginal::Mixed);
        for (original, was_cut_off, needs_check) in [
            (DraftOriginal::None, false, false),
            (DraftOriginal::None, true, false),
            (DraftOriginal::Apart, true, false),
            (DraftOriginal::Apart, false, true),
            (DraftOriginal::Mixed, true, true),
            (DraftOriginal::Mixed, false, true),
        ] {
            assert_eq!(original.needs_check(was_cut_off), needs_check, "{original:?} {was_cut_off}");
        }
    }
}
