//! IMAP commands whose answer is read here, to the server's verdict.
//!
//! async-imap 0.12 ends the answer of `UID SEARCH`, `UID FETCH`, `UID STORE`,
//! `UID EXPUNGE` and `CAPABILITY` at the command's tagged line without
//! looking at it, and also when the connection closes between two lines, so
//! a refused or cut-off command reads as a complete one with less in it (no
//! UIDs, no messages). Its `append` reports a refusal that comes in place of
//! the continuation request, a closed connection and any other line in that
//! place alike as `Error::Append`, after which the connection's state is
//! unknown. The commands here send the command themselves and read every
//! response up to the tagged one: a NO is [`async_imap::error::Error::No`], a
//! BAD is `Bad`, and a connection that closes first is `ConnectionLost`.
//! Untagged responses that are not part of the answer (new mail, expunges in
//! the selected mailbox) are passed over, as the sync re-reads the mailbox
//! anyway. Callers keep their own time limits around these, except around
//! [`append`], whose steps have limits of their own.

use std::collections::HashSet;

use async_imap::error::Error as ImapError;
use async_imap::imap_proto::{AttributeValue, Capability, MailboxDatum, RequestId, Response, ResponseCode, Status};
use async_imap::types::Flag;
use async_imap::Session;
use tokio::io::AsyncWriteExt;

use crate::connect::ImapStream;
use crate::error::{Result, SyncError};
use crate::timeout::{self, within};
use crate::upload::Upload;

/// One FETCH response, with what the sync reads from it copied out.
///
/// The same accessors as async-imap's `Fetch`, which cannot be built
/// outside that crate.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Fetched {
    /// The message's UID, when the response carries it.
    pub(crate) uid: Option<u32>,
    /// `RFC822.SIZE`, when asked for.
    pub(crate) size: Option<u32>,
    /// The message's mod-sequence (CONDSTORE), when the server sent it.
    pub(crate) modseq: Option<u64>,
    /// The flags, when the response carries them.
    flags: Vec<Flag<'static>>,
    /// The whole message (`BODY[]` or `RFC822`), when asked for.
    body: Option<Vec<u8>>,
    /// Gmail's message id (`X-GM-MSGID`), when asked for.
    gmail_msg_id: Option<u64>,
    /// The raw `Message-ID` of the message's `ENVELOPE`, when the envelope
    /// was asked for and the message has one.
    envelope_message_id: Option<Vec<u8>>,
    /// When the server received the message (`INTERNALDATE`), in Unix
    /// seconds, when asked for.
    pub(crate) received: Option<i64>,
}

impl Fetched {
    /// Copy the parts the sync uses out of one FETCH response.
    ///
    /// Input: the response's attributes. Returns the copy; attributes the
    /// sync does not read are left out.
    fn from_attributes(attributes: &[AttributeValue<'_>]) -> Self {
        let mut fetched = Fetched::default();
        for attribute in attributes {
            match attribute {
                AttributeValue::Uid(uid) => fetched.uid = Some(*uid),
                AttributeValue::Rfc822Size(size) => fetched.size = Some(*size),
                AttributeValue::ModSeq(modseq) => fetched.modseq = Some(*modseq),
                AttributeValue::Flags(flags) => {
                    fetched.flags.extend(flags.iter().map(|flag| Flag::from(flag.to_string())));
                }
                AttributeValue::BodySection { section: None, data: Some(body), .. }
                | AttributeValue::Rfc822(Some(body)) => {
                    fetched.body.get_or_insert_with(|| body.to_vec());
                }
                AttributeValue::GmailMsgId(id) => fetched.gmail_msg_id = Some(*id),
                AttributeValue::InternalDate(date) => fetched.received = internal_date(date),
                AttributeValue::Envelope(envelope) => {
                    fetched.envelope_message_id = envelope.message_id.as_deref().map(<[u8]>::to_vec);
                }
                // Every other attribute (parts of a message, Gmail
                // labels and thread ids, ...) is not asked for by the sync;
                // `AttributeValue` is a non-exhaustive enum from imap-proto.
                _ => {}
            }
        }
        fetched
    }

    /// The flags the response carries.
    ///
    /// Returns them in the server's order; none when the response has none.
    pub(crate) fn flags(&self) -> impl Iterator<Item = &Flag<'static>> {
        self.flags.iter()
    }

