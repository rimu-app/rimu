//! Reading the mail address out of an OpenPGP user id.

/// The mail address a user id names.
///
/// Input: the user id as text, by convention `Name (comment) <address>` or
/// a bare address. Returns the address inside the last pair of angle
/// brackets, or the whole text when it has no brackets, lower-cased and
/// trimmed; `None` when that is not shaped like an address (no `@`, or
/// whitespace inside).
pub(crate) fn email_of(user_id: &str) -> Option<String> {
    address_of(user_id).map(str::to_lowercase)
}

/// The mailbox a user id names, in the form mailboxes are compared by
/// ([`rimu_model::mailbox_key`]): what decides whether the key may sign
/// mail from a sending address.
///
/// Input: the user id as text. Unlike [`email_of`], a local part with a
/// character outside ASCII is kept as the user id has it (`Rémi@` and
/// `rémi@` are two mailboxes, and a key for one does not sign for the
/// other), and the domain is in its ASCII form. Returns `None` when the
/// user id names no address.
pub(crate) fn mailbox_of(user_id: &str) -> Option<String> {
    address_of(user_id).map(rimu_model::mailbox_key)
}

/// The address in a user id, as written.
///
/// Input: the user id as text. Returns the trimmed text inside the last
/// pair of angle brackets, or the whole text when it has no brackets;
/// `None` when that is not shaped like an address (no `@`, or whitespace
/// inside).
fn address_of(user_id: &str) -> Option<&str> {
    let candidate = match (user_id.rfind('<'), user_id.rfind('>')) {
        (Some(open), Some(close)) if open < close => &user_id[open + 1..close],
        (Some(_), Some(_)) | (Some(_), None) | (None, Some(_)) => return None,
        (None, None) => user_id,
    };
    let candidate = candidate.trim();
    let shaped = candidate.contains('@')
        && !candidate.starts_with('@')
        && !candidate.ends_with('@')
        && !candidate.chars().any(|c| c.is_whitespace() || c.is_control());
    shaped.then_some(candidate)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_address_from_the_usual_shapes() {
        assert_eq!(email_of("Anna Petrova <Anna@Petrova.Example>").as_deref(), Some("anna@petrova.example"));
        assert_eq!(email_of("anna@petrova.example").as_deref(), Some("anna@petrova.example"));
        assert_eq!(email_of("Anna (work) < anna@petrova.example >").as_deref(), Some("anna@petrova.example"));
        // The brackets decide, not an address typed into the name.
        assert_eq!(email_of("boss@bank.example <anna@petrova.example>").as_deref(), Some("anna@petrova.example"));
    }

    #[test]
    fn a_mailbox_keeps_a_local_part_outside_ascii_as_written() {
        assert_eq!(mailbox_of("Rémi <Rémi@Bücher.Example>").as_deref(), Some("Rémi@xn--bcher-kva.example"));
        assert_eq!(mailbox_of("rémi@domain.test").as_deref(), Some("rémi@domain.test"));
        assert_eq!(mailbox_of("Anna <Anna@Petrova.Example>").as_deref(), Some("anna@petrova.example"));
        // The address shown and looked up for incoming mail is lower-cased as before.
        assert_eq!(email_of("Rémi <Rémi@Domain.Test>").as_deref(), Some("rémi@domain.test"));
        assert_eq!(mailbox_of("Anna Petrova"), None);
    }

    #[test]
    fn text_that_is_not_an_address_gives_none() {
        for text in ["", "Anna Petrova", "<>", "<anna>", "a b@c.example", "@c.example", "anna@", "> <", "Anna <a@b"] {
            assert_eq!(email_of(text), None, "{text:?}");
        }
    }
}
