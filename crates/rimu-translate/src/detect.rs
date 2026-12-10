//! Which language a text is written in.
//!
//! Detection is `whatlang`'s (trigram statistics, no model files). Its
//! answer is used only when it calls it reliable, so a two-word mail or a
//! mail that is mostly numbers gets no answer and no translation is offered.

/// `whatlang`'s ISO 639-3 codes and the catalog's codes for the same
/// languages.
const CODES: &[(&str, &str)] = &[
    ("afr", "af"),
    ("ara", "ar"),
    ("aze", "az"),
    ("bel", "be"),
    ("ben", "bn"),
    ("bul", "bg"),
    ("cat", "ca"),
    ("ces", "cs"),
    ("cmn", "zh"),
    ("dan", "da"),
    ("deu", "de"),
    ("ell", "el"),
    ("eng", "en"),
    ("est", "et"),
    ("fin", "fi"),
    ("fra", "fr"),
    ("guj", "gu"),
    ("heb", "he"),
    ("hin", "hi"),
    ("hrv", "hr"),
    ("hun", "hu"),
    ("ind", "id"),
    ("ita", "it"),
    ("jpn", "ja"),
    ("kan", "kn"),
    ("kor", "ko"),
    ("lav", "lv"),
    ("lit", "lt"),
    ("mal", "ml"),
    ("mar", "mr"),
    ("nld", "nl"),
    ("nob", "nb"),
    ("pes", "fa"),
    ("pol", "pl"),
    ("por", "pt"),
    ("ron", "ro"),
    ("rus", "ru"),
    ("slk", "sk"),
    ("slv", "sl"),
    ("spa", "es"),
    ("sqi", "sq"),
    ("srp", "sr"),
    ("swe", "sv"),
    ("tam", "ta"),
    ("tel", "te"),
    ("tgl", "tl"),
    ("tha", "th"),
    ("tur", "tr"),
    ("ukr", "uk"),
    ("urd", "ur"),
    ("vie", "vi"),
];

/// The most text looked at; the start of a mail says enough.
const SAMPLE_CHARS: usize = 4000;

/// The language of a text, as a catalog code.
///
/// Input: plain text (no markup; quoted earlier messages are best left
/// out, they may be in another language). Returns the code (`ru`, `de`,
/// `en`) when the detector is sure and the language is one the catalog
/// knows, and `None` otherwise.
pub fn detect_language(text: &str) -> Option<&'static str> {
    let end = text.char_indices().nth(SAMPLE_CHARS).map_or(text.len(), |(index, _)| index);
    let info = whatlang::detect(&text[..end])?;
    if !info.is_reliable() {
        return None;
    }
    let code = info.lang().code();
    CODES.iter().find(|(long, _)| *long == code).map(|(_, short)| *short)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Catalog;

    #[test]
    fn detects_the_language_of_a_few_sentences() {
        for (text, code) in [
            ("Привет! Скинула фотографии с дачи, посмотри, когда будет минутка. Яблок в этом году столько, что ветки пришлось подпирать.", "ru"),
            ("Hello, here is the invoice for November. I split the hosting costs into two lines as we agreed last week.", "en"),
            ("Guten Tag, anbei erhalten Sie die Rechnung für November. Bitte überweisen Sie den Betrag bis zum Monatsende.", "de"),
            ("Bonjour, vous trouverez ci-joint la facture du mois de novembre. Merci de régler le montant avant la fin du mois.", "fr"),
            ("こんにちは。11月分の請求書を添付いたします。月末までにお支払いくださいますようお願いいたします。", "ja"),
        ] {
            assert_eq!(detect_language(text), Some(code), "{text}");
        }
    }

    #[test]
    fn gives_no_answer_for_text_with_too_little_to_go_on() {
        for text in ["", "12345 67890", "OK", "https://example.com/a/b?c=d"] {
            assert_eq!(detect_language(text), None, "{text}");
        }
    }

    #[test]
    fn every_code_it_can_return_is_a_catalog_language() {
        let catalog = Catalog::bundled();
        let targets = catalog.targets();
        for (_, short) in CODES {
            assert!(
                *short == "en" || targets.contains(short) || catalog.models.contains_key(&format!("{short}-en")),
                "{short}"
            );
        }
    }
}
