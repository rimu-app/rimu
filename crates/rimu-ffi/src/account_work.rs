//! An account's network work that removing the account stops and waits for.
//!
//! A sync round, a delivery pass and the live connection each run as one
//! future per call. Each is counted while it runs ([`AccountWork::begin`])
//! and raced against the account's removal ([`AccountWork::unless_removed`]):
//! when the removal starts, the future is dropped at its next wait (a
//! network read or write; the store writes in between are synchronous, so
//! none is cut in half), and new work for the account is refused. Work that
//! is handing a message to the server is let go on until that is over, for a
//! limited time ([`AccountWork::unless_removed_or_sending`]), so that it is
//! known whether the message went out.
//! [`AccountWork::quiesce`] returns once nothing is left running, so the
//! account's rows are deleted with no writer of that account still going.

use std::collections::HashMap;
use std::future::Future;
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::Duration;

use tokio::sync::Notify;

use crate::error::RimuError;

/// How often a waiting removal looks whether the message is through.
const SENDING_CHECK: Duration = Duration::from_millis(20);

/// How long a removal waits for a message that is being handed to the server.
pub(crate) const SENDING_LIMIT: Duration = Duration::from_secs(10);

/// What runs and what is being removed, by account id.
#[derive(Default)]
struct Counts {
    /// Calls of each account running now.
    running: HashMap<i64, usize>,
    /// Removals of each account under way (more than one when a removal is
    /// asked for twice at once).
    removing: HashMap<i64, usize>,
}

/// The running work of every account, and the removals that stop it.
#[derive(Default)]
pub(crate) struct AccountWork {
    /// The counts, behind one lock so starting work and starting a removal
    /// are ordered.
    counts: Mutex<Counts>,
    /// Signalled whenever a call ends.
    ended: Condvar,
    /// Woken whenever a removal starts.
    removal_started: Notify,
}

/// A running call of an account; counted until it is dropped.
pub(crate) struct Running {
    /// The work it is counted in.
    work: Arc<AccountWork>,
    /// The account.
    account: i64,
}

/// A removal under way; the account's work is refused until it is dropped.
pub(crate) struct Removal {
    /// The work it stopped.
    work: Arc<AccountWork>,
    /// The account.
    account: i64,
}

impl AccountWork {
    /// Lock the counts, also after a panic elsewhere.
    ///
    /// Returns the guard.
    fn counts(&self) -> MutexGuard<'_, Counts> {
        self.counts.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Count a call of an account as running.
    ///
    /// Input: the account. Returns the guard that counts it until dropped,
    /// or a `NotFound` error while the account is being removed.
    pub(crate) fn begin(self: &Arc<Self>, account: i64) -> Result<Running, RimuError> {
        let mut counts = self.counts();
        if counts.removing.contains_key(&account) {
            return Err(being_removed());
        }
        *counts.running.entry(account).or_default() += 1;
        Ok(Running { work: Arc::clone(self), account })
    }

    /// Whether an account is being removed.
    ///
    /// Input: the account. Returns true while a removal is under way.
    pub(crate) fn is_removing(&self, account: i64) -> bool {
        self.counts().removing.contains_key(&account)
    }

    /// Wait until an account's removal starts (forever if it never does).
    ///
    /// Input: the account. Returns once a removal of it is under way.
    async fn removal_of(&self, account: i64) {
        loop {
            let mut started = std::pin::pin!(self.removal_started.notified());
            // Register before looking, so a removal that starts in between still wakes us.
            started.as_mut().enable();
            if self.is_removing(account) {
                return;
            }
            started.await;
        }
    }

    /// Run an account's work until it ends or the account's removal starts.
    ///
    /// Inputs: the account and the work. When the removal starts first, the
    /// work is dropped at its next wait. Returns the work's output, or
    /// `None` when it was stopped.
    pub(crate) async fn unless_removed<T>(&self, account: i64, work: impl Future<Output = T>) -> Option<T> {
        tokio::select! {
            output = work => Some(output),
            () = self.removal_of(account) => None,
        }
    }

    /// [`AccountWork::unless_removed`] for work that sends mail.
    ///
    /// Inputs: the account, the work, a function that says whether a message
    /// of the account is being handed to the server right now, and for how
    /// long at most a removal waits for that to end. No further message may
    /// be begun once the removal starts
    /// ([`rimu_core::Core::stop_sending`]). Returns as
    /// [`AccountWork::unless_removed`].
    pub(crate) async fn unless_removed_or_sending<T>(
        &self,
        account: i64,
        work: impl Future<Output = T>,
        is_sending: impl Fn() -> bool,
        limit: Duration,
    ) -> Option<T> {
        tokio::select! {
            output = work => Some(output),
            () = async {
                self.removal_of(account).await;
                let end = tokio::time::Instant::now() + limit;
                while is_sending() && tokio::time::Instant::now() < end {
                    tokio::time::sleep(SENDING_CHECK).await;
                }
            } => None,
        }
    }

