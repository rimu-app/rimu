//! Replaying the offline action queue to the server.

use async_imap::imap_proto::rfc4315::UidSetMember;
use async_imap::imap_proto::{Response, ResponseCode, Status};
use async_imap::Session;
use futures_util::TryStreamExt;
use rimu_core::Core;
use rimu_store::{AccountId, Action, ActionKind, Flags, MailboxId};

use crate::connect::ImapStream;
use crate::error::{Result, SyncError};
use crate::timeout::{self, within};

/// What one replay of the queue did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct FlushReport {
    /// Actions the server accepted.
    pub applied: usize,
    /// Actions the server refused; their local change was rolled back.
    pub rejected: usize,
}

/// Outcome of sending one action.
enum Sent {
    /// Accepted; for a move or an added label, the destination copy if the
    /// server reported it (`COPYUID`).
    Applied(Option<CopiedUid>),
    /// Refused by the server with this explanation, or refused here
    /// because the copy's UID no longer names it on the server.
    Rejected(String),
    /// Not sent, for this reason, and left queued for a later flush.
    Held(&'static str),
}

/// The destination of a copy or move as `COPYUID` names it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct CopiedUid {
    /// The destination mailbox's UIDVALIDITY the UID belongs to.
    uidvalidity: u32,
    /// The copy's UID there.
    uid: u32,
}

/// Why an action on a renumbered mailbox is refused without being sent.
const RENUMBERED: &str = "the mailbox was renumbered on the server";

/// Why an action is held: its copy was stored by an earlier version of the
/// app during a first download that did not finish, without the UIDVALIDITY.
const NUMBERING_UNKNOWN: &str = "the mailbox's numbering is not known yet; it is checked by the next sync";

/// One lock per account for applying actions, so two passes that overlap
/// never apply the same queued action twice.
fn flush_lock(account: AccountId) -> std::sync::Arc<tokio::sync::Mutex<()>> {
    static LOCKS: std::sync::OnceLock<
        std::sync::Mutex<std::collections::HashMap<i64, std::sync::Arc<tokio::sync::Mutex<()>>>>,
    > = std::sync::OnceLock::new();
    let mut locks = LOCKS.get_or_init(Default::default).lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    locks.entry(account.0).or_default().clone()
}

/// Send every due action of an account to the server, oldest first.
///
/// Inputs: the core, the account, an authenticated session and the current
/// time in Unix seconds (actions inside their undo window are skipped). An
/// action the server refuses (`NO` or `BAD`) is rolled back locally, and so
/// is one whose mailbox the server renumbered (a new UIDVALIDITY) since its
/// copy was downloaded, without any command being sent for it. One whose
/// mailbox has no UIDVALIDITY stored stays queued, unsent (see [`send`]).
/// A destination UID from `COPYUID` is recorded only under the UIDVALIDITY
/// stored for that mailbox ([`uid_to_keep`]). A connection failure
/// leaves the action queued and ends the flush with that error.
/// The due actions are read after the account's flush lock is taken.
/// Returns how many actions were applied and rejected.
pub async fn flush_actions<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    now: i64,
) -> Result<FlushReport> {
    // One flush per account at a time: a sync round and a delivery pass may overlap.
    let lock = flush_lock(account);
    let _flushing = lock.lock().await;
    let mut report = FlushReport::default();
    let actions = blocking(|| core.store().due_actions(account, now))?;
    if actions.is_empty() {
        return Ok(report);
    }
    let capabilities = within("asking for capabilities", timeout::COMMAND, session.capabilities()).await?;
    let server = Server {
        can_move: capabilities.has_str("MOVE"),
        has_uidplus: capabilities.has_str("UIDPLUS"),
        is_gmail: capabilities.has_str("X-GM-EXT-1"),
    };
    let mut selected: Option<(MailboxId, Option<u32>)> = None;

    for action in actions {
        let started = std::time::Instant::now();
        let outcome =
            within("sending a queued action", timeout::COMMAND, send(core, &action, session, &mut selected, server))
                .await;
        tracing::debug!(action = action.id.0, kind = ?action.kind, elapsed = ?started.elapsed(), "action sent");
        match outcome {
            Ok(Sent::Applied(copied)) => {
                let new_uid = match copied {
                    Some(copied) => uid_to_keep(core, &action, copied)?,
                    None => None,
                };
                tracing::debug!(action = action.id.0, ?copied, ?new_uid, "action applied");
                blocking(|| core.store().complete_action(action.id, new_uid))?;
                report.applied += 1;
            }
            Ok(Sent::Rejected(reason)) => {
                tracing::warn!(action = action.id.0, reason, "server refused an action; rolling it back");
                blocking(|| core.store().reject_action(action.id))?;
                report.rejected += 1;
            }
            Ok(Sent::Held(reason)) => {
                tracing::info!(action = action.id.0, reason, "action not sent yet");
            }
            Err(e) => {
                blocking(|| core.store().retry_action_later(action.id, &e.to_string()))?;
                return Err(e);
            }
        }
    }
    Ok(report)
}

