//! Whether the account's own mail provider vouches for a message's sender.
//!
//! The `From` header proves nothing by itself. The server that received a
//! message for the account records its checks in an
//! `Authentication-Results` field that starts with the server's name (the
//! authserv-id) and, per RFC 8601, removes any such field carrying its own
//! name that the message already had. So a field with the provider's name
//! that reaches the mailbox was written by the provider. Fields with other
//! names were written by someone else (often the sender) and are ignored;
//! among the provider's fields the topmost, the most recent, decides. The
//! sender counts as verified when that field says DMARC passed for the
//! `From` domain.

use std::net::IpAddr;

use rimu_mime::{authentication_results, parse_authentication_results, AuthResults};

/// How the provider names itself in the fields it writes.
#[derive(Debug, Clone, Copy)]
enum IdMatch {
    /// Exactly this name.
    Exact(&'static str),
    /// This domain or any name under it (dot-bounded).
    Domain(&'static str),
    /// No authserv-id at all: Microsoft's servers start the field with the
    /// first result.
    Missing,
}

/// A mail provider Rimu knows, by the IMAP hosts its accounts use.
#[derive(Debug)]
struct Provider {
    /// IMAP hosts, lower-case.
    imap_hosts: &'static [&'static str],
    /// The names its receiving servers write as authserv-id.
    ids: &'static [IdMatch],
    /// Whether a DKIM signature aligned with the `From` domain counts when
    /// the provider reports no DMARC result (or `dmarc=none`). Off wherever
    /// the provider reports DMARC: there the rule is "DMARC passed". On for
    /// Yandex, which never writes a DMARC result, so its accounts could
    /// otherwise never verify a sender.
    dkim_fallback: bool,
}

/// The providers whose authserv-ids are known. Google Workspace and
/// Microsoft 365 accounts on their own domains use the Gmail and Outlook
/// hosts, so they are covered too.
const PROVIDERS: &[Provider] = &[
    // Gmail and Google Workspace: one field, `mx.google.com; ... dmarc=pass
    // (p=REJECT sp=REJECT dis=NONE) header.from=...`; no `dmarc` result when
    // the domain publishes no DMARC record.
    Provider {
        imap_hosts: &["imap.gmail.com", "imap.googlemail.com"],
        ids: &[IdMatch::Exact("mx.google.com")],
        dkim_fallback: false,
    },
    // Fastmail: `mx1.messagingengine.com` to `mx6.messagingengine.com`.
    Provider {
        imap_hosts: &["imap.fastmail.com", "mail.messagingengine.com"],
        ids: &[IdMatch::Domain("messagingengine.com")],
        dkim_fallback: false,
    },
    // iCloud: one field per method (`spf.icloud.com`,
    // `dkim-verifier.icloud.com`, ...); the DMARC result is in the
    // `dmarc.icloud.com` field.
    Provider { imap_hosts: &["imap.mail.me.com"], ids: &[IdMatch::Exact("dmarc.icloud.com")], dkim_fallback: false },
    // Outlook.com and Microsoft 365: `spf=...; dkim=...; dmarc=pass
    // action=none header.from=...; compauth=...` with no authserv-id. A
    // field the message already had is renamed `Authentication-Results-Original`.
    Provider {
        imap_hosts: &["outlook.office365.com", "outlook.office.com", "imap-mail.outlook.com"],
        ids: &[IdMatch::Missing, IdMatch::Domain("protection.outlook.com"), IdMatch::Domain("prod.outlook.com")],
        dkim_fallback: false,
    },
    // Yahoo: `atlas210.free.mail.ne1.yahoo.com` and the like.
    Provider { imap_hosts: &["imap.mail.yahoo.com"], ids: &[IdMatch::Domain("yahoo.com")], dkim_fallback: false },
    // Yandex: `mxfront1o.mail.yandex.net` and the like; writes SPF and DKIM
    // but no DMARC result, so an aligned DKIM signature stands in for it.
    Provider {
        imap_hosts: &["imap.yandex.com", "imap.yandex.ru"],
        ids: &[IdMatch::Domain("mail.yandex.net")],
        dkim_fallback: true,
    },
    // Mail.ru: `mxs.mail.ru`.
    Provider { imap_hosts: &["imap.mail.ru"], ids: &[IdMatch::Domain("mail.ru")], dkim_fallback: false },
];

/// Two-label public suffixes under which unrelated people own domains. An
/// IMAP host directly under one of these (`imap.example.co.uk` is fine,
/// `mail.co.uk` is not) is trusted only for its own exact name.
const SHARED_SUFFIXES: &[&str] = &[
    "co.uk", "org.uk", "me.uk", "ac.uk", "gov.uk", "ltd.uk", "plc.uk", "net.uk", "com.au", "net.au", "org.au",
    "edu.au", "co.nz", "net.nz", "org.nz", "co.jp", "ne.jp", "or.jp", "ac.jp", "co.kr", "or.kr", "co.za", "org.za",
    "co.in", "net.in", "org.in", "co.il", "org.il", "com.br", "net.br", "org.br", "com.ar", "com.mx", "com.cn",
    "net.cn", "org.cn", "com.tw", "com.hk", "com.sg", "com.my", "com.tr", "com.ua", "com.pl", "com.ru", "net.ru",
    "org.ru", "msk.ru", "spb.ru", "co.id", "or.id", "com.vn", "com.ph", "com.pk", "com.eg", "com.sa", "co.th", "in.th",
    "com.co", "com.pe", "com.es", "com.gr", "com.pt", "co.at", "or.at", "co.hu", "eu.org",
];

/// Which `Authentication-Results` fields to believe for one account.
#[derive(Debug, Clone, Copy)]
enum Verifier<'a> {
    /// A known provider.
    Provider(&'static Provider),
    /// Any other server, by its IMAP host (lower-case, no trailing dot).
    Server(&'a str),
}

impl Verifier<'_> {
    /// Whether a field written under this authserv-id is the provider's.
    ///
    /// Input: the field's lower-case authserv-id, `None` when it has none.
    /// A known provider's fields are matched by its table; another server's
    /// by the rule in [`server_trusts`].
    fn trusts(&self, id: Option<&str>) -> bool {
        match self {
            Verifier::Provider(provider) => provider.ids.iter().any(|pattern| match (pattern, id) {
                (IdMatch::Exact(name), Some(id)) => id == *name,
                (IdMatch::Domain(domain), Some(id)) => within(id, domain),
                (IdMatch::Missing, None) => true,
                (IdMatch::Exact(_) | IdMatch::Domain(_), None) | (IdMatch::Missing, Some(_)) => false,
            }),
            Verifier::Server(host) => id.is_some_and(|id| server_trusts(host, id)),
        }
    }

    /// Whether an aligned DKIM pass stands in for a missing DMARC result.
    fn dkim_fallback(&self) -> bool {
        match self {
            Verifier::Provider(provider) => provider.dkim_fallback,
            Verifier::Server(_) => false,
        }
    }
}

/// Whether a name is a domain or under it, dot-bounded.
///
/// Inputs: the name and the domain, both lower-case. Returns true for
/// `mx3.messagingengine.com` under `messagingengine.com`, false for
/// `evilmessagingengine.com`.
fn within(name: &str, domain: &str) -> bool {
    name == domain || name.strip_suffix(domain).is_some_and(|head| head.ends_with('.'))
}

/// Whether a server that is not a known provider wrote a field.
///
/// Inputs: the account's IMAP host and the field's authserv-id, both
/// lower-case. Trusted: the IMAP host itself, and names under the host's
/// parent domain (`mx.example.org` for `imap.example.org`) when that parent
/// has at least two labels and is not a shared public suffix such as
/// `co.uk`. An IP address host is trusted only for its exact text. Without
/// a public-suffix list this misses some setups (a provider whose mail
/// servers sit under another domain than its IMAP host): those messages
/// just do not verify.
fn server_trusts(host: &str, id: &str) -> bool {
    if id == host {
        return true;
    }
    if host.trim_start_matches('[').trim_end_matches(']').parse::<IpAddr>().is_ok() {
        return false;
    }
    match host.split_once('.') {
        Some((_, parent)) if parent.contains('.') && !SHARED_SUFFIXES.contains(&parent) => within(id, parent),
        Some(_) | None => false,
    }
}

/// Pick the rule for an account.
///
/// Input: the account's IMAP host. Returns the known provider whose host it
/// is, or the server rule for the host itself.
fn verifier(host: &str) -> Verifier<'_> {
    match PROVIDERS.iter().find(|provider| provider.imap_hosts.contains(&host)) {
        Some(provider) => Verifier::Provider(provider),
        None => Verifier::Server(host),
    }
}

