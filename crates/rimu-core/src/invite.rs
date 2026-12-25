//! Meeting invitations: the reader's card for a stored invitation, the
//! answer sent to its organizer (an iTIP `REPLY`, RFC 5546/6047), the
//! answer remembered per event, and the calendar file for "Add to
//! Calendar".
//!
//! Nothing is stored per message: the invitation is read from the raw file
//! each time it is asked for, and answering reads it again rather than
//! taking anything from the caller. A card is offered only for an
//! invitation (`REQUEST`), a cancellation or a published event, never for
//! the user's own mail; it can be answered only when the user is a guest,
//! the organizer has an address, and the sender passes the provider check
//! that guards remote images (see `sender_trust.rs`) outside Junk.

use std::time::Duration;

use rimu_calendar::{attendee_match, build_reply, parse_invite, Answer, EventTime, Invite, Method, Person, Repeat};
use rimu_mime::{calendar_attachments, invitation_calendar, no_extract, parse_message, OutgoingCalendar};
use rimu_model::{Address, DocId, ParsedMessage};
use rimu_store::{AccountId, InviteKey, OutboxId, SenderAddress};
pub use rimu_store::{InviteAnswer, StoredInviteAnswer};

use crate::compose::Draft;
use crate::error::{CoreError, Result};
use crate::file_messages::is_file_id;
use crate::read::{copy_kind, CopyKind};
use crate::sender_trust::sender_verified;
use crate::Core;

/// The `method` of the calendar part in an answer.
const REPLY_METHOD: &str = "REPLY";

/// When an event starts or ends, as the card shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum InviteTime {
    /// A fixed moment.
    Instant {
        /// Seconds since the Unix epoch, UTC.
        utc_seconds: i64,
        /// The IANA zone the organizer wrote it in, when known.
        tzid: Option<String>,
    },
    /// A wall-clock time with no zone.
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
    /// A whole day (as an end: the last day, inclusive).
    AllDay {
        /// Year.
        year: i32,
        /// Month, 1 to 12.
        month: u32,
        /// Day of the month, 1 to 31.
        day: u32,
    },
}

/// What the card lets the user do, and what it says about the answer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InviteState {
    /// The event is cancelled.
    Cancelled,
    /// Details and "Add to Calendar" only: a published event, an
    /// invitation the user is not a guest of or that has no organizer
    /// address, or one in Junk or from a sender the provider did not
    /// vouch for.
    ReadOnly,
    /// The user can answer and has not.
    Unanswered,
    /// The user answered this version (or a newer one) of the invitation.
    Answered(InviteAnswer),
    /// The organizer changed the event after the user answered an older
    /// version; the old answer is given.
    Updated(InviteAnswer),
}

/// The reader's card for an invitation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InviteCard {
    /// The event's title; empty when it has none.
    pub title: String,
    /// When it starts.
    pub start: InviteTime,
    /// When it ends, when known.
    pub end: Option<InviteTime>,
    /// How it repeats: a phrase, or exactly "Repeats" for a rule the card
    /// does not describe; `None` when it does not repeat.
    pub repeat: Option<String>,
    /// Where.
    pub location: Option<String>,
    /// The organizer's name, else address; `None` without an organizer.
    pub organizer_name: Option<String>,
    /// The other guests (not the organizer, not the user), name else
    /// address, in the invitation's order.
    pub guest_names: Vec<String>,
    /// Whether the user is among the guests.
    pub you_are_guest: bool,
    /// What can be done.
    pub state: InviteState,
}

/// What answering did, for the undo bar.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InviteReply {
    /// The queued answer, for [`Core::undo_invite_answer`].
    pub outbox_id: OutboxId,
    /// The organizer's name, else address.
    pub organizer_name: String,
    /// The answer remembered before, for [`Core::undo_invite_answer`].
    pub previous: Option<StoredInviteAnswer>,
}

/// Everything worked out from a stored invitation that has a card.
struct Assessed {
    /// The iCalendar bytes.
    ics: Vec<u8>,
    /// The parsed event.
    invite: Invite,
    /// The account holding the message.
    account: AccountId,
    /// The user's address the invitation names, as stored.
    own: Option<SenderAddress>,
    /// The card.
    card: InviteCard,
}

