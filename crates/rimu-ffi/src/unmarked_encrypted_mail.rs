//! The background thread that finds encrypted mail stored without its mark.

use std::sync::Arc;
use std::time::Duration;

use rimu_core::Core;

/// Messages looked at per step.
const STEP_MESSAGES: usize = 500;

/// The pause between two steps, so reading mail and syncing go first.
const STEP_PAUSE: Duration = Duration::from_millis(20);

/// Look once at every stored message an earlier version may have left
/// without its mark, on a background thread (see
/// [`Core::look_for_encrypted_mail`]).
///
/// Input: the core. The thread ends when nothing is left, at once in a store
/// that was looked through, or on the first error, which is logged; the next
/// launch goes on from there, also with the messages that could not be read.
pub(crate) fn find_in_background(core: Arc<Core>) {
    let spawned = std::thread::Builder::new().name("rimu-encrypted".to_string()).spawn(move || match find(&core) {
        Ok((0, 0)) => {}
        Ok((found, unreadable)) => tracing::info!(found, unreadable, "looked for unmarked encrypted messages"),
        Err(error) => tracing::warn!("looking for unmarked encrypted messages stopped: {error}"),
    });
    if let Err(error) = spawned {
        tracing::warn!("could not start looking for unmarked encrypted messages: {error}");
    }
}

/// Run the steps until every message was looked at.
///
/// Input: the core. Returns how many messages were found encrypted and how
/// many could not be read, or the first error.
fn find(core: &Core) -> rimu_core::Result<(usize, usize)> {
    let (mut after, mut found, mut unreadable) = (0, 0, 0);
    while let Some(step) = core.look_for_encrypted_mail(after, STEP_MESSAGES)? {
        after = step.last;
        found += step.found;
        unreadable += step.unreadable;
        if step.found > 0 {
            core.index_pending(step.found)?;
        }
        std::thread::sleep(STEP_PAUSE);
    }
    Ok((found, unreadable))
}

#[cfg(test)]
mod tests {
    use rimu_store::{Flags, Location, MailboxRole};

    use super::*;

    /// Every message is looked at once, over as many steps as it takes.
    #[test]
    fn every_message_is_looked_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        assert_eq!(find(&core).unwrap(), (0, 0));
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let mailbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        for uid in 1..=(STEP_MESSAGES as u32 + 1) {
            let raw = format!("Message-ID: <{uid}@x>\r\nSubject: Plain\r\n\r\nText\r\n");
            let parsed = rimu_model::ParsedMessage { message_id: format!("{uid}@x"), ..Default::default() };
            let at = Location { mailbox, uid, flags: Flags::default(), modseq: None };
            core.store().ingest(&at, raw.as_bytes(), &parsed).unwrap();
        }
        assert_eq!(core.store().encryption_unknown(0, 1000).unwrap().len(), STEP_MESSAGES + 1);
        assert_eq!(find(&core).unwrap(), (0, 0));
        assert!(core.store().encryption_unknown(0, 1000).unwrap().is_empty());
    }
}
