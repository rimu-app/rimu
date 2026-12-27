//! A tiny scripted IMAP server for tests.
//!
//! It understands exactly the commands the sync engine sends: LOGIN, LIST,
//! EXAMINE, SELECT, CAPABILITY, UID SEARCH (see [`matches_search`]), UID FETCH, UID STORE,
//! CREATE, RENAME, DELETE, UID MOVE, UID COPY (FETCH items: UID, FLAGS, RFC822.SIZE, INTERNALDATE, ENVELOPE
//! with only its Message-ID, X-GM-MSGID, BODY.PEEK[]), Gmail's UID STORE -X-GM-LABELS, UID EXPUNGE, STATUS, APPEND, IDLE, NOOP and LOGOUT. Mailbox contents live in a
//! shared [`Mailboxes`] map that tests change between sync passes; switches
//! on a mailbox make the server refuse a command or drop the connection, and
//! pauses hold an answer back while a test acts.

use std::collections::BTreeMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};

use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};

/// One message in a fake mailbox.
#[derive(Debug, Clone, Default)]
pub struct FakeMessage {
    /// Flags as IMAP text, e.g. `\Seen \Flagged`.
    pub flags: String,
    /// Raw message bytes.
    pub raw: Vec<u8>,
    /// Gmail's message id; when any message has one the server acts as Gmail.
    pub gmail_id: Option<u64>,
}

