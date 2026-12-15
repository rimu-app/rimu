//! Tests of the missing-attachment check through its one entry point.

use std::time::{Duration, Instant};

use super::attachment_mention;
use super::words::{Case, Entry, DUTCH, ENGLISH, FRENCH, GERMAN, ITALIAN, PORTUGUESE, RUSSIAN, SPANISH, TABLES};

/// Search a body only (no subject, no signature).
///
/// Input: the Markdown. Returns what was found.
fn body(markdown: &str) -> Option<String> {
    attachment_mention("", markdown, None)
}

/// The ways a form is written in a test: as listed, capitalised, in capitals
/// and, for Russian, with "е" for "ё". An exact entry is written only as
/// listed.
///
/// Input: the entry. Returns the spellings.
fn spellings(entry: &Entry) -> Vec<String> {
    match entry.case {
        Case::Exact => vec![entry.text.to_string()],
        Case::Any => {
            let mut chars = entry.text.chars();
            let capitalised: String =
                chars.next().map(|first| first.to_uppercase().chain(chars).collect()).unwrap_or_default();
            let mut all = vec![entry.text.to_string(), capitalised, entry.text.to_uppercase()];
            if entry.text.contains('ё') {
                all.push(entry.text.replace('ё', "е"));
            }
            all
        }
    }
}

/// Check that every form of a table is found in sentences, with punctuation
/// around it, exactly as written.
///
/// Inputs: the table and its language's name for messages.
fn every_form_is_found(table: &[Entry], language: &str) {
    for entry in table {
        for written in spellings(entry) {
            for sentence in [
                written.clone(),
                format!("Hello, {written}!"),
                format!("Hi.\n\n({written}) see\nthanks"),
                format!("«{written}»."),
                format!("“{written}”, ok?"),
                format!("**{written}**: here"),
                format!("x — {written}; y"),
                format!("'{written}'"),
            ] {
                assert_eq!(body(&sentence).as_deref(), Some(written.as_str()), "{language}: {sentence:?}");
            }
        }
    }
}

/// Check that none of some sentences is found.
///
/// Inputs: the sentences and their language's name for messages.
fn none_is_found(sentences: &[&str], language: &str) {
    assert!(sentences.len() >= 8, "{language}: at least eight near misses");
    for sentence in sentences {
        assert_eq!(body(sentence), None, "{language}: {sentence:?}");
    }
}

#[test]
fn english_forms_are_found() {
    every_form_is_found(ENGLISH, "English");
}

#[test]
fn english_look_alikes_are_not() {
    none_is_found(
        &[
            "The attaché arrived.",
            "A detached house.",
            "She is unattached.",
            "Is it attachable?",
            "We disclosed it.",
            "It encloses the yard.",
            "The enclosure is big.",
            "attach_file is a function",
            "attachment2 and attachments123",
            "nonattached",
            "pfa or Pfa is not the abbreviation",
            "attachement is French",
        ],
        "English",
    );
}

#[test]
fn russian_forms_are_found() {
    every_form_is_found(RUSSIAN, "Russian");
}

#[test]
fn russian_look_alikes_are_not() {
    none_is_found(
        &[
            "Установи приложение на телефон.",
            "Зайди в приложение.",
            "Мобильные приложения тормозят.",
            "Это вложенный цикл.",
            "Глубокая вложенность.",
            "Надо приложить усилия.",
            "Он открепил бейдж.",
            "Краткое изложение.",
            "Есть предложение.",
            "Он положил трубку.",
            "Атташе посольства.",
            "вложенияx и xвложения",
        ],
        "Russian",
    );
}

#[test]
fn german_forms_are_found() {
    every_form_is_found(GERMAN, "German");
}

#[test]
fn german_look_alikes_are_not() {
    none_is_found(
        &[
            "Das Verfahren ist anhängig.",
            "Der Anhänger ist voll.",
            "Sie ist eine Anhängerin.",
            "Im Zusammenhang damit.",
            "Der Vorhang fällt.",
            "Die Anlage läuft wieder.",
            "Eine gute Geldanlage.",
            "Die Kläranlage.",
            "Er ist beigetreten.",
            "Eine Beilage zum Essen.",
        ],
        "German",
    );
}

#[test]
fn french_forms_are_found() {
    every_form_is_found(FRENCH, "French");
}

#[test]
fn french_look_alikes_are_not() {
    none_is_found(
        &[
            "Un attaché de presse.",
            "La jointure est faite.",
            "Change le joint du robinet.",
            "Sa conjointe arrive.",
            "Il nous a rejoint.",
            "L'annexion de la Crimée.",
            "Voir pj ou Pj plus tard.",
            "Une pièce de théâtre.",
            "Voir ci-dessous.",
            "Je joindrai Paul demain.",
        ],
        "French",
    );
}

