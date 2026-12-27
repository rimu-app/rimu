//! Reading a published mail configuration: the XML file a mail domain or
//! Mozilla's provider database gives (`clientConfig`, version 1.1).
//!
//! Format: <https://datatracker.ietf.org/doc/draft-ietf-mailmaint-autoconfig/>
//! and, for what Thunderbird reads, `readFromXML.sys.mjs` in its sources. The
//! file is somebody else's input: a document type (the only place to define
//! entities) is refused, as is any entity XML does not define itself, and
//! depth, text and the number of servers are limited.

use quick_xml::escape::resolve_predefined_entity;
use quick_xml::events::{BytesRef, BytesStart, Event};
use quick_xml::Reader;
use rimu_store::ImapSecurity;

use super::address::MailAddress;
use crate::connect::ImapServer;
use crate::setup::ServerSettings;
use crate::smtp::SmtpServer;

/// Deepest nesting read; the elements used are at depth 4.
const MAX_DEPTH: usize = 16;
/// Most servers read from one file.
const MAX_SERVERS: usize = 64;
/// Longest text of one field.
const MAX_TEXT: usize = 1024;
/// Where the servers are listed.
const SERVERS_IN: [&str; 2] = ["clientConfig", "emailProvider"];

/// Whether a listed server receives or sends mail.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Direction {
    /// `incomingServer`.
    Incoming,
    /// `outgoingServer`.
    Outgoing,
}

/// How a listed server is encrypted.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Encryption {
    /// TLS from the first byte (`SSL`).
    Tls,
    /// TLS after STARTTLS.
    StartTls,
}

/// One server as the file lists it, not checked yet.
#[derive(Debug, Clone, PartialEq, Eq)]
struct ListedServer {
    /// Whether it receives or sends.
    direction: Direction,
    /// Its `type`: `imap`, `pop3`, `smtp`, ...
    kind: String,
    /// The host name, with placeholders.
    host: String,
    /// The port as written.
    port: String,
    /// The user name, with placeholders.
    username: String,
    /// The `socketType` values, best first.
    sockets: Vec<String>,
    /// The `authentication` values, best first.
    authentications: Vec<String>,
}

impl ListedServer {
    /// A server without any of its fields.
    ///
    /// Inputs: the direction and the element that starts it. Returns the
    /// server with its `type`.
    fn new(direction: Direction, element: &BytesStart<'_>) -> Option<Self> {
        let kind = element.try_get_attribute("type").ok()??;
        Some(Self {
            direction,
            kind: kind.value.trim().to_ascii_lowercase(),
            host: String::new(),
            port: String::new(),
            username: String::new(),
            sockets: Vec::new(),
            authentications: Vec::new(),
        })
    }

    /// Take the text of one of the server's fields.
    ///
    /// Inputs: the element's name and its text. The first host, port and
    /// user name count; other elements are ignored.
    fn take(&mut self, field: &str, text: &str) {
        let first = |slot: &mut String| {
            if slot.is_empty() {
                *slot = text.to_string();
            }
        };
        match field {
            "hostname" => first(&mut self.host),
            "port" => first(&mut self.port),
            "username" => first(&mut self.username),
            "socketType" => self.sockets.push(text.to_string()),
            "authentication" => self.authentications.push(text.to_string()),
            // Deliberate fallback: the format has more fields and may grow.
            _ => {}
        }
    }

    /// The first encryption listed that Rimu knows.
    ///
    /// Returns `None` for a server that only works in clear (`plain`), which
    /// is never used.
    fn encryption(&self) -> Option<Encryption> {
        self.sockets.iter().find_map(|socket| match socket.to_ascii_uppercase().as_str() {
            "SSL" => Some(Encryption::Tls),
            "STARTTLS" => Some(Encryption::StartTls),
            // Deliberate fallback: `plain` and anything a newer format may add.
            _ => None,
        })
    }

    /// Whether the server takes a password, sent through TLS.
    ///
    /// `plain` is the former name of `password-cleartext`. Servers that take
    /// only a challenge-response scheme, OAuth or a certificate do not count.
    fn takes_password(&self) -> bool {
        self.authentications
            .iter()
            .any(|way| way.eq_ignore_ascii_case("password-cleartext") || way.eq_ignore_ascii_case("plain"))
    }