/// One fake mailbox.
#[derive(Debug, Clone, Default)]
pub struct FakeMailbox {
    /// LIST attributes as IMAP text, e.g. `\HasNoChildren \Trash`.
    pub attributes: String,
    /// UIDVALIDITY value.
    pub uidvalidity: u32,
    /// HIGHESTMODSEQ value, for servers with CONDSTORE; tests bump it by hand.
    pub highestmodseq: Option<u64>,
    /// Lowest UID an appended message gets; APPEND moves it on, so that the
    /// UID of a deleted message is not given again.
    pub next_uid: u32,
    /// Messages by UID.
    pub messages: BTreeMap<u32, FakeMessage>,
    /// When set, the connection drops once this many body downloads have
    /// been answered in this mailbox, to simulate an interrupted sync.
    pub drop_after_body_fetches: Option<usize>,
    /// When set, every body download is preceded by a flag update nobody
    /// asked for (`* 1 FETCH (FLAGS (\Seen))`, without UID or body), as
    /// Gmail sends when a message changes during a sync.
    pub unsolicited_flag_updates: bool,
    /// When set on any mailbox, LIST is answered NO.
    pub refuse_list: bool,
    /// When set, LIST sends the lines up to and including this mailbox's,
    /// then the connection drops.
    pub drop_list: bool,
    /// When set on any mailbox, LIST takes its list of names, then waits at
    /// this barrier twice before it answers: the test meets it once to know
    /// the names are taken and again to let the answer go.
    pub list_pause: Option<Arc<tokio::sync::Barrier>>,
    /// When set, SELECT of this mailbox waits at this barrier twice before
    /// it answers, as `list_pause` does.
    pub select_pause: Option<Arc<tokio::sync::Barrier>>,
    /// When set, a body download in this mailbox takes its answer from the
    /// mailbox as it is, then waits at this barrier twice before sending it:
    /// the test meets it once to know the answer is taken and again to let
    /// it go.
    pub body_fetch_pause: Option<Arc<tokio::sync::Barrier>>,
    /// When set, `UID SEARCH` in this mailbox is answered NO.
    pub refuse_search: bool,
    /// When set, the next `UID SEARCH` in this mailbox leaves this UID out, as
    /// on a connection that has not been told of the message yet.
    pub not_yet_found: Option<u32>,
    /// When set, a body download (`UID FETCH` of `BODY.PEEK[]`) in this
    /// mailbox is answered NO without any message; the connection stays.
    pub refuse_body_fetch: bool,
    /// When set, a body download in this mailbox sends the first message it
    /// asks for, then the connection drops before the command's answer.
    pub drop_during_body_fetch: bool,
    /// When set, SELECT of this mailbox is answered NO.
    pub refuse_select: bool,
    /// When set, the next SELECT of this mailbox is answered NO, for good.
    pub refuse_next_select: bool,
    /// The INTERNALDATE of every message here, in place of 3 March 2026.
    pub received: Option<&'static str>,
    /// When set, SELECT and STORE in this mailbox are answered NO because the
    /// server is busy.
    pub busy: bool,
    /// When set on any mailbox, the server has no UIDPLUS: it does not name
    /// the capability, refuses `UID EXPUNGE` and gives no `APPENDUID` and, for
    /// `UID COPY`, no `COPYUID`.
    pub no_uidplus: bool,
    /// When set, APPEND into this mailbox stores the message with a header
    /// of the server's own in front, as Exchange does.
    pub rewrites_appended: bool,
    /// When set, EXAMINE of this mailbox is given this tagged answer, such
    /// as `NO [NOPERM] no access`, and no mailbox is selected.
    pub refuse_examine: Option<&'static str>,
    /// When set, STATUS of this mailbox is answered NO.
    pub refuse_status: bool,
    /// When set, SELECT of this mailbox sends its message count, then the
    /// connection drops before the UIDVALIDITY and the command's answer.
    pub drop_during_select: bool,
    /// When set, a flag change (`UID STORE` of `FLAGS`) in this mailbox is
    /// answered NO and changes nothing; the connection stays.
    pub refuse_store: bool,
    /// When set, a flag change whose text starts with this (such as `-FLAGS`)
    /// is answered NO because the server is busy, and changes nothing.
    pub busy_for: Option<&'static str>,
    /// When set on any mailbox, the server does not have `MOVE`.
    pub no_move: bool,
    /// The same as `busy_for`, but refused for good.
    pub refuse_for: Option<&'static str>,
    /// When set, a `UID FETCH` of `ENVELOPE` in this mailbox (the check of
    /// stored copies) is answered NO without any message.
    pub refuse_envelope_fetch: bool,
    /// When set, APPEND into this mailbox is refused: [`AppendRefusal`] says
    /// whether before the server asks for the message or after it took it.
    pub refuse_append: Option<AppendRefusal>,
    /// When set on any mailbox, LIST gives this hierarchy delimiter for
    /// every mailbox, and RENAME and DELETE use it; `/` otherwise.
    pub delimiter: Option<char>,
    /// When set, EXAMINE of this mailbox waits at this barrier twice before
    /// it looks the mailbox up and answers, as `list_pause` does.
    pub examine_pause: Option<Arc<tokio::sync::Barrier>>,
    /// When set, the next EXAMINE of this mailbox is answered as it is then,
    /// but the answer waits at this barrier twice before it is sent; it
    /// happens once.
    pub examine_answer_pause: Option<Arc<tokio::sync::Barrier>>,
    /// When set, RENAME gives this mailbox (moved to its new name) this
    /// UIDVALIDITY, as servers that renumber a renamed mailbox do.
    pub uidvalidity_after_rename: Option<u32>,
    /// When set on any mailbox, RENAME is given this tagged answer, such as
    /// `NO [NOPERM] not allowed`, and changes nothing.
    pub refuse_rename: Option<&'static str>,
    /// When set on any mailbox, CREATE and RENAME treat names that differ
    /// only in letter case as the same name, as Gmail does with labels
    /// (ASCII and Unicode lowercase of the names as sent); a RENAME to a
    /// case variant of the mailbox's own name is allowed.
    pub case_insensitive_names: bool,
    /// The commands received that change messages here (`UID STORE`,
    /// `UID EXPUNGE`, `EXPUNGE`), as sent, in order.
    pub changes: Vec<String>,
    /// When set, the connection drops instead of carrying out a flag change
    /// (`UID STORE` of `FLAGS`) here once this many have been answered.
    pub drop_after_stores: Option<usize>,
    /// When set, `UID EXPUNGE` in this mailbox is answered NO and removes
    /// nothing.
    pub refuse_expunge: bool,
    /// When set, `UID EXPUNGE` in this mailbox is carried out, then the
    /// connection drops before the answer.
    pub drop_after_expunge: bool,
    /// When set, a command that changes messages while this mailbox is
    /// selected (`UID STORE`, `UID MOVE`, `UID COPY`) is carried out, or
    /// refused, then waits at this barrier twice before it is answered, as
    /// `list_pause` does.
    pub change_pause: Option<Arc<tokio::sync::Barrier>>,
    /// When set, such a command is carried out, then the connection drops
    /// before the answer.
    pub drop_after_change: bool,
    /// When set on any mailbox, the next `CREATE`, `RENAME` or `DELETE` is
    /// carried out, or refused, then waits at this barrier twice before it is
    /// answered, as `list_pause` does; it happens once.
    pub folder_pause: Option<Arc<tokio::sync::Barrier>>,
    /// When set, what goes wrong with the next command of a kind while this
    /// mailbox is selected; it happens once.
    pub fault: Option<Fault>,
    /// When set, `UID MOVE` out of this mailbox is given this tagged answer
    /// and moves nothing.
    pub refuse_move: Option<&'static str>,
    /// When set, `UID MOVE` and `UID COPY` out of this mailbox do not name the
    /// new copy.
    pub no_copyuid: bool,
    /// When set, these are the lines that answer `UID MOVE` and `UID COPY` out
    /// of this mailbox: untagged ones, and the tagged one last. `{v}` stands for
    /// the UIDVALIDITY of the new copy, `{new}` for its UID and `{uid}` for the
    /// original's.
    pub copy_answer: Option<&'static [&'static str]>,
    /// When set, `UID MOVE` and `UID COPY` of a UID that is not in this mailbox
    /// (any more) are answered OK, as the standard has it, instead of NO.
    pub absent_is_fine: bool,
    /// When set, SELECT of this mailbox names these PERMANENTFLAGS, as IMAP
    /// text, and a flag change with any other keyword is answered NO.
    pub permanent_flags: Option<&'static str>,
}

/// What goes wrong with one command.
#[derive(Debug, Clone)]
pub struct Fault {
    /// How the command starts, such as `UID COPY`.
    pub command: &'static str,
    /// What happens to it.
    pub kind: FaultKind,
    /// When set, the server waits at this barrier twice before that shows, as
    /// `list_pause` does.
    pub pause: Option<Arc<tokio::sync::Barrier>>,
}

/// The ways a command can go wrong.
// Every test program has this module, and few use all of them.
#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FaultKind {
    /// The connection drops and the command is not carried out.
    NotArrived,
    /// The command is carried out, then the connection drops.
    NoAnswer,
    /// It is answered NO for good and not carried out.
    Refused,
}

