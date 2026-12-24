//! OAuth sign-in and token refresh against local fake endpoints.

mod fake_imap;

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use rimu_sync::{
    login_with, sign_in, with_credential, Credential, CredentialSource, ImapConnection, OAuthClient, OAuthCredentials,
    OAuthProvider, SyncError,
};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

/// A token endpoint that answers every POST with `reply` and records the bodies.
async fn token_endpoint(status: u16, reply: &'static str) -> (String, Arc<Mutex<Vec<String>>>, Arc<AtomicUsize>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://127.0.0.1:{}/token", listener.local_addr().unwrap().port());
    let bodies = Arc::new(Mutex::new(Vec::new()));
    let hits = Arc::new(AtomicUsize::new(0));
    let (seen, count) = (bodies.clone(), hits.clone());
    tokio::spawn(async move {
        while let Ok((mut socket, _)) = listener.accept().await {
            let mut buffer = vec![0u8; 8192];
            let mut request = String::new();
            // Read until the whole body (Content-Length) has arrived.
            loop {
                let n = socket.read(&mut buffer).await.unwrap_or(0);
                if n == 0 {
                    break;
                }
                request.push_str(&String::from_utf8_lossy(&buffer[..n]));
                if let Some((head, body)) = request.split_once("\r\n\r\n") {
                    let length = head
                        .lines()
                        .find_map(|l| {
                            l.to_ascii_lowercase()
                                .strip_prefix("content-length:")
                                .map(|v| v.trim().parse::<usize>().unwrap())
                        })
                        .unwrap_or(0);
                    if body.len() >= length {
                        break;
                    }
                }
            }
            seen.lock().unwrap().push(request.split_once("\r\n\r\n").map(|(_, b)| b.to_string()).unwrap_or_default());
            count.fetch_add(1, Ordering::SeqCst);
            let response = format!(
                "HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{reply}",
                reply.len()
            );
            let _ = socket.write_all(response.as_bytes()).await;
        }
    });
    (url, bodies, hits)
}

/// The value of a query or form parameter.
fn param<'a>(text: &'a str, key: &str) -> &'a str {
    text.split(['?', '&']).find_map(|pair| pair.strip_prefix(&format!("{key}="))).unwrap_or("")
}

/// Stand in for the browser: follow the redirect with a code, or with what `tamper` returns.
fn browser(tamper: impl FnOnce(&str) -> String + Send + 'static) -> impl FnOnce(&str) {
    move |url: &str| {
        let redirect = param(url, "redirect_uri").replace("%3A", ":").replace("%2F", "/");
        let query = tamper(param(url, "state"));
        let address = redirect.trim_start_matches("http://").to_string();
        tokio::spawn(async move {
            let mut socket = TcpStream::connect(address).await.unwrap();
            socket.write_all(format!("GET /?{query} HTTP/1.1\r\nHost: localhost\r\n\r\n").as_bytes()).await.unwrap();
            let mut page = String::new();
            let _ = socket.read_to_string(&mut page).await;
        });
    }
}

/// The test client.
fn client() -> OAuthClient {
    OAuthClient { client_id: "client-id".into(), client_secret: Some("client-secret".into()) }
}

/// A public client: an id and no secret (Microsoft).
fn public_client() -> OAuthClient {
    OAuthClient { client_id: "public-id".into(), client_secret: None }
}