    /// Start removing an account: refuse its new work, stop the running
    /// work and wait until it has ended.
    ///
    /// Input: the account. Blocks the calling thread (never call it on the
    /// network runtime). Returns the removal; the account's work is refused
    /// until it is dropped.
    pub(crate) fn quiesce(self: &Arc<Self>, account: i64) -> Removal {
        let mut counts = self.counts();
        *counts.removing.entry(account).or_default() += 1;
        self.removal_started.notify_waiters();
        while counts.running.get(&account).is_some_and(|running| *running > 0) {
            counts = self.ended.wait(counts).unwrap_or_else(|poisoned| poisoned.into_inner());
        }
        Removal { work: Arc::clone(self), account }
    }
}

impl Drop for Running {
    /// The call ended: count it out and wake a waiting removal.
    fn drop(&mut self) {
        let mut counts = self.work.counts();
        if let Some(running) = counts.running.get_mut(&self.account) {
            *running -= 1;
            if *running == 0 {
                counts.running.remove(&self.account);
            }
        }
        self.work.ended.notify_all();
    }
}

impl Drop for Removal {
    /// The removal ended (done or failed): the account may run work again,
    /// unless another removal of it is still under way.
    fn drop(&mut self) {
        let mut counts = self.work.counts();
        if let Some(removing) = counts.removing.get_mut(&self.account) {
            *removing -= 1;
            if *removing == 0 {
                counts.removing.remove(&self.account);
            }
        }
    }
}

/// The error for work of an account that is being removed.
///
/// Returns a `NotFound` error: the account is going away.
pub(crate) fn being_removed() -> RimuError {
    RimuError::NotFound { message: "the account is being removed".to_string() }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::Instant;

    /// A removal stops running work at its next wait, waits for it to end,
    /// refuses new work meanwhile and allows it again afterwards; other
    /// accounts are not touched.
    #[test]
    fn a_removal_stops_waits_for_and_refuses_the_accounts_work() {
        let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().unwrap();
        let work = Arc::new(AccountWork::default());
        let (running, other) = (work.begin(1).unwrap(), work.begin(2).unwrap());
        let stopped = {
            let work = Arc::clone(&work);
            runtime.spawn(async move {
                let _running = running;
                work.unless_removed(1, std::future::pending::<()>()).await
            })
        };
        let unaffected = {
            let work = Arc::clone(&work);
            runtime.spawn(async move {
                let _running = other;
                work.unless_removed(2, tokio::time::sleep(Duration::from_millis(200))).await
            })
        };
        // Returns only once the stopped work has counted itself out.
        let removal = work.quiesce(1);
        assert_eq!(runtime.block_on(stopped).unwrap(), None);
        assert!(matches!(work.begin(1), Err(RimuError::NotFound { .. })), "new work is refused");
        assert_eq!(runtime.block_on(unaffected).unwrap(), Some(()), "another account's work ran to its end");
        let again = work.quiesce(1);
        drop(removal);
        assert!(work.begin(1).is_err(), "still refused while the second removal is under way");
        drop(again);
        assert!(work.begin(1).is_ok(), "the account may work again once no removal is under way");
    }

    /// A removal lets a message that is being sent end, and then stops the
    /// work; one that takes too long is not waited for.
    #[test]
    fn a_removal_waits_for_the_message_being_sent() {
        for (sending, limit, ends) in [(100, 10_000, true), (60_000, 100, false)] {
            let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().unwrap();
            let work = Arc::new(AccountWork::default());
            let is_sending = Arc::new(AtomicBool::new(true));
            let running = work.begin(1).unwrap();
            let pass = {
                let (work, state) = (Arc::clone(&work), Arc::clone(&is_sending));
                runtime.spawn(async move {
                    let _running = running;
                    let sends = async {
                        tokio::time::sleep(Duration::from_millis(sending)).await;
                        state.store(false, Ordering::SeqCst);
                        std::future::pending::<()>().await;
                    };
                    let is_sending = || state.load(Ordering::SeqCst);
                    work.unless_removed_or_sending(1, sends, is_sending, Duration::from_millis(limit)).await
                })
            };
            let begun = Instant::now();
            drop(work.quiesce(1));
            assert_eq!(!is_sending.load(Ordering::SeqCst), ends);
            assert!(begun.elapsed() < Duration::from_secs(9), "{:?}", begun.elapsed());
            assert_eq!(runtime.block_on(pass).unwrap(), None, "the pass ends there");
        }
    }
}
