//! Keeping an inbox live: IDLE with reconnects.

use std::sync::Arc;
use std::time::Duration;

use rimu_core::Core;
use rimu_store::Account;
use tokio::sync::Notify;

use crate::connect::{connect_tls, login_with, ImapServer};
use crate::credential::{with_credential, CredentialSource};
use crate::error::{Result, SyncError};
use crate::run::account_fence;
use crate::sync::SyncReport;
use crate::watch::watch_fenced;

/// First wait before reconnecting after a failure.
const FIRST_RETRY: Duration = Duration::from_secs(5);
/// Longest wait between reconnect attempts.
const MAX_RETRY: Duration = Duration::from_secs(300);

/// What the push loop tells its owner.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PushEvent {
    /// An attempt to connect starts: the loop's first, one after a wait, or
    /// one asked for. Sent before every attempt, so an owner showing a wait
    /// ("retrying in 5 s") knows when the wait is over.
    Connecting,
    /// A connection is up and the inbox is current again. Sent once per
    /// connection, before its first [`PushEvent::Synced`].
    Connected,
    /// The inbox was synced; the report says what changed.
    Synced(SyncReport),
    /// The connection failed; the loop will retry after the given wait.
    Disconnected {
        /// Why it failed.
        error: String,
        /// Seconds until the next attempt.
        retry_in: u64,
    },
    /// The server refused the credentials; the loop has stopped.
    LoginFailed(String),
}

/// How the wait for a connection attempt to come up ended.
enum Early {
    /// The attempt ended before the connection was up, or right after.
    Ended(Result<()>),
    /// The connection is up: its first inbox sync is done.
    Connected,
    /// A check was asked for.
    CheckNow,
}

/// Watch an account's inbox until told to stop, reconnecting as needed.
///
/// Inputs: the core, the account (with its IMAP server), where to get its
/// credential (asked again on every reconnect), a
/// callback for events, a check-now signal (`refresh.notify_one()`) and a
/// stop signal (`stop.notify_one()`). Checking now cuts a wait before
/// reconnecting short (the attempt starts at once and the wait starts over
/// at 5 seconds), gives up an attempt that has not reached its first inbox
/// sync yet and starts a new one at once (a stalled attempt would otherwise
/// wait out its time limits; giving it up is not reported as a failure), and
/// makes a live connection sync the inbox again. Stopping also ends an
/// attempt that is still connecting. Every
/// attempt is announced with [`PushEvent::Connecting`] when it starts, and every
/// connection that gets as far as a first inbox sync is announced with
/// [`PushEvent::Connected`], so an owner showing "disconnected" knows when
/// that is over even if no mail changed. Connection
/// failures are retried with a growing wait (5 seconds doubling up to 5
/// minutes, reset after a successful sync); refused credentials end the loop,
/// since retrying cannot help (a refused OAuth access token is first replaced
/// by a fresh one, see [`with_credential`]). Returns when stopped or when login fails.
pub async fn push_inbox(
    core: Arc<Core>,
    account: Account,
    credentials: Arc<dyn CredentialSource>,
    on_event: impl Fn(PushEvent) + Send + Sync,
    refresh: Arc<Notify>,
    stop: Arc<Notify>,
) {
    let mut wait = FIRST_RETRY;
    loop {
        on_event(PushEvent::Connecting);
        let connected = std::sync::atomic::AtomicBool::new(false);
        // Signalled when this connection's first inbox sync is done.
        let came_up = Notify::new();
        let attempt = async {
            // Taken first, so a removed account whose id was given out again
            // is not watched under the new one.
            let fence = account_fence(&core, &account)?;
            let (host, port) =
                account.imap.clone().ok_or_else(|| SyncError::Protocol("no IMAP server configured".into()))?;
            let server = ImapServer { host, port };
            // A fresh credential for every connection: OAuth tokens expire.
            // One the server refuses is replaced and the login tried once more.
            let session = with_credential(credentials.as_ref(), |credential| {
                let server = &server;
                let account = &account;
                async move {
                    let stream = connect_tls(server).await?;
                    login_with(stream, account.login_name(), &credential).await
                }
            })
            .await?;
            let on_sync = |report: &SyncReport| {
                if !connected.swap(true, std::sync::atomic::Ordering::Relaxed) {
                    came_up.notify_one();
                    on_event(PushEvent::Connected);
                }
                on_event(PushEvent::Synced(report.clone()));
            };
            let session = watch_fenced(&core, &fence, "INBOX", session, on_sync, &refresh, &stop).await?;
            let mut session = session;
            // A failed LOGOUT loses nothing.
            let _ = session.logout().await;
            Result::Ok(())
        };
        // Until the connection is up nothing inside the attempt listens for
        // the signals, so they are heard here: an attempt that stalls (a
        // connection that died while the computer slept waits out limits of
        // up to five minutes) is given up when asked to check now or to stop.
        // Once it is up, `watch_mailbox` hears them and the attempt just runs.
        tokio::pin!(attempt);
        let early = tokio::select! {
            result = &mut attempt => Early::Ended(result),
            _ = came_up.notified() => Early::Connected,
            _ = refresh.notified() => Early::CheckNow,
            _ = stop.notified() => return,
        };
        let result = match early {
            Early::Ended(result) => result,
            Early::Connected => attempt.await,
            // The connection came up in the same instant: the request is for
            // the watch, so hand it back.
            Early::CheckNow if connected.load(std::sync::atomic::Ordering::Relaxed) => {
                refresh.notify_one();
                attempt.await
            }
            Early::CheckNow => {
                wait = FIRST_RETRY;
                continue;
            }
        };
        match result {
            // `watch_mailbox` only returns normally when it was stopped.
            Ok(()) => return,
            Err(SyncError::Login(reason)) => {
                on_event(PushEvent::LoginFailed(reason));
                return;
            }
            Err(e) => {
                if connected.load(std::sync::atomic::Ordering::Relaxed) {
                    wait = FIRST_RETRY;
                }
                on_event(PushEvent::Disconnected { error: e.to_string(), retry_in: wait.as_secs() });
                tokio::select! {
                    _ = tokio::time::sleep(wait) => wait = (wait * 2).min(MAX_RETRY),
                    // Asked to try now: the waits start over.
                    _ = refresh.notified() => wait = FIRST_RETRY,
                    _ = stop.notified() => return,
                }
            }
        }
    }
}