    /// The whole message, when `BODY[]` (or `BODY.PEEK[]`) was asked for.
    ///
    /// Returns the bytes, or `None` when the response does not carry them.
    pub(crate) fn body(&self) -> Option<&[u8]> {
        self.body.as_deref()
    }

    /// Gmail's message id, when `X-GM-MSGID` was asked for.
    ///
    /// Returns the id, or `None` when the response does not carry it.
    pub(crate) fn gmail_msg_id(&self) -> Option<&u64> {
        self.gmail_msg_id.as_ref()
    }

    /// The `Message-ID` of the message's envelope, as the server sent it.
    ///
    /// Returns the raw bytes (angle brackets included), or `None` when
    /// `ENVELOPE` was not asked for or the message has no `Message-ID`.
    pub(crate) fn envelope_message_id(&self) -> Option<&[u8]> {
        self.envelope_message_id.as_deref()
    }
}

/// Read an `INTERNALDATE`, such as `17-Jul-1996 02:44:25 -0700`.
///
/// Input: the text between the quotes; the day may be padded with a space.
/// Returns Unix seconds, or `None` for any other form.
fn internal_date(text: &str) -> Option<i64> {
    const MONTHS: [&str; 12] = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
    let mut words = text.split_whitespace();
    let (date, time, zone) = (words.next()?, words.next()?, words.next()?);
    let mut date = date.split('-');
    let day: i64 = date.next()?.parse().ok().filter(|day| (1..=31).contains(day))?;
    let name = date.next()?.to_ascii_lowercase();
    let month = MONTHS.iter().position(|month| *month == name)? as i64 + 1;
    let year: i64 = date.next()?.parse().ok().filter(|year| (1970..10_000).contains(year))?;
    let mut time = time.split(':').map(|part| part.parse::<i64>().ok().filter(|part| (0..=60).contains(part)));
    let seconds = time.next()?? * 3_600 + time.next()?? * 60 + time.next()??;
    let offset: i64 = zone.parse().ok().filter(|offset: &i64| offset.abs() < 2_400)?;
    let offset = (offset / 100 * 60 + offset % 100) * 60;
    // Days since 1970 of a date in the Gregorian calendar, with the year
    // taken to begin in March so that a leap day is its last.
    let (year, month) = if month > 2 { (year, month - 3) } else { (year - 1, month + 9) };
    let days = year * 365 + year / 4 - year / 100 + year / 400 + (month * 153 + 2) / 5 + day - 1 - 719_468;
    Some(days * 86_400 + seconds - offset)
}

/// What a `UID FETCH` brought back.
#[derive(Debug, Default)]
pub(crate) struct FetchAnswer {
    /// Every FETCH response that arrived whole before the command's answer,
    /// those of other messages (a server's flag updates) included.
    pub(crate) fetches: Vec<Fetched>,
    /// The server's reason when it ended the command with NO or BAD instead
    /// of OK. The fetches then cover only part of what was asked for (Gmail
    /// and Exchange answer NO when one message cannot be read).
    pub(crate) refused: Option<String>,
}

impl FetchAnswer {
    /// Whether the server answered the whole request; logs a refusal.
    ///
    /// Inputs: the mailbox and a short description of what was fetched, for
    /// the log. Returns false when the command was refused.
    pub(crate) fn complete(&self, mailbox: &str, what: &str) -> bool {
        match &self.refused {
            None => true,
            Some(reason) => {
                tracing::warn!(mailbox, what, reason, "the server refused part of a FETCH; the cursor is kept");
                false
            }
        }
    }
}

