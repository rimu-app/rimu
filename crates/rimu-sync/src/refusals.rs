//! Telling a refusal that will pass from one that will not.
//!
//! Servers answer a command they cannot carry out just now with the same `NO`
//! as one they never will. RFC 5530 has response codes to tell them apart;
//! many servers only say it in words.

/// Response codes (RFC 5530, and Exchange's and Gmail's own) of a refusal
/// that is worth trying again.
const TEMPORARY_CODES: &[&str] = &["[unavailable]", "[inuse]", "[serverbug]", "[limit]", "[throttled]", "[overloaded]"];

/// Response codes that are the server's verdict on a credential, whatever
/// the text after them says.
const CREDENTIAL_CODES: &[&str] = &["[authenticationfailed]", "[authorizationfailed]", "[expired]"];

/// Words servers use for trouble of their own.
const TEMPORARY_WORDS: &[&str] = &[
    // Dovecot, Courier, Cyrus: "Temporary authentication failure", "temporarily unavailable".
    "temporar",
    "try again",
    "try later",
    "retry later",
    // Gmail: "System Error (Failure)", "Too many simultaneous connections".
    "system error",
    "too many",
    "internal error",
    "server error",
    "server busy",
    "service unavailable",
    "timed out",
    "timeout",
    // Outlook, when the credential was accepted and the mailbox could not be opened.
    "authenticated but not connected",
];

/// Whether a refusal says that the server cannot do it now but may later.
///
/// Input: the text of a tagged `NO` or `BAD`, with its response code when
/// the parser does not know that. Returns false for any text that does not
/// say so.
pub(crate) fn is_temporary(reason: &str) -> bool {
    let reason = reason.to_ascii_lowercase();
    let has = |marks: &[&str]| marks.iter().any(|mark| reason.contains(mark));
    has(TEMPORARY_CODES) || (!has(CREDENTIAL_CODES) && has(TEMPORARY_WORDS))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn trouble_of_the_server_is_told_from_a_verdict() {
        for reason in [
            "code: None, info: Some(\"[UNAVAILABLE] Temporary authentication failure. [mx1]\")",
            "[INUSE] Mailbox is locked",
            "[SERVERBUG] LOGIN Server error - Please try again later",
            "code: Some(Alert), info: Some(\"Too many simultaneous connections. (Failure)\")",
            "System Error (Failure)",
            "User is authenticated but not connected.",
        ] {
            assert!(is_temporary(reason), "{reason}");
        }
        for reason in [
            "[AUTHENTICATIONFAILED] Invalid credentials, please try again",
            "code: Some(Alert), info: Some(\"Application-specific password required\")",
            "LOGIN failed.",
            "[TRYCREATE] no such mailbox",
            "[NOPERM] no access",
            "[OVERQUOTA] mailbox is full",
            "",
        ] {
            assert!(!is_temporary(reason), "{reason}");
        }
    }
}