/// The iTIP answer for a card's answer. Input: the answer. Returns it.
fn itip_answer(answer: InviteAnswer) -> Answer {
    match answer {
        InviteAnswer::Accepted => Answer::Accepted,
        InviteAnswer::Maybe => Answer::Tentative,
        InviteAnswer::Declined => Answer::Declined,
    }
}

/// The subject of an answer. Inputs: the answer and the event's title.
/// Returns e.g. "Accepted: Q1 planning".
fn answer_subject(answer: InviteAnswer, title: &str) -> String {
    let verb = match answer {
        InviteAnswer::Accepted => "Accepted",
        InviteAnswer::Maybe => "Tentative",
        InviteAnswer::Declined => "Declined",
    };
    format!("{verb}: {title}").trim_end().to_string()
}

/// The card's form of an event time. Input: the time. Returns it.
fn invite_time(time: &EventTime) -> InviteTime {
    match time {
        EventTime::Instant { utc_seconds, tzid } => {
            InviteTime::Instant { utc_seconds: *utc_seconds, tzid: tzid.clone() }
        }
        EventTime::Floating { year, month, day, hour, minute } => {
            InviteTime::Floating { year: *year, month: *month, day: *day, hour: *hour, minute: *minute }
        }
        EventTime::AllDay { year, month, day } => InviteTime::AllDay { year: *year, month: *month, day: *day },
    }
}

/// The card's form of a repeat rule. Input: the rule. Returns its phrase,
/// or "Repeats" for a rule with no phrase.
fn repeat_text(repeat: &Repeat) -> String {
    match repeat {
        Repeat::Phrase(phrase) => phrase.clone(),
        Repeat::Complex => "Repeats".to_string(),
    }
}

/// A person as the card names them. Input: the person. Returns the name,
/// else the address.
fn shown_name(person: &Person) -> String {
    person.name.clone().filter(|name| !name.trim().is_empty()).unwrap_or_else(|| person.email.clone())
}

/// The state an answerable invitation is in, from what was remembered.
///
/// Inputs: the remembered answer (if any) and the invitation's
/// `SEQUENCE`. Returns [`InviteState::Unanswered`] without an answer,
/// [`InviteState::Updated`] when the answer was to an older version, and
/// [`InviteState::Answered`] otherwise (also for an older copy of the
/// invitation than the one answered).
fn remembered_state(stored: Option<StoredInviteAnswer>, sequence: u32) -> InviteState {
    match stored {
        None => InviteState::Unanswered,
        Some(stored) if stored.sequence < sequence => InviteState::Updated(stored.answer),
        Some(stored) => InviteState::Answered(stored.answer),
    }
}

/// The key an invitation's answer is remembered by.
///
/// Inputs: the account and the event. Returns the key (the whole event
/// when it has no `RECURRENCE-ID`).
pub(crate) fn answer_key<'a>(account: AccountId, invite: &'a Invite) -> InviteKey<'a> {
    InviteKey { account, uid: &invite.uid, recurrence_id: invite.recurrence_id.as_deref().unwrap_or("") }
}

/// The parsed invitation of a raw message, of a method that can have a
/// card (request, cancellation, publication).
///
/// Input: the raw message. Returns the calendar bytes and the event, or
/// `None` when there is no readable calendar part or it is an answer, a
/// counter-proposal or another method.
pub(crate) fn card_invitation(raw: &[u8]) -> Option<(Vec<u8>, Invite)> {
    let ics = invitation_calendar(raw)?;
    let invite = parse_invite(&ics).ok()?;
    match invite.method {
        Method::Request | Method::Cancel | Method::Publish => Some((ics, invite)),
        Method::Reply | Method::Counter | Method::Other => None,
    }
}

impl Core {
    /// The reader's card for a meeting invitation.
    ///
    /// Input: the message. Reads the invitation's calendar part from the
    /// stored file. Returns `None` (the app shows the plain attachment)
    /// when there is no readable invitation, when it is an answer, a
    /// counter-proposal or another method, when the message has a copy in
    /// Sent or Drafts, when it comes from one of the user's addresses, or
    /// when it was opened from a file. Otherwise the card, whose state is, in order: cancelled
    /// (`METHOD:CANCEL` or `STATUS:CANCELLED`); read-only for a published
    /// event, when the user is not a guest (matched against the holding
    /// account's address and aliases, ignoring case), the organizer has no
    /// address, the message has a copy in Junk, or the provider did not
    /// vouch for the sender; cancelled or read-only again when a later
    /// message cancelled or changed the event ([`Core::overtaken`]); else
    /// unanswered, answered or updated by the
    /// answer remembered for the event. Returns a store error on failure.
    pub fn invite_card(&self, doc_id: DocId) -> Result<Option<InviteCard>> {
        Ok(self.assess_invite(doc_id)?.map(|assessed| assessed.card))
    }

