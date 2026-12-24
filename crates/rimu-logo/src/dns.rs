//! DNS TXT lookups for BIMI records: a trait and a small DNS-over-UDP client.
//!
//! The client asks the system's nameservers (the `nameserver` lines of
//! `/etc/resolv.conf`, read on every lookup so network changes are picked
//! up) one TXT question with recursion desired. It sends nothing but the
//! queried name. A reply with the TC (truncated) bit is used as far as it
//! goes when it still carries TXT data, and is treated as "unavailable"
//! otherwise: BIMI records are short, and falling back to TCP is not worth
//! its code here.
//!
//! The same client answers two more question types for account setup in
//! `rimu-sync`: MX ([`UdpResolver::mx`]), to recognise domains whose mail is
//! hosted by Google, and SRV ([`UdpResolver::srv`]), which domains name
//! their mail servers with. The answers are not signed: whoever can change
//! them on the way can name any host.

use std::collections::hash_map::RandomState;
use std::hash::{BuildHasher, Hasher};
use std::net::{SocketAddr, UdpSocket};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// Record type TXT.
const TYPE_TXT: u16 = 16;
/// Record type MX.
const TYPE_MX: u16 = 15;
/// Record type SRV.
const TYPE_SRV: u16 = 33;
/// Class IN.
const CLASS_IN: u16 = 1;
/// Time allowed for one lookup across all nameservers.
const LOOKUP_TIMEOUT: Duration = Duration::from_secs(5);
/// Receive buffer; plain DNS over UDP replies are at most 512 bytes, but
/// some servers send more.
const MAX_REPLY: usize = 4096;
/// Compression pointers followed while reading one name before the reply is
/// considered malformed (a loop).
const MAX_POINTER_JUMPS: usize = 32;
/// Where the system lists its nameservers.
const RESOLV_CONF: &str = "/etc/resolv.conf";

/// Why a lookup gave no records.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum DnsError {
    /// The name does not exist (NXDOMAIN) or has no records of the asked
    /// type: a definite answer, safe to remember.
    #[error("no records")]
    NoRecords,
    /// No answer could be had: timeout, no nameserver, socket error, a
    /// server failure or a malformed reply. Treated as being offline.
    #[error("DNS unavailable: {0}")]
    Unavailable(String),
}

/// One SRV record: a server of a service (RFC 2782).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SrvRecord {
    /// Servers with the lowest priority are used first.
    pub priority: u16,
    /// Share of the load among servers of one priority.
    pub weight: u16,
    /// The server's port.
    pub port: u16,
    /// The server's host name, lower-cased and without a trailing dot; empty
    /// when the domain says that it does not have the service.
    pub target: String,
}

/// Reads one record's data: the whole message (names may be compressed
/// against it), where the data starts and how long it is, within the message.
type ReadData<T> = fn(&[u8], usize, usize) -> Result<T, DnsError>;

/// Looks up the TXT records of a name.
pub trait TxtResolver: Send + Sync {
    /// The TXT records of `name`.
    ///
    /// Input: a fully qualified name without the trailing dot. Returns one
    /// string per record (its character-strings joined), or why there are
    /// none.
    fn txt(&self, name: &str) -> Result<Vec<String>, DnsError>;
}

/// TXT, MX and SRV lookups over UDP to the system's (or given) nameservers.
#[derive(Debug, Clone)]
pub struct UdpResolver {
    /// Fixed nameservers, or `None` to read `/etc/resolv.conf` per lookup.
    servers: Option<Vec<SocketAddr>>,
}

impl UdpResolver {
    /// A resolver that asks the nameservers listed in `/etc/resolv.conf`.
    ///
    /// Returns the resolver; the file is read on each lookup.
    pub fn system() -> Self {
        Self { servers: None }
    }

    /// A resolver that asks the given nameservers, in order.
    ///
    /// Input: the nameservers' socket addresses (normally port 53).
    /// Returns the resolver.
    pub fn with_servers(servers: Vec<SocketAddr>) -> Self {
        Self { servers: Some(servers) }
    }

    /// The nameservers to ask for this lookup.
    ///
    /// Returns the fixed list, or the system's current list (empty when the
    /// file cannot be read).
    fn nameservers(&self) -> Vec<SocketAddr> {
        match &self.servers {
            Some(servers) => servers.clone(),
            None => std::fs::read_to_string(RESOLV_CONF).map(|text| parse_resolv_conf(&text)).unwrap_or_default(),
        }
    }

