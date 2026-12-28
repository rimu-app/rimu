//! The background thread that counts the people of stored mail.

use std::sync::Arc;
use std::time::Duration;

use rimu_core::Core;

/// Messages counted per step.
const STEP_MESSAGES: usize = 200;

/// The pause between two steps, so reading mail and syncing go first.
const STEP_PAUSE: Duration = Duration::from_millis(20);

/// Count the people of stored mail that is not in the address book yet, on a
/// background thread (see [`Core::count_people_step`]).
///
/// Input: the core. The thread ends when nothing is left, at once in a store
/// where everything is counted, or on the first error, which is logged; the
/// next launch goes on from there.
pub(crate) fn count_in_background(core: Arc<Core>) {
    let spawned = std::thread::Builder::new().name("rimu-people".to_string()).spawn(move || {
        if let Err(error) = count(&core) {
            tracing::warn!("counting the people of stored mail stopped: {error}");
        }
    });
    if let Err(error) = spawned {
        tracing::warn!("could not start counting the people of stored mail: {error}");
    }
}

/// Run the steps until nothing is left.
///
/// Input: the core. Returns the first error.
fn count(core: &Core) -> rimu_core::Result<()> {
    let mut after = 0;
    while let Some(last) = core.count_people_step(after, STEP_MESSAGES)? {
        after = last;
        std::thread::sleep(STEP_PAUSE);
    }
    Ok(())
}
