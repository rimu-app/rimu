//! Reading `Authentication-Results` header fields (RFC 8601).
//!
//! A receiving mail server records what it checked (SPF, DKIM, DMARC, ...)
//! in an `Authentication-Results` field that starts with its own name, the
//! authserv-id. Anyone can write such a field into a message they send, so
//! which fields to believe is the caller's decision: this module only finds
//! and parses them. `ARC-Authentication-Results` is a different field and
//! is never read here.

/// One parsed `Authentication-Results` field.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuthResults {
    /// The authserv-id, lower-cased, naming the server that wrote the field.
    /// `None` when the field starts straight with a result, as Microsoft's
    /// servers write it.
    pub authserv_id: Option<String>,
    /// The results in the order written. Empty for `<id>; none`.
    pub results: Vec<MethodResult>,
}

/// One `method=result` entry of an `Authentication-Results` field.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MethodResult {
    /// The method, lower-cased and without a version (`dmarc`, `dkim`).
    pub method: String,
    /// The result, lower-cased (`pass`, `fail`, `none`, ...).
    pub result: String,
    /// Every `name=value` pair after the result, in order: properties such
    /// as `header.from` and other pairs such as `reason` or Microsoft's
    /// `action`. Names are lower-cased, values are as written (quotes
    /// removed).
    pub properties: Vec<(String, String)>,
}

impl MethodResult {
    /// The value of the first pair with a name.
    ///
    /// Input: the lower-case name, such as `header.from`. Returns its
    /// value, or `None` when the entry has no such pair.
    pub fn property(&self, name: &str) -> Option<&str> {
        self.properties.iter().find(|(key, _)| key == name).map(|(_, value)| value.as_str())
    }
}

/// The largest header block searched, in bytes. Real header blocks are a few
/// kilobytes; this only bounds the work on a hostile message.
const MAX_HEADER_BYTES: usize = 1 << 20;

/// The values of every `Authentication-Results` field of a message, top
/// first.
///
/// Input: the raw message. Only the header block (up to the first empty
/// line) is read; folded lines are joined. Fields whose value is not valid
/// UTF-8 are read lossily. Returns the unfolded values in the order they
/// appear, the most recently added first; an empty list when there are
/// none.
pub fn authentication_results(raw: &[u8]) -> Vec<String> {
    let block = &raw[..raw.len().min(MAX_HEADER_BYTES)];
    let mut fields: Vec<Vec<u8>> = Vec::new();
    let mut current: Option<Vec<u8>> = None;
    for line in block.split(|&byte| byte == b'\n') {
        let line = line.strip_suffix(b"\r").unwrap_or(line);
        if line.is_empty() {
            break;
        }
        if line[0] == b' ' || line[0] == b'\t' {
            if let Some(field) = current.as_mut() {
                field.push(b' ');
                field.extend_from_slice(line);
            }
            continue;
        }
        fields.extend(current.take());
        current = Some(line.to_vec());
    }
    fields.extend(current);
    fields
        .into_iter()
        .filter_map(|field| {
            let colon = field.iter().position(|&byte| byte == b':')?;
            let name = field[..colon].trim_ascii();
            if !name.eq_ignore_ascii_case(b"authentication-results") {
                return None;
            }
            Some(String::from_utf8_lossy(field[colon + 1..].trim_ascii()).into_owned())
        })
        .collect()
}

/// A lexical piece of a field value.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Token {
    /// A run of characters other than space, `;`, `=`, `(` and `"`.
    Word(String),
    /// A quoted string, without its quotes and escapes.
    Quoted(String),
    /// `=`.
    Equals,
    /// `;`.
    Semicolon,
}