/// Run `UID SEARCH` and return the UIDs it found.
///
/// Inputs: the session (a mailbox selected or examined) and the search
/// criteria, such as `ALL`. Returns the UIDs only once the server ended the
/// command with OK; a NO or BAD answer is `Error::No` or `Bad`, and a
/// connection that closes first is `ConnectionLost`, never an empty result.
pub(crate) async fn uid_search<S: ImapStream>(session: &mut Session<S>, query: &str) -> Result<HashSet<u32>> {
    let tag = session.run_command(format!("UID SEARCH {query}")).await?;
    let mut uids = HashSet::new();
    finish(session, &tag, |response| {
        if let Response::MailboxData(MailboxDatum::Search(found)) = response {
            uids.extend(found.iter().copied());
        }
    })
    .await?;
    Ok(uids)
}

/// Run `UID FETCH` and collect its responses.
///
/// Inputs: the session (a mailbox selected or examined), the UID set and the
/// items to fetch. The whole answer is held, as a batch of messages is
/// stored together. Returns the responses once the server ended the command;
/// a NO or BAD answer is returned as [`FetchAnswer::refused`] with the
/// responses that came before it (each of them whole), since the connection
/// is still usable. A connection that closes before the answer is the error
/// `ConnectionLost`, with nothing returned.
pub(crate) async fn uid_fetch<S: ImapStream>(session: &mut Session<S>, set: &str, items: &str) -> Result<FetchAnswer> {
    let tag = session.run_command(format!("UID FETCH {set} {items}")).await?;
    let mut fetches = Vec::new();
    let outcome = finish(session, &tag, |response| {
        if let Response::Fetch(_, attributes) = response {
            fetches.push(Fetched::from_attributes(attributes));
        }
    })
    .await;
    match refusal(outcome)? {
        Ok(()) => Ok(FetchAnswer { fetches, refused: None }),
        Err(reason) => Ok(FetchAnswer { fetches, refused: Some(reason) }),
    }
}

/// Run `CAPABILITY` and return the capabilities the server named.
///
/// Input: the session. Returns the named capabilities (`MOVE`, `UIDPLUS`,
/// `X-GM-EXT-1`, ...) in upper case, without `IMAP4rev1` and `AUTH=` ones,
/// only once the server ended the command with OK; a NO or BAD answer is
/// `Error::No` or `Bad`, and a connection that closes first is
/// `ConnectionLost`, never an empty set.
pub(crate) async fn capabilities<S: ImapStream>(session: &mut Session<S>) -> Result<HashSet<String>> {
    let tag = session.run_command("CAPABILITY").await?;
    let mut named = HashSet::new();
    finish(session, &tag, |response| {
        if let Response::Capabilities(capabilities) = response {
            for capability in capabilities {
                match capability {
                    Capability::Atom(atom) => {
                        named.insert(atom.to_ascii_uppercase());
                    }
                    Capability::Imap4rev1 | Capability::Auth(_) => {}
                }
            }
        }
    })
    .await?;
    Ok(named)
}

/// Run `APPEND`: put a message into a mailbox.
///
/// Inputs: the session, a short description of the step for the error
/// message of a time limit, the mailbox name as the server lists it, the
/// flags in IMAP syntax (such as `(\Seen)`) and the message. It keeps its own
/// time limits: [`timeout::COMMAND`] until the server asks for the message
/// and for an upload that stands still (one that moves takes as long as it
/// needs), [`timeout::TRANSFER`] for the answer after it. The message is sent
/// only after the server asks for it; a NO or BAD in place of that request
/// is `Error::No` or `Bad` and leaves the connection ready for the next
/// command, as does one after the message. Returns once the server ended the
/// command with OK, with the place of the message when the server said it
/// (UIDPLUS); a connection that closes first is `ConnectionLost`, and
/// a limit that passes `Timeout`.
pub(crate) async fn append<S: ImapStream>(
    session: &mut Session<S>,
    what: &'static str,
    mailbox: &str,
    flags: &str,
    message: &[u8],
) -> Result<Option<AppendedAt>> {
    let command = format!("APPEND {} {flags} {{{}}}", quote(mailbox)?, message.len());
    let tag = within(what, timeout::COMMAND, ask_to_append(session, command)).await?;
    let mut upload = Upload::new(session.get_mut(), timeout::COMMAND);
    let uploading = async {
        upload.write_all(message).await?;
        upload.write_all(b"\r\n").await?;
        upload.flush().await
    };
    uploading.await.map_err(|e| match e.kind() {
        std::io::ErrorKind::TimedOut => SyncError::Timeout { what, seconds: timeout::COMMAND.as_secs() },
        // `ErrorKind` is an open set: any other failure of the connection.
        _ => e.into(),
    })?;
    within(what, timeout::TRANSFER, finish_with_place(session, &tag, |_| {})).await
}

