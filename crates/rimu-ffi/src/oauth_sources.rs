//! The access-token sources of accounts that sign in with OAuth, kept in
//! memory while the app runs.
//!
//! The app passes an account's refresh token (its Keychain secret) with
//! every call; the source made for it is reused, so access tokens are too.
//! A provider may replace the refresh token with a refresh (Microsoft does):
//! the source then holds the newer one, the app keeps passing the older one
//! until it has asked for the replacement ([`OAuthSources::newest`]) and
//! stored it, and both find the same source.

use std::sync::{Arc, Mutex};

use rimu_sync::OAuthCredentials;

use crate::types::AuthMethod;

/// How many sources are kept; the oldest goes first. One per account and
/// sign-in, so a handful is plenty.
const LIMIT: usize = 8;

/// One account's source and the refresh tokens that lead to it.
struct Entry {
    /// The provider the source signs in with.
    auth: AuthMethod,
    /// The refresh tokens the app has passed or been told about for this source.
    secrets: Vec<String>,
    /// The source.
    source: Arc<OAuthCredentials>,
}

impl Entry {
    /// Whether a refresh token belongs to this entry: one the app passed
    /// before, or the source's newest.
    ///
    /// Inputs: the provider and the token. Returns whether they match.
    fn holds(&self, auth: AuthMethod, secret: &str) -> bool {
        self.auth == auth && (self.secrets.iter().any(|known| known == secret) || self.source.refresh_token() == secret)
    }
}

/// The sources, newest last.
#[derive(Default)]
pub(crate) struct OAuthSources {
    /// The entries.
    entries: Mutex<Vec<Entry>>,
}

impl OAuthSources {
    /// The source for a refresh token, made on first use.
    ///
    /// Inputs: the provider, the refresh token the app holds and a function
    /// that makes a source for it. Returns the source already made for this
    /// token (or for an older token of the same sign-in), else a new one.
    pub(crate) fn source(
        &self,
        auth: AuthMethod,
        secret: &str,
        make: impl FnOnce() -> OAuthCredentials,
    ) -> Arc<OAuthCredentials> {
        let mut entries = self.entries.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(entry) = entries.iter().find(|entry| entry.holds(auth, secret)) {
            return entry.source.clone();
        }
        let source = Arc::new(make());
        if entries.len() >= LIMIT {
            entries.remove(0);
        }
        entries.push(Entry { auth, secrets: vec![secret.to_string()], source: source.clone() });
        source
    }

    /// The refresh token that replaced one the app holds, if the provider
    /// replaced it.
    ///
    /// Input: the refresh token the app holds. Returns the newest token of
    /// the same sign-in when it differs, `None` when the app's is current or
    /// no source was made for it.
    pub(crate) fn newest(&self, secret: &str) -> Option<String> {
        let mut entries = self.entries.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let entry = entries
            .iter_mut()
            .find(|entry| entry.secrets.iter().any(|known| known == secret) || entry.source.refresh_token() == secret)?;
        let newest = entry.source.refresh_token();
        if newest == secret {
            return None;
        }
        if !entry.secrets.contains(&newest) {
            entry.secrets.push(newest.clone());
        }
        Some(newest)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rimu_sync::{CredentialSource, OAuthClient, OAuthProvider};
    use std::io::{Read, Write};

    /// Read one HTTP request to the end of its body.
    ///
    /// Input: the connection. Closing a socket with bytes still unread resets
    /// it, and the client would lose the answer, so nothing may be left.
    fn read_request(socket: &mut std::net::TcpStream) {
        let (mut request, mut buffer) = (Vec::new(), [0u8; 4096]);
        loop {
            let text = String::from_utf8_lossy(&request).to_ascii_lowercase();
            if let Some((head, body)) = text.split_once("\r\n\r\n") {
                let length = head.lines().find_map(|line| line.strip_prefix("content-length:")?.trim().parse().ok());
                if body.len() >= length.unwrap_or(0) {
                    return;
                }
            }
            match socket.read(&mut buffer) {
                Ok(count) if count > 0 => request.extend_from_slice(&buffer[..count]),
                Ok(_) | Err(_) => return,
            }
        }
    }

    /// A token endpoint on a local port that answers every request with a
    /// new access token and the refresh token `next`.
    fn token_endpoint(next: &'static str) -> String {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://127.0.0.1:{}/token", listener.local_addr().unwrap().port());
        std::thread::spawn(move || {
            for mut socket in listener.incoming().flatten() {
                read_request(&mut socket);
                let body = format!(r#"{{"access_token":"access","expires_in":3600,"refresh_token":"{next}"}}"#);
                let _ = write!(
                    socket,
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
            }
        });
        url
    }

    /// A source for a refresh token against a token endpoint.
    fn credentials(token_url: &str, refresh_token: &str) -> OAuthCredentials {
        let provider = OAuthProvider { token_url: token_url.to_string(), ..OAuthProvider::microsoft() };
        let client = OAuthClient { client_id: "id".into(), client_secret: None };
        OAuthCredentials::new(provider, client, refresh_token.to_string())
    }

    #[test]
    fn one_source_per_sign_in_and_per_provider() {
        let sources = OAuthSources::default();
        let first = sources.source(AuthMethod::Microsoft, "r1", || credentials("http://unused", "r1"));
        let again = sources.source(AuthMethod::Microsoft, "r1", || panic!("the source is reused"));
        assert!(Arc::ptr_eq(&first, &again));
        let other = sources.source(AuthMethod::Microsoft, "r2", || credentials("http://unused", "r2"));
        assert!(!Arc::ptr_eq(&first, &other));
        let google = sources.source(AuthMethod::Google, "r1", || credentials("http://unused", "r1"));
        assert!(!Arc::ptr_eq(&first, &google), "the same text under another provider is another sign-in");
        assert_eq!(sources.newest("r1"), None, "nothing was replaced");
        assert_eq!(sources.newest("unknown"), None);
    }

    #[test]
    fn a_replaced_refresh_token_is_reported_and_both_find_the_source() {
        let url = token_endpoint("r2");
        let sources = OAuthSources::default();
        let source = sources.source(AuthMethod::Microsoft, "r1", || credentials(&url, "r1"));
        source.credential().unwrap();

        assert_eq!(sources.newest("r1").as_deref(), Some("r2"), "the app is told what to store");
        assert_eq!(sources.newest("r2"), None, "the stored one is current");
        for held in ["r1", "r2"] {
            let found = sources.source(AuthMethod::Microsoft, held, || panic!("{held} leads to the same source"));
            assert!(Arc::ptr_eq(&source, &found));
        }
    }

    #[test]
    fn the_oldest_source_goes_when_there_are_too_many() {
        let sources = OAuthSources::default();
        let first = sources.source(AuthMethod::Google, "token-0", || credentials("http://unused", "token-0"));
        for n in 1..=LIMIT {
            let secret = format!("token-{n}");
            sources.source(AuthMethod::Google, &secret, || credentials("http://unused", &secret));
        }
        let remade = sources.source(AuthMethod::Google, "token-0", || credentials("http://unused", "token-0"));
        assert!(!Arc::ptr_eq(&first, &remade));
    }
}
