//! The background thread that corrects mail stored with garbled text.

use std::sync::Arc;
use std::time::Duration;

use rimu_core::Core;

/// Messages read again per step.
const STEP_MESSAGES: usize = 50;

/// The pause between two steps, so reading mail and syncing go first.
const STEP_PAUSE: Duration = Duration::from_millis(50);

/// Correct the stored text of mail once read in the wrong charset, on a
/// background thread (see [`Core::repair_garbled_text_step`]).
///
/// Input: the core. Corrected messages are put into the keyword index
/// again after each step; the app's own passes give them to the system's
/// search and embed them. The thread ends when nothing is left, at once in
/// a store that has no such mail, or on the first error, which is logged;
/// the next launch goes on from there.
pub(crate) fn repair_in_background(core: Arc<Core>) {
    let spawned = std::thread::Builder::new().name("rimu-charsets".to_string()).spawn(move || match repair(&core) {
        Ok(0) => {}
        Ok(corrected) => tracing::info!(corrected, "stored messages with garbled text corrected"),
        Err(error) => tracing::warn!("correcting garbled text stopped: {error}"),
    });
    if let Err(error) = spawned {
        tracing::warn!("could not start correcting garbled text: {error}");
    }
}

/// Run the steps of the repair until nothing is left.
///
/// Input: the core. Returns how many messages were corrected, or the first
/// error.
fn repair(core: &Core) -> rimu_core::Result<usize> {
    let mut corrected = 0;
    loop {
        let step = core.repair_garbled_text_step(STEP_MESSAGES)?;
        if step.checked == 0 {
            return Ok(corrected);
        }
        if step.corrected > 0 {
            corrected += step.corrected;
            core.index_pending(STEP_MESSAGES)?;
        }
        std::thread::sleep(STEP_PAUSE);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_store_without_such_mail_needs_one_look() {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        assert_eq!(repair(&core).unwrap(), 0);
    }
}