/// Split a field value into tokens, dropping comments.
///
/// Input: the unfolded value. Comments nest and may hold quoted pairs;
/// quoted strings may hold `\"`. An unclosed comment or quoted string ends
/// at the end of the value. Returns the tokens in order.
fn tokens(value: &str) -> Vec<Token> {
    let mut out = Vec::new();
    let mut chars = value.chars().peekable();
    while let Some(&c) = chars.peek() {
        match c {
            ' ' | '\t' | '\r' | '\n' => {
                chars.next();
            }
            ';' => {
                chars.next();
                out.push(Token::Semicolon);
            }
            '=' => {
                chars.next();
                out.push(Token::Equals);
            }
            '(' => {
                chars.next();
                let mut depth = 1usize;
                while depth > 0 {
                    match chars.next() {
                        Some('\\') => {
                            chars.next();
                        }
                        Some('(') => depth += 1,
                        Some(')') => depth -= 1,
                        Some(_) => {}
                        None => break,
                    }
                }
            }
            '"' => {
                chars.next();
                let mut text = String::new();
                loop {
                    match chars.next() {
                        Some('\\') => text.extend(chars.next()),
                        Some('"') | None => break,
                        Some(other) => text.push(other),
                    }
                }
                out.push(Token::Quoted(text));
            }
            _ => {
                let mut word = String::new();
                while let Some(&c) = chars.peek() {
                    if matches!(c, ' ' | '\t' | '\r' | '\n' | ';' | '=' | '(' | '"') {
                        break;
                    }
                    word.push(c);
                    chars.next();
                }
                out.push(Token::Word(word));
            }
        }
    }
    out
}

/// The text of a word or quoted string.
///
/// Input: a token. Returns its text, or `None` for `=` and `;`.
fn text(token: &Token) -> Option<&str> {
    match token {
        Token::Word(word) => Some(word),
        Token::Quoted(quoted) => Some(quoted),
        Token::Equals | Token::Semicolon => None,
    }
}

/// Parse one `method=result name=value ...` group.
///
/// Input: the tokens between two `;`. Returns the entry, or `None` when the
/// group does not start with `method=result`. Pairs that are not
/// `name=value` are skipped.
fn method_result(group: &[Token]) -> Option<MethodResult> {
    let [Token::Word(method), Token::Equals, result, rest @ ..] = group else {
        return None;
    };
    let method = method.split('/').next().unwrap_or_default().to_ascii_lowercase();
    let result = text(result)?.to_ascii_lowercase();
    if method.is_empty() || result.is_empty() {
        return None;
    }
    let mut properties = Vec::new();
    let mut index = 0;
    while index < rest.len() {
        match (&rest[index], rest.get(index + 1), rest.get(index + 2).and_then(text)) {
            (Token::Word(name), Some(Token::Equals), Some(value)) => {
                properties.push((name.to_ascii_lowercase(), value.to_string()));
                index += 3;
            }
            _ => index += 1,
        }
    }
    Some(MethodResult { method, result, properties })
}

