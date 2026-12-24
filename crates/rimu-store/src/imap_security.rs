//! How the connection to an IMAP server is encrypted.

/// Port on which IMAP servers start in clear and offer STARTTLS.
const STARTTLS_PORT: u16 = 143;

/// How the connection to an IMAP server is encrypted.
///
/// There is no kind for a connection without TLS: a server that offers none
/// is not used.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub enum ImapSecurity {
    /// TLS from the first byte, normally on port 993.
    #[default]
    Tls,
    /// The connection starts in clear and must be turned into TLS with
    /// STARTTLS before anything else is said, normally on port 143.
    StartTls,
}

impl ImapSecurity {
    /// Every kind, for iteration in tests.
    pub const ALL: [ImapSecurity; 2] = [ImapSecurity::Tls, ImapSecurity::StartTls];

    /// The kind a port stands for when nothing else says it.
    ///
    /// Input: the server's port. Returns STARTTLS for 143 and TLS from the
    /// first byte for 993 and every other port.
    pub fn for_port(port: u16) -> Self {
        if port == STARTTLS_PORT {
            ImapSecurity::StartTls
        } else {
            ImapSecurity::Tls
        }
    }

    /// The kind's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            ImapSecurity::Tls => "tls",
            ImapSecurity::StartTls => "starttls",
        }
    }

    /// Parse a stored kind name.
    ///
    /// Input: the database text. Returns the kind, or `None` for an unknown
    /// name.
    pub fn parse(text: &str) -> Option<Self> {
        ImapSecurity::ALL.into_iter().find(|kind| kind.as_str() == text)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_kind_round_trips() {
        for kind in ImapSecurity::ALL {
            assert_eq!(ImapSecurity::parse(kind.as_str()), Some(kind));
        }
        assert_eq!(ImapSecurity::parse("plain"), None);
    }

    #[test]
    fn only_port_143_stands_for_starttls() {
        assert_eq!(ImapSecurity::for_port(143), ImapSecurity::StartTls);
        for port in [993, 1143, 1993, 1] {
            assert_eq!(ImapSecurity::for_port(port), ImapSecurity::Tls, "{port}");
        }
    }
}
