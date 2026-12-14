//! The one error type of the crate.

/// Why an invitation could not be read or answered.
///
/// Every variant means "show the attachment, not a card": the reader never
/// draws a card from a partly understood event.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum InviteError {
    /// The input is larger than [`crate::MAX_INVITE_BYTES`].
    #[error("the invitation is larger than 1 MiB")]
    TooLarge,
    /// The input holds no `VCALENDAR` component.
    #[error("not an iCalendar object")]
    NotCalendar,
    /// The calendar holds no `VEVENT`.
    #[error("the calendar has no event")]
    NoEvent,
    /// The chosen event has no `UID`, or an empty one.
    #[error("the event has no UID")]
    NoUid,
    /// The chosen event has no `DTSTART`, or one that cannot be read.
    #[error("the event has no readable start")]
    BadStart,
    /// A value that would be written into a reply contains a line break or
    /// another control character, or the attendee address is unusable.
    #[error("a value cannot be written safely into the reply")]
    UnsafeValue,
}
