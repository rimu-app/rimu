//! Setting up an account: guessing its servers and checking a login.

use rimu_store::ImapSecurity;

use crate::connect::{connect_tls, login_with, ImapServer};
use crate::credential::Credential;
use crate::error::Result;
use crate::smtp::{connect_smtp_with, SmtpServer};

/// The servers of a mail account.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerSettings {
    /// IMAP server.
    pub imap: ImapServer,
    /// SMTP submission server.
    pub smtp: SmtpServer,
}

/// Known providers: e-mail domains and their IMAP and SMTP hosts.
const PROVIDERS: &[(&[&str], &str, &str)] = &[
    (&["gmail.com", "googlemail.com"], "imap.gmail.com", "smtp.gmail.com"),
    (&["fastmail.com", "fastmail.fm", "sent.com"], "imap.fastmail.com", "smtp.fastmail.com"),
    (&["icloud.com", "me.com", "mac.com"], "imap.mail.me.com", "smtp.mail.me.com"),
    (&["outlook.com", "hotmail.com", "live.com", "msn.com"], "outlook.office365.com", "smtp-mail.outlook.com"),
    (&["yahoo.com", "ymail.com"], "imap.mail.yahoo.com", "smtp.mail.yahoo.com"),
    (&["yandex.ru", "yandex.com", "ya.ru"], "imap.yandex.com", "smtp.yandex.com"),
    (&["mail.ru", "inbox.ru", "list.ru", "bk.ru"], "imap.mail.ru", "smtp.mail.ru"),
];

/// Host for which SMTP submission uses STARTTLS on 587 instead of implicit TLS.
const STARTTLS_SMTP_HOSTS: &[&str] = &["smtp.mail.me.com", "smtp-mail.outlook.com"];

/// Guess the servers for an e-mail address.
///
/// Input: the address. Known providers get their published hosts; any other
/// domain gets the conventional `imap.<domain>` and `smtp.<domain>`. IMAP is
/// always port 993 with TLS from the first byte; SMTP is 465, or 587 where the provider only offers
/// STARTTLS. Returns the guess for the user to confirm or edit.
pub fn guess_servers(email: &str) -> ServerSettings {
    let domain = email.rsplit_once('@').map_or("", |(_, domain)| domain).trim().to_lowercase();
    known_servers(&domain).unwrap_or_else(|| usual_servers(format!("imap.{domain}"), format!("smtp.{domain}")))
}

/// The servers of a known provider.
///
/// Input: the mail domain in lower case. Returns the hosts its provider
/// publishes, or `None` for a domain that is not in [`PROVIDERS`].
pub(crate) fn known_servers(domain: &str) -> Option<ServerSettings> {
    let (_, imap, smtp) = PROVIDERS.iter().find(|(domains, _, _)| domains.contains(&domain))?;
    Some(usual_servers(imap.to_string(), smtp.to_string()))
}

/// Settings with the usual ports for two hosts.
///
/// Inputs: the IMAP and the SMTP host. Returns IMAP with TLS on 993, and
/// SMTP on 465, or on 587 for the hosts that only offer STARTTLS.
fn usual_servers(imap_host: String, smtp_host: String) -> ServerSettings {
    let smtp_port = if STARTTLS_SMTP_HOSTS.contains(&smtp_host.as_str()) { 587 } else { 465 };
    ServerSettings {
        imap: ImapServer { host: imap_host, port: 993, security: ImapSecurity::Tls },
        smtp: SmtpServer { host: smtp_host, port: smtp_port },
    }
}

/// The servers of an account that signs in with Google.
///
/// Gmail's hosts serve every Google account, including Google Workspace
/// accounts on their own domain, so the address's domain is not consulted.
pub fn google_servers() -> ServerSettings {
    ServerSettings {
        imap: ImapServer { host: "imap.gmail.com".to_string(), port: 993, security: ImapSecurity::Tls },
        smtp: SmtpServer { host: "smtp.gmail.com".to_string(), port: 465 },
    }
}

/// The servers of an account that signs in with Microsoft (Outlook.com or
/// Microsoft 365).
///
/// The hosts Microsoft publishes for Outlook.com with OAuth: IMAP on
/// `outlook.office365.com:993` and SMTP on `smtp-mail.outlook.com:587` with
/// STARTTLS. They are the guess for an outlook.com address, and the address's
/// own domain is not consulted, so a Microsoft 365 domain gets them too.
pub fn microsoft_servers() -> ServerSettings {
    guess_servers("you@outlook.com")
}

/// Check that an account's servers accept its credentials.
///
/// Inputs: the servers, the user name and the password or OAuth token. Logs in to IMAP and
/// to SMTP and logs out again; nothing is read or changed. Returns the first
/// failure: [`crate::SyncError::Login`] for refused credentials, a network or
/// TLS error otherwise.
pub async fn check_login(settings: &ServerSettings, username: &str, credential: &Credential) -> Result<()> {
    let connection = connect_tls(&settings.imap).await?;
    let mut session = login_with(connection, username, credential).await?;
    // A failed LOGOUT does not matter: the login itself succeeded.
    let _ = session.logout().await;
    let client = connect_smtp_with(&settings.smtp, username, credential).await?;
    let _ = client.quit().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn google_accounts_use_gmail_hosts_whatever_their_domain() {
        assert_eq!(google_servers(), guess_servers("someone@gmail.com"));
        assert_ne!(google_servers(), guess_servers("someone@workspace.example"));
    }

    #[test]
    fn microsoft_accounts_use_outlook_hosts_whatever_their_domain() {
        let servers = microsoft_servers();
        assert_eq!((servers.imap.host.as_str(), servers.imap.port), ("outlook.office365.com", 993));
        assert_eq!((servers.smtp.host.as_str(), servers.smtp.port), ("smtp-mail.outlook.com", 587), "STARTTLS");
        assert_eq!(servers, guess_servers("someone@hotmail.com"));
    }

    #[test]
    fn known_providers_and_the_fallback() {
        let gmail = guess_servers("Someone@Gmail.com");
        assert_eq!((gmail.imap.host.as_str(), gmail.imap.port), ("imap.gmail.com", 993));
        assert_eq!((gmail.smtp.host.as_str(), gmail.smtp.port), ("smtp.gmail.com", 465));
        let icloud = guess_servers("a@icloud.com");
        assert_eq!((icloud.imap.host.as_str(), icloud.smtp.port), ("imap.mail.me.com", 587));
        let own = guess_servers("me@example.org");
        assert_eq!(
            (own.imap.host.as_str(), own.smtp.host.as_str(), own.smtp.port),
            ("imap.example.org", "smtp.example.org", 465)
        );
        assert_eq!(guess_servers("no-at-sign").imap.host, "imap.");
    }
}