    /// Ask one nameserver.
    ///
    /// Inputs: the server, the query packet, the question it carries, what
    /// reads the data of its records and when to give up. Replies with
    /// another id are ignored (a late answer to an earlier query). Returns
    /// the parsed reply, or [`DnsError::Unavailable`] on a socket error or
    /// timeout.
    fn ask<T>(
        &self,
        server: SocketAddr,
        packet: &[u8],
        question: &Question<'_>,
        read_data: ReadData<T>,
        deadline: Instant,
    ) -> Result<Vec<T>, DnsError> {
        let unavailable = |e: std::io::Error| DnsError::Unavailable(format!("{server}: {e}"));
        let local: SocketAddr = if server.is_ipv4() { ([0, 0, 0, 0], 0).into() } else { ([0u16; 8], 0).into() };
        let socket = UdpSocket::bind(local).map_err(unavailable)?;
        socket.connect(server).map_err(unavailable)?;
        socket.send(packet).map_err(unavailable)?;
        let mut buf = [0u8; MAX_REPLY];
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err(DnsError::Unavailable(format!("{server}: timed out")));
            }
            socket.set_read_timeout(Some(remaining)).map_err(unavailable)?;
            let read = socket.recv(&mut buf).map_err(unavailable)?;
            let reply = &buf[..read];
            if reply.len() >= 2 && reply[..2] == question.id.to_be_bytes() {
                return parse_answers(reply, question, read_data);
            }
        }
    }

    /// Look a name up, asking each nameserver in turn until one answers.
    ///
    /// Inputs: the name, the record type, what reads the data of such a
    /// record and the time allowed for the whole lookup, shared evenly among
    /// the servers not yet asked. Returns the records, or the last server's error ([`DnsError::Unavailable`] when
    /// there is no nameserver at all).
    fn lookup<T>(
        &self,
        name: &str,
        kind: u16,
        read_data: ReadData<T>,
        limit: Duration,
    ) -> Result<Vec<T>, DnsError> {
        let servers = self.nameservers();
        let question = Question { id: random_id(), name, kind };
        let packet = build_query(question.id, name, kind)?;
        let deadline = Instant::now() + limit;
        let mut last = DnsError::Unavailable("no nameserver configured".into());
        for (index, server) in servers.iter().enumerate() {
            let left = u32::try_from(servers.len() - index).unwrap_or(u32::MAX);
            let share = deadline.saturating_duration_since(Instant::now()) / left;
            match self.ask(*server, &packet, &question, read_data, Instant::now() + share) {
                Ok(records) => return Ok(records),
                Err(DnsError::NoRecords) => return Err(DnsError::NoRecords),
                Err(error @ DnsError::Unavailable(_)) => last = error,
            }
        }
        Err(last)
    }

    /// The mail exchange hosts of a domain (its MX records).
    ///
    /// Inputs: the domain (fully qualified, a trailing dot is allowed) and
    /// the time allowed for the whole lookup. Blocks for at most that long.
    /// Returns the exchange host names, lower-cased and without a trailing
    /// dot, the preferred one first; [`DnsError::NoRecords`] for NXDOMAIN or
    /// a domain without MX records; [`DnsError::Unavailable`] when no answer
    /// could be had.
    pub fn mx(&self, domain: &str, limit: Duration) -> Result<Vec<String>, DnsError> {
        let mut exchanges = self.lookup(domain, TYPE_MX, mx_data, limit)?;
        exchanges.sort_by_key(|(preference, _)| *preference);
        Ok(exchanges.into_iter().map(|(_, host)| host).collect())
    }

    /// The servers of a service (its SRV records).
    ///
    /// Inputs: the service's name, such as `_imaps._tcp.example.org`, and
    /// the time allowed for the whole lookup. Blocks for at most that long.
    /// Returns the records in the order the server sent them;
    /// [`DnsError::NoRecords`] and [`DnsError::Unavailable`] as
    /// [`UdpResolver::mx`].
    pub fn srv(&self, name: &str, limit: Duration) -> Result<Vec<SrvRecord>, DnsError> {
        self.lookup(name, TYPE_SRV, srv_data, limit)
    }
}