#[test]
fn spanish_forms_are_found() {
    every_form_is_found(SPANISH, "Spanish");
}

#[test]
fn spanish_look_alikes_are_not() {
    none_is_found(
        &[
            "Es un conjunto.",
            "Vamos junto al río.",
            "La anexión fue ilegal.",
            "Fue adjudicado ayer.",
            "Territorio anexionado.",
            "Un adjetivo.",
            "El modo subjuntivo.",
            "Estamos juntos.",
            "No queremos adjuntarnos.",
        ],
        "Spanish",
    );
}

#[test]
fn portuguese_forms_are_found() {
    every_form_is_found(PORTUGUESE, "Portuguese");
}

#[test]
fn portuguese_look_alikes_are_not() {
    none_is_found(
        &[
            "A anexação foi rápida.",
            "Um texto conexo.",
            "Isso não tem nexo.",
            "Sem conexão.",
            "Segue o baile.",
            "Abra o arquivo.",
            "Um velho anexim.",
            "Vamos desanexar.",
        ],
        "Portuguese",
    );
}

#[test]
fn italian_forms_are_found() {
    every_form_is_found(ITALIAN, "Italian");
}

#[test]
fn italian_look_alikes_are_not() {
    none_is_found(
        &[
            "Che allegria!",
            "Un allegro andante.",
            "Una persona allegra.",
            "Bisogna alleggerire.",
            "Una allegoria.",
            "Suonare legato.",
            "È collegato.",
            "Ridono allegramente.",
        ],
        "Italian",
    );
}

#[test]
fn dutch_forms_are_found() {
    every_form_is_found(DUTCH, "Dutch");
}

#[test]
fn dutch_look_alikes_are_not() {
    none_is_found(
        &[
            "Pak de bijl.",
            "Zullen we het bijleggen?",
            "Een dikke laag.",
            "Bijgevolg gaan we.",
            "De winkel is gesloten.",
            "Hij heeft bijgedragen.",
            "Hij voegde iets toe.",
            "Zij is bijgelovig.",
            "Het is toegevoegd.",
        ],
        "Dutch",
    );
}

#[test]
fn every_table_entry_is_found_alone() {
    for entry in TABLES.iter().flat_map(|table| table.iter()) {
        assert_eq!(body(entry.text).as_deref(), Some(entry.text), "{}", entry.text);
    }
}

#[test]
fn the_text_is_returned_as_the_user_wrote_it() {
    assert_eq!(body("PLEASE SEE ATTACHED.").as_deref(), Some("ATTACHED"));
    assert_eq!(body("Файл ВО  ВЛОЖЕНИИ").as_deref(), Some("ВО  ВЛОЖЕНИИ"));
    assert_eq!(body("Voici la Pièce\u{a0}Jointe").as_deref(), Some("Pièce\u{a0}Jointe"));
    assert_eq!(body("Прикреплен файл").as_deref(), Some("Прикреплен"));
    assert_eq!(body("Siehe PDF-Anhang").as_deref(), Some("Anhang"));
    assert_eq!(body("Ecco l'allegato").as_deref(), Some("allegato"));
    assert_eq!(body("The attachment's name").as_deref(), Some("attachment"));
    assert_eq!(body("Re-attached it").as_deref(), Some("attached"));
}

#[test]
fn the_first_place_wins_over_a_later_longer_phrase() {
    assert_eq!(body("Attached, and also in the attachment").as_deref(), Some("Attached"));
    assert_eq!(body("Anhang? Ja, im Anhang.").as_deref(), Some("Anhang"));
}

#[test]
fn a_word_only_in_the_quote_is_not_found() {
    let draft =
        "Thanks, will do.\n\nAnna <anna@example.com> wrote:\n\n> I attached the invoice.\n>\n> > see attachment";
    assert_eq!(body(draft), None);
    assert_eq!(body("Ok\n   > во вложении"), None);
    let foreign = "Gut.\n\nAm 14.12.2026 um 10:00 schrieb Anna Petrova:\n> Anbei";
    assert_eq!(body(foreign), None);
    let attribution_with_word = "Ok\n\nOn Mon, the attachment guy wrote:\n> hi";
    assert_eq!(body(attribution_with_word), None);
}

