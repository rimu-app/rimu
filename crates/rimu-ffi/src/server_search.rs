//! Finding the servers of a new account's address, for the user to confirm.

use crate::{server_info, Rimu, ServerInfo};

/// Where the servers of an address were found.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ServersSource {
    /// Rimu's own list of providers.
    KnownProvider,
    /// The domain's mail is hosted by Google: Gmail's servers.
    GoogleHosted,
    /// The domain's mail is hosted by Microsoft: Outlook's servers.
    MicrosoftHosted,
    /// The configuration the domain itself publishes.
    MailDomain,
    /// The domain's SRV records.
    ServiceRecords,
    /// Mozilla's provider database, under the domain.
    ProviderDatabase,
    /// Mozilla's provider database, under the domain of the mail exchange.
    MailExchange,
    /// Nothing was found: `imap.<domain>` and `smtp.<domain>`, which may not exist.
    Guess,
}

impl From<rimu_sync::ServersSource> for ServersSource {
    /// Convert for the bridge.
    fn from(source: rimu_sync::ServersSource) -> Self {
        match source {
            rimu_sync::ServersSource::KnownProvider => ServersSource::KnownProvider,
            rimu_sync::ServersSource::GoogleHosted => ServersSource::GoogleHosted,
            rimu_sync::ServersSource::MicrosoftHosted => ServersSource::MicrosoftHosted,
            rimu_sync::ServersSource::MailDomain => ServersSource::MailDomain,
            rimu_sync::ServersSource::ServiceRecords => ServersSource::ServiceRecords,
            rimu_sync::ServersSource::ProviderDatabase => ServersSource::ProviderDatabase,
            rimu_sync::ServersSource::MailExchange => ServersSource::MailExchange,
            rimu_sync::ServersSource::Guess => ServersSource::Guess,
        }
    }
}

/// The servers found for an address. A proposal for the form: nothing was
/// signed in to, and the user should see the servers before the password is
/// sent to them.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FoundServers {
    /// The servers.
    pub servers: ServerInfo,
    /// The user name to sign in with; empty when it is the address.
    pub username: String,
    /// Where they were found.
    pub source: ServersSource,
    /// Whether either server is neither the address's domain nor a name
    /// under it, so that the password goes to somebody else than the domain.
    /// Usual for hosted mail.
    pub outside_domain: bool,
}

impl From<rimu_sync::FoundServers> for FoundServers {
    /// Convert for the bridge.
    fn from(found: rimu_sync::FoundServers) -> Self {
        FoundServers {
            servers: server_info(found.servers),
            username: found.username.unwrap_or_default(),
            source: found.source.into(),
            outside_domain: found.outside_domain,
        }
    }
}

/// A task that is stopped when nobody waits for it any more.
struct StopOnDrop<T>(tokio::task::JoinHandle<T>);

impl<T> Drop for StopOnDrop<T> {
    /// Stop the task; does nothing to one that has ended.
    fn drop(&mut self) {
        self.0.abort();
    }
}

#[uniffi::export]
impl Rimu {
    /// Find the servers for an e-mail address, to fill in the account form.
    ///
    /// Input: the address, also one still being typed. Known providers are
    /// answered at once. For any other domain the lookups take at most five
    /// seconds: Google or Microsoft hosting, the configuration the domain
    /// publishes and its SRV records, and only when these give nothing
    /// Mozilla's provider database. Returns the best answer, or the guess of
    /// [`crate::guess_servers`] when there is none; it never fails.
    ///
    /// Only the domain is sent, never the address. The call does not block
    /// and may be made from the main thread, but wait until the user stops
    /// typing: every call asks the domain typed so far. An answer that is no
    /// longer wanted can be ignored; the search ends by itself.
    pub async fn find_servers(&self, email: String) -> FoundServers {
        let mut search = StopOnDrop(self.runtime.spawn({
            let email = email.clone();
            async move { rimu_sync::find_servers(&email).await }
        }));
        match (&mut search.0).await {
            Ok(found) => found.into(),
            Err(error) => {
                tracing::warn!(%error, "the search for mail servers failed");
                FoundServers {
                    servers: crate::guess_servers(email),
                    username: String::new(),
                    source: ServersSource::Guess,
                    outside_domain: false,
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ImapSecurity;

    /// Addresses that need no lookup: these tests ask nobody.
    #[test]
    fn known_providers_and_unfinished_addresses_are_answered_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        // Any executor may wait for it, as Swift's does.
        let waiting = tokio::runtime::Builder::new_current_thread().build().unwrap();
        let found = waiting.block_on(rimu.find_servers("me@gmail.com".into()));
        assert_eq!((found.servers, found.source), (crate::google_servers(), ServersSource::KnownProvider));
        assert!(!found.outside_domain && found.username.is_empty());
        let found = waiting.block_on(rimu.find_servers("me@exam".into()));
        assert_eq!((found.servers, found.source), (crate::guess_servers("me@exam".into()), ServersSource::Guess));
    }

    #[test]
    fn everything_found_reaches_the_app() {
        let servers = rimu_sync::ServerSettings {
            imap: rimu_sync::ImapServer {
                host: "imap.hoster.example".into(),
                port: 1143,
                security: rimu_store::ImapSecurity::StartTls,
            },
            smtp: rimu_sync::SmtpServer { host: "smtp.hoster.example".into(), port: 587 },
        };
        let found = FoundServers::from(rimu_sync::FoundServers {
            servers,
            username: Some("anna".into()),
            source: rimu_sync::ServersSource::MailExchange,
            outside_domain: true,
        });
        assert_eq!((found.username.as_str(), found.source), ("anna", ServersSource::MailExchange));
        assert_eq!((found.servers.imap_port, found.servers.imap_security), (1143, Some(ImapSecurity::StartTls)));
        assert!(found.outside_domain);
    }
}
