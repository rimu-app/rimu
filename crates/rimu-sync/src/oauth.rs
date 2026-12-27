//! OAuth 2.0 sign-in for mail accounts (authorization code with PKCE and a
//! loopback redirect, RFC 8252), and access-token refresh.
//!
//! The user signs in in their own browser; Rimu never sees the password. The
//! app opens the authorization URL, the provider redirects the browser to a
//! one-shot listener on `127.0.0.1`, and the code is exchanged for a refresh
//! token (kept in the Keychain by the app) and short-lived access tokens
//! (kept in memory only).
//!
//! Two providers: Google, whose installed-app client has a secret that is
//! sent along, and Microsoft (Outlook.com and Microsoft 365), a public
//! client that sends none. Microsoft's redirect names the listener
//! `http://localhost:<port>` (its portal registers `http://localhost` and
//! ignores the port; it refuses `http://127.0.0.1`), and it hands out a new
//! refresh token with every refresh, which replaces the old one.

use std::path::Path;
use std::sync::Mutex;
use std::time::{Duration, SystemTime};

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use ring::rand::SecureRandom;
use serde::Deserialize;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpListener;

use crate::credential::{Credential, CredentialSource};
use crate::error::{Result, SyncError};

/// File in the data directory that may hold the Google OAuth client.
const GOOGLE_CLIENT_FILE: &str = "google-oauth-client.json";
/// File in the data directory that may hold the Microsoft OAuth client.
const MICROSOFT_CLIENT_FILE: &str = "microsoft-oauth-client.json";
/// How long the user has to finish signing in in the browser.
const SIGN_IN_TIMEOUT: Duration = Duration::from_secs(300);
/// Limit for one request to the token endpoint.
const TOKEN_TIMEOUT: Duration = Duration::from_secs(30);
/// An access token is refreshed this long before it expires.
const EXPIRY_MARGIN: Duration = Duration::from_secs(120);

/// An OAuth provider's endpoints and the mail scope to ask for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OAuthProvider {
    /// Where the browser is sent to sign in.
    pub auth_url: String,
    /// Where codes and refresh tokens are exchanged.
    pub token_url: String,
    /// The scope that grants IMAP and SMTP access.
    pub scope: String,
    /// The host in the loopback redirect URI (`http://<host>:<port>`). The
    /// listener is on `127.0.0.1` either way.
    pub redirect_host: String,
    /// Further parameters of the authorization request, as (name, value).
    pub authorize_params: Vec<(String, String)>,
}

impl OAuthProvider {
    /// Google (Gmail and Google Workspace).
    pub fn google() -> Self {
        Self {
            auth_url: "https://accounts.google.com/o/oauth2/v2/auth".into(),
            token_url: "https://oauth2.googleapis.com/token".into(),
            scope: "https://mail.google.com/".into(),
            redirect_host: "127.0.0.1".into(),
            // Ask for a refresh token, and ask again even if access was granted before.
            authorize_params: vec![("access_type".into(), "offline".into()), ("prompt".into(), "consent".into())],
        }
    }

    /// Microsoft (Outlook.com and Microsoft 365), for any tenant and for
    /// personal accounts (`common`).
    ///
    /// The scopes are the ones Microsoft documents for IMAP and SMTP AUTH
    /// with the Outlook resource, plus `offline_access`, without which no
    /// refresh token is given. The redirect is `http://localhost:<port>`:
    /// Microsoft matches a registered `http://localhost` whatever the port.
    pub fn microsoft() -> Self {
        Self {
            auth_url: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize".into(),
            token_url: "https://login.microsoftonline.com/common/oauth2/v2.0/token".into(),
            scope:
                "https://outlook.office.com/IMAP.AccessAsUser.All https://outlook.office.com/SMTP.Send offline_access"
                    .into(),
            redirect_host: "localhost".into(),
            authorize_params: Vec::new(),
        }
    }
}

/// The registered application: who is asking for access.
#[derive(Clone, PartialEq, Eq)]
pub struct OAuthClient {
    /// Client id.
    pub client_id: String,
    /// Client secret, if the client has one. For installed apps Google does
    /// not treat it as confidential, but it is still kept out of logs and out
    /// of the repository. A public client (Microsoft) has none, and none is sent.
    pub client_secret: Option<String>,
}