/// The destination UID of an applied copy or move to record, if it can be trusted.
///
/// Inputs: the core, the applied action and what `COPYUID` said. The UID is
/// kept only under the UIDVALIDITY stored for the destination, recorded now
/// when none was and the destination holds no copy with a server UID yet
/// ([`rimu_store::Store::begin_mailbox_generation`]). Otherwise (the server
/// renumbered the destination since it was downloaded, or its numbering is
/// unknown) the placeholder is dropped and the next sync of the destination
/// finds the copy. Returns the UID to record, or `None`.
fn uid_to_keep(core: &Core, action: &Action, copied: CopiedUid) -> Result<Option<u32>> {
    let dest = match action.kind {
        ActionKind::Move { dest } | ActionKind::AddLabel { label: dest } => dest,
        // Neither copies a message, so neither gets a `COPYUID`.
        ActionKind::SetFlags { .. } | ActionKind::RemoveLabel => return Ok(None),
    };
    let same = blocking(|| core.store().begin_mailbox_generation(dest, copied.uidvalidity, false))?;
    Ok(same.then_some(copied.uid))
}

/// What the server can do, as far as sending actions cares.
#[derive(Debug, Clone, Copy)]
struct Server {
    /// Has `MOVE` (RFC 6851).
    can_move: bool,
    /// Has `UIDPLUS` (RFC 4315): `UID EXPUNGE` and `COPYUID`.
    has_uidplus: bool,
    /// Is Gmail (`X-GM-EXT-1`), where mailboxes are labels.
    is_gmail: bool,
}