    /// The calendar file of an invitation, for "Add to Calendar".
    ///
    /// Input: the message. Returns the iCalendar bytes exactly when
    /// [`Core::invite_card`] gives a card, `None` otherwise.
    pub fn invite_ics(&self, doc_id: DocId) -> Result<Option<Vec<u8>>> {
        Ok(self.assess_invite(doc_id)?.map(|assessed| assessed.ics))
    }

    /// Answer an invitation.
    ///
    /// Inputs: the message, the answer, the undo-send delay and the current
    /// time, Unix seconds. The card is worked out again from the stored
    /// message; unless it is unanswered, answered or updated this is
    /// [`CoreError::InviteNotAnswerable`] and nothing is sent. The answer
    /// is an iTIP `REPLY` built from the invitation (its `UID`,
    /// `SEQUENCE`, times and organizer, one `ATTENDEE`: the user's matched
    /// address exactly as the account stores it, with that address's
    /// display name; `DTSTAMP` now), sent from that address of the holding
    /// account to the organizer only, with the subject and plain text
    /// "Accepted: <title>" ("Tentative: …", "Declined: …") and the calendar
    /// as the last alternative of the body. It threads under the invitation
    /// and goes through the outbox with the undo-send delay, as any reply.
    /// In the same store transaction the answer is remembered for the event
    /// with the invitation's `SEQUENCE`, so on an error neither happened and
    /// answering again leaves one reply. Returns the outbox id, the
    /// organizer's name and the answer remembered before (for
    /// [`Core::undo_invite_answer`]).
    pub fn answer_invite(
        &self,
        doc_id: DocId,
        answer: InviteAnswer,
        undo_window: Duration,
        now: i64,
    ) -> Result<InviteReply> {
        let assessed = self.assess_invite(doc_id)?.ok_or(CoreError::InviteNotAnswerable)?;
        match assessed.card.state {
            InviteState::Unanswered | InviteState::Answered(_) | InviteState::Updated(_) => {}
            InviteState::Cancelled | InviteState::ReadOnly => return Err(CoreError::InviteNotAnswerable),
        }
        let own = assessed.own.as_ref().ok_or(CoreError::InviteNotAnswerable)?;
        let organizer = assessed.invite.organizer.as_ref().ok_or(CoreError::InviteNotAnswerable)?;
        let name = Some(own.display_name.as_str()).filter(|name| !name.trim().is_empty());
        let ics = build_reply(&assessed.ics, &own.email, name, itip_answer(answer), now)
            .map_err(|_| CoreError::InviteNotAnswerable)?;
        let subject = answer_subject(answer, &assessed.invite.summary);
        let draft = Draft {
            account: assessed.account,
            from: Some(own.email.clone()),
            to: vec![Address { name: organizer.name.clone(), email: Some(organizer.email.clone()) }],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: subject.clone(),
            markdown: subject,
            in_reply_to: Some(doc_id),
            forward_of: None,
            quoted: None,
            attachments: Vec::new(),
            adds_signature: None,
        };
        let calendar = OutgoingCalendar { method: REPLY_METHOD.to_string(), ics };
        let stored = StoredInviteAnswer { sequence: assessed.invite.sequence, answer, answered_at: now };
        let event = answer_key(assessed.account, &assessed.invite);
        let (outbox_id, previous) = self.send_invite_answer(&draft, undo_window, calendar, &event, &stored)?;
        Ok(InviteReply { outbox_id, organizer_name: shown_name(organizer), previous })
    }