/// When the fake server refuses an APPEND.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AppendRefusal {
    /// A tagged NO in place of the continuation request: the message is never sent.
    BeforeContinuation,
    /// A tagged NO once the whole message has been sent.
    AfterBody,
}

/// Put a copied or moved message into a mailbox and name it.
///
/// Inputs: the mailbox it goes to, the message, the UID it had, whether the
/// server names copies, the answer given instead ([`FakeMailbox::copy_answer`]),
/// the command's name and the untagged lines so far, which are added to. A
/// Gmail message has a label once: the copy that is there is named then.
/// Returns the tagged answer.
fn put_copy(
    target: &mut FakeMailbox,
    message: FakeMessage,
    uid: u32,
    names_copies: bool,
    answer: Option<&[&str]>,
    command: &str,
    out: &mut Vec<u8>,
) -> String {
    let labelled = |m: &FakeMessage| m.gmail_id.is_some() && m.gmail_id == message.gmail_id;
    let there = target.messages.iter().find(|(_, m)| labelled(m)).map(|(uid, _)| *uid);
    let new = there.unwrap_or_else(|| target.messages.keys().next_back().map_or(1, |last| last + 1));
    target.messages.entry(new).or_insert(message);
    let uidvalidity = target.uidvalidity;
    let Some((tagged, untagged)) = answer.and_then(|lines| lines.split_last()) else {
        if names_copies {
            out.extend(format!("* OK [COPYUID {uidvalidity} {uid} {new}] done\r\n").as_bytes());
        }
        return format!("OK {command} done");
    };
    let fill = |line: &str| {
        let line = line.replace("{v}", &uidvalidity.to_string()).replace("{new}", &new.to_string());
        line.replace("{uid}", &uid.to_string())
    };
    for line in untagged {
        out.extend(format!("{}\r\n", fill(line)).as_bytes());
    }
    fill(tagged)
}

/// Wakes every idling connection, as a real server does when mail arrives.
pub static NEW_MAIL: tokio::sync::Notify = tokio::sync::Notify::const_new();

/// Shared server state: mailboxes by name.
pub type Mailboxes = Arc<Mutex<BTreeMap<String, FakeMailbox>>>;

/// Start the server on a free local port.
///
/// Inputs: the shared mailboxes and the password that LOGIN accepts. Returns
/// the address to connect to; the server runs until the test ends.
pub async fn start(mailboxes: Mailboxes, password: &'static str) -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((socket, _)) = listener.accept().await {
            tokio::spawn(serve(socket, mailboxes.clone(), password));
        }
    });
    addr
}

/// Whether a message matches the criteria of a `UID SEARCH`.
///
/// Inputs: the criteria (`ALL`, `UNDELETED`, `UID <set>`, `X-GM-MSGID <id>` and
/// `HEADER Message-ID "<id>"`, all of which must hold; a part of the header's
/// value is enough, as RFC 3501 has it), the message's UID and the message.
/// Returns true when it matches; panics on any other criterion.
fn matches_search(criteria: &str, uid: u32, message: &FakeMessage) -> bool {
    let mut words = criteria.split_whitespace();
    while let Some(word) = words.next() {
        let holds = match word.to_ascii_uppercase().as_str() {
            "ALL" => true,
            "UNDELETED" => !message.flags.contains("\\Deleted"),
            "UID" => in_set(words.next().unwrap(), uid),
            "X-GM-MSGID" => message.gmail_id == Some(words.next().unwrap().parse().unwrap()),
            "HEADER" => {
                assert!(words.next().unwrap().eq_ignore_ascii_case("Message-ID"));
                let wanted = words.next().unwrap().trim_matches('"').to_ascii_lowercase();
                message_id_of(&message.raw).is_some_and(|id| id.to_ascii_lowercase().contains(&wanted))
            }
            other => panic!("the fake server does not search by {other}"),
        };
        if !holds {
            return false;
        }
    }
    true
}

