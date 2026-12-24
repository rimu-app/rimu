//! Which words are searched with typo tolerance, and how much.
//!
//! One wrong digit is another order, and one wrong letter in an address is
//! another person, so numbers and addresses are matched only as typed.

use crate::build::fuzzy_distance;

/// The edit distance allowed for one analyzed word.
///
/// Input: an index token. Returns 0 (no typo tolerance) for a word with a
/// digit in it (an order number, a flight, a date), otherwise what its length
/// allows ([`fuzzy_distance`]).
pub fn typo_distance(token: &str) -> u8 {
    if token.chars().any(char::is_numeric) {
        0
    } else {
        fuzzy_distance(token.chars().count())
    }
}

/// Whether typed text names an e-mail address or a domain, alone or inside a
/// link (`anna@acme.com`, `@acme.com`, `acme.com`, `https://acme.com/a`).
///
/// Input: one query term as typed. A domain is two or more labels joined by
/// dots, the last one of at least two letters, so a file name such as
/// `report.pdf` reads as one too. Returns true when the term's words are
/// parts of an address and must not be corrected.
pub fn names_an_address(text: &str) -> bool {
    text.contains('@')
        || text.split(|c: char| !(c.is_alphanumeric() || matches!(c, '.' | '-' | '_'))).any(|piece| {
            let labels: Vec<&str> = piece.trim_matches('.').split('.').collect();
            labels.len() > 1
                && labels.iter().all(|label| !label.is_empty())
                && labels.last().is_some_and(|last| last.chars().count() > 1 && last.chars().all(char::is_alphabetic))
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A digit anywhere in a word switches typo tolerance off.
    #[test]
    fn words_with_digits_allow_no_edits() {
        for token in ["10234567", "ba2490", "2026w48", "covid19", "१२३४५"] {
            assert_eq!(typo_distance(token), 0, "{token}");
        }
        assert_eq!((typo_distance("the"), typo_distance("order"), typo_distance("invoices")), (0, 1, 2));
    }

    /// Addresses and domains are recognised, plain and abbreviated words not.
    #[test]
    fn addresses_and_domains_are_recognised() {
        for text in [
            "anna@acme.com",
            "@acme.com",
            "anna@",
            "acme.com",
            "mail.acme.co.uk",
            "https://acme.com/a?b",
            "<acme.com>,",
        ] {
            assert!(names_an_address(text), "{text}");
        }
        for text in ["invoice", "invoice.", "U.S.", "e.g.", "wide-angle", "3.14", "...", "", "a..b", "re:hello"] {
            assert!(!names_an_address(text), "{text}");
        }
    }
}
