//! Meeting invitations: read the iCalendar part of an invitation into a small
//! model for the reader's card, and build the iTIP `REPLY` that answers it.
//!
//! Pure library, no I/O. The iCalendar reader is hand-written (RFC 5545
//! content lines, a subset of the value types) so it can stay lenient with
//! the shapes Google, Outlook, Apple Calendar and Fastmail send while
//! refusing anything that would make a broken card: an invitation with no
//! event, no `UID` or no readable `DTSTART` is an error, and the app then
//! shows the attachment instead.
//!
//! Time zones are resolved with `chrono-tz` (IANA names), a built-in table
//! of Windows zone names (Outlook), and the file's own `VTIMEZONE` for
//! anything else.

#![deny(missing_docs)]

mod error;
mod lines;
mod model;
mod parse;
mod repeat;
mod reply;
mod rrule;
mod text;
mod time;
mod vtimezone;
mod windows_zones;

pub use error::InviteError;
pub use model::{attendee_match, Answer, Attendee, EventTime, Invite, Method, PartStat, Person, Repeat};
pub use parse::parse_invite;
pub use reply::build_reply;
pub use windows_zones::{windows_zone_names, windows_zone_to_iana};

/// Largest invitation accepted, in bytes. Anything bigger is refused with
/// [`InviteError::TooLarge`] before it is read.
pub const MAX_INVITE_BYTES: usize = 1024 * 1024;

/// Most characters kept of an event's title.
pub const MAX_SUMMARY_CHARS: usize = 300;

/// Most characters kept of an event's location.
pub const MAX_LOCATION_CHARS: usize = 300;

/// Most characters kept of a person's display name.
pub const MAX_NAME_CHARS: usize = 120;

/// Most attendees kept from one event; later ones are dropped.
pub const MAX_ATTENDEES: usize = 500;
