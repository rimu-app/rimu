//! Meeting invitations across the bridge: the reader's card, answering
//! (through the outbox, with undo), putting the remembered answer back,
//! and the calendar file for "Add to Calendar". Everything is worked out
//! again from the stored message; the app passes only its id.

use std::time::Duration;

use rimu_store::OutboxId;

use crate::{unix_now, Result, Rimu};

/// When an event starts or ends.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum InviteTime {
    /// A fixed moment.
    Instant {
        /// Seconds since the Unix epoch, UTC.
        utc_seconds: i64,
        /// The IANA zone the organizer wrote it in, when known.
        tzid: Option<String>,
    },
    /// A wall-clock time with no zone: the same local time anywhere.
    Floating {
        /// Year.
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
    /// A whole day; as an end, the last day of the event (inclusive).
    AllDay {
        /// Year.
        year: i32,
        /// Month, 1 to 12.
        month: u32,
        /// Day of the month, 1 to 31.
        day: u32,
    },
}

impl From<rimu_core::InviteTime> for InviteTime {
    /// Carry the core's time across the bridge. Input: the core's time.
    /// Returns the bridge's.
    fn from(time: rimu_core::InviteTime) -> Self {
        match time {
            rimu_core::InviteTime::Instant { utc_seconds, tzid } => Self::Instant { utc_seconds, tzid },
            rimu_core::InviteTime::Floating { year, month, day, hour, minute } => {
                Self::Floating { year, month, day, hour, minute }
            }
            rimu_core::InviteTime::AllDay { year, month, day } => Self::AllDay { year, month, day },
        }
    }
}

/// The user's answer to an invitation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum InviteAnswer {
    /// "Yes".
    Accepted,
    /// "Maybe".
    Maybe,
    /// "No".
    Declined,
}

impl From<rimu_core::InviteAnswer> for InviteAnswer {
    /// Carry the core's answer across the bridge. Input: the core's answer.
    /// Returns the bridge's.
    fn from(answer: rimu_core::InviteAnswer) -> Self {
        match answer {
            rimu_core::InviteAnswer::Accepted => Self::Accepted,
            rimu_core::InviteAnswer::Maybe => Self::Maybe,
            rimu_core::InviteAnswer::Declined => Self::Declined,
        }
    }
}

impl From<InviteAnswer> for rimu_core::InviteAnswer {
    /// Carry the app's answer to the core. Input: the bridge's answer.
    /// Returns the core's.
    fn from(answer: InviteAnswer) -> Self {
        match answer {
            InviteAnswer::Accepted => Self::Accepted,
            InviteAnswer::Maybe => Self::Maybe,
            InviteAnswer::Declined => Self::Declined,
        }
    }
}

/// What the card lets the user do.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum InviteState {
    /// The event is cancelled.
    Cancelled,
    /// Details and "Add to Calendar" only.
    ReadOnly,
    /// The user can answer and has not.
    Unanswered,
    /// The user answered this version of the invitation (or a newer one).
    Answered {
        /// The answer.
        answer: InviteAnswer,
    },
    /// The event changed after the user answered an older version.
    Updated {
        /// The answer given to the older version.
        previous: InviteAnswer,
    },
}

impl From<rimu_core::InviteState> for InviteState {
    /// Carry the core's state across the bridge. Input: the core's state.
    /// Returns the bridge's.
    fn from(state: rimu_core::InviteState) -> Self {
        match state {
            rimu_core::InviteState::Cancelled => Self::Cancelled,
            rimu_core::InviteState::ReadOnly => Self::ReadOnly,
            rimu_core::InviteState::Unanswered => Self::Unanswered,
            rimu_core::InviteState::Answered(answer) => Self::Answered { answer: answer.into() },
            rimu_core::InviteState::Updated(previous) => Self::Updated { previous: previous.into() },
        }
    }
}

