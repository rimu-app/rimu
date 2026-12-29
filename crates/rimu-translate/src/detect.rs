//! Which language a text is written in.
//!
//! Detection is `whatlang`'s (trigram statistics, no model files). Its
//! answer is used only when it calls it reliable, so a two-word mail or a
//! mail that is mostly numbers gets no answer and no translation is offered.

use crate::chinese::is_traditional;

/// The catalog's code for Chinese in Simplified script.
const SIMPLIFIED_CHINESE: &str = "zh";
/// The catalog's code for Chinese in Traditional script.
const TRADITIONAL_CHINESE: &str = "zh_hant";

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
    ("cmn", SIMPLIFIED_CHINESE),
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
/// `en`; `zh` for Simplified and `zh_hant` for Traditional Chinese) when
/// the detector is sure and the language is one the catalog
/// knows, and `None` otherwise.
pub fn detect_language(text: &str) -> Option<&'static str> {
    let end = text.char_indices().nth(SAMPLE_CHARS).map_or(text.len(), |(index, _)| index);
    let sample = &text[..end];
    let info = whatlang::detect(sample)?;
    if !info.is_reliable() {
        return None;
    }
    let code = info.lang().code();
    let short = CODES.iter().find(|(long, _)| *long == code).map(|(_, short)| *short)?;
    // `whatlang` has one answer for both scripts of Chinese; the catalog has
    // a model for each.
    if short == SIMPLIFIED_CHINESE && is_traditional(sample) {
        return Some(TRADITIONAL_CHINESE);
    }
    Some(short)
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
    fn tells_the_two_chinese_scripts_apart() {
        for (text, code) in [
            ("親愛的客戶：閣下的服務計劃期限即將屆滿，我們會自動續約 12 個月。如有疑問，歡迎致電。", "zh_hant"),
            ("您好，附件是十一月份的發票，請於月底前付款，謝謝！", "zh_hant"),
            ("亲爱的客户：您的服务计划即将到期，我们会自动续约 12 个月。如有疑问，欢迎致电。", "zh"),
            ("您好，附件是十一月份的发票，请于月底前付款，谢谢！", "zh"),
            ("臺灣分公司已完成審核，掃描檔案附在下方。若需補充材料，可直接回信，我方可協助。", "zh_hant"),
            // Few telling characters beside some that both scripts use.
            ("我想把椿芽做成菜，請先把香椿洗好。", "zh_hant"),
            ("下班後來喝茶，我先沏茶，沏好再叫你一起喝。", "zh_hant"),
            ("李璟玥，你好，我明天下午来，我想和你一起去吃吧。", "zh"),
            // Written the same in both scripts.
            ("你好，明天下午三一起去吃吧。", "zh"),
            // A Simplified mail that names a company in either script.
            ("您好，这是東京電子公司的发票，请在月底以前付款，谢谢您的来信。", "zh"),
            ("您好，東海航空已完成审核，扫描档案附在下方。若需补充材料，可直接回信，我方可协助。", "zh"),
            ("您好，东海航空已完成审核，扫描档案附在下方。若需补充材料，可直接回信，我方可协助。", "zh"),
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
        for short in CODES.iter().map(|(_, short)| short).chain([&TRADITIONAL_CHINESE]) {
            assert!(
                *short == "en" || targets.contains(short) || catalog.models.contains_key(&format!("{short}-en")),
                "{short}"
            );
        }
    }
}