#[test]
fn a_word_only_in_the_signature_is_not_found() {
    let signature = "Gleb\nAttachments may be confidential.";
    let above_quote = "Thanks!\n\n-- \nGleb\nAttachments may be confidential.\n\nAnna wrote:\n\n> attached is the file";
    assert_eq!(attachment_mention("", above_quote, Some(signature)), None);
    let at_end = "Thanks!\n\nAnna wrote:\n\n> hi\n\n-- \nGleb\nAttachments may be confidential.";
    assert_eq!(attachment_mention("", at_end, Some(signature)), None);
    let new_mail = "Thanks!\n\n-- \nGleb\nAttachments may be confidential.";
    assert_eq!(attachment_mention("", new_mail, Some(signature)), None);
    // The user edited it: cut from the delimiter to the quote.
    let edited = "Thanks!\n\n-- \nGleb (mobile)\nAttachments may be confidential.\n\nAnna wrote:\n> hi";
    assert_eq!(attachment_mention("", edited, Some(signature)), None);
    // No signature given: the delimiter still counts.
    assert_eq!(attachment_mention("", new_mail, None), None);
    // Trailing whitespace and CRLF around the signature.
    let crlf = "Thanks!\r\n\r\n--  \r\nGleb  \r\nAttachments may be confidential.\r\n";
    assert_eq!(attachment_mention("", crlf, Some(signature)), None);
    // The delimiter deleted, the signature kept as it is.
    assert_eq!(attachment_mention("", "Thanks!\n\nGleb\nAttachments may be confidential.", Some(signature)), None);
}

#[test]
fn text_after_an_exact_signature_is_the_user_s() {
    let draft = "Hi\n\n-- \nGleb\n\nPS: attached the file";
    assert_eq!(attachment_mention("", draft, Some("Gleb")).as_deref(), Some("attached"));
    let signed_above = "Attached!\n\n-- \nGleb\n\nAnna wrote:\n> x";
    assert_eq!(attachment_mention("", signed_above, Some("Gleb")).as_deref(), Some("Attached"));
}

#[test]
fn a_word_only_in_a_forwarded_header_is_not_found() {
    let gmail =
        "FYI\n\n---------- Forwarded message ---------\nFrom: Anna\nSubject: Attached invoice\n\nSee attachment";
    assert_eq!(body(gmail), None);
    let russian = "Смотри\n\n---------- Пересылаемое сообщение ---------\nТема: Во вложении счёт";
    assert_eq!(body(russian), None);
    let apple = "FYI\n\nBegin forwarded message:\n\nFrom: Anna\nSubject: attached";
    assert_eq!(body(apple), None);
    let outlook = "FYI\n\n________________________________\n**From:** Anna\n**Sent:** Monday\n**Subject:** Anhang";
    assert_eq!(body(outlook), None);
    let original = "FYI\n-----Original Message-----\nattached";
    assert_eq!(body(original), None);
}

#[test]
fn words_in_images_links_and_addresses_are_not_found() {
    assert_eq!(body("Look: ![attachment.png](cid:abc123)"), None);
    assert_eq!(body("Look: ![attachment][img]"), None);
    assert_eq!(body("See [here](https://x.io/attachments/123)."), None);
    assert_eq!(body("See https://x.io/attachments/123 and <https://y.io/attached>."), None);
    assert_eq!(body("See x.io/attachments/123 now"), None);
    assert_eq!(body("Mail attachments@acme.com"), None);
    assert_eq!(body("See [the attachment](https://x.io)").as_deref(), Some("attachment"));
}

#[test]
fn a_reply_s_subject_is_not_searched_and_a_new_mail_s_is() {
    assert_eq!(attachment_mention("Re: attached invoice", "Thanks", None), None);
    assert_eq!(attachment_mention("Fwd: Anhang", "", None), None);
    assert_eq!(attachment_mention("AW: Anhang", "", None), None);
    assert_eq!(attachment_mention("Отв: во вложении", "", None), None);
    assert_eq!(attachment_mention("Invoice attached", "Hi", None).as_deref(), Some("attached"));
    assert_eq!(attachment_mention("Счёт во вложении", "", None).as_deref(), Some("во вложении"));
    assert_eq!(attachment_mention("See https://x.io/attachments/1", "", None), None);
}

#[test]
fn the_body_wins_over_the_subject() {
    assert_eq!(attachment_mention("Attachment", "I enclosed it", None).as_deref(), Some("enclosed"));
    assert_eq!(attachment_mention("Attachment", "Nothing here", None).as_deref(), Some("Attachment"));
}

#[test]
fn crlf_and_empty_input_are_fine() {
    assert_eq!(body("Hi,\r\nsee attached.\r\n"), Some("attached".to_string()));
    assert_eq!(body("Hi\r\n\r\nAnna wrote:\r\n\r\n> attached\r\n"), None);
    assert_eq!(attachment_mention("", "", None), None);
    assert_eq!(attachment_mention("", "", Some("")), None);
    assert_eq!(attachment_mention("   ", "\n\n\r\n", Some("  \n ")), None);
}

/// Run the check on a text and return how long it took.
///
/// Inputs: the subject and the body. Returns the result and the time.
fn timed(subject: &str, markdown: &str, signature: Option<&str>) -> (Option<String>, Duration) {
    let start = Instant::now();
    let found = attachment_mention(subject, markdown, signature);
    (found, start.elapsed())
}