/// The reader's card for an invitation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct InviteCard {
    /// The event's title; empty when it has none.
    pub title: String,
    /// When it starts.
    pub start: InviteTime,
    /// When it ends, when known.
    pub end: Option<InviteTime>,
    /// How it repeats ("Repeats" for a rule with no phrase); `None` when it
    /// does not.
    pub repeat: Option<String>,
    /// Where.
    pub location: Option<String>,
    /// The organizer's name, else address.
    pub organizer_name: Option<String>,
    /// The other guests, name else address, in the invitation's order.
    pub guest_names: Vec<String>,
    /// Whether the user is a guest.
    pub you_are_guest: bool,
    /// What can be done.
    pub state: InviteState,
}

impl From<rimu_core::InviteCard> for InviteCard {
    /// Carry the core's card across the bridge. Input: the core's card.
    /// Returns the bridge's.
    fn from(card: rimu_core::InviteCard) -> Self {
        Self {
            title: card.title,
            start: card.start.into(),
            end: card.end.map(InviteTime::from),
            repeat: card.repeat,
            location: card.location,
            organizer_name: card.organizer_name,
            guest_names: card.guest_names,
            you_are_guest: card.you_are_guest,
            state: card.state.into(),
        }
    }
}

/// An answer as it was remembered, to put back on undo.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct StoredInviteAnswer {
    /// The `SEQUENCE` of the invitation answered.
    pub sequence: u32,
    /// The answer.
    pub answer: InviteAnswer,
    /// When it was given, Unix seconds.
    pub answered_at: i64,
}

impl From<rimu_core::StoredInviteAnswer> for StoredInviteAnswer {
    /// Carry a remembered answer across the bridge. Input: the core's.
    /// Returns the bridge's.
    fn from(stored: rimu_core::StoredInviteAnswer) -> Self {
        Self { sequence: stored.sequence, answer: stored.answer.into(), answered_at: stored.answered_at }
    }
}

impl From<StoredInviteAnswer> for rimu_core::StoredInviteAnswer {
    /// Carry a remembered answer back to the core. Input: the bridge's.
    /// Returns the core's.
    fn from(stored: StoredInviteAnswer) -> Self {
        Self { sequence: stored.sequence, answer: stored.answer.into(), answered_at: stored.answered_at }
    }
}

/// What answering did, for the undo bar.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct InviteReply {
    /// The queued answer, for [`Rimu::undo_invite_answer`].
    pub outbox_id: i64,
    /// The organizer's name, else address, for the bar.
    pub organizer_name: String,
    /// The answer remembered before, for [`Rimu::undo_invite_answer`].
    pub previous: Option<StoredInviteAnswer>,
}

#[uniffi::export]
impl Rimu {
    /// The card for a meeting invitation, worked out from the stored
    /// message.
    ///
    /// Input: the message id. Returns `None` when the message is no
    /// invitation the reader shows a card for (the app then lists the
    /// calendar file as an attachment, as before): no readable calendar
    /// part, an answer or counter-proposal, the user's own mail. When a card
    /// is returned, `message_details` leaves out the calendar files it
    /// stands in for and `attachment` counts the same way.
    pub fn invite_card(&self, message_id: u64) -> Result<Option<InviteCard>> {
        Ok(self.core.invite_card(message_id)?.map(InviteCard::from))
    }

    /// Answer an invitation: queue the answer to the organizer through the
    /// outbox and remember it, both or, on an error, neither.
    ///
    /// Inputs: the message id, the answer and the undo-send delay in
    /// seconds. Fails with `Invalid` unless the card is unanswered,
    /// answered or updated. Returns the outbox id, the organizer's name and
    /// the answer remembered before (undo: [`Rimu::undo_invite_answer`]
    /// with the id and `previous`).
    pub fn answer_invite(&self, message_id: u64, answer: InviteAnswer, undo_seconds: u32) -> Result<InviteReply> {
        let reply = self.core.answer_invite(
            message_id,
            answer.into(),
            Duration::from_secs(u64::from(undo_seconds)),
            unix_now(),
        )?;
        Ok(InviteReply {
            outbox_id: reply.outbox_id.0,
            organizer_name: reply.organizer_name,
            previous: reply.previous.map(StoredInviteAnswer::from),
        })
    }

