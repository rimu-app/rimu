//! The parts of an e-mail address that finding its servers needs.

use rimu_logo::ascii_host;

/// Longest user name taken from a published configuration.
const MAX_USERNAME: usize = 320;

/// An e-mail address whose servers are looked for.
///
/// Only [`MailAddress::domain`] ever leaves this computer; the address and
/// its local part are used here, to fill in a published user name.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct MailAddress {
    /// The whole address, trimmed.
    address: String,
    /// The part before the last `@`.
    local: String,
    /// The part after it as typed.
    typed_domain: String,
    /// The domain in the form it is looked up: lower case, ASCII.
    domain: String,
}

impl MailAddress {
    /// Split an address.
    ///
    /// Input: the address as typed. Returns it, or `None` when it has no
    /// local part or no valid domain with at least two labels (an address
    /// still being typed, an IP address in brackets).
    pub(crate) fn parse(text: &str) -> Option<Self> {
        let address = text.trim();
        let (local, typed_domain) = address.rsplit_once('@')?;
        if local.is_empty() || address.chars().any(|c| c.is_control() || c.is_whitespace()) {
            return None;
        }
        let domain = ascii_host(typed_domain)?;
        Some(Self {
            address: address.to_string(),
            local: local.to_string(),
            typed_domain: typed_domain.to_string(),
            domain,
        })
    }

    /// The domain as it is looked up: lower case, international names in
    /// their `xn--` form, no trailing dot.
    pub(crate) fn domain(&self) -> &str {
        &self.domain
    }

    /// Whether a host is the domain itself or a name under it.
    ///
    /// Input: a lower-case ASCII host name. Returns false for any other
    /// host, also for one that shares only a parent domain with it.
    pub(crate) fn has_host(&self, host: &str) -> bool {
        host.strip_suffix(self.domain.as_str()).is_some_and(|rest| rest.is_empty() || rest.ends_with('.'))
    }

    /// The host name a published configuration gives.
    ///
    /// Input: the name, in which `%EMAILDOMAIN%` stands for the domain. The
    /// other placeholders are not filled in: a host name is looked up in the
    /// DNS, where the address must not appear. Returns the name in ASCII, or
    /// `None` when it is not a valid host name.
    pub(crate) fn published_host(&self, template: &str) -> Option<String> {
        ascii_host(&template.replace("%EMAILDOMAIN%", &self.domain))
    }

    /// The user name a published configuration gives.
    ///
    /// Input: the name with its placeholders `%EMAILADDRESS%`,
    /// `%EMAILLOCALPART%` and `%EMAILDOMAIN%`. Returns the name to sign in
    /// with when it differs from the address; `None` when it is the address,
    /// and when the name cannot be used (empty, too long, control characters,
    /// or a placeholder Rimu does not know), as the address is the best
    /// guess then.
    pub(crate) fn published_username(&self, template: &str) -> Option<String> {
        let mut name = String::new();
        let mut rest = template.trim();
        // One pass from left to right, so that nothing in the address itself
        // is taken for a placeholder.
        while let Some(at) = rest.find('%') {
            name.push_str(&rest[..at]);
            let after = &rest[at + 1..];
            let (key, remaining) = after.split_once('%')?;
            name.push_str(match key {
                "EMAILADDRESS" => &self.address,
                "EMAILLOCALPART" => &self.local,
                "EMAILDOMAIN" => &self.typed_domain,
                // Deliberate fallback: configurations may name fields only their own provider asks for.
                _ => return None,
            });
            rest = remaining;
        }
        name.push_str(rest);
        let usable = !name.is_empty() && name.len() <= MAX_USERNAME && !name.chars().any(char::is_control);
        (usable && !name.eq_ignore_ascii_case(&self.address)).then_some(name)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_are_split_at_the_last_at_sign() {
        let address = MailAddress::parse(" Anna@Mail.Example.ORG. ").unwrap();
        assert_eq!((address.domain(), address.local.as_str()), ("mail.example.org", "Anna"));
        assert_eq!(MailAddress::parse("info@Bücher.example").unwrap().domain(), "xn--bcher-kva.example");
        for bad in [
            "",
            "anna",
            "anna@",
            "@example.org",
            "anna@example",
            "anna@[127.0.0.1]",
            "a b@example.org",
            "anna@example.org/x",
            "anna@127.0.0.1",
            "anna@example.org?x=1",
            "anna@ex\nample.org",
        ] {
            assert_eq!(MailAddress::parse(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn placeholders_are_filled_in_here() {
        let address = MailAddress::parse("anna@example.org").unwrap();
        let name = |template: &str| address.published_username(template);
        assert_eq!(name("%EMAILADDRESS%"), None, "the address itself");
        assert_eq!(name("%EMAILLOCALPART%@%EMAILDOMAIN%"), None);
        assert_eq!(name(" %EMAILLOCALPART% ").as_deref(), Some("anna"));
        assert_eq!(name("%EMAILDOMAIN%_%EMAILLOCALPART%").as_deref(), Some("example.org_anna"));
        assert_eq!(name("shared").as_deref(), Some("shared"));
        for unusable in ["", "%USERNAME%", "100%", "a\u{7}b", &"x".repeat(400)] {
            assert_eq!(name(unusable), None, "{unusable:?}");
        }
        // What looks like a placeholder in the address stays as it is.
        let odd = MailAddress::parse("%EMAILDOMAIN%@example.org").unwrap();
        assert_eq!(odd.published_username("%EMAILLOCALPART%").as_deref(), Some("%EMAILDOMAIN%"));
    }

    #[test]
    fn host_names_never_carry_the_address() {
        let address = MailAddress::parse("anna@example.org").unwrap();
        let host = |template: &str| address.published_host(template);
        assert_eq!(host("IMAP.%EMAILDOMAIN%").as_deref(), Some("imap.example.org"));
        for bad in [
            "%EMAILLOCALPART%.example.org",
            "%EMAILADDRESS%",
            "10.0.0.1",
            "localhost",
            "a_b.example",
            "",
            "imap.example.org:993",
            "imap.example.org/x",
            "::1",
        ] {
            assert_eq!(host(bad), None, "{bad}");
        }
    }

    #[test]
    fn hosts_under_the_domain_are_its_own() {
        let address = MailAddress::parse("anna@example.org").unwrap();
        assert!(address.has_host("example.org") && address.has_host("imap.example.org"));
        for other in ["notexample.org", "example.org.evil.example", "org", "imap.example.com"] {
            assert!(!address.has_host(other), "{other}");
        }
    }
}
