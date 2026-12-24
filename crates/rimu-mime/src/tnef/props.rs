//! MAPI property lists: what `attMAPIProps`, `attAttachment` and each row of
//! `attRecipTable` hold ([MS-OXTNEF] 2.1.3.4).

use super::reader::Reader;
use super::text::RawText;

/// Property ids from here on are named ones, whose meaning depends on the
/// name that follows them. None of them is of interest here.
const FIRST_NAMED_ID: u16 = 0x8000;
/// The bit of a property type that says there is a list of values.
const MULTIPLE_VALUES: u16 = 0x1000;

/// The value of a property.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Value<'a> {
    /// A 32-bit number.
    Long(u32),
    /// A time: 100-nanosecond steps since the year 1601.
    Time(u64),
    /// A string.
    Text(RawText<'a>),
    /// Bytes.
    Binary(&'a [u8]),
    /// An embedded object: 16 bytes that say what it is, then its content.
    Object(&'a [u8]),
}

/// How the values of a property type are laid out.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Layout {
    /// A fixed number of bytes, padded to four.
    Fixed(usize),
    /// A count, then for each value its length and its padded bytes.
    Counted,
}

/// How the values of a property type are laid out.
///
/// Input: the type without the bit for several values. Returns `None` for an
/// unknown type: its length cannot be told, so nothing after it can be read.
fn layout_of(kind: u16) -> Option<Layout> {
    match kind {
        0x0002 | 0x000B => Some(Layout::Fixed(2)),
        0x0003 | 0x0004 | 0x000A => Some(Layout::Fixed(4)),
        0x0005 | 0x0006 | 0x0007 | 0x0014 | 0x0040 => Some(Layout::Fixed(8)),
        0x0048 => Some(Layout::Fixed(16)),
        0x000D | 0x001E | 0x001F | 0x0102 => Some(Layout::Counted),
        // Types come from the input, so anything may stand here.
        _ => None,
    }
}

/// The value some bytes of a property type stand for.
///
/// Inputs: the type and the bytes. Returns `None` for a type nobody here
/// asks for.
fn value_of(kind: u16, bytes: &[u8]) -> Option<Value<'_>> {
    match kind {
        0x0003 => Some(Value::Long(Reader::new(bytes).u32()?)),
        0x0040 => Some(Value::Time(u64::from_le_bytes(bytes.try_into().ok()?))),
        0x001E => Some(Value::Text(RawText::CodePage(bytes))),
        0x001F => Some(Value::Text(RawText::Utf16(bytes))),
        0x0102 => Some(Value::Binary(bytes)),
        0x000D => Some(Value::Object(bytes)),
        // Numbers and flags of other types are skipped on purpose.
        _ => None,
    }
}

/// Read one property list.
///
/// Inputs: the reader, left after the list, and a callback given the id and
/// the first value of each property in order (named properties, lists of
/// values and types of no interest are passed over). Nothing is stored, so
/// a list of any length costs only its own bytes. Returns `None` when the
/// list is damaged; the properties before the damage were handed out.
pub(super) fn read_props<'a>(reader: &mut Reader<'a>, mut each: impl FnMut(u16, Value<'a>)) -> Option<()> {
    let count = reader.u32()?;
    for _ in 0..count {
        let kind = reader.u16()?;
        let id = reader.u16()?;
        if id >= FIRST_NAMED_ID {
            skip_name(reader)?;
        }
        let single = kind & !MULTIPLE_VALUES;
        let is_list = kind != single;
        let layout = layout_of(single)?;
        let values = match layout {
            Layout::Fixed(_) if !is_list => 1,
            Layout::Fixed(_) | Layout::Counted => reader.u32()?,
        };
        for index in 0..values {
            let bytes = match layout {
                Layout::Fixed(len) => reader.take_padded(len)?,
                Layout::Counted => {
                    let len = reader.len()?;
                    reader.take_padded(len)?
                }
            };
            if index == 0 && !is_list && id < FIRST_NAMED_ID {
                if let Some(value) = value_of(single, bytes) {
                    each(id, value);
                }
            }
        }
    }
    Some(())
}

/// Skip the name of a named property: a GUID, then a number or a string.
///
/// Input: the reader, left after the name. Returns `None` when it is cut
/// off or of an unknown kind.
fn skip_name(reader: &mut Reader<'_>) -> Option<()> {
    reader.take(16)?;
    match reader.u32()? {
        0 => reader.take(4).map(|_| ()),
        1 => {
            let len = reader.len()?;
            reader.take_padded(len).map(|_| ())
        }
        // The kind comes from the input: any other one is damage.
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Read a list. Input: its bytes. Returns the properties handed out and
    /// whether the list was whole.
    fn read(bytes: &[u8]) -> (Vec<(u16, Value<'_>)>, bool) {
        let mut found = Vec::new();
        let whole = read_props(&mut Reader::new(bytes), |id, value| found.push((id, value))).is_some();
        (found, whole)
    }

    #[test]
    fn named_and_listed_properties_are_passed_over() {
        let mut list = 5u32.to_le_bytes().to_vec();
        list.extend(b"\x0b\0\x01\0\x01\0\0\0"); // a flag
        list.extend(b"\x1f\0\x05\x80"); // a named string
        list.extend([7; 16]);
        list.extend(b"\x01\0\0\0\x06\0\0\0a\0b\0\0\0\0\0"); // its name, padded
        list.extend(b"\x01\0\0\0\x02\0\0\0x\0\0\0");
        list.extend(b"\x02\x10\x10\0\x02\0\0\0\x01\0\0\0\x02\0\0\0"); // two 16-bit numbers
        list.extend(b"\x1e\0\x01\x30\x01\0\0\0\x03\0\0\0ab\0\0"); // a string
        list.extend(b"\x03\0\x05\x37\x05\0\0\0"); // a number
        let expected = vec![(0x3001, Value::Text(RawText::CodePage(b"ab\0"))), (0x3705, Value::Long(5))];
        assert_eq!(read(&list), (expected, true));
        for len in 0..list.len() {
            assert!(!read(&list[..len]).1, "cut after {len} bytes");
        }
    }

    #[test]
    fn counts_and_lengths_that_lie_end_the_list() {
        assert_eq!(read(b"\xff\xff\xff\xff"), (vec![], false));
        assert_eq!(read(b"\x01\0\0\0\x02\x01\x01\x37\xff\xff\xff\xff"), (vec![], false));
        assert_eq!(read(b"\x01\0\0\0\x02\x01\x01\x37\x01\0\0\0\xff\xff\xff\xffab"), (vec![], false));
        assert_eq!(read(b"\x01\0\0\0\x77\x07\x01\x37\0\0\0\0"), (vec![], false), "an unknown type");
    }
}
