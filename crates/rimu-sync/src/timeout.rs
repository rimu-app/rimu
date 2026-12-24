//! Time limits for network steps.
//!
//! A mail server that stops answering must not hang a sync forever. Every
//! network step runs under one of these limits; when a limit passes the step
//! fails with [`SyncError::Timeout`] and the connection has to be dropped,
//! because a reply may still arrive later and confuse the next command.

use std::future::Future;
use std::time::Duration;

use crate::error::{Result, SyncError};

/// Limit for connecting, the TLS handshake and logging in.
pub(crate) const CONNECT: Duration = Duration::from_secs(30);
/// Limit for a command with a short reply (SELECT, STORE, MOVE, LIST, IDLE
/// start and end), and for an upload during which the connection takes
/// nothing (see [`crate::upload`]).
pub(crate) const COMMAND: Duration = Duration::from_secs(60);
/// Limit for a command whose reply grows with the mailbox or carries message
/// bodies (UID SEARCH, FETCH of flags, FETCH of one batch of messages), and
/// for the answer to an uploaded message.
pub(crate) const TRANSFER: Duration = Duration::from_secs(300);

/// Run a network step under a time limit.
///
/// Inputs: a short description of the step for the error message, the limit
/// and the future to run. Returns the step's result, or
/// [`SyncError::Timeout`] if the limit passes first.
pub(crate) async fn within<T, E, F>(what: &'static str, limit: Duration, step: F) -> Result<T>
where
    E: Into<SyncError>,
    F: Future<Output = std::result::Result<T, E>>,
{
    match tokio::time::timeout(limit, step).await {
        Ok(result) => result.map_err(Into::into),
        Err(_) => Err(SyncError::Timeout { what, seconds: limit.as_secs() }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn a_stalled_step_times_out_and_a_quick_one_passes() {
        let stalled = within("waiting forever", Duration::from_secs(5), std::future::pending::<Result<()>>()).await;
        assert!(matches!(stalled, Err(SyncError::Timeout { what: "waiting forever", seconds: 5 })), "{stalled:?}");
        let quick = within("answering", Duration::from_secs(5), async { Ok::<_, SyncError>(7) }).await;
        assert_eq!(quick.unwrap(), 7);
    }
}
