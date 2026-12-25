//! Accounts that hand no further message to their server.
//!
//! Removing an account lets the message that is being sent end, so that its
//! fate is known, but no other may follow it. The send loop asks
//! [`Core::sending_stopped`] before it claims each message.

use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard, PoisonError};

use rimu_store::AccountId;

use crate::Core;

/// How many callers stop each account's sending now.
#[derive(Debug, Default)]
pub(crate) struct SendingStops(Mutex<HashMap<AccountId, usize>>);

impl SendingStops {
    /// Lock the counts, also after a panic elsewhere. Returns the guard.
    fn counts(&self) -> MutexGuard<'_, HashMap<AccountId, usize>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// An account whose sending is stopped until this is dropped.
#[must_use]
pub struct SendingStop<'a> {
    /// Where it is counted.
    stops: &'a SendingStops,
    /// The account.
    account: AccountId,
}

impl Drop for SendingStop<'_> {
    /// Count it out; the account sends again once nobody stops it.
    fn drop(&mut self) {
        let mut counts = self.stops.counts();
        if let Some(count) = counts.get_mut(&self.account) {
            *count -= 1;
            if *count == 0 {
                counts.remove(&self.account);
            }
        }
    }
}

impl Core {
    /// Let no further message of an account be handed to the server.
    ///
    /// Input: the account. One that is being handed over goes on. Returns
    /// the stop, which holds until it is dropped.
    pub fn stop_sending(&self, account: AccountId) -> SendingStop<'_> {
        *self.sending_stops.counts().entry(account).or_default() += 1;
        SendingStop { stops: &self.sending_stops, account }
    }

    /// Whether an account's sending is stopped ([`Core::stop_sending`]).
    ///
    /// Input: the account. A send loop asks before it claims a message.
    pub fn sending_stopped(&self, account: AccountId) -> bool {
        self.sending_stops.counts().contains_key(&account)
    }
}