/// One question as it was asked, to check a reply against.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Question<'a> {
    /// The query id.
    pub(crate) id: u16,
    /// The queried name (a trailing dot is allowed).
    pub(crate) name: &'a str,
    /// The record type, [`TYPE_TXT`], [`TYPE_MX`] or [`TYPE_SRV`].
    pub(crate) kind: u16,
}

impl TxtResolver for UdpResolver {
    /// Look the name up, asking each nameserver in turn until one answers.
    ///
    /// Input: the name. The whole lookup takes at most 5 seconds, shared
    /// evenly among the servers not yet asked. Returns the records, or the
    /// last server's error ([`DnsError::Unavailable`] when there is no
    /// nameserver at all).
    fn txt(&self, name: &str) -> Result<Vec<String>, DnsError> {
        self.lookup(name, TYPE_TXT, txt_data, LOOKUP_TIMEOUT)
    }
}

/// The nameservers in a `resolv.conf` text.
///
/// Input: the file's text. Returns port-53 addresses of the `nameserver`
/// lines, IPv4 and IPv6, in order. Lines that do not parse (comments, an
/// IPv6 address with a named zone such as `%en0`) are skipped.
pub fn parse_resolv_conf(text: &str) -> Vec<SocketAddr> {
    text.lines()
        .filter_map(|line| {
            let mut words = line.split_whitespace();
            (words.next() == Some("nameserver")).then(|| words.next()).flatten()
        })
        .filter_map(|address| address.parse::<std::net::IpAddr>().ok())
        .map(|ip| SocketAddr::new(ip, 53))
        .collect()
}

/// A query id that is hard to guess.
///
/// Returns 16 bits of a hash, keyed by the standard library's per-process
/// random keys, of the time and a counter.
fn random_id() -> u16 {
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let mut hasher = RandomState::new().build_hasher();
    hasher.write_u128(SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_nanos()));
    hasher.write_u64(COUNTER.fetch_add(1, Ordering::Relaxed));
    (hasher.finish() & 0xFFFF) as u16
}

/// Build a query.
///
/// Inputs: the query id, the name (a trailing dot is allowed) and the record
/// type. The header asks for recursion (RD) and has one question, of that
/// type in class IN. Returns the
/// packet, or [`DnsError::Unavailable`] for a name that cannot be encoded
/// (empty or over-long labels, non-ASCII, longer than 253 characters).
pub(crate) fn build_query(id: u16, name: &str, kind: u16) -> Result<Vec<u8>, DnsError> {
    let name = name.trim_end_matches('.');
    if name.is_empty() || name.len() > 253 || !name.is_ascii() {
        return Err(DnsError::Unavailable(format!("cannot query {name:?}")));
    }
    let mut packet = Vec::with_capacity(18 + name.len());
    packet.extend_from_slice(&id.to_be_bytes());
    packet.extend_from_slice(&[0x01, 0x00]); // RD
    packet.extend_from_slice(&[0, 1, 0, 0, 0, 0, 0, 0]); // QDCOUNT 1, others 0
    for label in name.split('.') {
        if label.is_empty() || label.len() > 63 {
            return Err(DnsError::Unavailable(format!("cannot query {name:?}")));
        }
        packet.push(label.len() as u8);
        packet.extend_from_slice(label.as_bytes());
    }
    packet.push(0);
    packet.extend_from_slice(&kind.to_be_bytes());
    packet.extend_from_slice(&CLASS_IN.to_be_bytes());
    Ok(packet)
}

/// A malformed reply.
///
/// Input: what is wrong. Returns the matching [`DnsError::Unavailable`].
fn malformed(what: &str) -> DnsError {
    DnsError::Unavailable(format!("malformed DNS reply: {what}"))
}

/// Read a big-endian `u16` at `pos`.
///
/// Inputs: the message and the offset. Returns the value, or a malformed
/// error past the end.
fn read_u16(msg: &[u8], pos: usize) -> Result<u16, DnsError> {
    msg.get(pos..pos + 2).map(|b| u16::from_be_bytes([b[0], b[1]])).ok_or_else(|| malformed("truncated"))
}

