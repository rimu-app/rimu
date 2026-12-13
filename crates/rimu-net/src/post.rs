//! The one-click unsubscribe request (RFC 8058): one HTTPS POST, with the
//! same destination checks as [`crate::http`].
//!
//! [`UreqOneClick`] sends exactly the body `List-Unsubscribe=One-Click` as
//! `application/x-www-form-urlencoded` to the link the message gave, and
//! nothing about the user: a generic user agent, no cookies, no `Referer`,
//! no credentials, no proxy. Only `https:` URLs on the default port with a
//! host name are allowed; the host is resolved first and refused when any of
//! its addresses is not public, and the connection itself goes through the
//! public-only resolver (see [`crate::http`]). Redirects are not followed: a
//! `3xx` answer is reported as a failure carrying its status, like any
//! other status outside `2xx`.

use std::time::Duration;

use crate::http::{check_destination, public_agent, HttpError, USER_AGENT};

/// The body of a one-click unsubscribe request.
pub const ONE_CLICK_BODY: &str = "List-Unsubscribe=One-Click";
/// The content type of a one-click unsubscribe request.
pub const ONE_CLICK_CONTENT_TYPE: &str = "application/x-www-form-urlencoded";
/// Time allowed for the request, connecting and reading included.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(5);

/// Why a one-click request did not succeed.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum PostError {
    /// The URL is not allowed: not `https:`, an IP literal, another port,
    /// credentials in the URL, or a host with a non-public address. Nothing
    /// was sent.
    #[error("refused: {0}")]
    Refused(String),
    /// The server answered with a status outside `2xx` (a redirect
    /// included, which is not followed).
    #[error("the server answered with status {0}")]
    Status(u16),
    /// The request failed: DNS, connection, TLS, timeout.
    #[error("request failed: {0}")]
    Network(String),
}

impl From<HttpError> for PostError {
    /// Carry a destination check's verdict over.
    ///
    /// Input: the check's error. Returns [`PostError::Refused`] for a refused
    /// URL and [`PostError::Network`] for a failed lookup (or, never raised by
    /// the check, a reply over its size limit).
    fn from(error: HttpError) -> Self {
        match error {
            HttpError::Refused(message) => PostError::Refused(message),
            HttpError::Network(message) => PostError::Network(message),
            HttpError::TooLarge => PostError::Network(error.to_string()),
        }
    }
}

/// Sends one-click unsubscribe requests.
pub trait OneClickPost: Send + Sync {
    /// POST `List-Unsubscribe=One-Click` to a URL once, without following
    /// redirects.
    ///
    /// Input: the URL from the message's `List-Unsubscribe` field. Returns
    /// `Ok(())` for a `2xx` answer, otherwise why the request failed.
    fn post_one_click(&self, url: &str) -> Result<(), PostError>;
}

/// [`OneClickPost`] over `ureq` with rustls and the platform's certificate
/// verifier.
pub struct UreqOneClick {
    /// The configured agent.
    agent: ureq::Agent,
    /// The check run on the URL before anything is sent:
    /// [`check_destination`] for every client built outside this crate's
    /// tests.
    check: fn(&str) -> Result<(), HttpError>,
}

impl UreqOneClick {
    /// Build the client.
    ///
    /// Returns a client that allows only `https:`, connects only to public
    /// addresses, never follows redirects, gives up after 5 seconds, sends a
    /// generic user agent, uses no proxy and keeps no cookies.
    pub fn new() -> Self {
        let config = ureq::Agent::config_builder()
            .https_only(true)
            .max_redirects(0)
            .timeout_global(Some(REQUEST_TIMEOUT))
            .http_status_as_error(false)
            .user_agent(USER_AGENT)
            .proxy(None)
            .tls_config(ureq::tls::TlsConfig::builder().root_certs(ureq::tls::RootCerts::PlatformVerifier).build())
            .build();
        Self { agent: public_agent(config), check: check_destination }
    }

    /// A client for this crate's tests that talks plain HTTP to a server on
    /// the loopback address: no destination check, ureq's own resolver.
    /// Everything else (no redirects, timeout, user agent, no proxy) is as
    /// in [`UreqOneClick::new`].
    ///
    /// Returns the client. It exists only in test builds.
    #[cfg(test)]
    fn loopback() -> Self {
        let config = ureq::Agent::config_builder()
            .max_redirects(0)
            .timeout_global(Some(REQUEST_TIMEOUT))
            .http_status_as_error(false)
            .user_agent(USER_AGENT)
            .proxy(None)
            .build();
        Self { agent: ureq::Agent::new_with_config(config), check: |_| Ok(()) }
    }
}

impl Default for UreqOneClick {
    /// Same as [`UreqOneClick::new`].
    fn default() -> Self {
        Self::new()
    }
}