/// Serve one connection until LOGOUT or disconnect.
async fn serve(socket: TcpStream, mailboxes: Mailboxes, password: &'static str) {
    let (read, mut write) = socket.into_split();
    let mut lines = BufReader::new(read).lines();
    write.write_all(b"* OK fake IMAP ready\r\n").await.unwrap();
    let mut selected: Option<String> = None;
    while let Ok(Some(line)) = lines.next_line().await {
        let (tag, rest) = line.split_once(' ').unwrap_or((&line, ""));
        let upper = rest.to_ascii_uppercase();
        let mut out: Vec<u8> = Vec::new();
        if ["UID STORE ", "UID EXPUNGE ", "EXPUNGE"].iter().any(|command| upper.starts_with(command)) {
            let mut state = mailboxes.lock().unwrap();
            let mailbox = state.get_mut(selected.as_deref().unwrap_or("")).expect("a mailbox is selected");
            mailbox.changes.push(rest.to_string());
            if upper.starts_with("UID STORE ") && mailbox.drop_after_stores == Some(0) {
                return;
            }
        }
        let fault = {
            let mut state = mailboxes.lock().unwrap();
            let mailbox = selected.as_ref().and_then(|name| state.get_mut(name));
            mailbox.and_then(|m| m.fault.take_if(|fault| upper.starts_with(fault.command)))
        };
        if let Some(Fault { kind: kind @ (FaultKind::NotArrived | FaultKind::Refused), pause, .. }) = &fault {
            if let Some(pause) = pause {
                pause.wait().await;
                pause.wait().await;
            }
            if *kind == FaultKind::NotArrived {
                return;
            }
            write.write_all(format!("{tag} NO [CANNOT] not possible\r\n").as_bytes()).await.unwrap();
            continue;
        }
        let status = if upper.starts_with("AUTHENTICATE XOAUTH2") {
            // The client sends the base64 response on the next line; accept the token "good-token".
            write.write_all(b"+ \r\n").await.unwrap();
            let response = lines.next_line().await.unwrap().unwrap_or_default();
            // base64("user=me@example.com\x01auth=Bearer good-token\x01\x01")
            if response == "dXNlcj1tZUBleGFtcGxlLmNvbQFhdXRoPUJlYXJlciBnb29kLXRva2VuAQE=" {
                "OK authenticated".to_string()
            } else {
                "NO [AUTHENTICATIONFAILED] invalid token".to_string()
            }
        } else if upper.starts_with("LOGIN ") {
            if rest.ends_with(&format!("\"{password}\"")) {
                "OK logged in".to_string()
            } else {
                "NO [AUTHENTICATIONFAILED] invalid credentials".to_string()
            }
        } else if upper.starts_with("LIST ") {
            let (lines_out, refuse, drop, pause) = {
                let state = mailboxes.lock().unwrap();
                let delimiter = delimiter_of(&state);
                let lines_out: Vec<String> = state
                    .iter()
                    .map(|(name, mailbox)| format!("* LIST ({}) \"{delimiter}\" \"{name}\"\r\n", mailbox.attributes))
                    .collect();
                let refuse = state.values().any(|m| m.refuse_list);
                let drop = state.values().position(|m| m.drop_list);
                let pause = state.values().find_map(|m| m.list_pause.clone());
                (lines_out, refuse, drop, pause)
            };
            if let Some(pause) = pause {
                pause.wait().await;
                pause.wait().await;
            }
            if let Some(last) = drop {
                let _ = write.write_all(lines_out[..=last].concat().as_bytes()).await;
                return;
            }
            if refuse {
                "NO [UNAVAILABLE] listing failed".to_string()
            } else {
                for line in &lines_out {
                    out.extend(line.as_bytes());
                }
                "OK LIST done".to_string()
            }
        } else if upper.starts_with("APPEND ") {
            // APPEND "name" (\Seen) {len}
            let name = rest[7..].split('"').nth(1).unwrap().to_string();
            let flags = rest.split_once('(').and_then(|(_, r)| r.split_once(')')).map_or("", |(f, _)| f).to_string();
            let len: usize =
                rest.rsplit_once('{').unwrap().1.trim_end_matches('}').trim_end_matches('+').parse().unwrap();
            let refusal = mailboxes.lock().unwrap().get(&name).and_then(|m| m.refuse_append);
            if refusal == Some(AppendRefusal::BeforeContinuation) {
                // Refused at once: the client must not send the message.
                write.write_all(format!("{tag} NO [OVERQUOTA] mailbox is full\r\n").as_bytes()).await.unwrap();
                continue;
            }
            write.write_all(b"+ go ahead\r\n").await.unwrap();
            let mut raw = Vec::new();
            while raw.len() < len {
                let line = lines.next_line().await.unwrap().unwrap();
                raw.extend(line.as_bytes());
                raw.extend(b"\r\n");
            }
            if raw.len() == len {
                // The literal ended on a line break; the command's own CRLF follows.
                lines.next_line().await.unwrap();
            }
            raw.truncate(len);
            let mut state = mailboxes.lock().unwrap();
            match state.get_mut(&name) {
                Some(_) if refusal == Some(AppendRefusal::AfterBody) => "NO [OVERQUOTA] mailbox is full".to_string(),
                Some(mailbox) => {
                    let uid = mailbox.messages.keys().next_back().map_or(1, |last| last + 1).max(mailbox.next_uid);
                    mailbox.next_uid = uid + 1;
                    if mailbox.rewrites_appended {
                        raw.splice(0..0, *b"X-Server: 1\r\n");
                    }
                    let uidvalidity = mailbox.uidvalidity;
                    mailbox.messages.insert(uid, FakeMessage { flags, raw, gmail_id: None });
                    if state.values().any(|m| m.no_uidplus) {
                        "OK APPEND done".to_string()
                    } else {
                        format!("OK [APPENDUID {uidvalidity} {uid}] APPEND done")
                    }
                }
                None => "NO [TRYCREATE] no such mailbox".to_string(),
            }
        } else if upper == "CAPABILITY" {
            let gmail =
                mailboxes.lock().unwrap().values().any(|m| m.messages.values().any(|msg| msg.gmail_id.is_some()));
            let extra = if gmail { " X-GM-EXT-1" } else { "" };
            let uidplus = if mailboxes.lock().unwrap().values().any(|m| m.no_uidplus) { "" } else { " UIDPLUS" };
            let moves = if mailboxes.lock().unwrap().values().any(|m| m.no_move) { "" } else { " MOVE" };
            out.extend(format!("* CAPABILITY IMAP4rev1 IDLE{moves}{uidplus}{extra}\r\n").as_bytes());
            "OK CAPABILITY done".to_string()
        } else if upper.starts_with("UID STORE ") && upper.contains(" -X-GM-LABELS ") {
            // UID STORE <uid> -X-GM-LABELS ("Label"): Gmail only; the message
            // leaves the label's mailbox and stays everywhere else. As on
            // Gmail, a mailbox's own label is not among the labels of the
            // messages seen in it, so taking it off there changes nothing.
            let gmail =
                mailboxes.lock().unwrap().values().any(|m| m.messages.values().any(|msg| msg.gmail_id.is_some()));
            let mut parts = rest[10..].splitn(3, ' ');
            let uid = parts.next().unwrap().parse::<u32>().unwrap();
            let label = parts.nth(1).unwrap().trim_matches(|c| c == '(' || c == ')').trim_matches('"').to_string();
            let label = if label == "\\Inbox" { "INBOX".to_string() } else { label };
            let mut state = mailboxes.lock().unwrap();
            let gmail_id = state[selected.as_ref().unwrap()].messages.get(&uid).and_then(|m| m.gmail_id);
            let own = selected.as_deref() == Some(label.as_str());
            match (gmail, gmail_id, state.get_mut(&label)) {
                (false, _, _) => "BAD unknown data item X-GM-LABELS".to_string(),
                (true, Some(_), Some(_)) if own => "OK STORE done".to_string(),
                (true, Some(id), Some(mailbox)) => {
                    mailbox.messages.retain(|_, m| m.gmail_id != Some(id));
                    "OK STORE done".to_string()
                }
                (true, _, _) => "NO no such message or label".to_string(),
            }
        } else if upper.starts_with("CREATE ") {
            let name = rest[7..].trim().trim_matches('"').to_string();
            let mut state = mailboxes.lock().unwrap();
            let folded = folds_case(&state);
            let taken_in_other_case = folded && state.keys().any(|other| other.to_lowercase() == name.to_lowercase());
            match state.entry(name) {
                std::collections::btree_map::Entry::Vacant(_) if taken_in_other_case => {
                    "NO [ALREADYEXISTS] mailbox exists".to_string()
                }
                std::collections::btree_map::Entry::Occupied(_) => "NO [ALREADYEXISTS] mailbox exists".to_string(),
                std::collections::btree_map::Entry::Vacant(free) => {
                    free.insert(FakeMailbox { uidvalidity: 1, ..Default::default() });
                    "OK CREATE done".to_string()
                }
            }
        } else if upper.starts_with("RENAME ") {
            // RENAME "old" "new": the mailboxes below the old name move too.
            let names = quoted_names(&rest[7..]);
            let (from, to) = (names[0].clone(), names[1].clone());
            let mut state = mailboxes.lock().unwrap();
            let delimiter = delimiter_of(&state);
            if let Some(answer) = state.values().find_map(|m| m.refuse_rename) {
                answer.to_string()
            } else if from.eq_ignore_ascii_case("INBOX") {
                "NO [CANNOT] the inbox is not renamed here".to_string()
            } else if !state.contains_key(&from) {
                "NO [NONEXISTENT] no such mailbox".to_string()
            } else if state.contains_key(&to)
                || (folds_case(&state)
                    && state.keys().any(|other| {
                        other != &from
                            && !other.starts_with(&format!("{from}{delimiter}"))
                            && other.to_lowercase() == to.to_lowercase()
                    }))
            {
                "NO [ALREADYEXISTS] mailbox exists".to_string()
            } else {
                let prefix = format!("{from}{delimiter}");
                let moving: Vec<String> =
                    state.keys().filter(|name| **name == from || name.starts_with(&prefix)).cloned().collect();
                for name in moving {
                    let mut mailbox = state.remove(&name).unwrap();
                    if let Some(uidvalidity) = mailbox.uidvalidity_after_rename.take() {
                        mailbox.uidvalidity = uidvalidity;
                    }
                    state.insert(format!("{to}{}", &name[from.len()..]), mailbox);
                }
                "OK RENAME done".to_string()
            }
        } else if upper.starts_with("DELETE ") {
            // DELETE "name": refused while mailboxes below it exist.
            let name = quoted_names(&rest[7..]).remove(0);
            let mut state = mailboxes.lock().unwrap();
            let prefix = format!("{name}{}", delimiter_of(&state));
            if name.eq_ignore_ascii_case("INBOX") {
                "NO [CANNOT] the inbox cannot be deleted".to_string()
            } else if !state.contains_key(&name) {
                "NO [NONEXISTENT] no such mailbox".to_string()
            } else if state.keys().any(|other| other.starts_with(&prefix)) {
                "NO [HASCHILDREN] delete the mailboxes inside first".to_string()
            } else {
                state.remove(&name);
                "OK DELETE done".to_string()
            }
        } else if upper.starts_with("UID COPY ") {
            let (uid, dest) = rest[9..].split_once(' ').unwrap();
            let (uid, dest) = (uid.parse::<u32>().unwrap(), dest.trim_matches('"').to_string());
            let mut state = mailboxes.lock().unwrap();
            let source = &state[selected.as_ref().unwrap()];
            let names_copies = !source.no_copyuid && !state.values().any(|mailbox| mailbox.no_uidplus);
            let (answer, absent_is_fine) = (source.copy_answer, source.absent_is_fine);
            if !state.contains_key(&dest) {
                "NO [TRYCREATE] no such destination".to_string()
            } else {
                match state[selected.as_ref().unwrap()].messages.get(&uid).cloned() {
                    Some(message) => {
                        put_copy(state.get_mut(&dest).unwrap(), message, uid, names_copies, answer, "COPY", &mut out)
                    }
                    None if absent_is_fine => "OK COPY done".to_string(),
                    None => "NO no such message".to_string(),
                }
            }
        } else if upper.starts_with("UID STORE ") {
            // UID STORE <uid> +FLAGS.SILENT (\Seen \Flagged)
            let mut parts = rest[10..].splitn(3, ' ');
            let set = parts.next().unwrap().to_string();
            let mode = parts.next().unwrap();
            let names = parts.next().unwrap().trim_matches(|c| c == '(' || c == ')');
            let mut state = mailboxes.lock().unwrap();
            let mailbox = state.get_mut(selected.as_ref().unwrap()).unwrap();
            if let Some(left) = mailbox.drop_after_stores.as_mut() {
                *left -= 1;
            }
            let unknown_keyword = mailbox.permanent_flags.is_some_and(|kept| {
                !kept.contains("\\*")
                    && names
                        .split_whitespace()
                        .any(|n| !n.starts_with('\\') && !kept.split_whitespace().any(|k| k == n))
            });
            // Refused: nothing is touched.
            let busy = mailbox.busy_for.is_some_and(|change| mode.starts_with(change));
            let refused_for = mailbox.refuse_for.is_some_and(|change| format!("{mode} ({names})").starts_with(change));
            let refused = mailbox.refuse_store || unknown_keyword || busy || refused_for;
            let mut touched = if refused { None } else { Some(0) };
            for (uid, message) in mailbox.messages.iter_mut().filter(|_| !refused) {
                if !in_set(&set, *uid) {
                    continue;
                }
                let mut flags: Vec<String> = message.flags.split_whitespace().map(String::from).collect();
                for name in names.split_whitespace() {
                    flags.retain(|f| f != name);
                    if mode.starts_with('+') {
                        flags.push(name.to_string());
                    }
                }
                message.flags = flags.join(" ");
                touched = touched.map(|count| count + 1);
            }
            match touched {
                None if busy => "NO [UNAVAILABLE] try again later".to_string(),
                None => "NO [CANNOT] flags cannot be changed".to_string(),
                Some(0) => "NO no such message".to_string(),
                Some(_) => "OK STORE done".to_string(),
            }
        } else if upper.starts_with("UID MOVE ") {
            let (uid, dest) = rest[9..].split_once(' ').unwrap();
            let (uid, dest) = (uid.parse::<u32>().unwrap(), dest.trim_matches('"').to_string());
            let mut state = mailboxes.lock().unwrap();
            let source = &state[selected.as_ref().unwrap()];
            let (refused, names_copies) = (source.refuse_move, !source.no_copyuid);
            let (answer, absent_is_fine) = (source.copy_answer, source.absent_is_fine);
            if let Some(answer) = refused {
                answer.to_string()
            } else if !state.contains_key(&dest) {
                "NO [TRYCREATE] no such destination".to_string()
            } else {
                match state.get_mut(selected.as_ref().unwrap()).unwrap().messages.remove(&uid) {
                    Some(message) => {
                        put_copy(state.get_mut(&dest).unwrap(), message, uid, names_copies, answer, "MOVE", &mut out)
                    }
                    None if absent_is_fine => "OK MOVE done".to_string(),
                    None => "NO no such message".to_string(),
                }
            }
        } else if upper.starts_with("EXAMINE ") || upper.starts_with("SELECT ") {
            let name = rest.split_once(' ').unwrap().1.trim().trim_matches('"').to_string();
            let pause = if upper.starts_with("SELECT ") {
                mailboxes.lock().unwrap().get(&name).and_then(|m| m.select_pause.clone())
            } else {
                mailboxes.lock().unwrap().get(&name).and_then(|m| m.examine_pause.clone())
            };
            if let Some(pause) = pause {
                pause.wait().await;
                pause.wait().await;
            }
            let dropped = upper.starts_with("SELECT ")
                && mailboxes.lock().unwrap().get(&name).is_some_and(|m| m.drop_during_select);
            if dropped {
                // The message count, then the connection drops.
                let count = mailboxes.lock().unwrap()[&name].messages.len();
                let _ = write.write_all(format!("* {count} EXISTS\r\n").as_bytes()).await;
                return;
            }
            let refuse_next = |mailbox: &mut FakeMailbox| {
                upper.starts_with("SELECT ") && std::mem::take(&mut mailbox.refuse_next_select)
            };
            let refused_once = mailboxes.lock().unwrap().get_mut(&name).is_some_and(refuse_next);
            match mailboxes.lock().unwrap().get(&name) {
                Some(mailbox) if mailbox.busy && upper.starts_with("SELECT ") => {
                    "NO [UNAVAILABLE] try again later".to_string()
                }
                Some(mailbox) if (mailbox.refuse_select || refused_once) && upper.starts_with("SELECT ") => {
                    "NO [NOPERM] mailbox cannot be opened for writing".to_string()
                }
                Some(FakeMailbox { refuse_examine: Some(answer), .. }) if upper.starts_with("EXAMINE ") => {
                    selected = None;
                    answer.to_string()
                }
                Some(mailbox) => {
                    let next = mailbox.messages.keys().next_back().map_or(1, |uid| uid + 1);
                    out.extend(format!("* {} EXISTS\r\n", mailbox.messages.len()).as_bytes());
                    out.extend(format!("* OK [UIDVALIDITY {}] ok\r\n", mailbox.uidvalidity).as_bytes());
                    out.extend(format!("* OK [UIDNEXT {next}] ok\r\n").as_bytes());
                    if let Some(kept) = mailbox.permanent_flags.filter(|_| upper.starts_with("SELECT ")) {
                        out.extend(format!("* OK [PERMANENTFLAGS ({kept})] ok\r\n").as_bytes());
                    }
                    if let Some(modseq) = mailbox.highestmodseq {
                        out.extend(format!("* OK [HIGHESTMODSEQ {modseq}] ok\r\n").as_bytes());
                    }
                    selected = Some(name);
                    "OK [READ-ONLY] EXAMINE done".to_string()
                }
                None => "NO no such mailbox".to_string(),
            }
        } else if upper.starts_with("UID SEARCH ")
            && mailboxes.lock().unwrap().get(selected.as_deref().unwrap_or("")).is_some_and(|m| m.refuse_search)
        {
            "NO [UNAVAILABLE] search failed".to_string()
        } else if upper.starts_with("UID SEARCH ") {
            let mut state = mailboxes.lock().unwrap();
            let mailbox = state.get_mut(selected.as_ref().unwrap()).unwrap();
            let left_out = mailbox.not_yet_found.take();
            let uids: Vec<String> = mailbox
                .messages
                .iter()
                .filter(|(uid, message)| Some(**uid) != left_out && matches_search(&rest[11..], **uid, message))
                .map(|(uid, _)| uid.to_string())
                .collect();
            out.extend(format!("* SEARCH {}\r\n", uids.join(" ")).trim_end().as_bytes());
            out.extend(b"\r\n");
            "OK SEARCH done".to_string()
        } else if upper.starts_with("UID EXPUNGE ") && mailboxes.lock().unwrap().values().any(|m| m.no_uidplus) {
            "BAD unknown command".to_string()
        } else if upper.starts_with("UID EXPUNGE ") {
            let set = rest[12..].trim().to_string();
            let mut state = mailboxes.lock().unwrap();
            let mailbox = state.get_mut(selected.as_ref().unwrap()).unwrap();
            if mailbox.refuse_expunge {
                "NO [NOPERM] messages cannot be expunged".to_string()
            } else {
                mailbox.messages.retain(|uid, m| !(in_set(&set, *uid) && m.flags.contains("\\Deleted")));
                if mailbox.drop_after_expunge {
                    return;
                }
                "OK EXPUNGE done".to_string()
            }
        } else if upper.starts_with("STATUS ") {
            let name = rest[7..].split('"').nth(1).unwrap_or("").to_string();
            match mailboxes.lock().unwrap().get(&name) {
                Some(mailbox) if mailbox.refuse_status => "NO [NOPERM] no access".to_string(),
                Some(mailbox) => {
                    let next = mailbox.messages.keys().next_back().map_or(1, |last| last + 1);
                    let items: Vec<String> = [
                        ("MESSAGES", mailbox.messages.len().to_string()),
                        ("UIDNEXT", next.to_string()),
                        ("UIDVALIDITY", mailbox.uidvalidity.to_string()),
                    ]
                    .into_iter()
                    .filter(|(item, _)| upper.contains(item))
                    .map(|(item, value)| format!("{item} {value}"))
                    .collect();
                    let items = items.join(" ");
                    out.extend(format!("* STATUS \"{name}\" ({items})\r\n").as_bytes());
                    "OK STATUS done".to_string()
                }
                None => "NO no such mailbox".to_string(),
            }
        } else if upper.starts_with("UID FETCH ") {
            let (set, items) = rest[10..].split_once(' ').unwrap();
            let (status, cut_short, pause) = {
                let mut state = mailboxes.lock().unwrap();
                let mailbox = state.get_mut(selected.as_ref().unwrap()).unwrap();
                if items.contains("BODY.PEEK[]") {
                    match mailbox.drop_after_body_fetches {
                        Some(0) => return,
                        Some(left) => mailbox.drop_after_body_fetches = Some(left - 1),
                        None => {}
                    }
                }
                if items.contains("BODY.PEEK[]") && mailbox.unsolicited_flag_updates {
                    out.extend(b"* 1 FETCH (FLAGS (\\Seen))\r\n");
                }
                let body = items.contains("BODY.PEEK[]");
                let cut_short = body && mailbox.drop_during_body_fetch;
                let pause = mailbox.body_fetch_pause.clone().filter(|_| body);
                if (body && mailbox.refuse_body_fetch) || (items.contains("ENVELOPE") && mailbox.refuse_envelope_fetch)
                {
                    ("NO [UNAVAILABLE] messages could not be fetched".to_string(), false, pause)
                } else {
                    for (seq, (uid, message)) in mailbox.messages.iter().enumerate() {
                        if !in_set(set, *uid) {
                            continue;
                        }
                        out.extend(format!("* {} FETCH (UID {uid} FLAGS ({})", seq + 1, message.flags).as_bytes());
                        if items.contains("RFC822.SIZE") {
                            out.extend(format!(" RFC822.SIZE {}", message.raw.len()).as_bytes());
                        }
                        if items.contains("INTERNALDATE") {
                            let received = mailbox.received.unwrap_or(" 3-Mar-2026 09:30:00 +0100");
                            out.extend(format!(" INTERNALDATE \"{received}\"").as_bytes());
                        }
                        if items.contains("ENVELOPE") {
                            let id = message_id_of(&message.raw).map_or("NIL".to_string(), |id| format!("\"{id}\""));
                            out.extend(format!(" ENVELOPE (NIL NIL NIL NIL NIL NIL NIL NIL NIL {id})").as_bytes());
                        }
                        if let (true, Some(gmail_id)) = (items.contains("X-GM-MSGID"), message.gmail_id) {
                            out.extend(format!(" X-GM-MSGID {gmail_id}").as_bytes());
                        }
                        if body {
                            out.extend(format!(" BODY[] {{{}}}\r\n", message.raw.len()).as_bytes());
                            out.extend(&message.raw);
                        }
                        out.extend(b")\r\n");
                        if cut_short {
                            break;
                        }
                    }
                    ("OK FETCH done".to_string(), cut_short, pause)
                }
            };
            if let Some(pause) = pause {
                pause.wait().await;
                pause.wait().await;
            }
            if cut_short {
                // One whole message, then the connection drops.
                let _ = write.write_all(&out).await;
                return;
            }
            status
        } else if upper == "IDLE" {
            write.write_all(b"+ idling\r\n").await.unwrap();
            loop {
                tokio::select! {
                    _ = NEW_MAIL.notified() => {
                        let count = mailboxes.lock().unwrap()[selected.as_ref().unwrap()].messages.len();
                        write.write_all(format!("* {count} EXISTS\r\n").as_bytes()).await.unwrap();
                    }
                    line = lines.next_line() => {
                        assert_eq!(line.unwrap().as_deref(), Some("DONE"));
                        break;
                    }
                }
            }
            "OK IDLE terminated".to_string()
        } else if upper == "NOOP" {
            "OK NOOP done".to_string()
        } else if upper == "LOGOUT" {
            out.extend(b"* BYE bye\r\n");
            "OK LOGOUT done".to_string()
        } else {
            format!("BAD unsupported by the fake server: {rest}")
        };
        if ["UID STORE ", "UID MOVE ", "UID COPY "].iter().any(|command| upper.starts_with(command)) {
            let (pause, dropped) = {
                let state = mailboxes.lock().unwrap();
                let source = &state[selected.as_ref().unwrap()];
                (source.change_pause.clone(), source.drop_after_change)
            };
            if let Some(pause) = pause {
                pause.wait().await;
                pause.wait().await;
            }
            if dropped {
                return;
            }
        }
        if ["CREATE ", "RENAME ", "DELETE "].iter().any(|command| upper.starts_with(command)) {
            let pause = mailboxes.lock().unwrap().values_mut().find_map(|m| m.folder_pause.take());
            if let Some(pause) = pause {
                pause.wait().await;
                pause.wait().await;
            }
        }
        if let Some(name) = rest.strip_prefix("EXAMINE ").map(|name| name.trim().trim_matches('"')) {
            let pause = mailboxes.lock().unwrap().get_mut(name).and_then(|m| m.examine_answer_pause.take());
            if let Some(pause) = pause {
                pause.wait().await;
                pause.wait().await;
            }
        }
        if let Some(Fault { pause, .. }) = fault {
            if let Some(pause) = pause {
                pause.wait().await;
                pause.wait().await;
            }
            return;
        }
        out.extend(format!("{tag} {status}\r\n").as_bytes());
        if write.write_all(&out).await.is_err() || upper == "LOGOUT" {
            break;
        }
    }
}