/// Read a possibly compressed domain name.
///
/// Inputs: the whole message and the offset where the name starts. Follows
/// compression pointers, at most [`MAX_POINTER_JUMPS`] of them (more means a
/// loop), and checks every access against the message length. Returns the
/// lower-cased name without a trailing dot and the offset just past the name
/// at its original position.
pub(crate) fn read_name(msg: &[u8], start: usize) -> Result<(String, usize), DnsError> {
    let mut labels: Vec<String> = Vec::new();
    let mut pos = start;
    let mut end: Option<usize> = None;
    let mut jumps = 0usize;
    let mut length = 0usize;
    loop {
        let len = *msg.get(pos).ok_or_else(|| malformed("truncated name"))? as usize;
        if len & 0xC0 == 0xC0 {
            let low = *msg.get(pos + 1).ok_or_else(|| malformed("truncated pointer"))? as usize;
            end.get_or_insert(pos + 2);
            jumps += 1;
            if jumps > MAX_POINTER_JUMPS {
                return Err(malformed("compression pointer loop"));
            }
            pos = ((len & 0x3F) << 8) | low;
        } else if len & 0xC0 != 0 {
            return Err(malformed("unsupported label type"));
        } else if len == 0 {
            return Ok((labels.join("."), end.unwrap_or(pos + 1)));
        } else {
            let label = msg.get(pos + 1..pos + 1 + len).ok_or_else(|| malformed("truncated label"))?;
            length += len + 1;
            if length > 255 {
                return Err(malformed("name too long"));
            }
            labels.push(String::from_utf8_lossy(label).to_ascii_lowercase());
            pos += 1 + len;
        }
    }
}

/// Join the character-strings of one TXT record.
///
/// Inputs: as [`ReadData`]. Returns the strings concatenated (invalid
/// UTF-8 replaced), or a malformed error when a length runs past the end.
fn txt_data(msg: &[u8], start: usize, length: usize) -> Result<String, DnsError> {
    let data = msg.get(start..start + length).ok_or_else(|| malformed("truncated record"))?;
    let mut text: Vec<u8> = Vec::with_capacity(data.len());
    let mut pos = 0usize;
    while pos < data.len() {
        let len = data[pos] as usize;
        let part = data.get(pos + 1..pos + 1 + len).ok_or_else(|| malformed("truncated TXT string"))?;
        text.extend_from_slice(part);
        pos += 1 + len;
    }
    Ok(String::from_utf8_lossy(&text).into_owned())
}

/// Read a host name that ends a record's data.
///
/// Inputs: the whole message, where the name starts and where the record's
/// data ends. Returns the name, lower-cased and without a trailing dot, or a
/// malformed error when there is no room for one or it runs past the end.
fn host_data(msg: &[u8], start: usize, end: usize) -> Result<String, DnsError> {
    if start >= end {
        return Err(malformed("short record"));
    }
    let (host, after) = read_name(msg, start)?;
    if after > end {
        return Err(malformed("host runs past its record"));
    }
    Ok(host)
}

/// Read one MX record.
///
/// Inputs: as [`ReadData`]. Returns its preference (lower is better) and
/// its exchange host, or a malformed error.
fn mx_data(msg: &[u8], start: usize, length: usize) -> Result<(u16, String), DnsError> {
    let host = host_data(msg, start + 2, start + length)?;
    Ok((read_u16(msg, start)?, host))
}

/// Read one SRV record.
///
/// Inputs: as [`ReadData`]. Returns the record, or a malformed error.
fn srv_data(msg: &[u8], start: usize, length: usize) -> Result<SrvRecord, DnsError> {
    let target = host_data(msg, start + 6, start + length)?;
    Ok(SrvRecord {
        priority: read_u16(msg, start)?,
        weight: read_u16(msg, start + 2)?,
        port: read_u16(msg, start + 4)?,
        target,
    })
}

/// Parse a reply to a TXT query.
///
/// Inputs: the reply bytes, the id and name that were asked. Checks the id,
/// the QR bit and that the single question echoes the name (any case), TXT
/// and IN. Returns the TXT records of the answer section (other types, such
/// as CNAMEs, are skipped); [`DnsError::NoRecords`] for NXDOMAIN or an empty
/// answer; [`DnsError::Unavailable`] for another error code, a mismatch, a
/// malformed reply, or a truncated (TC) reply without TXT data.
#[cfg(test)]
pub(crate) fn parse_reply(reply: &[u8], id: u16, name: &str) -> Result<Vec<String>, DnsError> {
    parse_answers(reply, &Question { id, name, kind: TYPE_TXT }, txt_data)
}

