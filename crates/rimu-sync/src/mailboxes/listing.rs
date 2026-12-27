//! The server's folders as they are now, taken over before a folder changes:
//! the store knows them from the last sync, and their roles, the hierarchy's
//! separator and the folders themselves can be others by now.

use std::collections::HashMap;

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{AccountId, ListedMailbox};

use crate::connect::ImapStream;
use crate::error::Result;
use crate::roles::Listing;
use crate::sync::{list_mailboxes, listed_roles};
use crate::timeout::{self, within};

/// Ask the server for its folders (`LIST "" "*"`) and record them.
///
/// Inputs: the core, the account, the session and the server name of the
/// folder to change. Called with the change's turn and guard held, before the
/// change is worked out from the store. Every folder that holds mail is
/// stored with the role a sync gives it ([`listed_roles`]) and its
/// separator; the folder to change also when it is only a container by now.
/// Stored folders the server does not list stay for the next sync. Returns
/// the server's answer.
pub(super) async fn refresh_folders<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    folder: &str,
) -> Result<Vec<(String, Listing)>> {
    let names = within("listing mailboxes", timeout::COMMAND, list_mailboxes(session)).await?;
    let listings: HashMap<&str, &Listing> = names.iter().map(|(name, listing)| (name.as_str(), listing)).collect();
    let mut listed: Vec<ListedMailbox<'_>> = listed_roles(&names)
        .into_iter()
        .map(|(name, role)| ListedMailbox { name, role, delimiter: listings.get(name).and_then(|l| l.delimiter) })
        .collect();
    if let Some(container) = listings.get(folder).filter(|listing| !listing.selectable) {
        listed.push(ListedMailbox { name: folder, role: container.role, delimiter: container.delimiter });
    }
    tokio::task::block_in_place(|| core.store().record_listing(account, &listed))?;
    Ok(names)
}