/// Where the server put an appended message (`APPENDUID`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct AppendedAt {
    /// The mailbox's UIDVALIDITY.
    pub(crate) uidvalidity: u32,
    /// The message's UID.
    pub(crate) uid: u32,
}

/// Send an `APPEND` command and read up to the server's request for the
/// message.
///
/// Inputs: the session and the command with the message's length. Returns
/// the command's tag once the server asked for the message, or an error as
/// [`append`].
async fn ask_to_append<S: ImapStream>(session: &mut Session<S>, command: String) -> Result<RequestId> {
    let tag = session.run_command(command).await?;
    loop {
        let Some(response) = session.read_response().await? else {
            return Err(ImapError::ConnectionLost.into());
        };
        match response.parsed() {
            Response::Continue(_) => return Ok(tag),
            Response::Done { tag: done, status, outcome } if *done == tag => {
                let said = outcome.information.as_deref().unwrap_or_default().to_string();
                return match status {
                    Status::No => Err(ImapError::No(said).into()),
                    Status::Bad => Err(ImapError::Bad(said).into()),
                    // The command cannot be complete without the message.
                    Status::Ok | Status::PreAuth | Status::Bye => {
                        Err(SyncError::Protocol(format!("APPEND answered {status:?} before the message was sent")))
                    }
                };
            }
            // Untagged responses (new mail in the selected mailbox, an alert)
            // may come before the request; `Response` is an open set from
            // imap-proto.
            _ => {}
        }
    }
}

/// Split a command's result into a refusal by the server and real failures.
///
/// Input: the result of a command. Returns `Ok(Ok(value))` on success and
/// `Ok(Err(reason))` when the server answered NO or BAD, which leaves the
/// connection usable. Everything else (the connection closed or broke, a
/// time limit passed, an answer that makes no sense, a local failure) is
/// returned as the error, since the connection cannot be trusted after it.
pub(crate) fn refusal<T>(result: Result<T>) -> Result<std::result::Result<T, String>> {
    match result {
        Ok(value) => Ok(Ok(value)),
        Err(SyncError::Imap(ImapError::No(reason) | ImapError::Bad(reason))) => Ok(Err(reason)),
        // `SyncError::Imap` with any other IMAP error is fatal too: a lost
        // connection, an unreadable reply, async-imap's `Append` (whose
        // connection state is unknown); that enum is non-exhaustive.
        Err(
            e @ (SyncError::Io(_)
            | SyncError::Tls(_)
            | SyncError::Connect { .. }
            | SyncError::Login(_)
            | SyncError::Imap(_)
            | SyncError::Timeout { .. }
            | SyncError::Smtp(_)
            | SyncError::Protocol(_)
            | SyncError::Core(_)),
        ) => Err(e),
    }
}

/// Send a command that names mailboxes (`CREATE`, `RENAME`, `DELETE`) and
/// read it to its tagged answer.
///
/// Inputs: the session, the command's name and the mailbox names it takes,
/// as the server lists them (each sent as a quoted string). Returns once the
/// server answered OK; a NO or BAD is `Error::No` or `Bad` with the answer's
/// text (a response code async-imap does not know, such as
/// `[ALREADYEXISTS]`, is part of it), a connection that closes first
/// `ConnectionLost`, and a name with a line break a protocol error.
pub(crate) async fn mailbox_command<S: ImapStream>(
    session: &mut Session<S>,
    command: &str,
    names: &[&str],
) -> Result<()> {
    let quoted = names.iter().map(|name| quote(name)).collect::<Result<Vec<String>>>()?;
    let tag = session.run_command(format!("{command} {}", quoted.join(" "))).await?;
    finish(session, &tag, |_| {}).await
}