/// Parse a reply to a question.
///
/// Inputs: the reply bytes, the question that was asked and what reads the
/// data of a record of its type. Checks the id, the QR bit and that the
/// single question echoes the name (any case), the type and IN. Returns the
/// answer section's records of the asked type (other types, such as CNAMEs,
/// are skipped); [`DnsError::NoRecords`] for NXDOMAIN or an answer without
/// such records; [`DnsError::Unavailable`] for another error code, a
/// mismatch, a malformed reply, or a truncated (TC) reply without such
/// records.
pub(crate) fn parse_answers<T>(
    reply: &[u8],
    question: &Question<'_>,
    read_data: ReadData<T>,
) -> Result<Vec<T>, DnsError> {
    if reply.len() < 12 {
        return Err(malformed("short header"));
    }
    if read_u16(reply, 0)? != question.id {
        return Err(malformed("id mismatch"));
    }
    let flags = read_u16(reply, 2)?;
    if flags & 0x8000 == 0 {
        return Err(malformed("not a response"));
    }
    let truncated = flags & 0x0200 != 0;
    match flags & 0x000F {
        0 => {}
        3 => return Err(DnsError::NoRecords),
        code => return Err(DnsError::Unavailable(format!("DNS server answered with error code {code}"))),
    }
    if read_u16(reply, 4)? != 1 {
        return Err(malformed("expected one question"));
    }
    let answers = read_u16(reply, 6)?;
    let (asked, mut pos) = read_name(reply, 12)?;
    if !asked.eq_ignore_ascii_case(question.name.trim_end_matches('.'))
        || read_u16(reply, pos)? != question.kind
        || read_u16(reply, pos + 2)? != CLASS_IN
    {
        return Err(malformed("question does not match"));
    }
    pos += 4;
    let mut records = Vec::new();
    for _ in 0..answers {
        let parsed = read_name(reply, pos).and_then(|(_, after)| {
            let kind = read_u16(reply, after)?;
            let class = read_u16(reply, after + 2)?;
            let rdlength = read_u16(reply, after + 8)? as usize;
            let start = after + 10;
            reply.get(start..start + rdlength).ok_or_else(|| malformed("truncated record"))?;
            Ok((kind, class, start, rdlength))
        });
        let (kind, class, start, rdlength) = match parsed {
            Ok(record) => record,
            // A truncated reply may stop mid-record; keep what came before.
            Err(_) if truncated => break,
            Err(error) => return Err(error),
        };
        if kind == question.kind && class == CLASS_IN {
            records.push(read_data(reply, start, rdlength)?);
        }
        pos = start + rdlength;
    }
    match (records.is_empty(), truncated) {
        (false, _) => Ok(records),
        (true, false) => Err(DnsError::NoRecords),
        (true, true) => Err(DnsError::Unavailable("truncated DNS reply without data".into())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const NAME: &str = "default._bimi.example.com";

    /// Build a reply to [`build_query`]`(7, NAME)`.
    ///
    /// Inputs: the header flags and the answer records, each already
    /// encoded (name, type, class, TTL, RDLENGTH, RDATA). Returns the bytes.
    fn reply(flags: u16, answers: &[Vec<u8>]) -> Vec<u8> {
        let mut msg = build_query(7, NAME, TYPE_TXT).unwrap();
        msg[2..4].copy_from_slice(&flags.to_be_bytes());
        msg[6..8].copy_from_slice(&(answers.len() as u16).to_be_bytes());
        for answer in answers {
            msg.extend_from_slice(answer);
        }
        msg
    }

    /// Encode one resource record.
    ///
    /// Inputs: the encoded owner name, the type and the RDATA. Returns the
    /// record with class IN and a TTL of 300.
    fn record(name: &[u8], kind: u16, rdata: &[u8]) -> Vec<u8> {
        let mut out = name.to_vec();
        out.extend_from_slice(&kind.to_be_bytes());
        out.extend_from_slice(&CLASS_IN.to_be_bytes());
        out.extend_from_slice(&300u32.to_be_bytes());
        out.extend_from_slice(&(rdata.len() as u16).to_be_bytes());
        out.extend_from_slice(rdata);
        out
    }

    /// A pointer to the question name at offset 12.
    const QUESTION: [u8; 2] = [0xC0, 0x0C];
    /// A standard response with RD and RA set.
    const OK: u16 = 0x8180;

    #[test]
    fn queries_are_encoded() {
        let packet = build_query(0xBEEF, "default._bimi.example.com.", TYPE_TXT).unwrap();
        assert_eq!(&packet[..12], &[0xBE, 0xEF, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]);
        assert_eq!(&packet[12..20], b"\x07default");
        assert_eq!(&packet[packet.len() - 5..], &[0, 0, 16, 0, 1]);
        assert_eq!(read_name(&packet, 12).unwrap(), ("default._bimi.example.com".to_string(), packet.len() - 4));
        assert!(build_query(1, "", TYPE_TXT).is_err());
        assert!(build_query(1, "a..b", TYPE_TXT).is_err());
        assert!(build_query(1, &format!("{}.com", "a".repeat(64)), TYPE_TXT).is_err());
        assert!(build_query(1, "пример.рф", TYPE_TXT).is_err());
    }

    #[test]
    fn txt_answers_are_joined_per_record() {
        let first = record(&QUESTION, TYPE_TXT, b"\x08v=BIMI1;\x1Fl=https://example.com/logo.svg;");
        let second = record(&QUESTION, TYPE_TXT, b"\x0Av=spf1 -al\x01l");
        let records = parse_reply(&reply(OK, &[first, second]), 7, NAME).unwrap();
        assert_eq!(records, vec!["v=BIMI1;l=https://example.com/logo.svg;", "v=spf1 -all"]);
    }

    #[test]
    fn cnames_are_skipped_and_pointers_followed() {
        // CNAME to "x.example.com", spelled as "\x01x" + pointer to "example.com" in the question.
        let cname = record(&QUESTION, 5, &[1, b'x', 0xC0, 26]);
        let target_offset = (12 + NAME.len() + 2 + 4 + 12) as u8; // the CNAME's RDATA
        let txt = record(&[0xC0, target_offset], TYPE_TXT, b"\x05hello");
        let msg = reply(OK, &[cname, txt]);
        assert_eq!(read_name(&msg, target_offset as usize).unwrap().0, "x.example.com");
        assert_eq!(parse_reply(&msg, 7, NAME).unwrap(), vec!["hello"]);
    }

    #[test]
    fn nxdomain_and_empty_answers_mean_no_records() {
        assert_eq!(parse_reply(&reply(0x8183, &[]), 7, NAME), Err(DnsError::NoRecords));
        assert_eq!(parse_reply(&reply(OK, &[]), 7, NAME), Err(DnsError::NoRecords));
        let only_cname = record(&QUESTION, 5, &QUESTION);
        assert_eq!(parse_reply(&reply(OK, &[only_cname]), 7, NAME), Err(DnsError::NoRecords));
    }

    #[test]
    fn failures_and_mismatches_are_unavailable() {
        let unavailable = |result: Result<Vec<String>, DnsError>| matches!(result, Err(DnsError::Unavailable(_)));
        assert!(unavailable(parse_reply(&reply(0x8182, &[]), 7, NAME)), "SERVFAIL");
        assert!(unavailable(parse_reply(&reply(OK, &[]), 8, NAME)), "id");
        assert!(unavailable(parse_reply(&reply(0x0100, &[]), 7, NAME)), "not a response");
        assert!(unavailable(parse_reply(&reply(OK, &[]), 7, "default._bimi.other.com")), "question");
        assert!(unavailable(parse_reply(&[0, 7, 0x81], 7, NAME)), "short");
        assert!(unavailable(parse_reply(&reply(0x8380, &[]), 7, NAME)), "truncated without data");
    }

    #[test]
    fn truncated_data_is_refused_unless_flagged() {
        let full = reply(OK, &[record(&QUESTION, TYPE_TXT, b"\x05hello"), record(&QUESTION, TYPE_TXT, b"\x05world")]);
        let cut = &full[..full.len() - 3];
        assert!(matches!(parse_reply(cut, 7, NAME), Err(DnsError::Unavailable(_))));
        let mut flagged = cut.to_vec();
        flagged[2..4].copy_from_slice(&0x8380u16.to_be_bytes());
        assert_eq!(parse_reply(&flagged, 7, NAME).unwrap(), vec!["hello"], "TC: keep what came");
        let bad_string = reply(OK, &[record(&QUESTION, TYPE_TXT, b"\x09short")]);
        assert!(matches!(parse_reply(&bad_string, 7, NAME), Err(DnsError::Unavailable(_))));
    }

    #[test]
    fn pointer_loops_and_out_of_bounds_pointers_are_caught() {
        let mut msg = reply(OK, &[]);
        let at = msg.len();
        msg.extend_from_slice(&[0xC0, at as u8]);
        assert!(matches!(read_name(&msg, at), Err(DnsError::Unavailable(_))));
        let looped = {
            let mut m = reply(OK, &[]);
            let at = m.len() as u8;
            m.extend_from_slice(&record(&[0xC0, at], TYPE_TXT, b"\x01a"));
            m[6..8].copy_from_slice(&1u16.to_be_bytes());
            m
        };
        assert!(matches!(parse_reply(&looped, 7, NAME), Err(DnsError::Unavailable(_))));
        assert!(matches!(read_name(&[0xC0, 0xFF], 0), Err(DnsError::Unavailable(_))));
        assert!(matches!(read_name(&[0x40], 0), Err(DnsError::Unavailable(_))));
        assert!(matches!(read_name(&[3, b'a'], 0), Err(DnsError::Unavailable(_))));
    }

    #[test]
    fn resolv_conf_lists_nameservers() {
        let text = "# comment\nsearch lan\nnameserver 192.168.1.1\nnameserver  2001:db8::1 \n\
                    nameserver fe80::1%en0\nnameserver\noptions ndots:1\n";
        let servers: Vec<String> = parse_resolv_conf(text).iter().map(ToString::to_string).collect();
        assert_eq!(servers, vec!["192.168.1.1:53", "[2001:db8::1]:53"]);
    }

    #[test]
    fn ids_vary() {
        let ids: std::collections::HashSet<u16> = (0..64).map(|_| random_id()).collect();
        assert!(ids.len() > 50);
    }

    #[test]
    fn no_nameserver_is_unavailable() {
        assert!(matches!(UdpResolver::with_servers(Vec::new()).txt(NAME), Err(DnsError::Unavailable(_))));
        let limit = Duration::from_secs(1);
        assert!(matches!(
            UdpResolver::with_servers(Vec::new()).mx("example.com", limit),
            Err(DnsError::Unavailable(_))
        ));
    }

    /// Build a reply to an MX query for `example.com` with id 9.
    ///
    /// Inputs: the header flags and the encoded answer records. Returns the bytes.
    fn mx_reply(flags: u16, answers: &[Vec<u8>]) -> Vec<u8> {
        let mut msg = build_query(9, "example.com", TYPE_MX).unwrap();
        msg[2..4].copy_from_slice(&flags.to_be_bytes());
        msg[6..8].copy_from_slice(&(answers.len() as u16).to_be_bytes());
        for answer in answers {
            msg.extend_from_slice(answer);
        }
        msg
    }

    /// The question an [`mx_reply`] answers.
    const MX_QUESTION: Question<'static> = Question { id: 9, name: "example.com", kind: TYPE_MX };

    #[test]
    fn mx_queries_ask_for_type_15() {
        let packet = build_query(9, "example.com", TYPE_MX).unwrap();
        assert_eq!(&packet[packet.len() - 4..], &[0, 15, 0, 1]);
    }

    #[test]
    fn mx_answers_give_their_exchange_hosts() {
        // Preference 10, "ASPMX.L.GOOGLE.COM" spelled out; preference 20, "mx" + pointer to "example.com".
        let spelled = record(&QUESTION, TYPE_MX, b"\x00\x0A\x05ASPMX\x01L\x06GOOGLE\x03COM\x00");
        let pointed = record(&QUESTION, TYPE_MX, &[0, 20, 2, b'm', b'x', 0xC0, 0x0C]);
        let cname = record(&QUESTION, 5, &QUESTION);
        let hosts = parse_answers(&mx_reply(OK, &[cname, spelled, pointed]), &MX_QUESTION, mx_data).unwrap();
        assert_eq!(hosts, vec![(10, "aspmx.l.google.com".to_string()), (20, "mx.example.com".to_string())]);
    }

    /// Answer every question a resolver asks a local nameserver.
    ///
    /// Inputs: the answer records and how many questions to answer. Returns
    /// the nameserver's address.
    fn nameserver(answers: Vec<Vec<u8>>, questions: usize) -> SocketAddr {
        let socket = UdpSocket::bind("127.0.0.1:0").unwrap();
        let address = socket.local_addr().unwrap();
        std::thread::spawn(move || {
            let mut buf = [0u8; 512];
            for _ in 0..questions {
                let (read, from) = socket.recv_from(&mut buf).unwrap();
                let mut msg = buf[..read].to_vec();
                msg[2..4].copy_from_slice(&OK.to_be_bytes());
                msg[6..8].copy_from_slice(&(answers.len() as u16).to_be_bytes());
                msg.extend(answers.concat());
                socket.send_to(&msg, from).unwrap();
            }
        });
        address
    }

    #[test]
    fn the_preferred_exchange_comes_first() {
        let second = record(&QUESTION, TYPE_MX, &[0, 20, 1, b'b', 0xC0, 0x0C]);
        let first = record(&QUESTION, TYPE_MX, &[0, 5, 1, b'a', 0xC0, 0x0C]);
        let resolver = UdpResolver::with_servers(vec![nameserver(vec![second, first], 1)]);
        let hosts = resolver.mx("example.com", Duration::from_secs(5)).unwrap();
        assert_eq!(hosts, vec!["a.example.com", "b.example.com"]);
    }

    #[test]
    fn srv_records_name_a_services_servers() {
        // Priority 1, weight 2, port 993, "imap" + pointer to "example.com" after "_imaps._tcp".
        let name = "_imaps._tcp.example.com";
        let target = [&[0, 1, 0, 2, 0x03, 0xE1, 4][..], b"imap", &[0xC0, 12 + 12]].concat();
        let none = record(&QUESTION, TYPE_SRV, &[0, 0, 0, 0, 0, 0, 0]);
        let resolver =
            UdpResolver::with_servers(vec![nameserver(vec![record(&QUESTION, TYPE_SRV, &target), none], 1)]);
        let records = resolver.srv(name, Duration::from_secs(5)).unwrap();
        let imap = SrvRecord { priority: 1, weight: 2, port: 993, target: "imap.example.com".into() };
        assert_eq!(records, vec![imap, SrvRecord { priority: 0, weight: 0, port: 0, target: String::new() }]);
        for bad in [&[0u8, 1, 0, 2, 3, 0xE1][..], &[0, 1], &[], &[0, 1, 0, 2, 3, 0xE1, 9, b'a']] {
            let resolver = UdpResolver::with_servers(vec![nameserver(vec![record(&QUESTION, TYPE_SRV, bad)], 1)]);
            let result = resolver.srv(name, Duration::from_secs(5));
            assert!(matches!(result, Err(DnsError::Unavailable(_))), "{bad:?}: {result:?}");
        }
    }

    #[test]
    fn mx_replies_without_records_or_with_bad_ones_are_refused() {
        assert_eq!(parse_answers(&mx_reply(OK, &[]), &MX_QUESTION, mx_data), Err(DnsError::NoRecords));
        assert_eq!(parse_answers(&mx_reply(0x8183, &[]), &MX_QUESTION, mx_data), Err(DnsError::NoRecords));
        let unavailable = |result: Result<Vec<(u16, String)>, DnsError>| matches!(result, Err(DnsError::Unavailable(_)));
        let short = record(&QUESTION, TYPE_MX, &[0, 10]);
        assert!(unavailable(parse_answers(&mx_reply(OK, &[short]), &MX_QUESTION, mx_data)), "no host");
        let overrun = record(&QUESTION, TYPE_MX, &[0, 10, 5, b'a']);
        assert!(unavailable(parse_answers(&mx_reply(OK, &[overrun]), &MX_QUESTION, mx_data)), "host past the record");
        // A TXT answer to an MX question is skipped; a reply to a TXT question does not match.
        let txt = record(&QUESTION, TYPE_TXT, b"\x05hello");
        assert_eq!(parse_answers(&mx_reply(OK, &[txt]), &MX_QUESTION, mx_data), Err(DnsError::NoRecords));
        let as_txt = Question { id: 9, name: "example.com", kind: TYPE_TXT };
        assert!(unavailable(parse_answers(&mx_reply(OK, &[]), &as_txt, mx_data)), "question type");
    }
}