/// The domain part of an address or domain, normalised.
///
/// Input: `user@example.com`, `@example.com` or `example.com`. Returns the
/// lower-case text after the last `@`, without a trailing dot.
fn domain_of(value: &str) -> String {
    let domain = value.rsplit('@').next().unwrap_or_default();
    domain.trim().trim_end_matches('.').to_ascii_lowercase()
}

/// Whether a DKIM result in a field signs for the `From` domain.
///
/// Inputs: the field and the `From` domain. True when a `dkim=pass` names
/// (in `header.d`, else `header.i`) the same domain, a parent or a child of
/// it (relaxed alignment, with both sides having at least two labels).
fn dkim_aligned(field: &AuthResults, from_domain: &str) -> bool {
    field.results.iter().filter(|entry| entry.method == "dkim" && entry.result == "pass").any(|entry| {
        let Some(signer) = entry.property("header.d").or_else(|| entry.property("header.i")) else {
            return false;
        };
        let signer = domain_of(signer);
        signer.contains('.') && (within(&signer, from_domain) || within(from_domain, &signer))
    })
}

/// What the provider's field says about the `From` domain.
///
/// Inputs: the provider's topmost field, the `From` domain (lower-case) and
/// whether an aligned DKIM pass may stand in for a missing DMARC result.
/// The first `dmarc` result decides: `pass` verifies when its `header.from`
/// (if given) is the `From` domain; `none` or no DMARC result at all
/// verify only through the DKIM fallback; anything else (`fail`,
/// Microsoft's `bestguesspass`, `temperror`, ...) does not. Returns whether
/// the sender is verified.
fn field_verifies(field: &AuthResults, from_domain: &str, dkim_fallback: bool) -> bool {
    match field.results.iter().find(|entry| entry.method == "dmarc") {
        Some(dmarc) if dmarc.result == "pass" => {
            dmarc.property("header.from").is_none_or(|domain| domain_of(domain) == from_domain)
        }
        Some(dmarc) if dmarc.result == "none" => dkim_fallback && dkim_aligned(field, from_domain),
        Some(_) => false,
        None => dkim_fallback && dkim_aligned(field, from_domain),
    }
}

