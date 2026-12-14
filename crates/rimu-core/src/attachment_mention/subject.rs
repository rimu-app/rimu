//! Whether a subject belongs to someone else's mail: a reply's or forward's
//! subject repeats the original's, so a word in it was not written by the
//! user and the subject is not searched.

use crate::read::FORWARD_PREFIXES;

/// Subject prefixes mail programs put on a reply, lower-case, without the
/// colon: English and Latin "Re", German "AW"/"Antw", Scandinavian "SV",
/// Dutch "Antw", French "Réf", Italian "R"/"Rif", Portuguese "Res", Polish
/// "Odp", Lithuanian "Atb", Russian "Отв"/"Ответ". Forward prefixes come from
/// the reader's list, plus Russian "Пересл".
const REPLY_PREFIXES: &[&str] =
    &["re", "aw", "antw", "antwort", "sv", "ref", "réf", "rif", "r", "res", "odp", "atb", "отв", "ответ"];

/// Forward prefixes the reader's list does not have.
const MORE_FORWARD_PREFIXES: &[&str] = &["пересл", "переслано"];

/// Whether a subject starts with a reply or forward prefix.
///
/// Input: the subject. Returns `true` when the text before its first colon
/// is such a prefix, a counter after it allowed ("Re[2]:", "Re(3):",
/// "Re^2:", "RE 2:"); only the first prefix is read.
pub(crate) fn is_reply_or_forward(subject: &str) -> bool {
    let Some((prefix, _)) = subject.trim_start().split_once(':') else {
        return false;
    };
    let prefix = prefix.trim().to_lowercase();
    let prefix =
        prefix.trim_end_matches(|c: char| c.is_ascii_digit() || matches!(c, '[' | ']' | '(' | ')' | '^' | ' '));
    REPLY_PREFIXES.contains(&prefix) || FORWARD_PREFIXES.contains(&prefix) || MORE_FORWARD_PREFIXES.contains(&prefix)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reply_and_forward_prefixes_are_known() {
        for subject in [
            "Re: attached invoice",
            "RE: x",
            " re : x",
            "Re[2]: x",
            "Re(3): x",
            "Re^2: x",
            "AW: x",
            "WG: x",
            "Fwd: x",
            "FW: x",
            "TR: x",
            "RV: x",
            "SV: x",
            "Réf : x",
            "Отв: x",
            "Пересл: x",
            "Antw: x",
            "R: x",
        ] {
            assert!(is_reply_or_forward(subject), "{subject}");
        }
    }

    #[test]
    fn new_subjects_have_no_such_prefix() {
        for subject in ["attached invoice", "Meeting at 10:00", "Report: attached", "", ":", "Reply needed: x"] {
            assert!(!is_reply_or_forward(subject), "{subject}");
        }
    }
}