impl OneClickPost for UreqOneClick {
    /// Check the URL and its addresses, then POST the one-click body once.
    ///
    /// Input: the URL. Returns `Ok(())` for a `2xx` answer (its body is not
    /// read), [`PostError::Status`] for any other status, or the refusal or
    /// network failure.
    fn post_one_click(&self, url: &str) -> Result<(), PostError> {
        (self.check)(url)?;
        let response = self
            .agent
            .post(url)
            .header("Content-Type", ONE_CLICK_CONTENT_TYPE)
            .send(ONE_CLICK_BODY)
            .map_err(|e| PostError::Network(e.to_string()))?;
        let status = response.status().as_u16();
        if (200..300).contains(&status) {
            Ok(())
        } else {
            Err(PostError::Status(status))
        }
    }
}

#[cfg(test)]
mod tests {
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Mutex};

    use super::*;

    /// One request the test server received.
    #[derive(Debug, Clone)]
    struct Received {
        /// The request line, e.g. `POST /u HTTP/1.1`.
        line: String,
        /// The header lines, names lower-cased.
        headers: Vec<(String, String)>,
        /// The body.
        body: String,
    }

    /// Start a server on the loopback address that answers every request
    /// with a status (and a `Location` pointing back at itself).
    ///
    /// Input: the status to answer. Returns the base URL and the requests
    /// received so far.
    fn serve(status: u16) -> (String, Arc<Mutex<Vec<Received>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let received = Arc::new(Mutex::new(Vec::new()));
        let log = Arc::clone(&received);
        let location = format!("{base}/followed");
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { return };
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut line = String::new();
                reader.read_line(&mut line).unwrap();
                let mut headers = Vec::new();
                loop {
                    let mut header = String::new();
                    reader.read_line(&mut header).unwrap();
                    let header = header.trim_end();
                    if header.is_empty() {
                        break;
                    }
                    let (name, value) = header.split_once(':').unwrap();
                    headers.push((name.trim().to_lowercase(), value.trim().to_string()));
                }
                let length = headers
                    .iter()
                    .find(|(name, _)| name == "content-length")
                    .map_or(0, |(_, value)| value.parse::<usize>().unwrap());
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                log.lock().unwrap().push(Received {
                    line: line.trim_end().to_string(),
                    headers,
                    body: String::from_utf8(body).unwrap(),
                });
                let reply = format!(
                    "HTTP/1.1 {status} X\r\nLocation: {location}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                );
                stream.write_all(reply.as_bytes()).unwrap();
            }
        });
        (base, received)
    }

    #[test]
    fn sends_the_one_click_body_as_a_form_and_accepts_2xx() {
        for status in [200, 202, 204] {
            let (base, received) = serve(status);
            assert_eq!(UreqOneClick::loopback().post_one_click(&format!("{base}/u?id=7")), Ok(()), "{status}");
            let received = received.lock().unwrap();
            assert_eq!(received.len(), 1);
            let request = &received[0];
            assert_eq!(request.line, "POST /u?id=7 HTTP/1.1");
            assert_eq!(request.body, "List-Unsubscribe=One-Click");
            let header =
                |name: &str| request.headers.iter().find(|(key, _)| key == name).map(|(_, value)| value.as_str());
            assert_eq!(header("content-type"), Some("application/x-www-form-urlencoded"));
            assert_eq!(header("user-agent"), Some(USER_AGENT));
            for absent in ["cookie", "referer", "authorization", "origin"] {
                assert_eq!(header(absent), None, "{absent}");
            }
        }
    }

    #[test]
    fn a_redirect_is_refused_and_not_followed() {
        for status in [301, 302, 303, 307, 308] {
            let (base, received) = serve(status);
            assert_eq!(UreqOneClick::loopback().post_one_click(&format!("{base}/u")), Err(PostError::Status(status)));
            assert_eq!(received.lock().unwrap().len(), 1, "{status}: the Location was not visited");
        }
    }

    #[test]
    fn other_statuses_are_errors() {
        for status in [400, 404, 500, 503] {
            let (base, _) = serve(status);
            assert_eq!(UreqOneClick::loopback().post_one_click(&format!("{base}/u")), Err(PostError::Status(status)));
        }
    }

    #[test]
    fn a_closed_port_is_a_network_error() {
        let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let result = UreqOneClick::loopback().post_one_click(&format!("http://127.0.0.1:{port}/u"));
        assert!(matches!(result, Err(PostError::Network(_))), "{result:?}");
    }

    #[test]
    fn the_real_client_refuses_before_connecting() {
        // A server on the loopback address that must never be reached.
        let (base, received) = serve(200);
        let port = base.rsplit(':').next().unwrap().to_string();
        let client = UreqOneClick::new();
        for url in [
            format!("{base}/u"),
            "http://example.com/u".to_string(),
            "https://127.0.0.1/u".to_string(),
            format!("https://127.0.0.1:{port}/u"),
            "https://[::1]/u".to_string(),
            "https://user:pw@example.com/u".to_string(),
            "https://example.com:8443/u".to_string(),
            // Resolves to loopback addresses without the network.
            "https://localhost/u".to_string(),
            format!("https://localhost:{port}/u"),
            "not a url".to_string(),
        ] {
            let result = client.post_one_click(&url);
            assert!(matches!(result, Err(PostError::Refused(_))), "{url}: {result:?}");
        }
        assert!(received.lock().unwrap().is_empty());
    }
}
