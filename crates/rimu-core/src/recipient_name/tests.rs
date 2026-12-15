//! Tests of the recipient's name through its one entry point, as tables of
//! cases per source of the name.

use super::{recipient_name, RecipientName};

/// One case: the display name, the address, the answered message, and the
/// first and full name expected.
type Case = (Option<&'static str>, &'static str, Option<&'static str>, Option<&'static str>, Option<&'static str>);

/// Check a table of cases.
///
/// Input: the cases. Panics with the case's inputs when one differs.
fn check(cases: &[Case]) {
    for &(display_name, address, answered, first, full) in cases {
        let expected = RecipientName { first: first.map(str::to_string), full: full.map(str::to_string) };
        assert_eq!(
            recipient_name(display_name, address, answered),
            expected,
            "display name {display_name:?}, address {address:?}, answered {answered:?}"
        );
    }
}

/// An address that spells no name, for cases about the display name.
const PLAIN: &str = "ap77@example.com";

/// A role address, for display names that must not be rescued by it.
const ROLE: &str = "hello@acme.com";

/// An address whose start agrees with "Anna" but spells no name by itself,
/// for cases about the sign-off.
const ANNA: &str = "anna77@example.com";

#[test]
fn a_personal_display_name_gives_its_given_name_in_either_order() {
    check(&[
        (Some("Anna Petrova"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Petrova, Anna"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Petrova,Anna"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Petrova, Anna Maria"), PLAIN, None, Some("Anna"), Some("Anna Maria Petrova")),
        (Some("Anna Petrova, PhD"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Petrova, Anna, PhD"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Petrova,"), PLAIN, None, Some("Petrova"), Some("Petrova")),
        (Some("One, Two, Three"), PLAIN, None, None, None),
    ]);
}

#[test]
fn quotes_spaces_and_trailing_notes_are_dropped() {
    check(&[
        (Some("\"Anna Petrova\""), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("  'Anna Petrova'  "), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("“Anna   Petrova”"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("\"Petrova, Anna\""), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Anna Petrova (ACME)"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Anna Petrova [External]"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Anna Petrova (ACME) [EXT]"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Petrova, Anna (Sales Team)"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Anna | ACME"), PLAIN, None, Some("Anna"), Some("Anna")),
        (Some("Anna Petrova - ACME GmbH"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("(ACME)"), PLAIN, None, None, None),
    ]);
}

#[test]
fn honorifics_at_the_start_are_skipped() {
    check(&[
        (Some("Dr. Anna Petrova"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Dr Anna Petrova"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Mr Tom Baker"), PLAIN, None, Some("Tom"), Some("Tom Baker")),
        (Some("Mr. Tom Baker"), PLAIN, None, Some("Tom"), Some("Tom Baker")),
        (Some("Mrs. Jane Doe"), PLAIN, None, Some("Jane"), Some("Jane Doe")),
        (Some("Ms Jane Doe"), PLAIN, None, Some("Jane"), Some("Jane Doe")),
        (Some("Prof. Dr. Anna Petrova"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Petrova, Dr. Anna"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Dr."), PLAIN, None, None, None),
    ]);
}

#[test]
fn company_like_and_role_like_display_names_are_not_names() {
    check(&[
        (Some("ACME"), ROLE, None, None, None),
        (Some("Anna2"), ROLE, None, None, None),
        (Some("R2D2"), ROLE, None, None, None),
        (Some("Support"), ROLE, None, None, None),
        (Some("team"), ROLE, None, None, None),
        (Some("Newsletter"), ROLE, None, None, None),
        (Some("notifications"), ROLE, None, None, None),
        (Some("Info"), ROLE, None, None, None),
        (Some("noreply"), ROLE, None, None, None),
        (Some("ACME Inc"), ROLE, None, None, None),
        (Some("ACME, Inc."), ROLE, None, None, None),
        (Some("Foo LLC"), ROLE, None, None, None),
        (Some("Foo Ltd."), ROLE, None, None, None),
        (Some("Foo GmbH"), ROLE, None, None, None),
        (Some("The Rimu Team"), ROLE, None, None, None),
        (Some("Acme Support"), ROLE, None, None, None),
        (Some("Acme Sales"), ROLE, None, None, None),
        (Some("Acme Newsletter"), ROLE, None, None, None),
        (Some("GitHub Notifications"), ROLE, None, None, None),
        (Some("Acme News"), ROLE, None, None, None),
        (Some("Stripe Billing"), ROLE, None, None, None),
        (Some("Customer Service"), ROLE, None, None, None),
        (Some("Acme Services"), ROLE, None, None, None),
        (Some("Acme Info"), ROLE, None, None, None),
        (Some("Johnson & Johnson"), ROLE, None, None, None),
        (Some("Anna from ACME"), ROLE, None, None, None),
        (Some("Anna Petrova via Docs"), ROLE, None, None, None),
        (Some("Windows 11"), ROLE, None, None, None),
        (Some("example.com"), ROLE, None, None, None),
        (Some("one two three four five six"), ROLE, None, None, None),
    ]);
}

#[test]
fn a_display_name_that_is_an_address_is_not_a_name() {
    check(&[
        (Some("anna@example.com"), "anna@example.com", None, None, None),
        (Some("ANNA@example.com"), "anna@example.com", None, None, None),
        (Some("<anna@example.com>"), "anna@example.com", None, None, None),
        (Some("Anna anna@example.com"), "x1@example.com", None, None, None),
        (Some("localhost"), "localhost", None, None, None),
        // The address still spells the name when it has two parts.
        (Some("anna.petrova@example.com"), "anna.petrova@example.com", None, Some("Anna"), Some("Anna")),
    ]);
}

#[test]
fn names_in_other_scripts_work_as_written() {
    check(&[
        (Some("Анна Петрова"), PLAIN, None, Some("Анна"), Some("Анна Петрова")),
        (Some("Петрова, Анна"), PLAIN, None, Some("Анна"), Some("Анна Петрова")),
        (Some("анна петрова"), PLAIN, None, Some("Анна"), Some("Анна Петрова")),
        (Some("田中 太郎"), PLAIN, None, Some("田中"), Some("田中 太郎")),
        (Some("田中太郎"), PLAIN, None, Some("田中太郎"), Some("田中太郎")),
        (Some("Élodie Durand"), PLAIN, None, Some("Élodie"), Some("Élodie Durand")),
        (Some("élodie durand"), PLAIN, None, Some("Élodie"), Some("Élodie Durand")),
        (Some("ÉLODIE DURAND"), PLAIN, None, Some("Élodie"), Some("Élodie Durand")),
        (Some("Durand, Élodie"), PLAIN, None, Some("Élodie"), Some("Élodie Durand")),
        // A decomposed accent is part of the letter.
        (Some("E\u{301}lodie Durand"), PLAIN, None, Some("E\u{301}lodie"), Some("E\u{301}lodie Durand")),
        (Some("Νίκος Παππάς"), PLAIN, None, Some("Νίκος"), Some("Νίκος Παππάς")),
        (Some("प्रिया शर्मा"), PLAIN, None, Some("प्रिया"), Some("प्रिया शर्मा")),
    ]);
}

#[test]
fn a_single_word_of_letters_is_a_name() {
    check(&[
        (Some("Anna"), PLAIN, None, Some("Anna"), Some("Anna")),
        (Some("anna"), PLAIN, None, Some("Anna"), Some("Anna")),
        (Some("JOE"), PLAIN, None, Some("Joe"), Some("Joe")),
        // Capitals longer than three letters read as a company…
        (Some("ANNA"), PLAIN, None, None, None),
        // …unless the address says the same word.
        (Some("ANNA"), "anna@example.com", None, Some("Anna"), Some("Anna")),
        (Some("A"), PLAIN, None, None, None),
        (Some("A."), PLAIN, None, None, None),
    ]);
}

#[test]
fn the_result_is_capitalised() {
    check(&[
        (Some("ANNA PETROVA"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("anna petrova"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("anna Petrova"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("McDonald"), PLAIN, None, Some("McDonald"), Some("McDonald")),
        (Some("mcDonald"), PLAIN, None, Some("McDonald"), Some("McDonald")),
        (Some("McDonald, Ronald"), PLAIN, None, Some("Ronald"), Some("Ronald McDonald")),
        (Some("Ludwig van Beethoven"), PLAIN, None, Some("Ludwig"), Some("Ludwig van Beethoven")),
        (Some("anne-marie dupont"), PLAIN, None, Some("Anne-Marie"), Some("Anne-Marie Dupont")),
        (Some("O'BRIEN, SEAN"), PLAIN, None, Some("Sean"), Some("Sean O'Brien")),
        (Some("AJ Styles"), PLAIN, None, Some("AJ"), Some("AJ Styles")),
        (Some("straße"), PLAIN, None, Some("Straße"), Some("Straße")),
        (None, "ANNA.PETROVA@EXAMPLE.COM", None, Some("Anna"), Some("Anna")),
        (None, ANNA, Some("ok\n\nANNA"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("ok\n\nanna"), Some("Anna"), Some("Anna")),
    ]);
}

#[test]
fn a_name_starting_with_an_initial_has_no_first_name_of_its_own() {
    check(&[
        (Some("J. Smith"), PLAIN, None, None, Some("J. Smith")),
        (Some("J Smith"), PLAIN, None, None, Some("J Smith")),
        (Some("J. Smith"), "john.smith@example.com", None, Some("John"), Some("J. Smith")),
        (Some("J. Smith"), "js@example.com", Some("Fine.\n\nJohn"), None, Some("J. Smith")),
        (Some("J. Smith"), "jsmith@example.com", Some("Fine.\n\nSmith"), Some("Smith"), Some("J. Smith")),
    ]);
}

#[test]
fn a_sign_off_line_that_agrees_with_the_address_is_the_name() {
    check(&[
        (None, ANNA, Some("Hi,\n\nSee you tomorrow.\n\nAnna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("Hi,\n\nSee you tomorrow.\n\nAnna\n\n"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("Hi,\r\n\r\nSee you.\r\n\r\nAnna\r\n"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nAnna."), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\n**Anna**"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\n- Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\n— Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\n-- Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nAnna Petrova"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nAnna Maria Petrova"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nAnne-Marie O'Neil"), None, None),
        (None, "anne@example.com", Some("See you.\n\nAnne-Marie O'Neil"), Some("Anne-Marie"), Some("Anne-Marie")),
        (None, "tom.b@example.com", Some("Done.\nTom"), Some("Tom"), Some("Tom")),
        (None, "alexander@example.com", Some("Done.\nAlex"), Some("Alex"), Some("Alex")),
        (None, "alex@example.com", Some("Done.\nAlexander"), Some("Alexander"), Some("Alexander")),
        (None, "x+anna@example.com", Some("Done.\nAnna"), Some("Anna"), Some("Anna")),
        (None, "p-anna@example.com", Some("Done.\nAnna"), Some("Anna"), Some("Anna")),
        // The display name's words count too, also when it is not a name.
        (Some("Anna from ACME"), ROLE, Some("Done.\nAnna"), Some("Anna"), Some("Anna")),
        (Some("Annabel (ACME) & Co"), ROLE, Some("Done.\nAnna"), Some("Anna"), Some("Anna")),
    ]);
}

#[test]
fn a_closing_on_the_same_line_or_the_line_above_is_taken_off() {
    check(&[
        (None, ANNA, Some("See you.\n\nThanks, Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nBest, Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nCheers, Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nRegards, Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nBest regards, Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nBEST REGARDS, Anna Petrova"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nThanks! Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\n*Thanks, Anna*"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nС уважением, Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nViele Grüße, Anna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nBest,\nAnna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nThanks,\\\nAnna"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("See you.\n\nBest regards,\n\nAnna\n"), Some("Anna"), Some("Anna")),
        // Not a closing before the comma: the line is a sentence.
        (None, ANNA, Some("See you, Anna"), None, None),
        // The closing alone on the last line: nothing.
        (None, ANNA, Some("Anna\nThanks,"), None, None),
        (None, ANNA, Some("Anna\nThanks"), None, None),
        (None, "thanks.giving@example.com", Some("Fine.\nThanks"), Some("Thanks"), Some("Thanks")),
    ]);
}

#[test]
fn a_sign_off_line_is_rejected_when_it_is_not_a_short_known_name() {
    check(&[
        // Too long.
        (None, ANNA, Some("See you.\n\nAnna Maria Petrova Smith"), None, None),
        (None, ANNA, Some("Anna will see you there tomorrow"), None, None),
        // Digits and signs.
        (None, ANNA, Some("See you.\n\nAnna2"), None, None),
        (None, ANNA, Some("See you.\n\nAnna 2"), None, None),
        (None, ANNA, Some("See you.\n\nAnna :)"), None, None),
        (None, ANNA, Some("See you.\n\nAnna, Bob"), None, None),
        (None, ANNA, Some("See you.\n\n-Anna-"), None, None),
        // A shared start under three letters.
        (None, "alan77@example.com", Some("Done.\nAl"), None, None),
        (None, "al@example.com", Some("Done.\nAlan"), None, None),
        // Neither is the start of the other.
        (None, "thomas@example.com", Some("Done.\nTom"), None, None),
        // No match at all.
        (None, ANNA, Some("Done.\nBob"), None, None),
        (None, ANNA, Some("See you tomorrow"), None, None),
        (None, "no at sign", Some("Done.\nSign"), None, None),
        // A role is not a name even when the address agrees.
        (Some("Acme Billing"), "support@acme.com", Some("Done.\nSupport"), None, None),
        (Some("Acme Billing"), "support@acme.com", Some("Done.\nThe Billing Team"), None, None),
        // Without a message there is no sign-off.
        (None, ANNA, None, None, None),
        (None, ANNA, Some(""), None, None),
        (None, ANNA, Some("\n\n  \n"), None, None),
    ]);
}

#[test]
fn only_their_own_text_before_the_first_quote_or_signature_is_read() {
    check(&[
        // A reply that is only a quote.
        (None, ANNA, Some("> Hi\n> Anna"), None, None),
        (None, ANNA, Some("\n\n> Hi\n>\n> Anna\n"), None, None),
        (None, ANNA, Some("Bob <bob@example.com> wrote:\n> Anna"), None, None),
        // The quote after their text.
        (
            None,
            ANNA,
            Some("Sure.\n\nAnna\n\nOn Monday Bob <bob@example.com> wrote:\n\n> Can you?\n> Bob"),
            Some("Anna"),
            Some("Anna"),
        ),
        // Text after the first quote is not read.
        (None, ANNA, Some("> Can you?\n\nYes.\n\nAnna"), None, None),
        (None, ANNA, Some("Sure.\nBob\n> Can you?\n\nAnna"), None, None),
        // A signature after the sign-off.
        (None, ANNA, Some("Sure.\n\nAnna\n-- \nAnna Petrova\nHead of Things, ACME"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("Sure.\n\nThanks, Anna\n\n--\nACME Inc\n+1 555 0100"), Some("Anna"), Some("Anna")),
        (None, ANNA, Some("-- \nAnna"), None, None),
        // A forwarded message after the sign-off.
        (
            None,
            ANNA,
            Some("FYI\n\nAnna\n\n---------- Forwarded message ---------\nFrom: Bob <bob@example.com>\nSubject: Hi\n\nBob"),
            Some("Anna"),
            Some("Anna"),
        ),
        (None, ANNA, Some("-----Original Message-----\nFrom: Bob\nSent: Monday\n\nAnna"), None, None),
    ]);
}

#[test]
fn the_display_name_comes_before_the_sign_off_and_the_sign_off_before_the_address() {
    check(&[
        (Some("Anna Petrova"), ANNA, Some("Done.\nAnnie"), Some("Anna"), Some("Anna Petrova")),
        (None, "anna.petrova@example.com", Some("Done.\nAnnie"), Some("Anna"), Some("Anna")),
        (None, "anastasia.petrova@example.com", Some("Done.\nAna"), Some("Ana"), Some("Ana")),
        (None, "petrova.anna@example.com", Some("Done.\nAnna"), Some("Anna"), Some("Anna")),
        (None, "petrova.anna@example.com", None, Some("Petrova"), Some("Petrova")),
    ]);
}

#[test]
fn an_address_of_two_or_three_name_parts_gives_the_first() {
    check(&[
        (None, "anna.petrova@example.com", None, Some("Anna"), Some("Anna")),
        (None, "anna_petrova@example.com", None, Some("Anna"), Some("Anna")),
        (None, "anna.maria.petrova@example.com", None, Some("Anna"), Some("Anna")),
        (None, "anna.maria_petrova@example.com", None, Some("Anna"), Some("Anna")),
        (None, "anna.petrova+news@example.com", None, Some("Anna"), Some("Anna")),
        (None, "anna.petrova+a.b.c.d@example.com", None, Some("Anna"), Some("Anna")),
        (None, " anna.petrova@example.com ", None, Some("Anna"), Some("Anna")),
        (None, "john.smith@example.com", None, Some("John"), Some("John")),
        (None, "élodie.durand@example.com", None, Some("Élodie"), Some("Élodie")),
        (Some(""), "anna.petrova@example.com", None, Some("Anna"), Some("Anna")),
        (Some("   "), "anna.petrova@example.com", None, Some("Anna"), Some("Anna")),
        (Some("\"\""), "anna.petrova@example.com", None, Some("Anna"), Some("Anna")),
        (Some("anna.petrova"), "anna.petrova@example.com", None, Some("Anna"), Some("Anna")),
        (Some("ACME Billing"), "john.smith@acme.com", None, Some("John"), Some("John")),
        // Too short, too many, or not letters.
        (None, "a.petrova@example.com", None, None, None),
        (None, "anna.p@example.com", None, None, None),
        (None, "anna.b.c.petrova@example.com", None, None, None),
        (None, "anna.petrova2@example.com", None, None, None),
        (None, "anna-maria.petrova@example.com", None, None, None),
        (None, "anna..petrova@example.com", None, None, None),
        (None, ".anna@example.com", None, None, None),
        (None, "anna.petrova.@example.com", None, None, None),
    ]);
}

#[test]
fn a_one_word_address_counts_only_when_the_display_name_has_the_word() {
    check(&[
        (None, "anna@example.com", None, None, None),
        (Some("Anna from ACME"), "anna@example.com", None, Some("Anna"), Some("Anna")),
        (Some("ANNA at ACME"), "anna@example.com", None, Some("Anna"), Some("Anna")),
        (Some("Anna from ACME"), "anna+news@example.com", None, Some("Anna"), Some("Anna")),
        (Some("Bob from ACME"), "anna@example.com", None, None, None),
        (Some("Annabel from ACME"), "anna@example.com", None, None, None),
        (Some("Acme Support"), "acme@example.com", None, Some("Acme"), Some("Acme")),
    ]);
}

#[test]
fn role_mailboxes_give_nothing() {
    let roles = [
        "info",
        "hello",
        "hi",
        "contact",
        "support",
        "help",
        "sales",
        "billing",
        "admin",
        "administrator",
        "noreply",
        "no-reply",
        "donotreply",
        "do-not-reply",
        "team",
        "office",
        "mail",
        "email",
        "news",
        "newsletter",
        "notifications",
        "notification",
        "jobs",
        "careers",
        "hr",
        "press",
        "marketing",
        "accounts",
        "accounting",
        "invoice",
        "invoices",
        "orders",
        "service",
        "postmaster",
        "webmaster",
        "abuse",
        "security",
        "feedback",
        "enquiries",
        "inquiries",
    ];
    for role in roles {
        let display_name = format!("{role} desk");
        for address in [
            format!("{role}@example.com"),
            format!("{}@example.com", role.to_uppercase()),
            format!("{role}+tag@example.com"),
            format!("{role}.smith@example.com"),
            format!("{role}_anna_petrova@example.com"),
        ] {
            let found = recipient_name(Some(&display_name), &address, Some("Done.\n\nThanks"));
            assert_eq!(found, RecipientName::default(), "{address}");
        }
    }
    check(&[(None, "anna.support@example.com", None, None, None), (None, "sales.team@example.com", None, None, None)]);
}

#[test]
fn empty_and_odd_inputs_give_nothing_or_what_is_left() {
    check(&[
        (None, "", None, None, None),
        (Some(""), "", Some(""), None, None),
        (None, "   ", None, None, None),
        (Some("   "), "   ", Some("   "), None, None),
        (None, "no at sign", None, None, None),
        (None, "anna.petrova", None, None, None),
        (None, "@", None, None, None),
        (None, "@example.com", None, None, None),
        (None, "anna.petrova@", None, Some("Anna"), Some("Anna")),
        (None, "\"anna.petrova@home\"@example.com", None, None, None),
        (Some("🌸🌸"), PLAIN, None, None, None),
        (Some("Anna 🌸"), PLAIN, None, Some("Anna"), Some("Anna")),
        (Some("🌸 Anna Petrova 🌸"), PLAIN, None, Some("Anna"), Some("Anna Petrova")),
        (Some("Anna🌸"), PLAIN, None, None, None),
        (Some("\"\"\"\""), PLAIN, None, None, None),
        (Some(")("), PLAIN, None, None, None),
        (Some("((("), PLAIN, None, None, None),
        (Some(")))"), PLAIN, None, None, None),
        (Some(",,,"), PLAIN, None, None, None),
        (Some("-"), PLAIN, None, None, None),
        (Some("\u{0}\u{7f}"), PLAIN, None, None, None),
        (None, "🌸.🌸@example.com", Some("🌸"), None, None),
    ]);
}

/// A small deterministic generator of odd text.
struct Random(u64);

impl Random {
    /// The next number below a bound.
    ///
    /// Input: the bound, above zero. Returns a number from zero up to it.
    fn below(&mut self, bound: usize) -> usize {
        self.0 = self.0.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
        ((self.0 >> 33) as usize) % bound
    }

    /// A text of pieces that the name rules care about, in any order.
    ///
    /// Input: the most pieces. Returns the text.
    fn text(&mut self, most: usize) -> String {
        const PIECES: &[&str] = &[
            "Anna",
            "anna",
            "PETROVA",
            "Петрова",
            "田中",
            "É",
            "e\u{301}",
            "ß",
            "ǆ",
            "İ",
            "🌸",
            "👩‍💻",
            " ",
            "  ",
            "\n",
            "\r\n",
            "\t",
            ",",
            ".",
            "_",
            "-",
            "+",
            "@",
            "'",
            "’",
            "\"",
            "(",
            ")",
            "[",
            "]",
            ">",
            "-- ",
            "--",
            "—",
            "*",
            "\\",
            "!",
            ":",
            "&",
            "|",
            "Thanks",
            "Best regards",
            "wrote",
            "From",
            "Sent",
            "Dr",
            "Inc",
            "info",
            "7",
            "\u{0}",
            "\u{feff}",
            "\u{200d}",
            "\u{202e}",
            "\u{ff09}",
            "\u{ff08}",
            "\u{10ffff}",
        ];
        let count = self.below(most + 1);
        (0..count).map(|_| PIECES[self.below(PIECES.len())]).collect()
    }
}

#[test]
fn odd_unicode_never_panics_and_a_found_name_is_never_empty() {
    let mut random = Random(0x9E37_79B9_7F4A_7C15);
    for round in 0..3000 {
        let display_name = random.text(8);
        let address = random.text(8);
        let answered = random.text(40);
        let display_name = if round % 5 == 0 { None } else { Some(display_name.as_str()) };
        let answered = if round % 3 == 0 { None } else { Some(answered.as_str()) };
        let found = recipient_name(display_name, &address, answered);
        if let Some(first) = &found.first {
            assert!(!first.trim().is_empty());
            assert!(!first.contains(char::is_whitespace), "{first:?}");
            assert!(found.full.is_some());
        }
        if let Some(full) = &found.full {
            assert!(!full.trim().is_empty());
        }
    }
}

#[test]
fn long_inputs_of_one_repeated_piece_are_handled() {
    for piece in ["(", ")", "(a) ", ",", "a ", "Anna\n", "> q\n", "-- \n", "🌸", "a.", "x@"] {
        let long = piece.repeat(20_000);
        let _ = recipient_name(Some(&long), &long, Some(&long));
    }
}
