//! Following redirects over the one-hop client.

use url::Url;

use crate::http::{plain_https_url, HttpError, HttpGet, HttpReply, HttpRequest};

/// GET a URL and follow its redirects, one checked hop at a time.
///
/// Every hop must pass [`plain_https_url`] (`https:`, default port, a host
/// name, no credentials) before it is requested, and the client checks its
/// addresses again; so a redirect cannot lead to a clear connection or into
/// the local network. A relative `Location` is resolved against the hop's
/// URL. Inputs: the client, the first request, how many redirects may be
/// followed, and a check asked before every hop whether to go on (the time is
/// not up, somebody still wants the answer). Returns the first reply that is
/// not a redirect, whatever its status, or why there is none.
pub fn get_following(
    http: &dyn HttpGet,
    request: &HttpRequest,
    max_redirects: usize,
    go_on: &dyn Fn() -> bool,
) -> Result<HttpReply, HttpError> {
    let mut request = request.clone();
    for _ in 0..=max_redirects {
        request.url = plain_https_url(&request.url)?.url;
        if !go_on() {
            return Err(HttpError::Network("no longer wanted".to_string()));
        }
        let reply = http.get(&request)?;
        if !matches!(reply.status, 301 | 302 | 303 | 307 | 308) {
            return Ok(reply);
        }
        let target = reply.location.ok_or_else(|| HttpError::Network("a redirect without a target".to_string()))?;
        request.url = Url::parse(&request.url)
            .and_then(|current| current.join(&target))
            .map_err(|e| HttpError::Refused(format!("redirect: {e}")))?
            .into();
    }
    Err(HttpError::Refused("too many redirects".to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    /// Redirects by URL; any other URL is answered 200 with its own URL.
    struct Redirects {
        /// From and to.
        hops: Vec<(&'static str, Option<&'static str>)>,
        /// What was asked for.
        asked: Mutex<Vec<String>>,
    }

    impl HttpGet for Redirects {
        /// Answer from the list.
        fn get(&self, request: &HttpRequest) -> Result<HttpReply, HttpError> {
            self.asked.lock().unwrap().push(request.url.clone());
            Ok(match self.hops.iter().find(|(from, _)| *from == request.url) {
                Some((_, to)) => HttpReply { status: 302, location: to.map(str::to_string), ..Default::default() },
                None => HttpReply { status: 200, body: request.url.clone().into_bytes(), ..Default::default() },
            })
        }
    }

    /// Follow from `https://a.example/` with at most two redirects.
    ///
    /// Inputs: the redirects and how many hops may be asked for before
    /// nobody wants the answer. Returns the result and how many were made.
    fn follow(hops: Vec<(&'static str, Option<&'static str>)>, wanted: usize) -> (Result<HttpReply, HttpError>, usize) {
        let http = Redirects { hops, asked: Mutex::default() };
        let request = HttpRequest::new("https://a.example/", "text/xml", 100);
        let result = get_following(&http, &request, 2, &|| http.asked.lock().unwrap().len() < wanted);
        let asked = http.asked.lock().unwrap().len();
        (result, asked)
    }

    #[test]
    fn redirects_are_followed_up_to_the_limit() {
        let two = vec![
            ("https://a.example/", Some("/x?y=1")),
            ("https://a.example/x?y=1", Some("https://b.example/z")),
        ];
        assert_eq!(follow(two.clone(), 9).0.unwrap().body, b"https://b.example/z");
        let mut three = two;
        three.push(("https://b.example/z", Some("/end")));
        let (result, asked) = follow(three, 9);
        assert!(matches!(result, Err(HttpError::Refused(_))), "{result:?}");
        assert_eq!(asked, 3);
    }

    #[test]
    fn only_plain_https_targets_are_asked() {
        for target in ["http://b.example/", "https://10.0.0.1/", "https://b.example:8443/", "https://u:p@b.example/"] {
            let (result, asked) = follow(vec![("https://a.example/", Some(target))], 9);
            assert!(matches!(result, Err(HttpError::Refused(_))), "{target}: {result:?}");
            assert_eq!(asked, 1, "{target}");
        }
        let (result, _) = follow(vec![("https://a.example/", None)], 9);
        assert!(matches!(result, Err(HttpError::Network(_))), "{result:?}");
    }

    #[test]
    fn nothing_is_asked_once_the_answer_is_not_wanted() {
        let hops = vec![("https://a.example/", Some("/x"))];
        assert_eq!(follow(hops.clone(), 0).1, 0);
        let (result, asked) = follow(hops, 1);
        assert!(result.is_err());
        assert_eq!(asked, 1);
    }
}