    /// Take back an answer to an invitation (undo): cancel the queued reply
    /// and put back the answer remembered before it, in one store
    /// transaction.
    ///
    /// Inputs: the message, [`InviteReply::outbox_id`] and
    /// [`InviteReply::previous`] (`None` forgets the event's answer).
    /// Returns true when it was undone, false, with nothing changed, when
    /// the reply is being sent or was sent;
    /// [`CoreError::InviteNotAnswerable`] when the stored message holds no
    /// invitation, or a store error, with nothing changed.
    pub fn undo_invite_answer(
        &self,
        doc_id: DocId,
        reply: OutboxId,
        previous: Option<StoredInviteAnswer>,
    ) -> Result<bool> {
        let raw = self.store().raw_message(doc_id)?;
        let (_, invite) = card_invitation(&raw).ok_or(CoreError::InviteNotAnswerable)?;
        let account = self.store().message_account(doc_id)?;
        Ok(self.store().cancel_invite_answer(reply, &answer_key(account, &invite), previous.as_ref())?)
    }

    /// Put back the answer remembered for an invitation's event before an
    /// answer was given, after the queued answer was cancelled with
    /// [`Core::cancel_send`]. [`Core::undo_invite_answer`] does both at once.
    ///
    /// Inputs: the message and [`InviteReply::previous`]: `Some` is written
    /// back, `None` forgets the event's answer. Returns
    /// [`CoreError::InviteNotAnswerable`] when the stored message holds no
    /// invitation, or a store error.
    pub fn restore_invite_answer(&self, doc_id: DocId, previous: Option<StoredInviteAnswer>) -> Result<()> {
        let raw = self.store().raw_message(doc_id)?;
        let (_, invite) = card_invitation(&raw).ok_or(CoreError::InviteNotAnswerable)?;
        let account = self.store().message_account(doc_id)?;
        self.store().restore_invite_answer(&answer_key(account, &invite), previous.as_ref())?;
        Ok(())
    }

    /// The positions of the calendar files a card stands in for, among a
    /// message's regular attachments.
    ///
    /// Inputs: the message and its raw bytes. When the message has a card,
    /// these are its calendar files (`text/calendar`, `application/ics` or
    /// `.ics`) whose event has the card's `UID`, the body's calendar
    /// alternative among them when the parser lists it; otherwise none.
    /// Returns the positions in [`rimu_mime::attachment_data`]'s numbering,
    /// ascending.
    pub(crate) fn hidden_calendar_attachments(&self, doc_id: DocId, raw: &[u8]) -> Result<Vec<usize>> {
        let Some(assessed) = self.assess_invite(doc_id)? else {
            return Ok(Vec::new());
        };
        Ok(calendar_attachments(raw)
            .into_iter()
            .filter(|file| parse_invite(&file.data).is_ok_and(|event| event.uid == assessed.invite.uid))
            .map(|file| file.index)
            .collect())
    }

    /// Work out a stored invitation's card and what answering needs.
    ///
    /// Input: the message. Returns `None` in the cases
    /// [`Core::invite_card`] lists and for a message opened from a file
    /// (it belongs to no account, so nothing can answer it), the
    /// assessment otherwise.
    fn assess_invite(&self, doc_id: DocId) -> Result<Option<Assessed>> {
        if is_file_id(doc_id) {
            return Ok(None);
        }
        let raw = self.store().raw_message(doc_id)?;
        let Some((ics, invite)) = card_invitation(&raw) else {
            return Ok(None);
        };
        let Some(parsed) = parse_message(&raw, &no_extract) else {
            return Ok(None);
        };
        let mut junk = false;
        for (_, role) in self.store().mailboxes_of(doc_id)? {
            match copy_kind(role) {
                CopyKind::Own => return Ok(None),
                CopyKind::Junk => junk = true,
                CopyKind::Received => {}
            }
        }
        let sender = sender_of(&parsed);
        // Whether it is the user's own mail is asked about the address
        // as written: the user's `Rémi@` is not the mailbox `rémi@`.
        if let Some(written) = parsed.from.iter().find_map(|address| address.email.as_deref()) {
            if self.is_own_address(written)? {
                return Ok(None);
            }
        }
        let account = self.store().message_account(doc_id)?;
        let addresses = self.store().sender_addresses(account)?;
        let own_emails: Vec<&str> = addresses.iter().map(|address| address.email.as_str()).collect();
        let attendee = attendee_match(&invite, &own_emails);
        let own = attendee.and_then(|attendee| {
            addresses.iter().find(|address| address.email.trim().to_lowercase() == attendee.person.email).cloned()
        });
        let organizer = invite.organizer.as_ref().filter(|person| !person.email.trim().is_empty());
        let state = if invite.cancelled {
            InviteState::Cancelled
        } else {
            let verified = match (&sender, parsed.from.len()) {
                (Some(sender), 1) => {
                    let host = self.store().account(account)?.imap.map(|(host, _)| host);
                    sender_verified(&raw, host.as_deref(), sender)
                }
                (Some(_), _) | (None, _) => false,
            };
            let read_only = match invite.method {
                Method::Publish => true,
                Method::Request | Method::Cancel | Method::Reply | Method::Counter | Method::Other => {
                    own.is_none() || organizer.is_none() || junk || !verified
                }
            };
            if read_only {
                InviteState::ReadOnly
            } else if let Some(overtaken) = self.overtaken(account, &invite, sender.as_deref().unwrap_or_default())? {
                overtaken
            } else {
                remembered_state(self.store().invite_answer(&answer_key(account, &invite))?, invite.sequence)
            }
        };
        let own_lower: Vec<String> = own_emails.iter().map(|email| email.trim().to_lowercase()).collect();
        let organizer_email = organizer.map(|person| person.email.as_str());
        let guest_names = invite
            .attendees
            .iter()
            .filter(|guest| Some(guest.person.email.as_str()) != organizer_email)
            .filter(|guest| !own_lower.contains(&guest.person.email))
            .map(|guest| shown_name(&guest.person))
            .collect();
        let card = InviteCard {
            title: invite.summary.clone(),
            start: invite_time(&invite.start),
            end: invite.end.as_ref().map(invite_time),
            repeat: invite.repeat.as_ref().map(repeat_text),
            location: invite.location.clone(),
            organizer_name: organizer.map(shown_name),
            guest_names,
            you_are_guest: own.is_some(),
            state,
        };
        Ok(Some(Assessed { ics, invite, account, own, card }))
    }
}

