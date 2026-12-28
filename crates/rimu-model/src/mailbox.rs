//! Comparing mail addresses: when two spellings are one mailbox.

/// The form of an address that two spellings of one mailbox share.
///
/// Input: an address as typed, as stored, or as a certificate names it.
/// The domain is lower-cased and its internationalized labels are turned
/// into A-labels (`bücher.example` and `xn--bcher-kva.example` are one
/// domain). The local part depends on what it holds: an ASCII local part
/// is lower-cased, as everywhere in Rimu (mail systems do not tell
/// `Anna@` from `anna@`); a local part with a character outside ASCII is
/// kept byte for byte, with no case folding and no Unicode
/// normalization, as RFC 9598 section 5 has such mailboxes compared
/// (`Rémi@` and `rémi@` are two mailboxes). Returns that form; for text
/// without an `@`, the trimmed text lower-cased when it is ASCII and as
/// it is otherwise.
pub fn mailbox_key(address: &str) -> String {
    let address = address.trim();
    let Some((local, domain)) = address.rsplit_once('@') else {
        return local_part_key(address);
    };
    // A domain that is not a valid internationalized name is compared as
    // written, lower-cased.
    let domain = idna::domain_to_ascii(domain).unwrap_or_else(|_| domain.to_lowercase());
    format!("{}@{domain}", local_part_key(local))
}

/// Whether two addresses are one mailbox ([`mailbox_key`]).
///
/// Inputs: the addresses, in any spelling. Returns whether they are.
pub fn same_mailbox(one: &str, other: &str) -> bool {
    mailbox_key(one) == mailbox_key(other)
}

/// An address as Rimu keeps it: what the user typed, tidied.
///
/// Input: an address. Returns it trimmed, with the domain lower-cased
/// (and otherwise as written, so a domain typed with its own letters is
/// shown with them) and the local part as [`mailbox_key`] has it: lower
/// case when it is ASCII, untouched when it is not.
pub fn mailbox_as_kept(address: &str) -> String {
    let address = address.trim();
    match address.rsplit_once('@') {
        Some((local, domain)) => {
            // Lower-casing makes another domain of one that ends in a capital
            // sigma; the domain's own rules are asked then.
            let lowered = domain.to_lowercase();
            let is_same = idna::domain_to_ascii(domain).ok() == idna::domain_to_ascii(&lowered).ok();
            let domain = if is_same { lowered } else { idna::domain_to_unicode(domain).0 };
            format!("{}@{domain}", local_part_key(local))
        }
        None => local_part_key(address),
    }
}

/// The local part of an address as it is compared.
///
/// Input: the local part. Returns it lower-cased when it is ASCII and
/// unchanged when it holds any other character.
fn local_part_key(local: &str) -> String {
    if local.is_ascii() {
        local.to_ascii_lowercase()
    } else {
        local.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_ascii_address_is_compared_without_case() {
        assert_eq!(mailbox_key("  Anna@Studio.Example "), "anna@studio.example");
        assert_eq!(mailbox_as_kept("  Anna@Studio.Example "), "anna@studio.example");
    }

    #[test]
    fn a_domain_is_one_domain_in_either_spelling() {
        assert_eq!(mailbox_key("rémi@bücher.example"), "rémi@xn--bcher-kva.example");
        assert_eq!(mailbox_key("rémi@xn--bcher-kva.example"), "rémi@xn--bcher-kva.example");
        assert_eq!(mailbox_key("rémi@BÜCHER.Example"), "rémi@xn--bcher-kva.example");
        // Kept as typed, apart from case.
        assert_eq!(mailbox_as_kept("rémi@BÜCHER.Example"), "rémi@bücher.example");
    }

    #[test]
    fn an_address_is_kept_as_the_mailbox_it_is() {
        for address in [
            "sales@example.\u{392}\u{38c}\u{39b}\u{39f}\u{3a3}",
            "sales@\u{39f}\u{3a3}.Example",
            "Pat@STRASSE.example",
            "a@\u{130}.example",
            "x@bad domain",
        ] {
            let kept = mailbox_as_kept(address);
            assert!(same_mailbox(&kept, address), "{address} kept as {kept}");
            assert_eq!(mailbox_as_kept(&kept), kept);
        }
    }

    #[test]
    fn a_local_part_outside_ascii_is_compared_exactly() {
        assert_ne!(mailbox_key("Rémi@rimu.example"), mailbox_key("rémi@rimu.example"));
        assert_eq!(mailbox_key("Rémi@Rimu.Example"), "Rémi@rimu.example");
        assert_eq!(mailbox_as_kept("Rémi@Rimu.Example"), "Rémi@rimu.example");
        // No normalization: a composed and a decomposed é are two spellings.
        assert_ne!(mailbox_key("r\u{e9}mi@rimu.example"), mailbox_key("re\u{301}mi@rimu.example"));
    }

    #[test]
    fn text_that_is_not_an_address_is_left_recognisable() {
        assert_eq!(mailbox_key(" Nobody "), "nobody");
        assert_eq!(mailbox_key(""), "");
    }
}
