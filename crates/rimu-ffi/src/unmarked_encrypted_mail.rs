//! The background thread that looks at mail stored by earlier versions, to
//! tell what may be shown of it.

use std::sync::Arc;
use std::time::Duration;

use rimu_core::{Core, EncryptionLook};

/// The pause between two steps, so reading mail and syncing go first.
const STEP_PAUSE: Duration = Duration::from_millis(20);

/// Look once at every stored message an earlier version may have left
/// without its mark, on a background thread (see
/// [`Core::look_through_stored_mail`]).
///
/// Input: the core. The thread ends when nothing is left, at once in a store
/// that was looked through, or on the first error, which is logged; the next
/// launch goes on from there, also with the messages that could not be read.
pub(crate) fn find_in_background(core: Arc<Core>) {
    let spawned = std::thread::Builder::new().name("rimu-encrypted".to_string()).spawn(move || {
        match core.look_through_stored_mail(STEP_PAUSE) {
            Ok(EncryptionLook { found: 0, unreadable: 0 }) => {}
            Ok(look) => tracing::info!(look.found, look.unreadable, "looked for unmarked encrypted messages"),
            Err(error) => tracing::warn!("looking for unmarked encrypted messages stopped: {error}"),
        }
    });
    if let Err(error) = spawned {
        tracing::warn!("could not start looking for unmarked encrypted messages: {error}");
    }
}

/// Wait until the withheld messages were looked at.
///
/// Input: the core. The background thread is at it after an upgrade; this
/// waits for it, so that the caller can have the lists read again once they
/// show everything they may. Nothing withheld, as nearly always, means no
/// wait. Returns how many messages are shown again, or the first error of the
/// store.
pub(crate) fn until_shown(core: &Core) -> rimu_core::Result<u64> {
    let before = core.store().withheld_messages(usize::MAX)?.len();
    if before == 0 {
        return Ok(0);
    }
    core.look_through_stored_mail(Duration::ZERO)?;
    Ok(before.saturating_sub(core.store().withheld_messages(usize::MAX)?.len()) as u64)
}

#[cfg(test)]
mod tests {
    use rimu_store::{Arrival, Flags, Location, MailboxRole, TextSource};

    use super::*;

    /// Every withheld message is looked at, over as many steps as it takes,
    /// and counted once as shown again.
    #[test]
    fn what_is_shown_again_is_counted() {
        const COUNT: u32 = 501;
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        assert_eq!(until_shown(&core).unwrap(), 0);
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let mailbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        for uid in 1..=COUNT {
            let raw = format!("Message-ID: <{uid}@x>\r\nSubject: Plain\r\n\r\nText\r\n");
            let parsed = rimu_model::ParsedMessage { message_id: format!("{uid}@x"), ..Default::default() };
            let at = Location { mailbox, uid, flags: Flags::default(), modseq: None };
            // As a row is after an upgrade: nobody knows where its text is from.
            core.store().ingest_known(&at, raw.as_bytes(), &parsed, TextSource::Inside, Arrival::Existing).unwrap();
        }
        assert_eq!(until_shown(&core).unwrap(), u64::from(COUNT));
        assert_eq!(until_shown(&core).unwrap(), 0);
        assert!(core.store().messages_to_look_at().unwrap().is_empty());
    }
}