/// Parse an `Authentication-Results` field value.
///
/// Input: the unfolded value (after the colon). Accepts the RFC 8601 form
/// `authserv-id [version]; method=result ...; ...`, with comments, quoted
/// strings and any case, `authserv-id; none`, and Microsoft's form that
/// starts with a result and names no authserv-id. Groups that are not
/// `method=result` are skipped. Returns the parsed field, or `None` when
/// the value is empty or starts with neither an authserv-id nor a result.
pub fn parse_authentication_results(value: &str) -> Option<AuthResults> {
    let tokens = tokens(value);
    let mut groups = tokens.split(|token| *token == Token::Semicolon);
    let first = groups.next()?;
    let id = match first {
        [id] => Some(id),
        [id, Token::Word(version)] if version.bytes().all(|byte| byte.is_ascii_digit()) => Some(id),
        _ => None,
    };
    let (authserv_id, first_result) = match (id, first) {
        (Some(id), _) => {
            let id = text(id)?.trim().trim_end_matches('.').to_ascii_lowercase();
            if id.is_empty() {
                return None;
            }
            (Some(id), None)
        }
        (None, [Token::Word(_), Token::Equals, ..]) => (None, Some(method_result(first)?)),
        (None, _) => return None,
    };
    let results = first_result.into_iter().chain(groups.filter_map(method_result)).collect();
    Some(AuthResults { authserv_id, results })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Shorthand for an expected entry.
    fn entry(method: &str, result: &str, properties: &[(&str, &str)]) -> MethodResult {
        MethodResult {
            method: method.to_string(),
            result: result.to_string(),
            properties: properties.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect(),
        }
    }

    #[test]
    fn finds_every_field_top_first_and_unfolds_it() {
        let raw = b"Received: from a\r\n\
Authentication-Results: mx.google.com;\r\n       dkim=pass header.i=@example.com;\r\n\
\tdmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=example.com\r\n\
ARC-Authentication-Results: i=1; mx.google.com; dmarc=pass header.from=evil.example\r\n\
authentication-results : forged.example; dmarc=pass\r\n\
Subject: x\r\n\r\nAuthentication-Results: body.example; dmarc=pass\r\n";
        assert_eq!(
            authentication_results(raw),
            vec![
                "mx.google.com;        dkim=pass header.i=@example.com; \tdmarc=pass (p=REJECT sp=REJECT dis=NONE) \
                 header.from=example.com"
                    .to_string(),
                "forged.example; dmarc=pass".to_string(),
            ]
        );
        assert!(authentication_results(b"").is_empty());
        assert!(authentication_results(b"\r\n\r\nAuthentication-Results: x; dmarc=pass").is_empty());
        assert_eq!(authentication_results(b"Authentication-Results: a; none\n"), vec!["a; none".to_string()]);
    }

    #[test]
    fn parses_real_world_fields() {
        let cases: Vec<(&str, &str, Option<&str>, Vec<MethodResult>)> = vec![
            (
                "gmail",
                "mx.google.com;\r\n       dkim=pass header.i=@example.com header.s=s1 header.b=AbC/d+e=;\r\n       \
                 spf=pass (google.com: domain of bounce@example.com designates 192.0.2.1 as permitted sender) \
                 smtp.mailfrom=bounce@example.com;\r\n       \
                 dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=example.com",
                Some("mx.google.com"),
                vec![
                    entry("dkim", "pass", &[("header.i", "@example.com"), ("header.s", "s1"), ("header.b", "AbC/d+e")]),
                    entry("spf", "pass", &[("smtp.mailfrom", "bounce@example.com")]),
                    entry("dmarc", "pass", &[("header.from", "example.com")]),
                ],
            ),
            (
                "outlook, no authserv-id",
                "spf=pass (sender IP is 192.0.2.1) smtp.mailfrom=example.com; dkim=pass (signature was verified) \
                 header.d=example.com;dmarc=bestguesspass action=none header.from=example.com;compauth=pass \
                 reason=109",
                None,
                vec![
                    entry("spf", "pass", &[("smtp.mailfrom", "example.com")]),
                    entry("dkim", "pass", &[("header.d", "example.com")]),
                    entry("dmarc", "bestguesspass", &[("action", "none"), ("header.from", "example.com")]),
                    entry("compauth", "pass", &[("reason", "109")]),
                ],
            ),
            (
                "fastmail",
                "mx3.messagingengine.com;\r\n    dkim=pass (2048-bit rsa key sha256) header.d=example.com \
                 header.i=@example.com header.b=Xy header.a=rsa-sha256 header.s=s1 x-bits=2048;\r\n    \
                 dmarc=pass policy.published-domain-policy=reject policy.applied-disposition=none \
                 policy.evaluated-disposition=none (p=reject,d=none,d.eval=none) policy.policy-from=p \
                 header.from=example.com;\r\n    spf=pass smtp.mailfrom=example.com; x-me-sender=none",
                Some("mx3.messagingengine.com"),
                vec![
                    entry(
                        "dkim",
                        "pass",
                        &[
                            ("header.d", "example.com"),
                            ("header.i", "@example.com"),
                            ("header.b", "Xy"),
                            ("header.a", "rsa-sha256"),
                            ("header.s", "s1"),
                            ("x-bits", "2048"),
                        ],
                    ),
                    entry(
                        "dmarc",
                        "pass",
                        &[
                            ("policy.published-domain-policy", "reject"),
                            ("policy.applied-disposition", "none"),
                            ("policy.evaluated-disposition", "none"),
                            ("policy.policy-from", "p"),
                            ("header.from", "example.com"),
                        ],
                    ),
                    entry("spf", "pass", &[("smtp.mailfrom", "example.com")]),
                    entry("x-me-sender", "none", &[]),
                ],
            ),
            (
                "yahoo, comment glued to the result",
                "atlas210.free.mail.ne1.yahoo.com;\r\n dkim=pass header.i=@example.com header.s=s1;\r\n \
                 spf=pass smtp.mailfrom=example.com;\r\n dmarc=pass(p=REJECT) header.from=example.com;",
                Some("atlas210.free.mail.ne1.yahoo.com"),
                vec![
                    entry("dkim", "pass", &[("header.i", "@example.com"), ("header.s", "s1")]),
                    entry("spf", "pass", &[("smtp.mailfrom", "example.com")]),
                    entry("dmarc", "pass", &[("header.from", "example.com")]),
                ],
            ),
            (
                "icloud, one method per field",
                "dmarc.icloud.com; dmarc=pass header.from=example.com",
                Some("dmarc.icloud.com"),
                vec![entry("dmarc", "pass", &[("header.from", "example.com")])],
            ),
            (
                "version, quoted id, nested comment, quoted value, method version, reason",
                "\"Example.ORG.\" 1; DKIM/1=Pass (good (really \\) nested)) header.d=\"ex ample.org\"; \
                 DMARC=FAIL reason=\"no; alignment\" Header.From=Example.org",
                Some("example.org"),
                vec![
                    entry("dkim", "pass", &[("header.d", "ex ample.org")]),
                    entry("dmarc", "fail", &[("reason", "no; alignment"), ("header.from", "Example.org")]),
                ],
            ),
            ("none", "mx.example.net; none", Some("mx.example.net"), vec![]),
            (
                "garbage groups are skipped",
                "mx.example.net; ===; dmarc; dmarc=; =pass; dmarc=pass header.from",
                Some("mx.example.net"),
                vec![entry("dmarc", "pass", &[])],
            ),
        ];
        for (name, value, id, results) in cases {
            let parsed = parse_authentication_results(value).unwrap_or_else(|| panic!("{name}: not parsed"));
            assert_eq!(parsed.authserv_id.as_deref(), id, "{name}");
            assert_eq!(parsed.results, results, "{name}");
        }
    }

    #[test]
    fn refuses_values_without_an_authserv_id_or_result() {
        for value in ["", "   ", ";", "; dmarc=pass", "(only a comment)", "a b c; dmarc=pass", "= pass", "\"\"; x=y"] {
            assert_eq!(parse_authentication_results(value), None, "{value:?}");
        }
    }

    #[test]
    fn never_panics_on_hostile_input() {
        let samples = ["(((", "\"", "\\", "a; (", "a; dmarc=\"", "a; dmarc=pass (\\", "é; dmarc=pâss", "a;;;;"];
        for value in samples {
            let _ = parse_authentication_results(value);
        }
        let _ = authentication_results(b"Authentication-Results\r\n \r\n");
        let _ = authentication_results(&[0xff, b':', 0xfe, b'\n']);
    }

    #[test]
    fn property_finds_the_first_pair() {
        let parsed = parse_authentication_results("a; dmarc=pass header.from=x.org header.from=y.org").unwrap();
        assert_eq!(parsed.results[0].property("header.from"), Some("x.org"));
        assert_eq!(parsed.results[0].property("header.d"), None);
    }
}