    /// Take back an answer given with [`Rimu::answer_invite`]: cancel the
    /// queued reply and put back the answer remembered before, both or, on
    /// an error, neither.
    ///
    /// Inputs: the message id and the reply's `outbox_id` and `previous`.
    /// Returns true when it was undone, false, with nothing changed, when
    /// the reply is on its way or sent. Fails with `Invalid` when the
    /// message holds no invitation.
    pub fn undo_invite_answer(
        &self,
        message_id: u64,
        outbox_id: i64,
        previous: Option<StoredInviteAnswer>,
    ) -> Result<bool> {
        let previous = previous.map(rimu_core::StoredInviteAnswer::from);
        Ok(self.core.undo_invite_answer(message_id, OutboxId(outbox_id), previous)?)
    }

    /// Put back the answer remembered before [`Rimu::answer_invite`], after
    /// the queued answer was cancelled with [`Rimu::cancel_send`].
    /// [`Rimu::undo_invite_answer`] does both at once.
    ///
    /// Inputs: the message id and the reply's `previous`: given, it is
    /// written back; `None` forgets the answer. Fails with `Invalid` when
    /// the message holds no invitation.
    pub fn restore_invite_answer(&self, message_id: u64, previous: Option<StoredInviteAnswer>) -> Result<()> {
        Ok(self.core.restore_invite_answer(message_id, previous.map(rimu_core::StoredInviteAnswer::from))?)
    }

    /// The invitation's calendar file, for "Add to Calendar".
    ///
    /// Input: the message id. Returns the iCalendar bytes exactly when
    /// [`Rimu::invite_card`] returns a card, `None` otherwise.
    pub fn invite_ics(&self, message_id: u64) -> Result<Option<Vec<u8>>> {
        Ok(self.core.invite_ics(message_id)?)
    }
}

#[cfg(test)]
mod tests {
    use rimu_store::{Flags, Location, MailboxRole};

    use super::*;
    use crate::RimuError;

    /// Google's invitation fixture: Maya invites `Gleb@Example.org`.
    const GOOGLE: &str = include_str!("../../rimu-calendar/tests/fixtures/google_request_utc.ics");

    /// Every answer, to check each crosses both ways.
    const ANSWERS: [InviteAnswer; 3] = [InviteAnswer::Accepted, InviteAnswer::Maybe, InviteAnswer::Declined];

    #[test]
    fn every_answer_crosses_both_ways() {
        for answer in ANSWERS {
            assert_eq!(InviteAnswer::from(rimu_core::InviteAnswer::from(answer)), answer);
        }
    }

    /// A card is read, answered, undone and read again across the bridge,
    /// and its calendar files leave the attachment list.
    #[test]
    fn invitations_cross_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("gleb@example.org", "Gleb").unwrap();
        store.set_imap_server(account, "imap.gmail.com", 993).unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let raw = format!(
            "Authentication-Results: mx.google.com; dmarc=pass header.from=example.com\r\n\
             Message-ID: <g@google.com>\r\nFrom: Maya Lindqvist <maya.lindqvist@example.com>\r\n\
             To: gleb@example.org\r\nSubject: Invitation: Q1 planning\r\n\
             Content-Type: multipart/mixed; boundary=\"mix\"\r\n\r\n--mix\r\n\
             Content-Type: multipart/alternative; boundary=\"alt\"\r\n\r\n--alt\r\n\
             Content-Type: text/plain\r\n\r\nInvited.\r\n--alt\r\n\
             Content-Type: text/calendar; charset=UTF-8; method=REQUEST\r\n\r\n{GOOGLE}\r\n--alt--\r\n--mix\r\n\
             Content-Type: application/ics; name=\"invite.ics\"\r\n\
             Content-Disposition: attachment; filename=\"invite.ics\"\r\n\r\n{GOOGLE}\r\n--mix--\r\n"
        );
        let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let doc = rimu.core.ingest(&location, raw.as_bytes()).unwrap().doc_id;
        let plain = rimu
            .core
            .ingest(
                &Location { mailbox: inbox, uid: 2, flags: Flags::default(), modseq: None },
                b"Message-ID: <p@x>\r\nFrom: a@example.com\r\nSubject: Hi\r\n\r\nHello.\r\n",
            )
            .unwrap()
            .doc_id;