    /// The server's address when Rimu can use it.
    ///
    /// Inputs: the direction and type wanted and the address the servers are
    /// for. Returns the host, port and encryption; `None` for another kind of
    /// server, one without TLS or password sign-in, and an invalid host or port.
    fn usable(&self, direction: Direction, kind: &str, address: &MailAddress) -> Option<(String, u16, Encryption)> {
        if self.direction != direction || self.kind != kind || !self.takes_password() {
            return None;
        }
        let port = self.port.parse::<u16>().ok().filter(|port| *port != 0)?;
        Some((address.published_host(&self.host)?, port, self.encryption()?))
    }
}

/// The servers of a published configuration.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct PublishedServers {
    /// The servers.
    pub(crate) servers: ServerSettings,
    /// The user name when it is not the address.
    pub(crate) username: Option<String>,
}

/// Choose the servers for an address from a published configuration.
///
/// Inputs: the file and the address. Servers count in the order of the file,
/// which is the provider's preference: the first IMAP server and the first
/// SMTP server with TLS or STARTTLS and a password, preferring an SMTP
/// server with the IMAP server's user name, since an account has one name
/// for both. An SMTP server must use the encryption its port stands for in
/// Rimu (TLS from the first byte on 465, STARTTLS elsewhere). Returns `None`
/// when the file cannot be read or lacks either server.
pub(crate) fn published_servers(file: &[u8], address: &MailAddress) -> Option<PublishedServers> {
    let listed = listed_servers(&String::from_utf8_lossy(file))?;
    let (imap, imap_username) = listed.iter().find_map(|server| {
        let (host, port, encryption) = server.usable(Direction::Incoming, "imap", address)?;
        let security = match encryption {
            Encryption::Tls => ImapSecurity::Tls,
            Encryption::StartTls => ImapSecurity::StartTls,
        };
        Some((ImapServer { host, port, security }, address.published_username(&server.username)))
    })?;
    let mut senders = listed.iter().filter_map(|server| {
        let (host, port, encryption) = server.usable(Direction::Outgoing, "smtp", address)?;
        let smtp = SmtpServer { host, port };
        (smtp.starts_with_tls() == (encryption == Encryption::Tls))
            .then(|| (smtp, address.published_username(&server.username)))
    });
    let first = senders.next()?;
    let smtp = if first.1 == imap_username {
        first.0
    } else {
        senders.find(|(_, username)| *username == imap_username).map_or(first.0, |(smtp, _)| smtp)
    };
    Some(PublishedServers { servers: ServerSettings { imap, smtp }, username: imap_username })
}

/// Read the servers a configuration lists.
///
/// Input: the XML text. Returns the servers of its `emailProvider` in
/// order; `None` for text that is not a complete, well-formed configuration
/// within the limits, one with a document type, or one with an unknown entity.
fn listed_servers(xml: &str) -> Option<Vec<ListedServer>> {
    let mut reader = Reader::from_str(xml);
    // The names of the open elements, outermost first.
    let mut open: Vec<String> = Vec::new();
    let mut servers: Vec<ListedServer> = Vec::new();
    // Whether the last of `servers` is still open, and the text of its open field.
    let mut in_server = false;
    let mut text = String::new();
    let mut seen_root = false;
    let field_depth = SERVERS_IN.len() + 2;
    loop {
        match reader.read_event().ok()? {
            Event::Start(element) => {
                let name = element.local_name().as_ref().to_string();
                if open == SERVERS_IN {
                    if let Some(direction) = direction_of(&name) {
                        if servers.len() == MAX_SERVERS {
                            return None;
                        }
                        servers.push(ListedServer::new(direction, &element)?);
                        in_server = true;
                    }
                }
                if open.is_empty() {
                    if seen_root || name != SERVERS_IN[0] {
                        return None;
                    }
                    seen_root = true;
                }
                open.push(name);
                if open.len() > MAX_DEPTH {
                    return None;
                }
                if open.len() == field_depth {
                    text.clear();
                }
            }
            Event::End(_) => {
                if in_server && open.len() == field_depth {
                    servers.last_mut()?.take(open.last()?, text.trim());
                } else if open.len() < field_depth {
                    in_server = false;
                }
                open.pop()?;
            }
            Event::Text(part) if in_server && open.len() == field_depth => push(&mut text, &part)?,
            Event::CData(part) if in_server && open.len() == field_depth => push(&mut text, &part)?,
            Event::GeneralRef(reference) => push(&mut text, &resolved(&reference)?)?,
            Event::DocType(_) => return None,
            Event::Eof => return (seen_root && open.is_empty()).then_some(servers),
            Event::Text(_) | Event::CData(_) | Event::Empty(_) | Event::Comment(_) | Event::Decl(_) | Event::PI(_) => {}
        }
    }
}