/// The hierarchy delimiter the server uses: the first mailbox's
/// [`FakeMailbox::delimiter`] that is set, else `/`.
fn delimiter_of(state: &BTreeMap<String, FakeMailbox>) -> char {
    state.values().find_map(|m| m.delimiter).unwrap_or('/')
}

/// Whether the server treats names that differ only in letter case as one.
///
/// Input: the mailboxes. Returns true when any has `case_insensitive_names`.
fn folds_case(state: &BTreeMap<String, FakeMailbox>) -> bool {
    state.values().any(|m| m.case_insensitive_names)
}

/// The quoted strings of a command's arguments, unescaped.
///
/// Input: the arguments, e.g. `"Old" "New \"one\""`. Returns each string's
/// content in order.
fn quoted_names(arguments: &str) -> Vec<String> {
    let mut names = Vec::new();
    let mut chars = arguments.chars();
    while let Some(c) = chars.next() {
        if c != '"' {
            continue;
        }
        let mut name = String::new();
        while let Some(c) = chars.next() {
            match c {
                '\\' => name.extend(chars.next()),
                '"' => break,
                other => name.push(other),
            }
        }
        names.push(name);
    }
    names
}

/// The `Message-ID` header value of a raw message, as written (with its
/// angle brackets), if it has one.
fn message_id_of(raw: &[u8]) -> Option<String> {
    String::from_utf8_lossy(raw)
        .lines()
        .take_while(|line| !line.is_empty())
        .find_map(|line| line.split_once(':').filter(|(name, _)| name.eq_ignore_ascii_case("message-id")))
        .map(|(_, value)| value.trim().to_string())
}

/// Whether `uid` is in an IMAP sequence set such as `1:*` or `3,7,9:12`.
fn in_set(set: &str, uid: u32) -> bool {
    set.split(',').any(|part| match part.split_once(':') {
        Some((low, high)) => {
            let low: u32 = low.parse().unwrap();
            let high: u32 = if high == "*" { u32::MAX } else { high.parse().unwrap() };
            (low..=high).contains(&uid)
        }
        None => part.parse::<u32>().unwrap() == uid,
    })
}