/// Send one action.
///
/// Inputs: the core, the action, the session, the mailbox currently selected
/// read-write with the UIDVALIDITY the server reported for it (updated
/// here), and what the server can do. Before any command for the action,
/// the UIDVALIDITY of the mailbox actually selected (for a removed Gmail
/// label, the one holding the other copy) is compared with the one stored
/// when its copies were downloaded: a different one means the stored UID
/// may now name another message, so the action is refused unsent. Sync
/// stores the UIDVALIDITY before the first copy of a download (also one
/// that does not finish), so the action is sent during an unfinished first
/// download when the server still has that numbering. None stored while the
/// server reports one means the copy was stored by an earlier version of
/// the app, which kept it only at the end of a download, during one that
/// did not finish: its numbering is unknown, so the action is held, unsent
/// and queued, until the next sync of the mailbox has checked the copies
/// and stored the UIDVALIDITY (or dropped them with their actions). A
/// server that reports none gives nothing to compare, and the action is sent.
/// Returns whether the server applied or refused it, or that it is held;
/// other errors mean the connection is unusable.
async fn send<S: ImapStream>(
    core: &Core,
    action: &Action,
    session: &mut Session<S>,
    selected: &mut Option<(MailboxId, Option<u32>)>,
    server: Server,
) -> Result<Sent> {
    // The copy the command is sent for: the one acted on, except that Gmail
    // takes a label off only through a copy in another mailbox (a mailbox's
    // own label is not among the labels of the messages seen in it, so a
    // STORE there answers OK and changes nothing).
    let (mailbox, uid) = match action.kind {
        ActionKind::SetFlags { .. } | ActionKind::Move { .. } | ActionKind::AddLabel { .. } => {
            (action.mailbox, action.uid)
        }
        ActionKind::RemoveLabel => {
            if !server.is_gmail {
                return Ok(Sent::Rejected("only Gmail has labels to remove".into()));
            }
            match blocking(|| core.store().copy_elsewhere(action.doc_id, action.mailbox))? {
                Some(copy) => copy,
                None => {
                    return Ok(Sent::Rejected("the message is in no other mailbox to reach its labels from".into()))
                }
            }
        }
    };
    let stored = blocking(|| core.store().mailbox(mailbox))?;
    let server_validity = match *selected {
        Some((open, validity)) if open == mailbox => validity,
        Some(_) | None => {
            *selected = None;
            let validity = match session.select(&stored.name).await {
                Ok(opened) => opened.uid_validity,
                Err(async_imap::error::Error::No(reason) | async_imap::error::Error::Bad(reason)) => {
                    return Ok(Sent::Rejected(reason))
                }
                // Everything else (network, protocol; the enum is
                // non-exhaustive) leaves the connection unusable, as in `refusal`.
                Err(e) => return Err(e.into()),
            };
            *selected = Some((mailbox, validity));
            validity
        }
    };
    match (stored.uidvalidity, server_validity) {
        (Some(downloaded_under), now) if now != Some(downloaded_under) => {
            return Ok(Sent::Rejected(RENUMBERED.into()));
        }
        (None, Some(_)) => return Ok(Sent::Held(NUMBERING_UNKNOWN)),
        (Some(_), _) | (None, None) => {}
    }
    match action.kind {
        ActionKind::SetFlags { add, remove } => {
            for (sign, flags) in [('+', add), ('-', remove)] {
                if flags == Flags::default() {
                    continue;
                }
                let query = format!("{sign}FLAGS.SILENT ({})", flag_names(flags));
                if let Some(reason) = refusal(store(session, uid, &query).await)? {
                    return Ok(Sent::Rejected(reason));
                }
            }
            Ok(Sent::Applied(None))
        }
        ActionKind::Move { dest } => {
            let dest_name = quote(&blocking(|| core.store().mailbox(dest))?.name);
            if server.can_move {
                return copy_command(session, format!("UID MOVE {uid} {dest_name}")).await;
            }
            // Without MOVE: copy, mark the original deleted, and expunge just
            // that message where UIDPLUS allows it.
            let copied = copy_command(session, format!("UID COPY {uid} {dest_name}")).await?;
            if let Sent::Applied(_) = copied {
                if let Some(reason) = refusal(store(session, uid, "+FLAGS.SILENT (\\Deleted)").await)? {
                    return Ok(Sent::Rejected(reason));
                }
                if server.has_uidplus {
                    let expunged = async { session.uid_expunge(uid.to_string()).await?.try_collect::<Vec<_>>().await };
                    if let Some(reason) = refusal(expunged.await.map(|_| ()))? {
                        return Ok(Sent::Rejected(reason));
                    }
                }
            }
            Ok(copied)
        }
        ActionKind::AddLabel { label } => {
            // On Gmail a copy into a label's mailbox gives the message that label.
            let label_name = quote(&blocking(|| core.store().mailbox(label))?.name);
            copy_command(session, format!("UID COPY {uid} {label_name}")).await
        }
        ActionKind::RemoveLabel => {
            // Taking the label off removes the message from the label's
            // mailbox and leaves its other labels (and All Mail) alone.
            // Marking the copy there deleted instead could delete the message
            // for good, depending on the account's settings.
            let name = blocking(|| core.store().mailbox(action.mailbox))?.name;
            let query = format!("-X-GM-LABELS ({})", gmail_label(&name));
            match refusal(store(session, uid, &query).await)? {
                Some(reason) => Ok(Sent::Rejected(reason)),
                None => Ok(Sent::Applied(None)),
            }
        }
    }
}

/// The `X-GM-LABELS` name of a Gmail mailbox.
///
/// Input: the mailbox name as the server lists it (modified UTF-7, which is
/// also how Gmail writes labels). Returns `\Inbox` for the inbox and the
/// quoted name for every other mailbox.
fn gmail_label(mailbox: &str) -> String {
    if mailbox.eq_ignore_ascii_case("INBOX") {
        "\\Inbox".to_string()
    } else {
        quote(mailbox)
    }
}

/// Run `UID STORE` and drain its responses.
///
/// Inputs: the session, the UID and the STORE query. Returns the IMAP result.
async fn store<S: ImapStream>(session: &mut Session<S>, uid: u32, query: &str) -> async_imap::error::Result<()> {
    session.uid_store(uid.to_string(), query).await?.try_collect::<Vec<_>>().await.map(|_| ())
}

/// Split an IMAP result into "refused by the server" and real failures.
///
/// Input: the result of a command. Returns `Ok(None)` on success,
/// `Ok(Some(reason))` when the server answered `NO` or `BAD`, and an error
/// for anything else (network, protocol).
fn refusal(result: async_imap::error::Result<()>) -> Result<Option<String>> {
    match result {
        Ok(()) => Ok(None),
        Err(async_imap::error::Error::No(reason) | async_imap::error::Error::Bad(reason)) => Ok(Some(reason)),
        Err(e) => Err(e.into()),
    }
}