/// Which direction an element lists a server for.
///
/// Input: the element's name. Returns `None` for any other element.
fn direction_of(element: &str) -> Option<Direction> {
    match element {
        "incomingServer" => Some(Direction::Incoming),
        "outgoingServer" => Some(Direction::Outgoing),
        // Deliberate fallback: `domain`, `displayName` and whatever else a provider has.
        _ => None,
    }
}

/// Add to the text of a field.
///
/// Inputs: the text so far and the part. Returns `None` when it gets too long.
fn push(text: &mut String, part: &str) -> Option<()> {
    text.push_str(part);
    (text.len() <= MAX_TEXT).then_some(())
}

/// The text a reference such as `&amp;` or `&#64;` stands for.
///
/// Input: the reference. Returns `None` for one XML does not define itself.
fn resolved(reference: &BytesRef<'_>) -> Option<String> {
    match reference.resolve_char_ref() {
        Ok(Some(character)) => Some(character.to_string()),
        Ok(None) => resolve_predefined_entity(reference).map(str::to_string),
        Err(_) => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// One listed server as XML.
    ///
    /// Inputs: the element, its type, host, port, socket type, authentication and user name.
    fn server(element: &str, kind: &str, host: &str, port: u16, socket: &str, way: &str, user: &str) -> String {
        format!(
            "<{element} type=\"{kind}\"><hostname>{host}</hostname><port>{port}</port><socketType>{socket}</socketType>\
             <username>{user}</username><authentication>{way}</authentication></{element}>"
        )
    }

    /// A whole file with the given servers.
    fn file(servers: &[String]) -> String {
        format!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!-- made up -->\n<clientConfig version=\"1.1\">\n\
             <emailProvider id=\"example.org\"><domain>example.org</domain><displayName>Mail &amp; more</displayName>\n\
             {}\n<documentation url=\"https://example.org/\"><descr lang=\"en\">How</descr></documentation>\
             </emailProvider><webMail><loginPage url=\"https://example.org/\"/></webMail></clientConfig>\n",
            servers.concat()
        )
    }

    /// Choose from a file for `anna@example.org`.
    fn chosen(xml: &str) -> Option<PublishedServers> {
        published_servers(xml.as_bytes(), &MailAddress::parse("anna@example.org").unwrap())
    }

    const IN: &str = "incomingServer";
    const OUT: &str = "outgoingServer";
    const PW: &str = "password-cleartext";
    const ADDRESS: &str = "%EMAILADDRESS%";

    /// A usual SMTP server.
    fn smtp() -> String {
        server(OUT, "smtp", "smtp.example.org", 465, "SSL", PW, ADDRESS)
    }

    #[test]
    fn the_first_usable_servers_are_chosen() {
        let xml = file(&[
            server(IN, "pop3", "pop.example.org", 995, "SSL", PW, ADDRESS),
            server(IN, "imap", "clear.example.org", 143, "plain", PW, ADDRESS),
            server(IN, "imap", "oauth.example.org", 993, "SSL", "OAuth2", ADDRESS),
            server(IN, "imap", "crypt.example.org", 993, "SSL", "password-encrypted", ADDRESS),
            server(IN, "imap", " IMAP.%EMAILDOMAIN% ", 143, "STARTTLS", PW, ADDRESS),
            server(IN, "imap", "later.example.org", 993, "SSL", PW, ADDRESS),
            server(OUT, "smtp", "clear.example.org", 25, "plain", PW, ADDRESS),
            server(OUT, "smtp", "open.example.org", 587, "STARTTLS", "none", ADDRESS),
            server(OUT, "smtp", "odd.example.org", 2465, "SSL", PW, ADDRESS),
            server(OUT, "smtp", "odd.example.org", 465, "STARTTLS", PW, ADDRESS),
            server(OUT, "smtp", "smtp.example.org", 587, "STARTTLS", PW, ADDRESS),
        ]);
        let found = chosen(&xml).unwrap();
        assert_eq!(
            found.servers.imap,
            ImapServer { host: "imap.example.org".into(), port: 143, security: ImapSecurity::StartTls }
        );
        assert_eq!(found.servers.smtp, SmtpServer { host: "smtp.example.org".into(), port: 587 });
        assert_eq!(found.username, None);
    }

    #[test]
    fn a_server_may_list_several_ways() {
        let imap =
            "<incomingServer type=\"imap\"><hostname><![CDATA[imap.example.org]]></hostname><port>99&#51;</port>\
                    <socketType>future</socketType><socketType>SSL</socketType><username>%EMAILLOCALPART%</username>\
                    <authentication>OAuth2</authentication><authentication>plain</authentication>\
                    <pop3><hostname>nested.example.org</hostname></pop3></incomingServer>";
        let named = server(OUT, "smtp", "second.example.org", 465, "SSL", PW, "%EMAILLOCALPART%");
        let found = chosen(&file(&[imap.to_string(), smtp(), named])).unwrap();
        assert_eq!((found.servers.imap.host.as_str(), found.servers.imap.port), ("imap.example.org", 993));
        assert_eq!(found.username.as_deref(), Some("anna"));
        assert_eq!(found.servers.smtp.host, "second.example.org", "the one with the same user name");
        let found = chosen(&file(&[imap.to_string(), smtp()])).unwrap();
        assert_eq!(found.servers.smtp.host, "smtp.example.org", "better than none");
    }

    #[test]
    fn a_file_without_both_servers_is_no_answer() {
        let imap = server(IN, "imap", "imap.example.org", 993, "SSL", PW, ADDRESS);
        assert!(chosen(&file(&[imap.clone(), smtp()])).is_some());
        assert_eq!(chosen(&file(&[imap])), None);
        assert_eq!(chosen(&file(&[smtp()])), None);
        assert_eq!(chosen(&file(&[])), None);
        for (host, port) in [
            ("10.0.0.1", 993),
            ("localhost", 993),
            ("%EMAILLOCALPART%.example.org", 993),
            ("imap.example.org", 0),
            ("imap.example.org@evil.example", 993),
        ] {
            let imap = server(IN, "imap", host, port, "SSL", PW, ADDRESS);
            assert_eq!(chosen(&file(&[imap, smtp()])), None, "{host}:{port}");
        }
    }

    #[test]
    fn hostile_or_broken_files_are_refused() {
        let imap = server(IN, "imap", "imap.example.org", 993, "SSL", PW, ADDRESS);
        let good = file(&[imap.clone(), smtp()]);
        assert!(chosen(&good).is_some());
        let entity = "<!DOCTYPE clientConfig [<!ENTITY h \"imap.example.org\">]>";
        let deep = "<a>".repeat(40) + &"</a>".repeat(40);
        let long = server(IN, "imap", &"a".repeat(5000), 993, "SSL", PW, ADDRESS);
        let cases = [
            ("a document type", good.replacen("<clientConfig", &format!("{entity}<clientConfig"), 1)),
            ("an unknown entity", good.replacen("imap.example.org", "&h;", 1)),
            ("too deep", good.replacen("<domain>", &format!("{deep}<domain>"), 1)),
            ("too long", file(&[long, smtp()])),
            ("too many", file(&vec![imap; MAX_SERVERS + 1])),
            ("cut short", good[..good.len() - 20].to_string()),
            ("crossed tags", good.replacen("</hostname>", "</port>", 1)),
            ("a web page", "<!DOCTYPE html><html><body>Not found</body></html>".to_string()),
            ("a web page without a type", "<html><body>Not found</body></html>".to_string()),
            ("another root around it", format!("<x>{}</x>", &good[good.find("<clientConfig").unwrap()..])),
            ("no type", good.replacen(" type=\"imap\"", "", 1)),
            ("nothing", String::new()),
            ("text", "Not found".to_string()),
        ];
        for (what, xml) in cases {
            assert_eq!(chosen(&xml), None, "{what}");
        }
        assert_eq!(published_servers(&[0xFF, 0xFE, 0, 1], &MailAddress::parse("a@example.org").unwrap()), None);
    }
}
