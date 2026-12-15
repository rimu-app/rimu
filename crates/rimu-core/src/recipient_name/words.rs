//! Word lists and letter rules shared by the three sources of a recipient's
//! name: which words mark a mailbox of a role or a company, which characters
//! a name is written in, and how a found name is capitalised.

/// Mailbox names that belong to a role, not a person, lower-case. An address
/// whose part before the `@` is one of them, or starts with one of them as
/// its first part, names nobody; a display name that has one as a word is
/// not a personal name.
const ROLE_WORDS: &[&str] = &[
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

/// Words that mark a display name as a company's or a service's, lower-case
/// and without dots: legal forms, departments, and the joining words of
/// "Anna from ACME" and "Anna via Docs", which are not a name as a whole.
const COMPANY_WORDS: &[&str] = &[
    "inc",
    "llc",
    "ltd",
    "limited",
    "gmbh",
    "corp",
    "corporation",
    "company",
    "plc",
    "ag",
    "bv",
    "srl",
    "sarl",
    "group",
    "holdings",
    "services",
    "customer",
    "customers",
    "department",
    "dept",
    "helpdesk",
    "desk",
    "alerts",
    "updates",
    "digest",
    "store",
    "shop",
    "bank",
    "university",
    "club",
    "community",
    "staff",
    "app",
    "via",
    "from",
    "at",
    "and",
    "the",
];

/// Whether a word marks a role mailbox.
///
/// Input: the word, lower-case. Returns `true` when it is one of
/// [`ROLE_WORDS`].
pub(crate) fn is_role_word(lower: &str) -> bool {
    ROLE_WORDS.contains(&lower)
}

/// Whether a word marks a role or a company and so cannot be part of a
/// personal name.
///
/// Input: the word, lower-case and without dots. Returns `true` when it is
/// one of [`ROLE_WORDS`] or [`COMPANY_WORDS`].
pub(crate) fn is_marker(lower: &str) -> bool {
    is_role_word(lower) || COMPANY_WORDS.contains(&lower)
}

/// Whether a character can be a letter of a name.
///
/// Input: the character. Returns `true` for a letter of any script, for a
/// combining accent after a Latin, Greek or Cyrillic letter (U+0300 to
/// U+036F) and for the vowel signs and other marks of the Indic and
/// South-East Asian scripts (U+0900 to U+109F, digits left out), which
/// Unicode does not all count as letters.
pub(crate) fn is_name_letter(c: char) -> bool {
    c.is_alphabetic()
        || ('\u{300}'..='\u{36f}').contains(&c)
        || (('\u{900}'..='\u{109f}').contains(&c) && !c.is_numeric())
}

/// Whether a character is an apostrophe a name can have inside ("O'Brien").
///
/// Input: the character. Returns `true` for the straight and the curly one.
pub(crate) fn is_apostrophe(c: char) -> bool {
    matches!(c, '\'' | '\u{2019}')
}

/// Capitalise one word of a name.
///
/// Input: the word as found. A word written in mixed case keeps its letters
/// and only gets its first one in upper case ("McDonald" stays, "deShawn"
/// becomes "DeShawn"). A word all in lower case or all in capitals gets a
/// capital first letter and the rest in lower case ("anna" and "ANNA" become
/// "Anna"), also after a hyphen ("anne-marie" becomes "Anne-Marie") and
/// after a one-letter start with an apostrophe ("O'BRIEN" becomes
/// "O'Brien"); one or two capitals stay as they are, being initials ("AJ").
/// Scripts without letter case come back unchanged. Returns the word.
pub(crate) fn capitalise(word: &str) -> String {
    let has_upper = word.chars().any(char::is_uppercase);
    let has_lower = word.chars().any(char::is_lowercase);
    if has_upper && has_lower {
        let mut chars = word.chars();
        return chars.next().map(|first| first.to_uppercase().chain(chars).collect()).unwrap_or_default();
    }
    if has_upper && word.chars().filter(|c| c.is_alphabetic()).count() <= 2 {
        return word.to_string();
    }
    let mut out = String::with_capacity(word.len());
    let mut at_start = true;
    let mut letters_in_piece = 0usize;
    for c in word.chars() {
        if c == '-' {
            out.push(c);
            at_start = true;
            letters_in_piece = 0;
        } else if is_apostrophe(c) {
            out.push(c);
            at_start = letters_in_piece == 1;
            letters_in_piece = 0;
        } else {
            if at_start {
                out.extend(c.to_uppercase());
            } else {
                out.extend(c.to_lowercase());
            }
            at_start = false;
            letters_in_piece += 1;
        }
    }
    out
}

/// Whether two lower-case words start the same way: one is the start of the
/// other and the shorter one has at least three letters ("alex" and
/// "alexander", not "tom" and "thomas", not "al" and "alan").
///
/// Inputs: the two words, lower-case. Returns `true` when they do.
pub(crate) fn shares_start(a: &str, b: &str) -> bool {
    let (shorter, longer) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    longer.starts_with(shorter) && shorter.chars().take(3).count() == 3
}
