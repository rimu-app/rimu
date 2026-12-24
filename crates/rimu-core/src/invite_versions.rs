//! Which version of a meeting event is the newest one mailed.
//!
//! Every invitation, change and cancellation from a verified sender is
//! noted when it is stored (`rimu_store::InviteVersion`), so the card of an
//! older one can say that it is out of date. Only the sender of an
//! invitation, or its organizer, can put it out of date: anyone may write a
//! message that names the same event.

use rimu_calendar::Invite;
use rimu_mime::{no_extract, parse_message};
use rimu_model::ParsedMessage;
use rimu_store::{AccountId, InviteKey, InviteVersion, MessageFile};

use crate::error::Result;
use crate::invite::{answer_key, card_invitation, sender_of, InviteState};
use crate::sender_trust::sender_verified;
use crate::Core;

/// The setting that says the invitations stored before versions were noted
/// have been looked through.
const NOTED_SETTING: &str = "invite_versions_noted";

/// The version an invitation is.
///
/// Input: the parsed event. Returns its place in the order of versions.
fn version_of(invite: &Invite) -> InviteVersion {
    InviteVersion {
        sequence: invite.sequence,
        stamped_at: invite.dtstamp_utc_seconds.unwrap_or(0),
        cancelled: invite.cancelled,
    }
}

/// Whether a raw message may hold a calendar file, without parsing it.
///
/// Input: the raw message. Looks for the types and the file name ending
/// `rimu_mime::invitation_calendar` goes by, and for a `winmail.dat`, whose
/// files are not readable in the raw message; true may be wrong.
fn may_hold_calendar(raw: &[u8]) -> bool {
    let has = |mark: &[u8]| raw.windows(mark.len()).any(|bytes| bytes.eq_ignore_ascii_case(mark));
    has(b"text/calendar") || has(b"application/ics") || has(b".ics") || has(b"ms-tnef") || has(b"winmail.dat")
}

impl Core {
    /// Note the version of the event a stored message invites to, changes
    /// or cancels.
    ///
    /// Inputs: the message's account, its raw bytes and its parsed form.
    /// Nothing is noted for a message without a calendar file for the card,
    /// or from a sender the provider did not vouch for.
    pub(crate) fn note_invite_version(&self, account: AccountId, raw: &[u8], parsed: &ParsedMessage) -> Result<()> {
        if !may_hold_calendar(raw) {
            return Ok(());
        }
        let Some((_, invite)) = card_invitation(raw) else { return Ok(()) };
        let Some(sender) = sender_of(parsed).filter(|_| parsed.from.len() == 1) else { return Ok(()) };
        let host = self.store().account(account)?.imap.map(|(host, _)| host);
        if sender_verified(raw, host.as_deref(), &sender) {
            self.store().note_invite_version(&answer_key(account, &invite), &sender, version_of(&invite))?;
        }
        Ok(())
    }

    /// Note, once per store, the versions of the invitations already there.
    ///
    /// Called when the core is opened. A message that cannot be read is
    /// passed over.
    pub(crate) fn note_stored_invites(&self) -> Result<()> {
        if self.store().setting(NOTED_SETTING)?.is_some() {
            return Ok(());
        }
        for id in self.store().messages_with_calendars()? {
            let raw = match self.store().message_file(id)? {
                MessageFile::Read(raw) => raw,
                MessageFile::Purged | MessageFile::Unreadable => continue,
            };
            if let Some(parsed) = parse_message(&raw, &no_extract) {
                self.note_invite_version(self.store().message_account(id)?, &raw, &parsed)?;
            }
        }
        self.store().set_setting(NOTED_SETTING, "1")?;
        Ok(())
    }

    /// Whether an invitation was overtaken by a later message.
    ///
    /// Inputs: its account, the event and the address it came from. Returns
    /// [`InviteState::Cancelled`] when its sender or organizer has cancelled
    /// the event since (or the whole series, for one instance of it),
    /// [`InviteState::ReadOnly`] when they have sent a version with a higher
    /// `SEQUENCE`, and `None` when it is the newest one.
    pub(crate) fn overtaken(&self, account: AccountId, invite: &Invite, sender: &str) -> Result<Option<InviteState>> {
        let mut senders = vec![sender];
        senders.extend(invite.organizer.as_ref().map(|person| person.email.as_str()));
        let own = version_of(invite);
        let key = answer_key(account, invite);
        if let Some(newest) = self.store().newest_invite_version(&key, &senders)? {
            if newest.cancelled && (newest.sequence, newest.stamped_at) >= (own.sequence, own.stamped_at) {
                return Ok(Some(InviteState::Cancelled));
            }
            if newest.sequence > own.sequence {
                return Ok(Some(InviteState::ReadOnly));
            }
        }
        if invite.recurrence_id.is_some() {
            let series = InviteKey { recurrence_id: "", ..key };
            let newest = self.store().newest_invite_version(&series, &senders)?;
            if newest.is_some_and(|newest| newest.cancelled && newest.stamped_at >= own.stamped_at) {
                return Ok(Some(InviteState::Cancelled));
            }
        }
        Ok(None)
    }
}

#[cfg(test)]
mod tests {
    use super::may_hold_calendar;

    #[test]
    fn a_calendar_file_is_seen_without_parsing() {
        for raw in [
            "Content-Type: TEXT/Calendar; method=REQUEST",
            "application/ics",
            "name=\"Invite.ICS\"",
            "Content-Type: application/ms-tnef",
            "name=WinMail.dat",
        ] {
            assert!(may_hold_calendar(raw.as_bytes()), "{raw}");
        }
        assert!(!may_hold_calendar(b"Subject: Your calendar for topics"));
    }
}
