//! What an account logs in with: a password or an OAuth access token.

use crate::error::Result;

/// A secret to log in with.
#[derive(Clone, PartialEq, Eq)]
pub enum Credential {
    /// A password or app password (IMAP LOGIN, SMTP AUTH PLAIN).
    Password(String),
    /// An OAuth 2.0 access token (SASL XOAUTH2).
    OAuthToken(String),
}

impl std::fmt::Debug for Credential {
    /// Show the kind only, never the secret.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Credential::Password(_) => f.write_str("Credential::Password(…)"),
            Credential::OAuthToken(_) => f.write_str("Credential::OAuthToken(…)"),
        }
    }
}

/// Where a connection gets its current credential from.
///
/// A password never changes; an OAuth access token expires and has to be
/// refreshed, which may take a network round trip, so this call can block.
pub trait CredentialSource: Send + Sync {
    /// The credential to log in with right now.
    fn credential(&self) -> Result<Credential>;
}

impl CredentialSource for Credential {
    /// A fixed credential is its own source.
    fn credential(&self) -> Result<Credential> {
        Ok(self.clone())
    }
}

/// The SASL XOAUTH2 initial response for a user and access token.
///
/// Inputs: the user name (the e-mail address) and the access token. Returns
/// the string to be base64-encoded by the transport.
pub(crate) fn xoauth2_response(username: &str, token: &str) -> String {
    format!("user={username}\x01auth=Bearer {token}\x01\x01")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn xoauth2_has_the_documented_shape_and_debug_hides_secrets() {
        assert_eq!(xoauth2_response("me@gmail.com", "ya29.tok"), "user=me@gmail.com\x01auth=Bearer ya29.tok\x01\x01");
        assert!(!format!("{:?}", Credential::Password("hunter2".into())).contains("hunter2"));
        assert!(!format!("{:?}", Credential::OAuthToken("ya29.tok".into())).contains("ya29"));
    }
}