/// Run `UID MOVE` or `UID COPY` and pick the new UID out of `COPYUID`.
///
/// Inputs: the session and the complete command text. async-imap's own
/// `uid_mv` discards the `COPYUID` response code, so the responses are read
/// here. Returns the outcome with the destination UID and the UIDVALIDITY it
/// belongs to when the server has UIDPLUS.
async fn copy_command<S: ImapStream>(session: &mut Session<S>, command: String) -> Result<Sent> {
    let tag = session.run_command(&command).await?;
    let mut new_uid = None;
    loop {
        let response = session
            .read_response()
            .await?
            .ok_or_else(|| SyncError::Protocol("connection closed while moving a message".into()))?;
        match response.parsed() {
            Response::Data { outcome, .. } => {
                new_uid = new_uid.or(copied_uid(outcome.code.as_ref()));
            }
            Response::Done { tag: done, status, outcome } if *done == tag => {
                new_uid = new_uid.or(copied_uid(outcome.code.as_ref()));
                let text = || outcome.information.as_deref().unwrap_or("no reason given").to_string();
                return match status {
                    Status::Ok => Ok(Sent::Applied(new_uid)),
                    Status::No | Status::Bad => Ok(Sent::Rejected(text())),
                    Status::PreAuth | Status::Bye => Err(SyncError::Protocol(format!("unexpected reply to {command}"))),
                };
            }
            // Untagged EXPUNGE, EXISTS, FETCH and the like that arrive
            // alongside are not about this command; `Response` is also a
            // non-exhaustive enum of imap-proto.
            _ => {}
        }
    }
}

/// The first destination UID of a `COPYUID` response code, with the
/// destination's UIDVALIDITY it names.
///
/// Input: the response code of a reply, if any. Returns both, or `None`
/// when the code is something else.
fn copied_uid(code: Option<&ResponseCode<'_>>) -> Option<CopiedUid> {
    match code {
        Some(ResponseCode::CopyUid(uidvalidity, _, dest)) => dest.first().map(|member| CopiedUid {
            uidvalidity: *uidvalidity,
            uid: match member {
                UidSetMember::Uid(uid) => *uid,
                UidSetMember::UidRange(range) => *range.start(),
            },
        }),
        // Every other response code (and none at all) carries no UID.
        Some(_) | None => None,
    }
}

/// IMAP names of the flags in a set, space separated.
///
/// Input: the flags. Returns e.g. `\Seen \Flagged`.
fn flag_names(flags: Flags) -> String {
    [
        (Flags::SEEN, "\\Seen"),
        (Flags::FLAGGED, "\\Flagged"),
        (Flags::ANSWERED, "\\Answered"),
        (Flags::DRAFT, "\\Draft"),
        (Flags::DELETED, "\\Deleted"),
    ]
    .into_iter()
    .filter(|(flag, _)| flags.contains(*flag))
    .map(|(_, name)| name)
    .collect::<Vec<_>>()
    .join(" ")
}

/// Quote a mailbox name for use in a command.
///
/// Input: the name. Returns it as an IMAP quoted string.
fn quote(name: &str) -> String {
    format!("\"{}\"", name.replace('\\', "\\\\").replace('"', "\\\""))
}

/// Run a blocking store call from async code (see `sync::blocking`).
fn blocking<T>(f: impl FnOnce() -> T) -> T {
    tokio::task::block_in_place(f)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flag_names_and_quoting() {
        assert_eq!(flag_names(Flags::SEEN.with(Flags::FLAGGED)), "\\Seen \\Flagged");
        assert_eq!(flag_names(Flags::DELETED), "\\Deleted");
        assert_eq!(quote("Work/\"Big\" deal"), "\"Work/\\\"Big\\\" deal\"");
    }

    #[test]
    fn copyuid_gives_the_first_destination_uid() {
        let code = ResponseCode::CopyUid(1, vec![UidSetMember::Uid(5)], vec![UidSetMember::UidRange(42..=43)]);
        assert_eq!(copied_uid(Some(&code)), Some(CopiedUid { uidvalidity: 1, uid: 42 }));
        assert_eq!(copied_uid(Some(&ResponseCode::ReadOnly)), None);
        assert_eq!(copied_uid(None), None);
    }
}