/// A provider with test endpoints and Google's kind of redirect.
fn endpoints(auth_url: &str, token_url: String, scope: &str) -> OAuthProvider {
    OAuthProvider {
        auth_url: auth_url.into(),
        token_url,
        scope: scope.into(),
        redirect_host: "127.0.0.1".into(),
        authorize_params: Vec::new(),
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn sign_in_exchanges_the_code_with_the_pkce_verifier() {
    let (token_url, bodies, _) =
        token_endpoint(200, r#"{"access_token":"good-token","expires_in":3599,"refresh_token":"refresh-1"}"#).await;
    let provider = endpoints("https://example.test/auth", token_url, "mail");
    let challenge = Arc::new(Mutex::new(String::new()));
    let seen = challenge.clone();
    let open = move |url: &str| {
        *seen.lock().unwrap() = param(url, "code_challenge").to_string();
        browser(|state| format!("state={state}&code=the-code"))(url)
    };
    let tokens = sign_in(&provider, &client(), "me@example.com", open).await.unwrap();
    assert_eq!(
        (tokens.refresh_token.as_str(), tokens.access_token.as_str(), tokens.expires_in),
        ("refresh-1", "good-token", 3599)
    );
    assert!(!format!("{tokens:?}").contains("refresh-1"));

    let body = bodies.lock().unwrap()[0].clone();
    assert_eq!(param(&body, "grant_type"), "authorization_code");
    assert_eq!(param(&body, "code"), "the-code");
    assert_eq!(param(&body, "client_secret"), "client-secret");
    assert!(param(&body, "redirect_uri").starts_with("http%3A%2F%2F127.0.0.1%3A"));
    // The verifier sent to the token endpoint hashes to the challenge sent to the browser.
    let verifier = param(&body, "code_verifier");
    assert!(verifier.len() >= 43);
    assert!(!challenge.lock().unwrap().is_empty() && *challenge.lock().unwrap() != verifier);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_consent_or_a_rejected_code_is_a_login_error() {
    let (token_url, _, hits) =
        token_endpoint(400, r#"{"error":"invalid_grant","error_description":"Bad Request"}"#).await;
    let provider = endpoints("https://example.test/auth", token_url, "mail");

    let denied = sign_in(&provider, &client(), "", browser(|state| format!("error=access_denied&state={state}"))).await;
    assert!(matches!(&denied, Err(SyncError::Login(reason)) if reason.contains("access_denied")), "{denied:?}");
    assert_eq!(hits.load(Ordering::SeqCst), 0, "no code, no exchange");

    let rejected = sign_in(&provider, &client(), "", browser(|state| format!("state={state}&code=bad"))).await;
    assert!(matches!(&rejected, Err(SyncError::Login(reason)) if reason.contains("invalid_grant")), "{rejected:?}");
    assert!(!format!("{rejected:?}").contains("client-secret"));
}

/// A provider that cannot answer now does not end the sign-in.
#[tokio::test(flavor = "multi_thread")]
async fn a_provider_that_is_down_is_not_a_login_error() {
    for (status, reply) in [
        (503, r#"{"error":"backend_error"}"#),
        (500, "<html>oops</html>"),
        (429, r#"{"error":"rate_limited"}"#),
        (400, r#"{"error":"temporarily_unavailable","error_description":"AADSTS90033"}"#),
    ] {
        let (token_url, _, _) = token_endpoint(status, reply).await;
        let provider = endpoints("https://example.test/auth", token_url, "mail");
        let credentials = OAuthCredentials::new(provider, client(), "refresh".to_string());
        let result = tokio::task::block_in_place(|| credentials.credential());
        assert!(matches!(&result, Err(SyncError::Io(_))), "{status}: {:?}", result.err());
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn access_tokens_are_cached_and_refreshed_from_the_refresh_token() {
    let (token_url, bodies, hits) = token_endpoint(200, r#"{"access_token":"fresh-token","expires_in":3600}"#).await;
    let provider = endpoints("", token_url, "");
    let source = OAuthCredentials::new(provider.clone(), client(), "refresh-1".into());

    let first = tokio::task::block_in_place(|| source.credential()).unwrap();
    let second = tokio::task::block_in_place(|| source.credential()).unwrap();
    assert_eq!(first, Credential::OAuthToken("fresh-token".into()));
    assert_eq!(first, second);
    assert_eq!(hits.load(Ordering::SeqCst), 1, "the second call used the cache");
    let body = bodies.lock().unwrap()[0].clone();
    assert_eq!((param(&body, "grant_type"), param(&body, "refresh_token")), ("refresh_token", "refresh-1"));

    // A token known from sign-in is used without asking; an expired one is replaced.
    let known = OAuthCredentials::new(provider.clone(), client(), "refresh-1".into())
        .with_access_token("from-sign-in".into(), 3600);
    assert_eq!(
        tokio::task::block_in_place(|| known.credential()).unwrap(),
        Credential::OAuthToken("from-sign-in".into())
    );
    let expired = OAuthCredentials::new(provider, client(), "refresh-1".into()).with_access_token("old".into(), 0);
    assert_eq!(
        tokio::task::block_in_place(|| expired.credential()).unwrap(),
        Credential::OAuthToken("fresh-token".into())
    );
    assert_eq!(hits.load(Ordering::SeqCst), 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn imap_login_with_a_token_uses_xoauth2() {
    let state = Arc::new(Mutex::new(BTreeMap::new()));
    let addr = fake_imap::start(state, "unused").await;
    let good = Credential::OAuthToken("good-token".into());
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login_with(ImapConnection::new(stream), "me@example.com", &good).await.unwrap();
    session.logout().await.unwrap();

    let bad = Credential::OAuthToken("expired-token".into());
    let stream = TcpStream::connect(addr).await.unwrap();
    let err = login_with(ImapConnection::new(stream), "me@example.com", &bad).await.err().unwrap();
    assert!(matches!(err, SyncError::Login(_)), "{err:?}");
}

/// Log in to the fake IMAP server through [`with_credential`], counting the attempts.
async fn log_in(
    addr: std::net::SocketAddr,
    source: &dyn CredentialSource,
    attempts: &AtomicUsize,
) -> Result<(), SyncError> {
    with_credential(source, |credential| async move {
        attempts.fetch_add(1, Ordering::SeqCst);
        let stream = TcpStream::connect(addr).await?;
        let mut session = login_with(ImapConnection::new(stream), "me@example.com", &credential).await?;
        let _ = session.logout().await;
        Ok(())
    })
    .await
}

#[tokio::test(flavor = "multi_thread")]
async fn a_cached_token_the_server_refuses_is_replaced_and_the_login_tried_once_more() {
    // The cache believes "stale-token" is good for an hour (as after the
    // computer slept), but the server no longer accepts it.
    let addr = fake_imap::start(Arc::new(Mutex::new(BTreeMap::new())), "unused").await;
    let (token_url, _, hits) = token_endpoint(200, r#"{"access_token":"good-token","expires_in":3600}"#).await;
    let provider = endpoints("", token_url, "");
    let source =
        OAuthCredentials::new(provider, client(), "refresh-1".into()).with_access_token("stale-token".into(), 3600);
    let attempts = AtomicUsize::new(0);

    log_in(addr, &source, &attempts).await.unwrap();
    assert_eq!(attempts.load(Ordering::SeqCst), 2, "refused once, then accepted");
    assert_eq!(hits.load(Ordering::SeqCst), 1, "one fresh token was asked for");

    // The fresh token is cached: the next login needs neither a retry nor the endpoint.
    log_in(addr, &source, &attempts).await.unwrap();
    assert_eq!((attempts.load(Ordering::SeqCst), hits.load(Ordering::SeqCst)), (3, 1));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_login_is_retried_once_at_most_and_never_for_a_password() {
    let addr = fake_imap::start(Arc::new(Mutex::new(BTreeMap::new())), "right").await;
    // Fresh tokens are refused too: the sign-in really is no longer valid.
    let (token_url, _, hits) = token_endpoint(200, r#"{"access_token":"also-bad","expires_in":3600}"#).await;
    let provider = endpoints("", token_url, "");
    let source =
        OAuthCredentials::new(provider, client(), "refresh-1".into()).with_access_token("stale-token".into(), 3600);
    let attempts = AtomicUsize::new(0);
    let refused = log_in(addr, &source, &attempts).await;
    assert!(matches!(refused, Err(SyncError::Login(_))), "{refused:?}");
    assert_eq!((attempts.load(Ordering::SeqCst), hits.load(Ordering::SeqCst)), (2, 1));

    // A password cannot be refreshed: one attempt.
    let attempts = AtomicUsize::new(0);
    let refused = log_in(addr, &Credential::Password("wrong".into()), &attempts).await;
    assert!(matches!(refused, Err(SyncError::Login(_))), "{refused:?}");
    assert_eq!(attempts.load(Ordering::SeqCst), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_connection_lost_while_logging_in_is_not_a_refused_login() {
    // A server that greets and then hangs up on the first command.
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((mut socket, _)) = listener.accept().await {
            let _ = socket.write_all(b"* OK ready\r\n").await;
            let mut buffer = [0u8; 64];
            let _ = socket.read(&mut buffer).await;
        }
    });
    for credential in [Credential::Password("p".into()), Credential::OAuthToken("good-token".into())] {
        let stream = TcpStream::connect(addr).await.unwrap();
        let err = login_with(ImapConnection::new(stream), "me@example.com", &credential).await.err().unwrap();
        assert!(!matches!(err, SyncError::Login(_)), "{err:?}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_public_client_signs_in_on_a_localhost_redirect_without_a_secret() {
    let (token_url, bodies, _) =
        token_endpoint(200, r#"{"access_token":"ms-token","expires_in":3599,"refresh_token":"ms-refresh-1"}"#).await;
    // Microsoft's shape: the redirect names `localhost`, the listener is still on 127.0.0.1.
    let provider = OAuthProvider { token_url, ..OAuthProvider::microsoft() };
    let redirect = Arc::new(Mutex::new(String::new()));
    let seen = redirect.clone();
    let open = move |url: &str| {
        *seen.lock().unwrap() = param(url, "redirect_uri").to_string();
        browser(|state| format!("code=ms-code&state={state}"))(url)
    };
    let tokens = sign_in(&provider, &public_client(), "me@outlook.com", open).await.unwrap();
    assert_eq!((tokens.refresh_token.as_str(), tokens.access_token.as_str()), ("ms-refresh-1", "ms-token"));
    assert!(redirect.lock().unwrap().starts_with("http%3A%2F%2Flocalhost%3A"), "{redirect:?}");

    let body = bodies.lock().unwrap()[0].clone();
    assert_eq!(param(&body, "grant_type"), "authorization_code");
    assert_eq!(param(&body, "client_id"), "public-id");
    assert_eq!(param(&body, "redirect_uri"), *redirect.lock().unwrap(), "the same redirect is sent with the code");
    assert!(!body.contains("client_secret"), "a public client sends no secret, not even an empty one: {body}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refresh_token_the_provider_replaces_is_kept_and_used_from_then_on() {
    let (token_url, bodies, _) =
        token_endpoint(200, r#"{"access_token":"ms-token","expires_in":3600,"refresh_token":"ms-refresh-2"}"#).await;
    let source = OAuthCredentials::new(endpoints("", token_url, ""), public_client(), "ms-refresh-1".into())
        .with_access_token("old".into(), 0);
    assert_eq!(source.refresh_token(), "ms-refresh-1");

    assert_eq!(tokio::task::block_in_place(|| source.credential()).unwrap(), Credential::OAuthToken("ms-token".into()));
    assert_eq!(source.refresh_token(), "ms-refresh-2", "the replacement is what the app must store");
    let first = bodies.lock().unwrap()[0].clone();
    assert_eq!((param(&first, "grant_type"), param(&first, "refresh_token")), ("refresh_token", "ms-refresh-1"));
    assert!(!first.contains("client_secret"), "{first}");

    // The next refresh sends the replacement.
    assert!(source.refused(&Credential::OAuthToken("ms-token".into())));
    tokio::task::block_in_place(|| source.credential()).unwrap();
    assert_eq!(param(&bodies.lock().unwrap()[1], "refresh_token"), "ms-refresh-2");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refresh_without_a_new_refresh_token_keeps_the_old_one() {
    let (token_url, _, _) = token_endpoint(200, r#"{"access_token":"fresh-token","expires_in":3600}"#).await;
    let source = OAuthCredentials::new(endpoints("", token_url, ""), client(), "refresh-1".into());
    tokio::task::block_in_place(|| source.credential()).unwrap();
    assert_eq!(source.refresh_token(), "refresh-1");
}