/// The message's first `From` address, trimmed and lower-cased.
///
/// Input: the parsed message. Returns `None` when it has no usable
/// address.
pub(crate) fn sender_of(parsed: &ParsedMessage) -> Option<String> {
    parsed
        .from
        .iter()
        .find_map(|address| address.email.as_deref())
        .map(|email| email.trim().to_lowercase())
        .filter(|email| !email.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every answer of the card.
    const ANSWERS: [InviteAnswer; 3] = [InviteAnswer::Accepted, InviteAnswer::Maybe, InviteAnswer::Declined];

    #[test]
    fn every_answer_has_an_itip_value_and_a_subject() {
        for answer in ANSWERS {
            let partstat = itip_answer(answer).partstat_value();
            let subject = answer_subject(answer, "Plan");
            assert!(subject.ends_with(": Plan"), "{subject}");
            assert!(!partstat.is_empty());
        }
        assert_eq!(answer_subject(InviteAnswer::Maybe, ""), "Tentative:");
    }

    #[test]
    fn a_complex_rule_reads_repeats() {
        assert_eq!(repeat_text(&Repeat::Complex), "Repeats");
        assert_eq!(repeat_text(&Repeat::Phrase("Repeats daily".into())), "Repeats daily");
    }

    #[test]
    fn the_remembered_answer_decides_the_state() {
        let stored = |sequence: u32| Some(StoredInviteAnswer { sequence, answer: InviteAnswer::Maybe, answered_at: 0 });
        assert_eq!(remembered_state(None, 3), InviteState::Unanswered);
        assert_eq!(remembered_state(stored(3), 3), InviteState::Answered(InviteAnswer::Maybe));
        assert_eq!(remembered_state(stored(2), 3), InviteState::Updated(InviteAnswer::Maybe));
        assert_eq!(remembered_state(stored(4), 3), InviteState::Answered(InviteAnswer::Maybe));
    }

    #[test]
    fn every_event_time_maps_to_the_card() {
        let times = [
            EventTime::Instant { utc_seconds: 5, tzid: Some("Europe/Berlin".into()) },
            EventTime::Floating { year: 2026, month: 12, day: 15, hour: 9, minute: 30 },
            EventTime::AllDay { year: 2026, month: 12, day: 15 },
        ];
        let mapped: Vec<InviteTime> = times.iter().map(invite_time).collect();
        assert_eq!(
            mapped,
            [
                InviteTime::Instant { utc_seconds: 5, tzid: Some("Europe/Berlin".into()) },
                InviteTime::Floating { year: 2026, month: 12, day: 15, hour: 9, minute: 30 },
                InviteTime::AllDay { year: 2026, month: 12, day: 15 },
            ]
        );
    }
}