        let card = rimu.invite_card(doc).unwrap().unwrap();
        assert_eq!(card.title, "Q1 planning");
        assert_eq!(card.start, InviteTime::Instant { utc_seconds: 1_797_346_800, tzid: None });
        assert_eq!(card.organizer_name.as_deref(), Some("Maya Lindqvist"));
        assert_eq!(card.state, InviteState::Unanswered);
        assert!(rimu.message_details(doc).unwrap().attachments.is_empty());
        assert!(rimu.invite_ics(doc).unwrap().is_some());
        assert_eq!(rimu.invite_card(plain).unwrap(), None);
        assert_eq!(rimu.invite_ics(plain).unwrap(), None);
        assert!(matches!(rimu.answer_invite(plain, InviteAnswer::Accepted, 0), Err(RimuError::Invalid { .. })));

        let reply = rimu.answer_invite(doc, InviteAnswer::Maybe, 30).unwrap();
        assert_eq!((reply.organizer_name.as_str(), reply.previous), ("Maya Lindqvist", None));
        assert_eq!(
            rimu.invite_card(doc).unwrap().unwrap().state,
            InviteState::Answered { answer: InviteAnswer::Maybe }
        );
        assert!(rimu.undo_invite_answer(doc, reply.outbox_id, reply.previous).unwrap());
        assert!(!rimu.undo_invite_answer(doc, reply.outbox_id, reply.previous).unwrap(), "undone already");
        assert_eq!(rimu.invite_card(doc).unwrap().unwrap().state, InviteState::Unanswered);

        let first = rimu.answer_invite(doc, InviteAnswer::Accepted, 0).unwrap();
        let second = rimu.answer_invite(doc, InviteAnswer::Declined, 0).unwrap();
        assert!(first.previous.is_none());
        let previous = second.previous.unwrap();
        assert_eq!((previous.sequence, previous.answer), (0, InviteAnswer::Accepted));
        rimu.restore_invite_answer(doc, Some(previous)).unwrap();
        assert_eq!(
            rimu.invite_card(doc).unwrap().unwrap().state,
            InviteState::Answered { answer: InviteAnswer::Accepted }
        );
    }

    #[test]
    fn every_state_and_time_crosses() {
        let states = [
            (rimu_core::InviteState::Cancelled, InviteState::Cancelled),
            (rimu_core::InviteState::ReadOnly, InviteState::ReadOnly),
            (rimu_core::InviteState::Unanswered, InviteState::Unanswered),
            (
                rimu_core::InviteState::Answered(rimu_core::InviteAnswer::Declined),
                InviteState::Answered { answer: InviteAnswer::Declined },
            ),
            (
                rimu_core::InviteState::Updated(rimu_core::InviteAnswer::Accepted),
                InviteState::Updated { previous: InviteAnswer::Accepted },
            ),
        ];
        for (core, bridge) in states {
            assert_eq!(InviteState::from(core), bridge);
        }
        assert_eq!(
            InviteTime::from(rimu_core::InviteTime::Floating { year: 2026, month: 1, day: 2, hour: 3, minute: 4 }),
            InviteTime::Floating { year: 2026, month: 1, day: 2, hour: 3, minute: 4 }
        );
        assert_eq!(
            InviteTime::from(rimu_core::InviteTime::AllDay { year: 2026, month: 1, day: 2 }),
            InviteTime::AllDay { year: 2026, month: 1, day: 2 }
        );
    }
}