impl std::fmt::Debug for OAuthClient {
    /// Show the client id only.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "OAuthClient {{ client_id: {:?}, client_secret: … }}", self.client_id)
    }
}

impl OAuthClient {
    /// The Google OAuth client configured for this installation, if any.
    ///
    /// Input: the data directory. Looked up in this order: the file named by
    /// the environment variable `RIMU_GOOGLE_OAUTH_FILE`; the file
    /// `google-oauth-client.json` in the data directory (both in the format
    /// Google's console downloads); then values compiled in from
    /// `RIMU_GOOGLE_CLIENT_ID` and `RIMU_GOOGLE_CLIENT_SECRET` at build
    /// time. Nothing is read from the source tree, so the secret stays out
    /// of the repository.
    pub fn google(data_dir: &Path) -> Option<Self> {
        if let Some(path) = std::env::var_os("RIMU_GOOGLE_OAUTH_FILE") {
            if let Some(client) = Self::from_google_file(Path::new(&path)) {
                return Some(client);
            }
        }
        if let Some(client) = Self::from_google_file(&data_dir.join(GOOGLE_CLIENT_FILE)) {
            return Some(client);
        }
        match (option_env!("RIMU_GOOGLE_CLIENT_ID"), option_env!("RIMU_GOOGLE_CLIENT_SECRET")) {
            (Some(id), Some(secret)) if !id.is_empty() => {
                Some(Self { client_id: id.to_string(), client_secret: Some(secret.to_string()) })
            }
            (Some(_), Some(_)) | (Some(_), None) | (None, Some(_)) | (None, None) => None,
        }
    }

    /// Read a client from the JSON file Google's console downloads
    /// (`{"installed": {"client_id": …, "client_secret": …}}`).
    ///
    /// Input: the file path. Returns the client, or `None` when the file is
    /// missing or is not such a file.
    pub fn from_google_file(path: &Path) -> Option<Self> {
        #[derive(Deserialize)]
        struct Installed {
            client_id: String,
            client_secret: String,
        }
        #[derive(Deserialize)]
        struct File {
            installed: Installed,
        }
        let text = std::fs::read_to_string(path).ok()?;
        let file: File = serde_json::from_str(&text).ok()?;
        Some(Self { client_id: file.installed.client_id, client_secret: Some(file.installed.client_secret) })
    }

    /// The Microsoft OAuth client configured for this installation, if any.
    ///
    /// Input: the data directory. Looked up in this order: the file named by
    /// the environment variable `RIMU_MICROSOFT_OAUTH_FILE`; the file
    /// `microsoft-oauth-client.json` in the data directory (both
    /// `{"client_id": …}`); then the value compiled in from
    /// `RIMU_MICROSOFT_CLIENT_ID` at build time. The client is a public one:
    /// it has an id (the "Application (client) ID" of the app registration)
    /// and no secret.
    pub fn microsoft(data_dir: &Path) -> Option<Self> {
        if let Some(path) = std::env::var_os("RIMU_MICROSOFT_OAUTH_FILE") {
            if let Some(client) = Self::from_microsoft_file(Path::new(&path)) {
                return Some(client);
            }
        }
        if let Some(client) = Self::from_microsoft_file(&data_dir.join(MICROSOFT_CLIENT_FILE)) {
            return Some(client);
        }
        match option_env!("RIMU_MICROSOFT_CLIENT_ID") {
            Some(id) if !id.trim().is_empty() => Some(Self { client_id: id.trim().to_string(), client_secret: None }),
            Some(_) | None => None,
        }
    }

    /// Read a Microsoft client from a JSON file (`{"client_id": …}`).
    ///
    /// Input: the file path. Returns the client, or `None` when the file is
    /// missing, is not such a file or holds an empty id.
    pub fn from_microsoft_file(path: &Path) -> Option<Self> {
        #[derive(Deserialize)]
        struct File {
            client_id: String,
        }
        let text = std::fs::read_to_string(path).ok()?;
        let file: File = serde_json::from_str(&text).ok()?;
        let client_id = file.client_id.trim().to_string();
        (!client_id.is_empty()).then_some(Self { client_id, client_secret: None })
    }
}

/// What a completed sign-in yields.
#[derive(Clone, PartialEq, Eq)]
pub struct OAuthTokens {
    /// Long-lived token to store in the Keychain.
    pub refresh_token: String,
    /// Short-lived token to log in with now.
    pub access_token: String,
    /// Seconds until the access token expires.
    pub expires_in: u64,
}

