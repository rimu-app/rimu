//! Taking messages from files that are still on this Mac instead of
//! downloading them, after the database was made anew.
//!
//! The server is asked for the size and the `Message-ID` of the messages
//! that may be among the kept files (see `kept_files.rs` in `rimu-store`),
//! which is a few hundred bytes for each instead of the whole message.

use std::collections::{HashMap, HashSet};

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{AccountId, Arrival, Fenced, Location, MailboxId, PassFence};

use crate::commands;
use crate::connect::ImapStream;
use crate::error::Result;
use crate::sync::{blocking, flags_of, mailbox_write, superseded, uid_set};
use crate::timeout::{self, within};

/// The mailbox being downloaded.
pub(crate) struct Place<'a> {
    /// The account.
    pub account: AccountId,
    /// The mailbox.
    pub mailbox: MailboxId,
    /// Its name, for the log.
    pub name: &'a str,
    /// The fence its writes are made under.
    pub fence: &'a PassFence,
    /// How its messages come to be stored.
    pub arrival: Arrival,
    /// Whether the server is Gmail, whose message ids are stored too.
    pub gmail: bool,
}

/// What was taken from kept files.
#[derive(Debug, Default)]
pub(crate) struct Taken {
    /// The UIDs that need not be downloaded.
    pub uids: HashSet<u32>,
    /// How many of them were new messages (not just another copy).
    pub new_messages: usize,
}

/// Store the messages of a batch whose files are still here.
///
/// Inputs: the core, the mailbox, the session with it selected, the UIDs of
/// the batch, the messages' sizes and the sizes of the kept files. Nothing
/// is asked when no size fits. A message is taken only when its size and its
/// `Message-ID` fit exactly one file. Returns what was taken, or `None` when
/// another pass renumbered or retired the mailbox meanwhile.
pub(crate) async fn take<S: ImapStream>(
    core: &Core,
    place: &Place<'_>,
    session: &mut Session<S>,
    uids: &[u32],
    sizes: &HashMap<u32, u64>,
    kept: &HashSet<u64>,
) -> Result<Option<Taken>> {
    let mut taken = Taken::default();
    let likely: Vec<u32> =
        uids.iter().copied().filter(|uid| sizes.get(uid).is_some_and(|size| kept.contains(size))).collect();
    if likely.is_empty() {
        return Ok(Some(taken));
    }
    let set = uid_set(&likely);
    let items = if place.gmail { "(UID FLAGS X-GM-MSGID ENVELOPE)" } else { "(UID FLAGS ENVELOPE)" };
    let asking = commands::uid_fetch(session, &set, items);
    // What a refusal leaves out is downloaded.
    let answer = within("looking for messages that are still here", timeout::TRANSFER, asking).await?;
    for fetch in &answer.fetches {
        let (Some(uid), Some(message_id)) = (fetch.uid, fetch.envelope_message_id()) else { continue };
        let Some(size) = sizes.get(&uid).filter(|_| likely.contains(&uid)) else { continue };
        let message_id = String::from_utf8_lossy(message_id);
        let Some(raw) = blocking(|| core.store().kept_message(place.account, *size, &message_id))? else { continue };
        let location =
            Location { mailbox: place.mailbox, uid, flags: flags_of(fetch), modseq: fetch.modseq };
        let ingest = || core.ingest_as(&location, &raw, place.arrival);
        let ingested = match blocking(|| core.store().fenced(place.fence, ingest)) {
            Ok(Fenced::Done(ingested)) => ingested,
            Ok(Fenced::Superseded(reason)) => return superseded(reason, place.name).map(|()| None),
            // Unlikely for a file that was stored once: let the download decide.
            Err(rimu_core::CoreError::NotAMessage) => continue,
            Err(error) => return Err(error.into()),
        };
        if let Some(gmail_id) = fetch.gmail_msg_id().copied() {
            let note = || core.store().set_gmail_id(ingested.doc_id, gmail_id);
            if mailbox_write(core, place.fence, place.name, note)?.is_none() {
                return Ok(None);
            }
        }
        taken.uids.insert(uid);
        taken.new_messages += usize::from(ingested.is_new);
    }
    Ok(Some(taken))
}
