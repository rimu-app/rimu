//! The public model of an invitation, as the reader's card needs it.

/// What the sender asks of the recipient (`METHOD` of the calendar, RFC 5546).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Method {
    /// An invitation, or an update to one, that expects an answer.
    Request,
    /// The organizer cancelled the event (or one instance of it).
    Cancel,
    /// An attendee's answer to an invitation.
    Reply,
    /// An event shared for information, with no answer expected. Also used
    /// when the calendar has no `METHOD` at all.
    Publish,
    /// An attendee proposes another time.
    Counter,
    /// Any other method (`ADD`, `REFRESH`, `DECLINECOUNTER`, extensions).
    Other,
}

impl Method {
    /// Read a `METHOD` value (case-insensitive).
    ///
    /// `value` is the property's value, or `None` when the calendar has no
    /// `METHOD`, which counts as [`Method::Publish`]. Returns the method.
    pub(crate) fn from_value(value: Option<&str>) -> Method {
        let Some(value) = value else {
            return Method::Publish;
        };
        let value = value.trim();
        if value.eq_ignore_ascii_case("REQUEST") {
            Method::Request
        } else if value.eq_ignore_ascii_case("CANCEL") {
            Method::Cancel
        } else if value.eq_ignore_ascii_case("REPLY") {
            Method::Reply
        } else if value.eq_ignore_ascii_case("PUBLISH") {
            Method::Publish
        } else if value.eq_ignore_ascii_case("COUNTER") {
            Method::Counter
        } else {
            // Deliberate fallback: METHOD is an open set of tokens.
            Method::Other
        }
    }
}

/// When an event starts or ends.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EventTime {
    /// A fixed moment.
    Instant {
        /// Seconds since the Unix epoch, UTC.
        utc_seconds: i64,
        /// The IANA name of the zone the organizer wrote the time in, when
        /// it is known (an IANA `TZID`, or a Windows zone name mapped to
        /// one). `None` for UTC times and for zones known only from the
        /// file's `VTIMEZONE`.
        tzid: Option<String>,
    },
    /// A wall-clock time with no zone: the same local time wherever the
    /// reader is.
    Floating {
        /// Year, e.g. 2026.
        year: i32,
        /// Month, 1 to 12.
        month: u32,
        /// Day of the month, 1 to 31.
        day: u32,
        /// Hour, 0 to 23.
        hour: u32,
        /// Minute, 0 to 59.
        minute: u32,
    },
    /// A whole day. As an event's end this is the last day the event
    /// covers (inclusive), not iCalendar's exclusive `DTEND`.
    AllDay {
        /// Year, e.g. 2026.
        year: i32,
        /// Month, 1 to 12.
        month: u32,
        /// Day of the month, 1 to 31.
        day: u32,
    },
}

/// How an event repeats.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Repeat {
    /// A rule simple enough to say in one English phrase, such as
    /// "Repeats weekly on Monday and Wednesday, until 31 Dec 2026".
    Phrase(String),
    /// A rule the card does not describe (several month days, `BYSETPOS`,
    /// hourly, several rules, …).
    Complex,
}

/// A person named in an event: the organizer or an attendee.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Person {
    /// The address, lower-cased, without `mailto:`.
    pub email: String,
    /// The display name (`CN`), cleaned and shortened, when given.
    pub name: Option<String>,
}

/// An attendee's answer (`PARTSTAT`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PartStat {
    /// No answer yet. Also the value when `PARTSTAT` is absent.
    NeedsAction,
    /// Will attend.
    Accepted,
    /// Might attend.
    Tentative,
    /// Will not attend.
    Declined,
    /// Passed the invitation to someone else.
    Delegated,
    /// Any other value (`COMPLETED`, `IN-PROCESS`, extensions).
    Other,
}