impl std::fmt::Debug for OAuthTokens {
    /// Never print tokens.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "OAuthTokens {{ expires_in: {} }}", self.expires_in)
    }
}

/// The PKCE pair of a sign-in attempt.
struct Pkce {
    /// The secret kept here and sent with the code exchange.
    verifier: String,
    /// Its SHA-256, sent with the authorization request.
    challenge: String,
}

/// Random bytes as unpadded URL-safe base64.
///
/// Input: the number of random bytes. Returns the text, or an error if the
/// system random source fails.
fn random_token(bytes: usize) -> Result<String> {
    let mut buffer = vec![0u8; bytes];
    ring::rand::SystemRandom::new()
        .fill(&mut buffer)
        .map_err(|_| SyncError::Protocol("the system random source failed".into()))?;
    Ok(URL_SAFE_NO_PAD.encode(buffer))
}

/// The PKCE challenge for a verifier (RFC 7636, method S256).
fn pkce_challenge(verifier: &str) -> String {
    URL_SAFE_NO_PAD.encode(ring::digest::digest(&ring::digest::SHA256, verifier.as_bytes()))
}

/// Percent-encode a value for a URL query or a form body.
///
/// Input: the text. Returns it with everything but unreserved characters encoded.
fn encode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for byte in value.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => out.push(byte as char),
            other => out.push_str(&format!("%{other:02X}")),
        }
    }
    out
}

