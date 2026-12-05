//! What an account logs in with: a password or an OAuth access token.

use std::future::Future;

use crate::error::{Result, SyncError};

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

    /// Told that a server refused `credential`, which this source gave out.
    ///
    /// Returns whether asking again may give a different credential, so one
    /// more attempt is worth it. A password never changes (`false`, the
    /// default); a source that caches access tokens forgets the refused one.
    fn refused(&self, _credential: &Credential) -> bool {
        false
    }
}

/// Run a login attempt with the source's credential; when the server refuses
/// it and the source can give a different one, run the attempt once more.
///
/// A cached OAuth access token can be dead although the cache believes it is
/// still good (revoked early, or a clock that was wrong); the server's refusal
/// is the only reliable sign. Inputs: the credential source and the attempt,
/// which gets the credential to use and may be called twice. Returns the
/// attempt's result: the second one when the first was refused with
/// [`SyncError::Login`] and the source offered to try again, else the first.
pub async fn with_credential<T, F, Fut>(credentials: &dyn CredentialSource, mut attempt: F) -> Result<T>
where
    F: FnMut(Credential) -> Fut,
    Fut: Future<Output = Result<T>>,
{
    let credential = tokio::task::block_in_place(|| credentials.credential())?;
    match attempt(credential.clone()).await {
        Err(SyncError::Login(_)) if credentials.refused(&credential) => {
            let fresh = tokio::task::block_in_place(|| credentials.credential())?;
            attempt(fresh).await
        }
        result => result,
    }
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
