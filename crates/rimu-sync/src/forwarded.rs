//! The keyword that says a message was forwarded.
//!
//! IMAP has a system flag for "answered" and none for "forwarded". Mail
//! programs agree on the keyword `$Forwarded` (RFC 5788), which a server
//! keeps only if it says so in PERMANENTFLAGS.

use async_imap::types::Flag;

/// The registered keyword, as Rimu writes it.
pub(crate) const FORWARDED_KEYWORD: &str = "$Forwarded";

/// Whether a keyword means that the message was forwarded.
///
/// Input: the keyword as the server gives it. Keywords are compared without
/// regard to case; `Forwarded` without the dollar sign is what older
/// programs (KMail, some webmail) write.
pub(crate) fn is_forwarded_keyword(keyword: &str) -> bool {
    keyword.eq_ignore_ascii_case(FORWARDED_KEYWORD) || keyword.eq_ignore_ascii_case("Forwarded")
}

/// Whether a mailbox keeps the forwarded keyword on its messages.
///
/// Input: the PERMANENTFLAGS of the SELECT answer. True when they name the
/// keyword or allow new ones (`\*`), and when there are none: a server that
/// does not say is assumed to keep every flag (RFC 3501, 7.1). That is also
/// how Gmail and Microsoft are told apart, not by their names.
pub(crate) fn keeps_forwarded(permanent: &[Flag<'_>]) -> bool {
    permanent.is_empty()
        || permanent.iter().any(|flag| match flag {
            Flag::MayCreate => true,
            Flag::Custom(keyword) => is_forwarded_keyword(keyword),
            Flag::Seen | Flag::Answered | Flag::Flagged | Flag::Deleted | Flag::Draft | Flag::Recent => false,
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every spelling in use is read, and look-alikes are not.
    #[test]
    fn the_keyword_is_known_in_its_usual_spellings() {
        for spelling in ["$Forwarded", "$forwarded", "$FORWARDED", "Forwarded", "forwarded"] {
            assert!(is_forwarded_keyword(spelling), "{spelling}");
        }
        for other in ["$MDNSent", "$NotForwarded", "Forward", "$Junk", ""] {
            assert!(!is_forwarded_keyword(other), "{other}");
        }
    }

    /// The keyword is stored where the server names it, allows new ones or
    /// says nothing, and nowhere else.
    #[test]
    fn permanent_flags_decide_whether_the_keyword_is_kept() {
        let named = [Flag::Seen, Flag::Custom("$Forwarded".into())];
        let open = [Flag::Seen, Flag::Answered, Flag::MayCreate];
        let closed = [Flag::Seen, Flag::Answered, Flag::Custom("$MDNSent".into())];
        assert!(keeps_forwarded(&named));
        assert!(keeps_forwarded(&open));
        assert!(keeps_forwarded(&[]));
        assert!(!keeps_forwarded(&closed));
    }
}