/// Decode a percent-encoded query value.
///
/// Input: the encoded text. Returns the decoded text; malformed escapes are
/// kept as they are.
fn decode(value: &str) -> String {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let escaped = (bytes[i] == b'%' && i + 2 < bytes.len())
            .then(|| std::str::from_utf8(&bytes[i + 1..i + 3]).ok().and_then(|hex| u8::from_str_radix(hex, 16).ok()))
            .flatten();
        match (bytes[i], escaped) {
            (_, Some(byte)) => {
                out.push(byte);
                i += 3;
            }
            (b'+', None) => {
                out.push(b' ');
                i += 1;
            }
            (other, None) => {
                out.push(other);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Build the URL the browser is sent to.
///
/// Inputs: the provider, the client, the loopback redirect URI, the PKCE
/// challenge, the anti-forgery state and the address to pre-fill. Returns the URL.
fn authorization_url(
    provider: &OAuthProvider,
    client: &OAuthClient,
    redirect_uri: &str,
    challenge: &str,
    state: &str,
    login_hint: &str,
) -> String {
    let mut params = vec![
        ("client_id", client.client_id.as_str()),
        ("redirect_uri", redirect_uri),
        ("response_type", "code"),
        ("scope", provider.scope.as_str()),
        ("code_challenge", challenge),
        ("code_challenge_method", "S256"),
        ("state", state),
    ];
    params.extend(provider.authorize_params.iter().map(|(key, value)| (key.as_str(), value.as_str())));
    if !login_hint.is_empty() {
        params.push(("login_hint", login_hint));
    }
    let query: Vec<String> = params.iter().map(|(key, value)| format!("{key}={}", encode(value))).collect();
    format!("{}?{}", provider.auth_url, query.join("&"))
}

/// The outcome of the browser redirect.
#[derive(Debug, PartialEq, Eq)]
enum Redirect {
    /// The provider sent a code.
    Code(String),
    /// The user refused or the provider reported an error.
    Denied(String),
    /// Some other request (a favicon, a stray connection); keep waiting.
    Unrelated,
}

/// Interpret the request line of a redirect.
///
/// Inputs: the HTTP request line and the state this attempt expects. A code
/// is only accepted together with the right state, which is what stops
/// another page from injecting a code.
fn parse_redirect(request_line: &str, expected_state: &str) -> Redirect {
    let Some(target) = request_line.split_whitespace().nth(1) else { return Redirect::Unrelated };
    let Some((_, query)) = target.split_once('?') else { return Redirect::Unrelated };
    let mut code = None;
    let mut state = None;
    let mut error = None;
    for pair in query.split('&') {
        let (key, value) = pair.split_once('=').unwrap_or((pair, ""));
        match key {
            "code" => code = Some(decode(value)),
            "state" => state = Some(decode(value)),
            "error" => error = Some(decode(value)),
            // Other parameters (scope, authuser, prompt) are not needed.
            _ => {}
        }
    }
    if state.as_deref() != Some(expected_state) {
        return Redirect::Unrelated;
    }
    match (code, error) {
        (Some(code), _) if !code.is_empty() => Redirect::Code(code),
        (_, Some(error)) => Redirect::Denied(error),
        (Some(_), None) | (None, None) => Redirect::Unrelated,
    }
}

/// The page shown in the browser after the redirect.
fn browser_page(message: &str) -> String {
    let body = format!(
        "<!doctype html><meta charset=\"utf-8\"><title>Rimu</title>\
         <body style=\"font:16px -apple-system,system-ui,sans-serif;margin:15vh auto;max-width:28em;text-align:center\">\
         <h1 style=\"font-size:22px\">Rimu</h1><p>{message}</p></body>"
    );
    format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    )
}

/// Sign in with an OAuth provider through the user's browser.
///
/// Inputs: the provider, the registered client, the address to pre-fill on
/// the provider's page, and a callback that opens a URL in the user's
/// browser. A listener on a free `127.0.0.1` port receives the redirect
/// (named `http://<provider.redirect_host>:<port>` to the provider); the
/// attempt is abandoned after five minutes. A client secret is sent with the
/// code only when the client has one. Returns the tokens, or
/// [`SyncError::Login`] when the user refuses or the provider rejects the
/// exchange.
pub async fn sign_in(
    provider: &OAuthProvider,
    client: &OAuthClient,
    login_hint: &str,
    open_url: impl FnOnce(&str),
) -> Result<OAuthTokens> {
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let redirect_uri = format!("http://{}:{}", provider.redirect_host, listener.local_addr()?.port());
    let pkce = {
        let verifier = random_token(48)?;
        Pkce { challenge: pkce_challenge(&verifier), verifier }
    };
    let state = random_token(24)?;
    open_url(&authorization_url(provider, client, &redirect_uri, &pkce.challenge, &state, login_hint));

    let waiting = async {
        loop {
            let (socket, _) = listener.accept().await?;
            let (read, mut write) = socket.into_split();
            let mut line = String::new();
            // A connection that sends nothing must not block the real redirect forever.
            let read_line =
                tokio::time::timeout(Duration::from_secs(10), BufReader::new(read).read_line(&mut line)).await;
            if !matches!(read_line, Ok(Ok(_))) {
                continue;
            }
            match parse_redirect(&line, &state) {
                Redirect::Code(code) => {
                    let _ = write
                        .write_all(browser_page("Signed in. You can close this tab and return to Rimu.").as_bytes())
                        .await;
                    return Ok(code);
                }
                Redirect::Denied(reason) => {
                    let _ = write
                        .write_all(browser_page("Sign-in was cancelled. You can close this tab.").as_bytes())
                        .await;
                    return Err(SyncError::Login(format!("sign-in was not completed: {reason}")));
                }
                Redirect::Unrelated => {
                    let _ = write
                        .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                        .await;
                }
            }
        }
    };
    let code: String = match tokio::time::timeout(SIGN_IN_TIMEOUT, waiting).await {
        Ok(result) => result?,
        Err(_) => {
            return Err(SyncError::Timeout {
                what: "waiting for the browser sign-in",
                seconds: SIGN_IN_TIMEOUT.as_secs(),
            })
        }
    };

    let mut form = vec![
        ("grant_type", "authorization_code".to_string()),
        ("code", code),
        ("client_id", client.client_id.clone()),
        ("redirect_uri", redirect_uri),
        ("code_verifier", pkce.verifier),
    ];
    if let Some(secret) = &client.client_secret {
        form.push(("client_secret", secret.clone()));
    }
    let token_url = provider.token_url.clone();
    let reply = tokio::task::spawn_blocking(move || token_request(&token_url, &form))
        .await
        .map_err(|e| SyncError::Protocol(format!("token request task failed: {e}")))??;
    let refresh_token = reply.refresh_token.ok_or_else(|| {
        SyncError::Login(
            "the provider did not return a refresh token; remove Rimu's access in the account and try again".into(),
        )
    })?;
    Ok(OAuthTokens { refresh_token, access_token: reply.access_token, expires_in: reply.expires_in })
}

/// The token endpoint's successful reply.
#[derive(Deserialize)]
struct TokenReply {
    /// The access token.
    access_token: String,
    /// Seconds until it expires.
    #[serde(default = "default_expiry")]
    expires_in: u64,
    /// The refresh token: present on the first exchange, and on a refresh
    /// when the provider replaces the one that was sent (Microsoft).
    refresh_token: Option<String>,
}

/// Lifetime assumed when the provider does not state one.
fn default_expiry() -> u64 {
    3600
}

/// The token endpoint's error reply.
#[derive(Deserialize)]
struct TokenError {
    /// Error code, e.g. `invalid_grant`.
    error: String,
    /// Optional explanation.
    #[serde(default)]
    error_description: String,
}

/// POST a form to the token endpoint (blocking).
///
/// Inputs: the endpoint URL and the form fields. Returns the parsed reply;
/// `invalid_grant` and similar provider errors are [`SyncError::Login`]
/// (the stored refresh token is no longer valid), transport failures and
/// trouble of the provider's own ([`provider_is_down`]) are network errors. Secrets from the form never appear in errors.
fn token_request(url: &str, form: &[(&str, String)]) -> Result<TokenReply> {
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .timeout_global(Some(TOKEN_TIMEOUT))
        .http_status_as_error(false)
        .tls_config(ureq::tls::TlsConfig::builder().root_certs(ureq::tls::RootCerts::PlatformVerifier).build())
        .build()
        .into();
    let body: Vec<String> = form.iter().map(|(key, value)| format!("{key}={}", encode(value))).collect();
    let mut response = agent
        .post(url)
        .header("Content-Type", "application/x-www-form-urlencoded")
        .send(body.join("&"))
        .map_err(|e| SyncError::Io(std::io::Error::other(format!("token endpoint unreachable: {e}"))))?;
    let status = response.status().as_u16();
    let text = response
        .body_mut()
        .read_to_string()
        .map_err(|e| SyncError::Io(std::io::Error::other(format!("token endpoint reply unreadable: {e}"))))?;
    if (200..300).contains(&status) {
        return serde_json::from_str(&text)
            .map_err(|_| SyncError::Protocol("the token endpoint sent an unexpected reply".into()));
    }
    match serde_json::from_str::<TokenError>(&text) {
        Ok(error) => {
            let text = format!("{} {}", error.error, error.error_description).trim().to_string();
            if provider_is_down(status, &error.error) {
                Err(SyncError::Io(std::io::Error::other(format!("token endpoint is unavailable: {text}"))))
            } else {
                Err(SyncError::Login(text))
            }
        }
        Err(_) if provider_is_down(status, "") => {
            Err(SyncError::Io(std::io::Error::other(format!("token endpoint is unavailable: status {status}"))))
        }
        Err(_) => Err(SyncError::Protocol(format!("the token endpoint answered with status {status}"))),
    }
}

/// Whether a refused token request says that the provider cannot answer now,
/// not that the sign-in is no longer good.
///
/// Inputs: the HTTP status and the `error` code of the reply, empty when it
/// has none. A server error and "too many requests" count, and so do the
/// codes for them (RFC 6749, and Google's own), whatever the status.
fn provider_is_down(status: u16, error: &str) -> bool {
    status >= 500
        || status == 429
        || matches!(error, "temporarily_unavailable" | "server_error" | "internal_failure" | "rate_limit_exceeded")
}

/// Access tokens for one account, refreshed from its refresh token as needed.
pub struct OAuthCredentials {
    /// The provider's endpoints.
    provider: OAuthProvider,
    /// The registered client.
    client: OAuthClient,
    /// The account's refresh token: the one it was created with until the
    /// provider hands out a newer one with a refresh.
    refresh_token: Mutex<String>,
    /// The current access token and when to stop using it. Wall-clock time:
    /// a token keeps ageing while the computer sleeps, which the monotonic
    /// clock (`Instant`) does not count on macOS.
    cached: Mutex<Option<(String, SystemTime)>>,
}

impl OAuthCredentials {
    /// Create a source for an account.
    ///
    /// Inputs: the provider, the client and the account's refresh token.
    pub fn new(provider: OAuthProvider, client: OAuthClient, refresh_token: String) -> Self {
        Self { provider, client, refresh_token: Mutex::new(refresh_token), cached: Mutex::new(None) }
    }

    /// The account's newest refresh token: the one this source was created
    /// with, or the one the provider last replaced it with. The app stores
    /// a replacement in the Keychain, since the older one stops working
    /// after a while.
    pub fn refresh_token(&self) -> String {
        self.refresh_token.lock().unwrap_or_else(|p| p.into_inner()).clone()
    }

    /// Start with an access token that is already known, e.g. right after sign-in.
    ///
    /// Inputs: the token and its remaining lifetime in seconds.
    pub fn with_access_token(self, access_token: String, expires_in: u64) -> Self {
        let until = SystemTime::now() + Duration::from_secs(expires_in).saturating_sub(EXPIRY_MARGIN);
        *self.cached.lock().unwrap_or_else(|p| p.into_inner()) = Some((access_token, until));
        self
    }
}

impl CredentialSource for OAuthCredentials {
    /// The cached access token, or a fresh one from the token endpoint.
    ///
    /// Blocks on the network when a refresh is needed. A refresh token the
    /// provider no longer accepts gives [`SyncError::Login`]. When the reply
    /// carries a new refresh token, it replaces the one held here (see
    /// [`OAuthCredentials::refresh_token`]). A client secret is sent only
    /// when the client has one.
    fn credential(&self) -> Result<Credential> {
        let mut cached = self.cached.lock().unwrap_or_else(|p| p.into_inner());
        if let Some((token, until)) = cached.as_ref() {
            if SystemTime::now() < *until {
                return Ok(Credential::OAuthToken(token.clone()));
            }
        }
        let mut form = vec![
            ("grant_type", "refresh_token".to_string()),
            ("refresh_token", self.refresh_token()),
            ("client_id", self.client.client_id.clone()),
        ];
        if let Some(secret) = &self.client.client_secret {
            form.push(("client_secret", secret.clone()));
        }
        let reply = token_request(&self.provider.token_url, &form)?;
        if let Some(newer) = reply.refresh_token.filter(|token| !token.is_empty()) {
            *self.refresh_token.lock().unwrap_or_else(|p| p.into_inner()) = newer;
        }
        let until = SystemTime::now() + Duration::from_secs(reply.expires_in).saturating_sub(EXPIRY_MARGIN);
        *cached = Some((reply.access_token.clone(), until));
        Ok(Credential::OAuthToken(reply.access_token))
    }

    /// Forget the cached access token when it is the refused one, so the
    /// next call asks the token endpoint for a new one.
    ///
    /// Input: the credential a server refused. Returns `true` for an access
    /// token (a new one may work), `false` for anything else.
    fn refused(&self, credential: &Credential) -> bool {
        match credential {
            Credential::OAuthToken(refused) => {
                let mut cached = self.cached.lock().unwrap_or_else(|p| p.into_inner());
                // Keep a token that already replaced the refused one.
                if matches!(cached.as_ref(), Some((token, _)) if token == refused) {
                    *cached = None;
                }
                true
            }
            Credential::Password(_) => false,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pkce_challenge_matches_the_rfc_example() {
        // RFC 7636, appendix B.
        assert_eq!(
            pkce_challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        );
        let a = random_token(48).unwrap();
        assert_ne!(a, random_token(48).unwrap());
        assert_eq!(a.len(), 64);
    }

    #[test]
    fn authorization_url_carries_every_parameter_encoded() {
        let client = OAuthClient { client_id: "id.apps".into(), client_secret: Some("s3cret".into()) };
        let url = authorization_url(
            &OAuthProvider::google(),
            &client,
            "http://127.0.0.1:5000",
            "chal",
            "st8",
            "me@gmail.com",
        );
        assert!(url.starts_with("https://accounts.google.com/o/oauth2/v2/auth?client_id=id.apps&"));
        for part in [
            "redirect_uri=http%3A%2F%2F127.0.0.1%3A5000",
            "scope=https%3A%2F%2Fmail.google.com%2F",
            "code_challenge=chal",
            "code_challenge_method=S256",
            "state=st8",
            "access_type=offline",
            "prompt=consent",
            "login_hint=me%40gmail.com",
        ] {
            assert!(url.contains(part), "{part} missing in {url}");
        }
        assert!(!url.contains("s3cret"), "the secret never goes to the browser");
        assert!(!format!("{client:?}").contains("s3cret"));
    }

    #[test]
    fn microsoft_asks_for_imap_smtp_and_a_refresh_token_on_a_localhost_redirect() {
        let provider = OAuthProvider::microsoft();
        assert_eq!(provider.token_url, "https://login.microsoftonline.com/common/oauth2/v2.0/token");
        assert_eq!(provider.redirect_host, "localhost");
        assert_eq!(OAuthProvider::google().redirect_host, "127.0.0.1", "Google's redirect is unchanged");
        let client = OAuthClient { client_id: "0000-app".into(), client_secret: None };
        let url = authorization_url(&provider, &client, "http://localhost:5000", "chal", "st8", "me@outlook.com");
        assert!(
            url.starts_with("https://login.microsoftonline.com/common/oauth2/v2.0/authorize?client_id=0000-app&"),
            "{url}"
        );
        for part in [
            "redirect_uri=http%3A%2F%2Flocalhost%3A5000",
            "response_type=code",
            "scope=https%3A%2F%2Foutlook.office.com%2FIMAP.AccessAsUser.All%20\
             https%3A%2F%2Foutlook.office.com%2FSMTP.Send%20offline_access",
            "code_challenge=chal",
            "code_challenge_method=S256",
            "state=st8",
            "login_hint=me%40outlook.com",
        ] {
            assert!(url.contains(part), "{part} missing in {url}");
        }
        // Google's own parameters are not sent to Microsoft.
        assert!(!url.contains("access_type") && !url.contains("prompt="), "{url}");
    }

    #[test]
    fn microsoft_client_files_are_read_and_bad_ones_ignored() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("client.json");
        std::fs::write(&file, r#"{"client_id":" 1b2c-app "}"#).unwrap();
        let client = OAuthClient::from_microsoft_file(&file).unwrap();
        assert_eq!((client.client_id.as_str(), client.client_secret), ("1b2c-app", None), "a public client");
        for bad in [r#"{"client_id":"  "}"#, "{}", "not json"] {
            std::fs::write(&file, bad).unwrap();
            assert!(OAuthClient::from_microsoft_file(&file).is_none(), "{bad}");
        }
        assert!(OAuthClient::from_microsoft_file(&dir.path().join("missing.json")).is_none());
        // The data directory's file is found by its fixed name.
        std::fs::write(dir.path().join(MICROSOFT_CLIENT_FILE), r#"{"client_id":"from-data-dir"}"#).unwrap();
        if std::env::var_os("RIMU_MICROSOFT_OAUTH_FILE").is_none() {
            assert_eq!(OAuthClient::microsoft(dir.path()).unwrap().client_id, "from-data-dir");
        }
    }

    #[test]
    fn only_a_redirect_with_the_right_state_is_accepted() {
        assert_eq!(
            parse_redirect("GET /?state=abc&code=4%2F0Ab-x&scope=x HTTP/1.1", "abc"),
            Redirect::Code("4/0Ab-x".into())
        );
        assert_eq!(parse_redirect("GET /?code=stolen&state=other HTTP/1.1", "abc"), Redirect::Unrelated);
        assert_eq!(parse_redirect("GET /?code=nostate HTTP/1.1", "abc"), Redirect::Unrelated);
        assert_eq!(
            parse_redirect("GET /?error=access_denied&state=abc HTTP/1.1", "abc"),
            Redirect::Denied("access_denied".into())
        );
        assert_eq!(parse_redirect("GET /favicon.ico HTTP/1.1", "abc"), Redirect::Unrelated);
        assert_eq!(parse_redirect("", "abc"), Redirect::Unrelated);
        assert_eq!(decode("a%20b+c%2"), "a b c%2");
    }

    #[test]
    fn google_client_files_are_read_and_bad_ones_ignored() {
        let dir = tempfile::tempdir().unwrap();
        let good = dir.path().join("client.json");
        std::fs::write(&good, r#"{"installed":{"client_id":"abc","client_secret":"xyz","token_uri":"t"}}"#).unwrap();
        let client = OAuthClient::from_google_file(&good).unwrap();
        assert_eq!((client.client_id.as_str(), client.client_secret.as_deref()), ("abc", Some("xyz")));
        std::fs::write(&good, "{}").unwrap();
        assert!(OAuthClient::from_google_file(&good).is_none());
        assert!(OAuthClient::from_google_file(&dir.path().join("missing.json")).is_none());
    }
}
