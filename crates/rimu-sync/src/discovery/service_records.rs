//! Choosing an address's servers from the SRV records of its domain
//! (RFC 6186, and RFC 8314 5.1 for `_submissions`).

use rimu_logo::{ascii_host, SrvRecord};
use rimu_store::ImapSecurity;

use crate::connect::ImapServer;
use crate::setup::ServerSettings;
use crate::smtp::SmtpServer;

/// The SRV records of a domain that name mail servers; empty where the
/// domain has none.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub(crate) struct ServiceRecords {
    /// `_imaps._tcp`: IMAP with TLS from the first byte.
    pub(crate) imaps: Vec<SrvRecord>,
    /// `_imap._tcp`: IMAP with STARTTLS.
    pub(crate) imap: Vec<SrvRecord>,
    /// `_submissions._tcp`: sending with TLS from the first byte.
    pub(crate) submissions: Vec<SrvRecord>,
    /// `_submission._tcp`: sending with STARTTLS.
    pub(crate) submission: Vec<SrvRecord>,
}

impl ServiceRecords {
    /// The servers the records name.
    ///
    /// TLS from the first byte is preferred to STARTTLS, as RFC 8314 asks. A
    /// sending server must use the encryption its port stands for in Rimu
    /// (TLS from the first byte on 465, STARTTLS elsewhere). Returns `None`
    /// unless there is a usable server for both.
    pub(crate) fn servers(&self) -> Option<ServerSettings> {
        let imap = |records: &[SrvRecord], security: ImapSecurity| {
            by_preference(records).into_iter().next().map(|(host, port)| ImapServer { host, port, security })
        };
        let smtp = |records: &[SrvRecord], with_tls: bool| {
            let servers = by_preference(records).into_iter().map(|(host, port)| SmtpServer { host, port });
            servers.into_iter().find(|server| server.starts_with_tls() == with_tls)
        };
        Some(ServerSettings {
            imap: imap(&self.imaps, ImapSecurity::Tls).or_else(|| imap(&self.imap, ImapSecurity::StartTls))?,
            smtp: smtp(&self.submissions, true).or_else(|| smtp(&self.submission, false))?,
        })
    }
}

/// The usable targets of a service, best first.
///
/// Input: its records. Lowest priority first, then the highest weight: the
/// weights are for spreading load, and a stored setting should be the same
/// every time. Returns host names (ASCII) and ports; a record that says the
/// service does not exist (target `.`), and one with an invalid host or
/// port, is left out.
fn by_preference(records: &[SrvRecord]) -> Vec<(String, u16)> {
    let mut sorted: Vec<&SrvRecord> = records.iter().collect();
    sorted.sort_by_key(|record| (record.priority, std::cmp::Reverse(record.weight)));
    sorted
        .into_iter()
        .filter(|record| record.port != 0)
        .filter_map(|record| Some((ascii_host(&record.target)?, record.port)))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A record.
    fn srv(priority: u16, weight: u16, port: u16, target: &str) -> SrvRecord {
        SrvRecord { priority, weight, port, target: target.to_string() }
    }

    #[test]
    fn tls_comes_before_starttls_and_low_priorities_first() {
        let records = ServiceRecords {
            imaps: vec![
                srv(10, 5, 993, "b.example.org"),
                srv(0, 1, 993, "c.example.org"),
                srv(0, 9, 993, "a.example.org"),
            ],
            imap: vec![srv(0, 0, 143, "clear.example.org")],
            submissions: vec![srv(0, 0, 465, "smtp.example.org")],
            submission: vec![srv(0, 0, 587, "submit.example.org")],
        };
        let found = records.servers().unwrap();
        assert_eq!(found.imap, ImapServer { host: "a.example.org".into(), port: 993, security: ImapSecurity::Tls });
        assert_eq!(found.smtp, SmtpServer { host: "smtp.example.org".into(), port: 465 });
    }

    #[test]
    fn a_service_that_does_not_exist_gives_way_to_the_other() {
        let records = ServiceRecords {
            imaps: vec![srv(0, 0, 0, "")],
            imap: vec![srv(0, 0, 143, "mail.example.org")],
            // A TLS port Rimu cannot tell from a STARTTLS one.
            submissions: vec![srv(0, 0, 2465, "mail.example.org")],
            submission: vec![srv(0, 0, 465, "odd.example.org"), srv(5, 0, 587, "mail.example.org")],
        };
        let found = records.servers().unwrap();
        assert_eq!((found.imap.port, found.imap.security), (143, ImapSecurity::StartTls));
        assert_eq!(found.smtp, SmtpServer { host: "mail.example.org".into(), port: 587 });
    }

    #[test]
    fn both_services_and_valid_hosts_are_needed() {
        assert_eq!(ServiceRecords::default().servers(), None);
        let only_imap = ServiceRecords { imaps: vec![srv(0, 0, 993, "imap.example.org")], ..Default::default() };
        assert_eq!(only_imap.servers(), None);
        for bad in ["localhost", "10.0.0.1", "a_b.example.org", "."] {
            let records = ServiceRecords {
                imaps: vec![srv(0, 0, 993, bad)],
                submissions: vec![srv(0, 0, 465, "smtp.example.org")],
                ..Default::default()
            };
            assert_eq!(records.servers(), None, "{bad}");
        }
    }
}
