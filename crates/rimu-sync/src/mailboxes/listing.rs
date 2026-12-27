//! The server's folders as they are now, looked at before one of them
//! changes: the store knows them from the last sync, and their roles, the
//! hierarchy's separator and the folders themselves can be others by now.

use async_imap::Session;
use rimu_core::{Core, CoreError, FolderRefusal};
use rimu_store::{is_below, AccountId, ListedMailbox, Mailbox, StoreError};

use crate::connect::ImapStream;
use crate::error::Result;
use crate::roles::Listing;
use crate::sync::{list_mailboxes, listed_roles, listing_delimiter};
use crate::timeout::{self, within};

/// One folder of a LIST answer: its name and what the answer says about it.
pub(super) type Listed = (String, Listing);

/// Every folder of an account in the server's latest LIST answer.
pub(super) struct LiveFolders(Vec<Listed>);

impl LiveFolders {
    /// Ask the server for its folders (`LIST "" "*"`) and record them.
    ///
    /// Inputs: the core, the account, the session and the stored folders the
    /// change is about. Called with the account's folder guard held, before
    /// the change is worked out from the store. Every folder that holds mail
    /// is stored with the role a sync gives it ([`listed_roles`]) and its
    /// separator. One the change is about that is only a container by now, or
    /// not listed, gets its separator ([`Self::separator`]) and keeps its
    /// role, unless the server gives the container another. Other stored
    /// folders the server does not list stay as they are for the next sync.
    /// Returns the server's folders.
    pub(super) async fn refresh<S: ImapStream>(
        core: &Core,
        account: AccountId,
        session: &mut Session<S>,
        about: &[&Mailbox],
    ) -> Result<Self> {
        let live = Self(within("listing mailboxes", timeout::COMMAND, list_mailboxes(session)).await?);
        let mut listed: Vec<ListedMailbox<'_>> = listed_roles(&live.0)
            .into_iter()
            .zip(live.0.iter().filter(|(_, listing)| listing.selectable))
            .map(|((name, role), (_, listing))| ListedMailbox { name, role, delimiter: listing.delimiter })
            .collect();
        for folder in about {
            let listing = live.listing(&folder.name);
            if !listing.is_some_and(|listing| listing.selectable) {
                let role = listing.and_then(|listing| listing.role).or(folder.role);
                listed.push(ListedMailbox { name: &folder.name, role, delimiter: live.separator(&folder.name) });
            }
        }
        tokio::task::block_in_place(|| core.store().record_listing(account, &listed))?;
        Ok(live)
    }

    /// What the server says about a folder.
    ///
    /// Input: its server name. Returns `None` when it is not listed.
    fn listing(&self, folder: &str) -> Option<Listing> {
        self.0.iter().find(|(name, _)| name == folder).map(|(_, listing)| *listing)
    }

    /// Whether the server has a folder, if only as a container.
    ///
    /// Input: its server name.
    pub(super) fn has(&self, folder: &str) -> bool {
        self.listing(folder).is_some()
    }

    /// Refuse a change that needs a folder the server no longer has.
    ///
    /// Input: the stored folder. Returns [`StoreError::NotFound`], as after
    /// the sync that finds it gone.
    pub(super) fn require(&self, folder: &Mailbox) -> Result<()> {
        if !self.has(&folder.name) {
            return Err(StoreError::NotFound("mailbox").into());
        }
        Ok(())
    }

    /// The separator below a folder.
    ///
    /// Input: its server name. Returns the one it is listed with. For a
    /// folder that is not listed it is the one of a listed folder that is
    /// below it by its own separator, else the account's.
    fn separator(&self, folder: &str) -> Option<char> {
        if let Some(listing) = self.listing(folder) {
            return listing.delimiter;
        }
        let below = |(name, listing): &Listed| listing.delimiter.filter(|&own| is_below(name, folder, own));
        self.0.iter().find_map(below).or_else(|| listing_delimiter(&self.0))
    }

    /// A folder and those below it, as far as the server has them.
    ///
    /// Inputs: the folder's server name and the separator below it. A folder
    /// counts as below only when it is listed with that separator itself.
    /// Returns the listed ones, the folder itself only when it is.
    pub(super) fn tree(&self, folder: &str, separator: char) -> Vec<&Listed> {
        let is_in = |(name, listing): &&Listed| {
            name == folder || (listing.delimiter == Some(separator) && is_below(name, folder, separator))
        };
        self.0.iter().filter(is_in).collect()
    }

    /// Refuse a change of folders one of which is special by now.
    ///
    /// Input: the folders, of [`Self::tree`]. The roles a sync would give
    /// now count ([`listed_roles`]), whatever a sync pass with an older list
    /// wrote to the store meanwhile, and any role a container is marked with.
    /// Returns [`FolderRefusal::Protected`] when one of the folders has a role.
    pub(super) fn check_roles(&self, folders: &[&Listed]) -> Result<()> {
        let by_a_sync = listed_roles(&self.0);
        let is_special = |(name, listing): &&Listed| {
            listing.role.is_some() || by_a_sync.iter().any(|(special, role)| special == name && role.is_some())
        };
        if folders.iter().any(is_special) {
            return Err(CoreError::Folder(FolderRefusal::Protected).into());
        }
        Ok(())
    }
}
