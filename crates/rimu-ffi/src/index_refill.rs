//! The background thread that indexes stored mail the keyword index lacks.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use rimu_core::Core;

/// Messages indexed per step.
const STEP_MESSAGES: usize = 100;

/// The pause between two steps, so new mail and syncing go first.
const STEP_PAUSE: Duration = Duration::from_millis(20);

/// Whether the index is being filled from stored mail.
///
/// A new version of the app can empty the index (see `Core::open`), and
/// indexing a large mailbox again takes minutes. While this thread does it,
/// a sync round and new mail wait only for the newest messages
/// ([`IndexRefill::index_waiting`]), not for the whole mailbox.
#[derive(Debug, Default)]
pub(crate) struct IndexRefill {
    /// Set from the start of the thread until nothing is left.
    running: AtomicBool,
}

impl IndexRefill {
    /// Index what is waiting, on a background thread.
    ///
    /// Input: the core. The thread ends when nothing is left, at once when
    /// the index is complete, or on the first error, which is logged; sync
    /// rounds then index the rest. Returns the state to share with them.
    pub(crate) fn start(core: Arc<Core>) -> Arc<Self> {
        let refill = Arc::new(Self { running: AtomicBool::new(true) });
        let state = Arc::clone(&refill);
        let spawned = std::thread::Builder::new().name("rimu-index".to_string()).spawn(move || {
            match fill(&core) {
                Ok(0) => {}
                Ok(indexed) => tracing::info!(indexed, "stored messages put into the search index"),
                Err(error) => tracing::warn!("indexing stored messages stopped: {error}"),
            }
            state.running.store(false, Ordering::SeqCst);
        });
        if let Err(error) = spawned {
            tracing::warn!("could not start indexing stored messages: {error}");
            refill.running.store(false, Ordering::SeqCst);
        }
        refill
    }

    /// Index waiting messages, the last stored first, for a caller that has
    /// just stored some.
    ///
    /// Inputs: the core, how many messages to take at once, and a check
    /// whether to stop early. Goes on until nothing is left, or, while the
    /// thread fills the index, for one batch. Returns how many messages were
    /// indexed, or the first error.
    pub(crate) fn index_waiting(
        &self,
        core: &Core,
        batch: usize,
        stop: &dyn Fn() -> bool,
    ) -> rimu_core::Result<usize> {
        let mut indexed = 0;
        while !stop() {
            let filling = self.running.load(Ordering::SeqCst);
            let taken = core.index_pending(batch)?;
            indexed += taken;
            if taken == 0 || filling {
                break;
            }
        }
        Ok(indexed)
    }
}

/// Index waiting messages in small steps until nothing is left.
///
/// Input: the core. Returns how many messages were indexed, or the first
/// error.
fn fill(core: &Core) -> rimu_core::Result<usize> {
    let mut indexed = 0;
    loop {
        let taken = core.index_pending(STEP_MESSAGES)?;
        if taken == 0 {
            return Ok(indexed);
        }
        indexed += taken;
        std::thread::sleep(STEP_PAUSE);
    }
}

#[cfg(test)]
mod tests {
    use rimu_store::{Flags, Location, MailboxRole};

    use super::*;

    /// A core in `dir` with `count` stored messages, none of them indexed.
    fn stored(dir: &std::path::Path, count: u32) -> Arc<Core> {
        let core = Core::open(dir).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        for uid in 1..=count {
            let raw = format!("Message-ID: <{uid}@x>\r\nFrom: a@example.com\r\nSubject: Parcel{uid}\r\n\r\nHello\r\n");
            let location = Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None };
            core.ingest(&location, raw.as_bytes()).unwrap();
        }
        Arc::new(core)
    }

    /// The thread indexes everything without a sync, then lets go.
    #[test]
    fn stored_mail_is_indexed_without_a_sync() {
        let dir = tempfile::tempdir().unwrap();
        let core = stored(dir.path(), 3);
        let refill = IndexRefill::start(Arc::clone(&core));
        for _ in 0..500 {
            if !refill.running.load(Ordering::SeqCst) {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(!refill.running.load(Ordering::SeqCst));
        assert_eq!(core.search("hello", 10, 0).unwrap().total, 3);
    }

    /// While the index is being filled, a round takes one batch and starts
    /// with the mail stored last; otherwise it takes everything.
    #[test]
    fn a_round_does_not_wait_for_the_whole_mailbox() {
        let dir = tempfile::tempdir().unwrap();
        let core = stored(dir.path(), 5);
        let refill = IndexRefill { running: AtomicBool::new(true) };
        assert_eq!(refill.index_waiting(&core, 2, &|| false).unwrap(), 2);
        assert_eq!(core.search("subject:parcel5", 10, 0).unwrap().total, 1);
        assert_eq!(core.search("subject:parcel1", 10, 0).unwrap().total, 0);

        refill.running.store(false, Ordering::SeqCst);
        assert_eq!(refill.index_waiting(&core, 2, &|| true).unwrap(), 0, "told to stop");
        assert_eq!(refill.index_waiting(&core, 2, &|| false).unwrap(), 3);
        assert_eq!(core.search("hello", 10, 0).unwrap().total, 5);
    }
}