impl PartStat {
    /// Read a `PARTSTAT` parameter value (case-insensitive).
    ///
    /// `value` is the parameter's value, or `None` when it is absent, which
    /// RFC 5545 defines as `NEEDS-ACTION`. Returns the answer.
    pub(crate) fn from_param(value: Option<&str>) -> PartStat {
        let Some(value) = value else {
            return PartStat::NeedsAction;
        };
        if value.eq_ignore_ascii_case("NEEDS-ACTION") {
            PartStat::NeedsAction
        } else if value.eq_ignore_ascii_case("ACCEPTED") {
            PartStat::Accepted
        } else if value.eq_ignore_ascii_case("TENTATIVE") {
            PartStat::Tentative
        } else if value.eq_ignore_ascii_case("DECLINED") {
            PartStat::Declined
        } else if value.eq_ignore_ascii_case("DELEGATED") {
            PartStat::Delegated
        } else {
            // Deliberate fallback: PARTSTAT is an open set of tokens.
            PartStat::Other
        }
    }
}

/// One attendee of an event.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Attendee {
    /// Who.
    pub person: Person,
    /// Their answer so far.
    pub partstat: PartStat,
    /// `ROLE=OPT-PARTICIPANT`: their presence is optional.
    pub role_optional: bool,
    /// `RSVP=TRUE`: the organizer asks them to answer.
    pub rsvp: bool,
}

/// The answer the user gives to an invitation.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Answer {
    /// "Yes".
    Accepted,
    /// "Maybe".
    Tentative,
    /// "No".
    Declined,
}

impl Answer {
    /// The `PARTSTAT` value written for this answer, e.g. `ACCEPTED`.
    pub fn partstat_value(self) -> &'static str {
        match self {
            Answer::Accepted => "ACCEPTED",
            Answer::Tentative => "TENTATIVE",
            Answer::Declined => "DECLINED",
        }
    }
}

/// The event of an invitation, as the reader's card shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Invite {
    /// What the sender asks for.
    pub method: Method,
    /// The event's `UID`, as written (it identifies the event across
    /// updates).
    pub uid: String,
    /// The event's `SEQUENCE`: higher means a newer version. 0 when absent
    /// or unreadable.
    pub sequence: u32,
    /// The raw `RECURRENCE-ID` value when the event is one instance of a
    /// repeating event, e.g. `20261216T100000`. Together with `uid` it keys
    /// the instance.
    pub recurrence_id: Option<String>,
    /// The title, cleaned; empty when the event has none.
    pub summary: String,
    /// Where, cleaned; `None` when absent or empty.
    pub location: Option<String>,
    /// When it starts.
    pub start: EventTime,
    /// When it ends: for all-day events the last day (inclusive), for timed
    /// events the end moment. `None` for a timed event with neither `DTEND`
    /// nor `DURATION`.
    pub end: Option<EventTime>,
    /// How it repeats, when it does.
    pub repeat: Option<Repeat>,
    /// Who organizes it.
    pub organizer: Option<Person>,
    /// Who is invited, in file order, without duplicates, at most
    /// [`crate::MAX_ATTENDEES`].
    pub attendees: Vec<Attendee>,
    /// The event is cancelled: `STATUS:CANCELLED` or `METHOD:CANCEL`.
    pub cancelled: bool,
    /// `DTSTAMP`, in seconds since the Unix epoch (UTC), when readable.
    pub dtstamp_utc_seconds: Option<i64>,
}

/// Find the user among an invitation's attendees.
///
/// `invite` is the parsed invitation; `own` are the user's addresses, in any
/// case, with or without surrounding spaces. Returns the first attendee (in
/// the invitation's order) whose address equals one of them, ignoring case,
/// or `None` when the user is not listed.
pub fn attendee_match<'a>(invite: &'a Invite, own: &[&str]) -> Option<&'a Attendee> {
    let own: Vec<String> = own.iter().map(|address| address.trim().to_lowercase()).collect();
    invite.attendees.iter().find(|attendee| own.contains(&attendee.person.email))
}