/// Run `NOOP`, passing over everything the server still says before its
/// answer.
///
/// Input: the session. Returns once the server answered it with OK; a NO or
/// BAD is `Error::No` or `Bad`, and a connection that closes first
/// `ConnectionLost`.
pub(crate) async fn noop<S: ImapStream>(session: &mut Session<S>) -> Result<()> {
    let tag = session.run_command("NOOP").await?;
    finish(session, &tag, |_| {}).await
}

/// Read a command's responses up to its tagged answer.
///
/// Inputs: the session, the command's tag and what to do with every other
/// response. Returns once the server answered the command with OK; a NO or
/// BAD answer is `Error::No` or `Bad`, and a connection that closes first
/// is `ConnectionLost`.
async fn finish<S: ImapStream>(
    session: &mut Session<S>,
    tag: &RequestId,
    on_response: impl FnMut(&Response<'_>),
) -> Result<()> {
    finish_with_place(session, tag, on_response).await.map(|_| ())
}

/// [`finish`], with the place of an appended message.
///
/// Inputs: the same. Returns the place the answer gives (`APPENDUID`), or
/// `None` when it gives none.
async fn finish_with_place<S: ImapStream>(
    session: &mut Session<S>,
    tag: &RequestId,
    mut on_response: impl FnMut(&Response<'_>),
) -> Result<Option<AppendedAt>> {
    loop {
        let Some(response) = session.read_response().await? else {
            return Err(ImapError::ConnectionLost.into());
        };
        match response.parsed() {
            Response::Done { tag: done, status, outcome } if done == tag => {
                let said = outcome.information.as_deref().unwrap_or_default().to_string();
                return match status {
                    Status::Ok => Ok(match &outcome.code {
                        Some(ResponseCode::AppendUid(uidvalidity, uids)) => {
                            only_uid(uids).map(|uid| AppendedAt { uidvalidity: *uidvalidity, uid })
                        }
                        // Any other code says nothing about a place;
                        // `ResponseCode` is an open set from imap-proto.
                        Some(_) | None => None,
                    }),
                    Status::No => Err(ImapError::No(said).into()),
                    Status::Bad | Status::PreAuth | Status::Bye => Err(ImapError::Bad(said).into()),
                };
            }
            other => on_response(other),
        }
    }
}

/// The UID in the UID set of an `APPENDUID` for one message.
///
/// Input: imap-proto's parsed set, whose element type that crate does not
/// export, so that it can only be read through its `Debug` form
/// (`[Uid(7)]`). Returns the UID, or `None` for a set that is not one UID;
/// callers then find the message by a search.
fn only_uid(set: &impl std::fmt::Debug) -> Option<u32> {
    format!("{set:?}").strip_prefix("[Uid(")?.strip_suffix(")]")?.parse().ok()
}

/// Write a mailbox name as an IMAP quoted string.
///
/// Input: the name as the server lists it. Returns it in double quotes with
/// `\` and `"` escaped, or a protocol error for a name with a line break,
/// which a quoted string cannot carry.
fn quote(name: &str) -> Result<String> {
    if name.contains(['\r', '\n']) {
        return Err(SyncError::Protocol(format!("a line break in the mailbox name {name:?}")));
    }
    Ok(format!("\"{}\"", name.replace('\\', "\\\\").replace('"', "\\\"")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn arrival_times_are_read() {
        assert_eq!(internal_date("17-Jul-1996 02:44:25 -0700"), Some(837_596_665));
        assert_eq!(internal_date(" 3-Mar-2026 09:30:00 +0100"), Some(1_772_526_600));
        assert_eq!(internal_date("29-Feb-2024 23:59:59 +0530"), Some(1_709_231_399));
        for odd in ["", "17-Jul-1996", "x-Jul-1996 02:44:25 -0700", "17-Foo-1996 02:44:25 -0700"] {
            assert_eq!(internal_date(odd), None, "{odd}");
        }
    }
    use std::time::Duration;
    use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader, DuplexStream};

    #[test]
    fn a_refusal_is_told_apart_from_a_failure() {
        assert_eq!(refusal(Ok::<_, SyncError>(3)).unwrap(), Ok(3));
        for refused in [ImapError::No("full".into()), ImapError::Bad("full".into())] {
            assert_eq!(refusal::<()>(Err(refused.into())).unwrap(), Err("full".to_string()));
        }
        for fatal in [
            SyncError::Imap(ImapError::ConnectionLost),
            SyncError::Imap(ImapError::Append),
            SyncError::Timeout { what: "fetching", seconds: 1 },
            SyncError::Protocol("odd".into()),
        ] {
            assert!(refusal::<()>(Err(fatal)).is_err());
        }
    }

    #[test]
    fn a_mailbox_name_is_quoted() {
        assert_eq!(quote("Sent Items").unwrap(), "\"Sent Items\"");
        assert_eq!(quote("a\"b\\c").unwrap(), "\"a\\\"b\\\\c\"");
        assert!(quote("bad\r\nLOGOUT").is_err());
    }

    /// A session with a server that asks for an appended message, takes it
    /// 1 KB at a time and then answers.
    ///
    /// Inputs: how long the server waits before each KB, how many bytes it
    /// takes before it stops reading for good, and how long it waits before
    /// its answer. Returns the session, not logged in.
    async fn appending(pace: Duration, takes: usize, answers_after: Duration) -> Session<DuplexStream> {
        let (near, far) = tokio::io::duplex(1024);
        tokio::spawn(async move {
            let (read, mut write) = tokio::io::split(far);
            let mut lines = BufReader::with_capacity(1024, read);
            let mut line = String::new();
            lines.read_line(&mut line).await.unwrap();
            write.write_all(b"A0001 OK logged in\r\n").await.unwrap();
            line.clear();
            lines.read_line(&mut line).await.unwrap();
            let tag = line.split(' ').next().unwrap().to_string();
            let length: usize = line.trim_end().trim_end_matches('}').rsplit_once('{').unwrap().1.parse().unwrap();
            write.write_all(b"+ go ahead\r\n").await.unwrap();
            let (mut read, mut buffer) = (0, [0; 1024]);
            while read < length + 2 {
                if read >= takes {
                    std::future::pending::<()>().await;
                }
                tokio::time::sleep(pace).await;
                read += lines.read(&mut buffer).await.unwrap();
            }
            tokio::time::sleep(answers_after).await;
            write.write_all(format!("{tag} OK [APPENDUID 9 41] done\r\n").as_bytes()).await.unwrap();
            std::future::pending::<()>().await;
        });
        async_imap::Client::new(near).login("me", "secret").await.map_err(|(e, _)| e).unwrap()
    }

    #[tokio::test(start_paused = true)]
    async fn an_append_may_take_long_but_not_stand_still() {
        let message = vec![b'a'; 20 * 1024];
        let pace = timeout::COMMAND - Duration::from_secs(5);
        let started = tokio::time::Instant::now();
        let mut slow = appending(pace, usize::MAX, timeout::COMMAND).await;
        let place = append(&mut slow, "uploading", "Drafts", "()", &message).await.unwrap();
        assert_eq!(place, Some(AppendedAt { uidvalidity: 9, uid: 41 }));
        assert!(started.elapsed() > timeout::TRANSFER * 3, "{:?}", started.elapsed());

        let started = tokio::time::Instant::now();
        let mut stalled = appending(Duration::ZERO, 5000, Duration::ZERO).await;
        let failed = append(&mut stalled, "uploading", "Drafts", "()", &message).await;
        assert!(matches!(failed, Err(SyncError::Timeout { what: "uploading", seconds: 60 })), "{failed:?}");
        assert!(started.elapsed() < timeout::COMMAND * 2, "{:?}", started.elapsed());
    }
}