/// How many `From` fields a message's header has.
///
/// Input: the raw message. A message must have exactly one (RFC 5322,
/// section 3.6). With two, readers disagree about which one counts and a
/// provider's verdict is about one of them at most, so nothing may be
/// tied to either: not the provider's word, not a signature. Returns the
/// number of fields named `From`, in any case.
pub(crate) fn from_field_count(raw: &[u8]) -> usize {
    rimu_mime::header_list(raw).iter().filter(|field| field.name.eq_ignore_ascii_case("From")).count()
}

/// Whether the account's provider says a message really comes from its
/// `From` domain.
///
/// Inputs: the raw message, the account's IMAP host (`None` when it has
/// none, which never verifies) and the address of the message's only
/// `From`. Reads the topmost `Authentication-Results` field the provider
/// wrote (see the module notes) and returns whether it reports DMARC
/// passing for that address's domain; false when there is no such field,
/// the address has no domain, the host is empty, or the message has more
/// than one `From` field (see [`from_field_count`]).
pub(crate) fn sender_verified(raw: &[u8], imap_host: Option<&str>, from: &str) -> bool {
    if from_field_count(raw) != 1 {
        return false;
    }
    let from_domain = match from.rsplit_once('@') {
        Some((_, domain)) => domain_of(domain),
        None => return false,
    };
    let host = imap_host.map(|host| host.trim().trim_end_matches('.').to_ascii_lowercase()).unwrap_or_default();
    if from_domain.is_empty() || host.is_empty() {
        return false;
    }
    let verifier = verifier(&host);
    authentication_results(raw)
        .iter()
        .filter_map(|value| parse_authentication_results(value))
        .find(|field| verifier.trusts(field.authserv_id.as_deref()))
        .is_some_and(|field| field_verifies(&field, &from_domain, verifier.dkim_fallback()))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A message with the given `Authentication-Results` values, top first.
    fn message(fields: &[&str]) -> Vec<u8> {
        let mut raw = String::from("Received: from mx by mx\r\n");
        for field in fields {
            raw.push_str(&format!("Authentication-Results: {field}\r\n"));
        }
        raw.push_str("From: Anna <anna@example.com>\r\nSubject: Hi\r\n\r\n<p>Hi</p>\r\n");
        raw.into_bytes()
    }

    /// Gmail's field for a message from example.com with the given DMARC clause.
    fn gmail(dmarc: &str) -> String {
        format!(
            "mx.google.com;\r\n       dkim=pass header.i=@example.com header.s=s1 header.b=AbC;\r\n       \
             spf=pass (google.com: domain of bounce@example.com designates 192.0.2.1 as permitted sender) \
             smtp.mailfrom=bounce@example.com{dmarc}"
        )
    }

    #[test]
    fn decides_by_the_providers_topmost_field() {
        let pass = gmail(";\r\n       dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=example.com");
        let fail = gmail(";\r\n       dmarc=fail (p=NONE sp=NONE dis=NONE) header.from=example.com");
        let no_dmarc = gmail("");
        let forged = "evil.example; dmarc=pass header.from=example.com";
        let outlook = |dmarc: &str| {
            format!(
                "spf=pass (sender IP is 192.0.2.1) smtp.mailfrom=example.com; dkim=pass (signature was verified) \
                 header.d=example.com;dmarc={dmarc} action=none header.from=example.com;compauth=pass reason=100"
            )
        };
        let fastmail = "mx3.messagingengine.com;\r\n    dkim=pass (2048-bit rsa key sha256) header.d=example.com \
            header.i=@example.com header.b=Xy;\r\n    dmarc=pass policy.published-domain-policy=reject \
            (p=reject,d=none,d.eval=none) policy.policy-from=p header.from=example.com;\r\n    \
            spf=pass smtp.mailfrom=example.com; x-me-sender=none";
        let icloud = [
            "bimi.icloud.com; bimi=skipped reason=\"insufficient dmarc\"",
            "dmarc.icloud.com; dmarc=pass header.from=example.com",
            "dkim-verifier.icloud.com; dkim=pass (2048-bit key) header.d=example.com header.i=@example.com",
            "spf.icloud.com; spf=pass (spf.icloud.com: domain of bounce@example.com designates 192.0.2.1 as \
             permitted sender) smtp.mailfrom=bounce@example.com",
        ];
        let yahoo = "atlas210.free.mail.ne1.yahoo.com;\r\n dkim=pass header.i=@example.com header.s=s1;\r\n \
            spf=pass smtp.mailfrom=example.com;\r\n dmarc=pass(p=REJECT) header.from=example.com;";
        let yandex = "mxfront1o.mail.yandex.net; spf=pass (mxfront1o.mail.yandex.net: domain of example.com \
            designates 192.0.2.1 as permitted sender, rule=[ip4:192.0.2.0/24]) smtp.mail=bounce@example.com; \
            dkim=pass header.i=@example.com";
        let yandex_other = "mxfront1o.mail.yandex.net; spf=pass smtp.mail=bounce@bulk.example; \
            dkim=pass header.i=@bulk.example";
        let yandex_spf = "mxfront1o.mail.yandex.net; spf=pass smtp.mail=bounce@example.com";
        let mail_ru = "mxs.mail.ru; spf=pass (mx152.i.mail.ru: domain of example.com designates 192.0.2.1 as \
            permitted sender) smtp.mailfrom=bounce@example.com smtp.helo=mail.example.com; \
            dkim=pass header.d=example.com; dmarc=pass header.from=anna@example.com";
        let owned = |fields: &[&str]| fields.iter().map(|field| field.to_string()).collect::<Vec<_>>();
        let cases: Vec<(&str, &str, Vec<String>, bool)> = vec![
            ("gmail pass", "imap.gmail.com", owned(&[&pass]), true),
            ("gmail host in any case", "IMAP.Gmail.com.", owned(&[&pass]), true),
            ("gmail fail", "imap.gmail.com", owned(&[&fail]), false),
            ("gmail, no DMARC record", "imap.gmail.com", owned(&[&no_dmarc]), false),
            ("gmail none", "imap.gmail.com", owned(&[&gmail("; dmarc=none header.from=example.com")]), false),
            (
                "pass for another domain",
                "imap.gmail.com",
                owned(&[&gmail("; dmarc=pass header.from=evil.example")]),
                false,
            ),
            ("pass without header.from", "imap.gmail.com", owned(&[&gmail("; dmarc=pass")]), true),
            ("no field", "imap.gmail.com", Vec::new(), false),
            ("only a forged field", "imap.gmail.com", owned(&[forged]), false),
            ("forged field above the real one", "imap.gmail.com", owned(&[forged, &fail]), false),
            ("forged field below the real one", "imap.gmail.com", owned(&[&fail, forged]), false),
            ("forged provider field below the real one", "imap.gmail.com", owned(&[&fail, &pass]), false),
            ("real pass above a forged provider fail", "imap.gmail.com", owned(&[&pass, &fail]), true),
            // Indistinguishable from the provider's own field; the provider
            // removes such fields on arrival (RFC 8601 section 5).
            ("only a forged provider field", "imap.gmail.com", owned(&[&pass]), true),
            ("first dmarc result decides", "imap.gmail.com", owned(&[&gmail("; dmarc=fail; dmarc=pass")]), false),
            ("outlook pass", "outlook.office365.com", owned(&[&outlook("pass")]), true),
            ("outlook bestguesspass", "outlook.office365.com", owned(&[&outlook("bestguesspass")]), false),
            ("outlook fail", "outlook.office365.com", owned(&[&outlook("fail")]), false),
            ("an id-less field elsewhere", "imap.gmail.com", owned(&[&outlook("pass")]), false),
            ("a named field at outlook", "outlook.office365.com", owned(&[&pass]), false),
            ("fastmail", "imap.fastmail.com", owned(&[fastmail]), true),
            ("fastmail field at gmail", "imap.gmail.com", owned(&[fastmail]), false),
            ("icloud", "imap.mail.me.com", owned(&icloud), true),
            ("icloud without its dmarc field", "imap.mail.me.com", owned(&[icloud[0], icloud[2]]), false),
            ("yahoo", "imap.mail.yahoo.com", owned(&[yahoo]), true),
            ("yandex: no DMARC result, the aligned DKIM signature counts", "imap.yandex.com", owned(&[yandex]), true),
            ("yandex: a signature of another domain does not count", "imap.yandex.com", owned(&[yandex_other]), false),
            ("yandex: SPF alone does not count", "imap.yandex.com", owned(&[yandex_spf]), false),
            ("mail.ru, address in header.from", "imap.mail.ru", owned(&[mail_ru]), true),
            ("no host", "", owned(&[&pass]), false),
        ];
        for (name, host, fields, verified) in cases {
            let fields: Vec<&str> = fields.iter().map(String::as_str).collect();
            let raw = message(&fields);
            let host = if host.is_empty() { None } else { Some(host) };
            assert_eq!(sender_verified(&raw, host, "anna@example.com"), verified, "{name}");
        }
        let arc = b"ARC-Authentication-Results: i=1; mx.google.com; dmarc=pass header.from=example.com\r\n\
From: anna@example.com\r\n\r\nx";
        assert!(!sender_verified(arc, Some("imap.gmail.com"), "anna@example.com"));
        let raw = message(&[&pass]);
        assert!(sender_verified(&raw, Some("imap.gmail.com"), "Anna@EXAMPLE.com"));
        assert!(!sender_verified(&raw, Some("imap.gmail.com"), "anna@sub.example.com"));
        assert!(!sender_verified(&raw, Some("imap.gmail.com"), "no-domain"));
        assert!(!sender_verified(&raw, Some("imap.gmail.com"), "anna@"));
    }

    #[test]
    fn matches_authserv_ids_per_provider() {
        let cases: &[(&str, Option<&str>, bool)] = &[
            ("imap.gmail.com", Some("mx.google.com"), true),
            ("imap.gmail.com", Some("mx2.google.com"), false),
            ("imap.gmail.com", Some("google.com"), false),
            ("imap.gmail.com", None, false),
            ("imap.fastmail.com", Some("mx6.messagingengine.com"), true),
            ("imap.fastmail.com", Some("evilmessagingengine.com"), false),
            ("imap.mail.me.com", Some("dmarc.icloud.com"), true),
            ("imap.mail.me.com", Some("dkim-verifier.icloud.com"), false),
            ("outlook.office365.com", None, true),
            ("outlook.office365.com", Some("bn8nam12ft063.mail.protection.outlook.com"), true),
            ("outlook.office365.com", Some("outlook.com"), false),
            ("imap.mail.yahoo.com", Some("atlas-production.v2.mail.gq1.yahoo.com"), true),
            ("imap.mail.yahoo.com", Some("yahoo.com.evil.example"), false),
            ("imap.yandex.com", Some("mxback12o.mail.yandex.net"), true),
            ("imap.mail.ru", Some("mxs.mail.ru"), true),
            // Other servers: the host, or a sibling under its parent domain.
            ("imap.example.org", Some("imap.example.org"), true),
            ("imap.example.org", Some("mx.example.org"), true),
            ("imap.example.org", Some("example.org"), true),
            ("imap.example.org", Some("mx.other.org"), false),
            ("imap.example.org", Some("mx.example.org.evil.example"), false),
            ("imap.example.org", None, false),
            ("mail.example.co.uk", Some("mx.example.co.uk"), true),
            ("mail.co.uk", Some("mx.co.uk"), false),
            ("mail.co.uk", Some("mail.co.uk"), true),
            ("example.com", Some("mx.example.com"), false),
            ("example.com", Some("example.com"), true),
            ("localhost", Some("localhost"), true),
            ("localhost", Some("other"), false),
            ("192.0.2.1", Some("192.0.2.1"), true),
            ("192.0.2.1", Some("0.2.1"), false),
            ("[2001:db8::1]", Some("db8::1]"), false),
        ];
        for (host, id, trusted) in cases {
            assert_eq!(verifier(host).trusts(*id), *trusted, "{host} {id:?}");
        }
    }

    #[test]
    fn the_dkim_fallback_needs_an_aligned_signature() {
        let field = |text: &str| parse_authentication_results(text).unwrap();
        let cases: &[(&str, bool)] = &[
            ("mx.example.org; dkim=pass header.i=@example.com", true),
            ("mx.example.org; dkim=pass header.d=mail.example.com", true),
            ("mx.example.org; dkim=pass header.d=com", false),
            ("mx.example.org; dkim=pass header.d=other.example", false),
            ("mx.example.org; dkim=fail header.d=example.com", false),
            ("mx.example.org; spf=pass smtp.mailfrom=example.com", false),
            ("mx.example.org; dkim=pass header.d=example.com; dmarc=none header.from=example.com", true),
            ("mx.example.org; dkim=pass header.d=example.com; dmarc=fail header.from=example.com", false),
        ];
        for (text, verified) in cases {
            assert_eq!(field_verifies(&field(text), "example.com", true), *verified, "{text}");
            assert!(!field_verifies(&field(text), "example.com", false), "{text} without the fallback");
        }
    }
}
