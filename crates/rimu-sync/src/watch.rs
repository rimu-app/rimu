//! Push: keep a connection in IMAP IDLE and sync a mailbox when it changes.

use std::time::Duration;

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{AccountId, Fenced, PassFence, Superseded};
use tokio::sync::Notify;

use crate::connect::ImapStream;
use crate::error::Result;
use crate::roles::classify;
use crate::sync::{account_removed, is_gmail, sync_mailbox, SyncProgress, SyncReport, Tracker, Visit};
use crate::timeout::{self, within};

/// How long one IDLE lasts before it is renewed. RFC 2177 asks for under 29
/// minutes; many NATs drop quiet connections sooner.
const IDLE_REFRESH: Duration = Duration::from_secs(9 * 60);

/// Watch one mailbox until told to stop.
///
/// Inputs: the core, the account, the mailbox's server name (normally
/// `INBOX`), an authenticated session, a callback invoked after every sync of
/// the mailbox, a check-now signal (`refresh.notify_one()` leaves IDLE and
/// syncs at once) and a stop signal (`stop.notify_one()` ends the watch). The
/// mailbox is synced once immediately and again whenever the server reports a
/// change, the IDLE is renewed or a check is asked for. A check asked for
/// while the mailbox is syncing runs right after that sync. Messages that vanish from the mailbox are
/// only unlinked here; a full [`crate::sync_account`] pass deletes them.
/// The watch is for the account that has this id when it starts (see
/// `watch_fenced`). Returns the session for reuse, or the first error.
pub async fn watch_mailbox<S: ImapStream>(
    core: &Core,
    account: AccountId,
    mailbox_name: &str,
    session: Session<S>,
    on_sync: impl FnMut(&SyncReport),
    refresh: &Notify,
    stop: &Notify,
) -> Result<Session<S>> {
    let fence = tokio::task::block_in_place(|| core.store().fence_account(account, None))?;
    watch_fenced(core, &fence, mailbox_name, session, on_sync, refresh, stop).await
}

/// [`watch_mailbox`] for the account of a fence.
///
/// Inputs: the fence taken on the account before the watch read anything
/// of it ([`rimu_store::Store::fence_account`]), then as [`watch_mailbox`].
/// Every sync is checked against it (see [`sync_mailbox`]), so the watch
/// writes nothing once the account was removed (its ids possibly given to a
/// new account) and ends with [`rimu_store::StoreError::NotFound`]; one
/// whose mailbox a full pass renumbered meanwhile leaves that sync to it
/// and syncs again on the next change. A mailbox the server refuses to open
/// ends the watch with that error. Returns as [`watch_mailbox`].
pub(crate) async fn watch_fenced<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    mailbox_name: &str,
    mut session: Session<S>,
    mut on_sync: impl FnMut(&SyncReport),
    refresh: &Notify,
    stop: &Notify,
) -> Result<Session<S>> {
    let role = classify(mailbox_name, &[]).role;
    let account = fence.account();
    let upserted = tokio::task::block_in_place(|| {
        core.store().fenced(fence, || core.store().upsert_mailbox(account, mailbox_name, role))
    })?;
    let mailbox = match upserted {
        Fenced::Done(mailbox) => mailbox,
        Fenced::Superseded(Superseded::AccountRemoved | Superseded::MailboxChanged) => return Err(account_removed()),
    };
    let gmail = is_gmail(&mut session).await?;
    let silent = |_: &SyncProgress| {};
    loop {
        let mut report = SyncReport { mailboxes: 1, ..Default::default() };
        let mut tracker = Tracker::new(&silent, 0, 0, true);
        match sync_mailbox(core, fence, mailbox, mailbox_name, gmail, &mut session, &mut report, &mut tracker).await? {
            Visit::Searched | Visit::Cut => {}
            // No mailbox is open to watch.
            Visit::Refused(e) => return Err(e),
        }
        on_sync(&report);

        let mut idle = session.idle();
        within("starting IDLE", timeout::COMMAND, idle.init()).await?;
        let stopped = {
            let (wait, interrupt) = idle.wait_with_timeout(IDLE_REFRESH);
            tokio::pin!(wait);
            tokio::select! {
                response = &mut wait => {
                    // New data, a timeout and an interrupt all lead to the same next step: sync again.
                    response?;
                    false
                }
                _ = refresh.notified() => {
                    // Asked to check now: end the IDLE and sync again. A
                    // connection that died quietly fails here and reconnects.
                    drop(interrupt);
                    wait.await?;
                    false
                }
                _ = stop.notified() => {
                    drop(interrupt);
                    wait.await?;
                    true
                }
            }
        };
        session = within("ending IDLE", timeout::COMMAND, idle.done()).await?;
        if stopped {
            return Ok(session);
        }
    }
}