#[test]
fn half_a_megabyte_is_checked_quickly() {
    const SIZE: usize = 500 * 1024;
    // A generous bound for a debug build on a slow machine; the release
    // build takes a few milliseconds.
    let bound = Duration::from_secs(3);
    let repeat = |unit: &str| unit.repeat(SIZE / unit.len() + 1);
    let cases: Vec<(String, Option<&str>)> = vec![
        (repeat("The detached attaché said во вложенииx и приложение, im Anhänger. "), None),
        (format!("{}see attached", repeat("prose without the word, ")), Some("attached")),
        (repeat("в "), None),
        (repeat("во  "), None),
        (repeat("en pièce "), None),
        (repeat("> quoted attached\n"), None),
        (repeat("-- \n"), None),
        (repeat("![x](y"), None),
        (repeat("![x]"), None),
        (repeat("](("), None),
        (repeat("a@b "), None),
        (repeat("x"), None),
        (repeat("From: a\n"), None),
        (repeat(" \n"), None),
    ];
    for (text, expected) in &cases {
        let (found, took) = timed("", text, Some("Gleb\nBest"));
        assert_eq!(found.as_deref(), *expected, "{}", &text[..40]);
        assert!(took < bound, "{} took {took:?}", &text[..40]);
    }
    // A long signature against a body of its own first line.
    let signature = "a\n".repeat(50);
    let (_, took) = timed("", &repeat("a\n"), Some(&signature));
    assert!(took < bound, "signature took {took:?}");
}

/// A small fixed-seed generator (xorshift), so the test needs no crate.
struct Random(u64);

impl Random {
    /// The next number.
    ///
    /// Returns a pseudo-random 64-bit number.
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }

    /// A number below a bound.
    ///
    /// Input: the bound, above zero. Returns a number in `0..bound`.
    fn below(&mut self, bound: usize) -> usize {
        (self.next() % bound as u64) as usize
    }

    /// A text of pieces: single characters chosen to stress the parsers and
    /// whole table entries.
    ///
    /// Input: the most pieces. Returns the text.
    fn text(&mut self, pieces: usize) -> String {
        const CHARS: &[char] = &[
            'a', 't', 'c', 'h', 'e', 'd', 'A', 'P', 'J', ' ', ' ', '\n', '\r', '\t', '>', '-', '-', '!', '[', ']', '(',
            ')', ':', '@', '/', '.', '_', '*', '=', 'в', 'о', 'л', 'ж', 'е', 'ё', 'Ё', 'İ', 'ß', '\u{301}', 'é',
            '\u{a0}', '\u{2011}', '😀', '’', '\'', 'ü', 'ä', '\u{0}', '\u{feff}',
        ];
        let entries: Vec<&Entry> = TABLES.iter().flat_map(|table| table.iter()).collect();
        let count = self.below(pieces + 1);
        let mut out = String::new();
        for _ in 0..count {
            if self.below(6) == 0 {
                out.push_str(entries[self.below(entries.len())].text);
            } else {
                out.push(CHARS[self.below(CHARS.len())]);
            }
        }
        out
    }
}

#[test]
fn arbitrary_unicode_never_panics_and_answers_with_a_slice_of_the_input() {
    let mut random = Random(0x9E37_79B9_7F4A_7C15);
    for _ in 0..600 {
        let subject = random.text(20);
        let markdown = random.text(200);
        let signature = random.text(12);
        let signature = if random.below(3) == 0 { None } else { Some(signature.as_str()) };
        if let Some(found) = attachment_mention(&subject, &markdown, signature) {
            assert!(!found.is_empty());
            assert!(markdown.contains(&found) || subject.contains(&found), "{found:?}");
        }
    }
}

#[test]
fn own_markdown_is_the_user_s_lines_as_written() {
    let draft = "\n\nHi **Anna**,\n\nsee [the plan](https://example.com/plan).\n\n-- \nGleb\nRimu\n\nOn Monday Anna <a@example.com> wrote:\n> Hello\n> there\n";
    assert_eq!(
        super::own_markdown(draft, Some("Gleb\nRimu")),
        "Hi **Anna**,\n\nsee [the plan](https://example.com/plan)."
    );
}

#[test]
fn own_markdown_keeps_text_typed_after_the_signature_and_drops_a_forward() {
    let draft = "First\n\n-- \nGleb\n\nLast\n\n---------- Forwarded message ----------\nFrom: a@example.com\nSubject: Hi\n\nBody";
    assert_eq!(super::own_markdown(draft, Some("Gleb")), "First\n\n\nLast");
}

#[test]
fn own_markdown_of_nothing_written_is_empty() {
    assert_eq!(super::own_markdown("", None), "");
    assert_eq!(super::own_markdown("\n\n-- \nGleb", Some("Gleb")), "");
    assert_eq!(super::own_markdown("\n\n> quoted\n", None), "");
}
