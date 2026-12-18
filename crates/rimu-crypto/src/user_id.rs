//! Reading the mail address out of an OpenPGP user id.

/// The mail address a user id names.
///
/// Input: the user id as text, by convention `Name (comment) <address>` or
/// a bare address. Returns the address inside the last pair of angle
/// brackets, or the whole text when it has no brackets, lower-cased and
/// trimmed; `None` when that is not shaped like an address (no `@`, or
/// whitespace inside).
pub(crate) fn email_of(user_id: &str) -> Option<String> {
    let candidate = match (user_id.rfind('<'), user_id.rfind('>')) {
        (Some(open), Some(close)) if open < close => &user_id[open + 1..close],
        (Some(_), Some(_)) | (Some(_), None) | (None, Some(_)) => return None,
        (None, None) => user_id,
    };
    let candidate = candidate.trim().to_lowercase();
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
    fn text_that_is_not_an_address_gives_none() {
        for text in ["", "Anna Petrova", "<>", "<anna>", "a b@c.example", "@c.example", "anna@", "> <", "Anna <a@b"] {
            assert_eq!(email_of(text), None, "{text:?}");
        }
    }
}
