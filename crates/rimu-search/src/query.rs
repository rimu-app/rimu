//! Parser for the user-facing query syntax (see the crate `README.md`).
//!
//! The parser is pure: it turns a string into a [`ParsedQuery`] AST. Turning
//! the AST into Tantivy queries happens in [`crate::build`].
//!
//! Operators on mutable state (`in:`, `folder:`, `is:`) are not executed by
//! the index. They are returned in [`ParsedQuery::state_filters`] for the
//! store to resolve into a [`rimu_model::DocSet`] allow-list.

/// Which text field(s) a term targets.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum TextField {
    /// Subject, people, body and attachments.
    Any,
    /// Subject only.
    Subject,
    /// Body only.
    Body,
    /// `From` addresses.
    From,
    /// `To` and `Cc`.
    To,
    /// `Cc` only.
    Cc,
    /// Attachment names and extracted attachment text.
    Attachment,
    /// Attachment names only.
    Filename,
}

impl TextField {
    /// Map a lower-case `field:` prefix to a text field.
    ///
    /// Returns `None` when `prefix` is not a text field operator. The input
    /// is arbitrary user text, so the final arm is a deliberate fallback for
    /// an open domain, not an omitted case.
    fn from_prefix(prefix: &str) -> Option<Self> {
        Some(match prefix {
            "subject" | "s" => Self::Subject,
            "body" => Self::Body,
            "from" | "f" => Self::From,
            "to" | "t" => Self::To,
            "cc" => Self::Cc,
            "attachment" | "att" => Self::Attachment,
            "filename" | "file" => Self::Filename,
            _ => return None,
        })
    }
}

/// A word or phrase restricted to a field.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TextTerm {
    /// Targeted field(s).
    pub field: TextField,
    /// The text as typed (not analyzed).
    pub text: String,
    /// Quoted: match words in order, without typo tolerance.
    pub phrase: bool,
}

/// One required clause: a single term, or alternatives joined with `OR`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Clause {
    /// A single required term.
    Term(TextTerm),
    /// At least one of these terms.
    Or(Vec<TextTerm>),
}

/// Restrictions on immutable, non-text fields, executed by Tantivy.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Filters {
    /// Inclusive lower bound, Unix seconds.
    pub after: Option<i64>,
    /// Exclusive upper bound, Unix seconds.
    pub before: Option<i64>,
    /// `has:attachment` (true) or `-has:attachment` (false).
    pub has_attachment: Option<bool>,
    /// Account substrings (lower-case); the account must contain one.
    pub accounts: Vec<String>,
    /// Account substrings (lower-case) to exclude.
    pub not_accounts: Vec<String>,
}

impl Filters {
    /// Whether any restriction is set.
    ///
    /// Returns true when at least one filter narrows the result set.
    pub fn is_restrictive(&self) -> bool {
        self.after.is_some()
            || self.before.is_some()
            || self.has_attachment.is_some()
            || !self.accounts.is_empty()
            || !self.not_accounts.is_empty()
    }
}

/// A message flag that the store tracks and the `is:` operator tests.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Flag {
    /// `is:unread`: not marked seen.
    Unread,
    /// `is:read`: marked seen.
    Read,
    /// `is:starred` (alias `is:flagged`): starred or flagged.
    Starred,
}

impl Flag {
    /// Every flag, for exhaustive tests and UI listings.
    pub const ALL: [Flag; 3] = [Flag::Unread, Flag::Read, Flag::Starred];

    /// Map a lower-case `is:` value to a flag.
    ///
    /// Returns `None` for unknown values, which are then treated as text. The
    /// input is arbitrary user text, so the final arm is a deliberate
    /// fallback for an open domain.
    fn from_value(value: &str) -> Option<Self> {
        match value {
            "unread" => Some(Self::Unread),
            "read" => Some(Self::Read),
            "starred" | "flagged" => Some(Self::Starred),
            _ => None,
        }
    }

    /// The canonical operator value, e.g. `unread` for `is:unread`.
    ///
    /// Returns a static lower-case name.
    pub fn as_str(self) -> &'static str {
        match self {
            Flag::Unread => "unread",
            Flag::Read => "read",
            Flag::Starred => "starred",
        }
    }
}

/// A filter on mutable state, resolved by the store rather than the index.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StateFilter {
    /// `in:NAME` or `folder:NAME`: the message is (or with `negated`, is not)
    /// in a matching mailbox. `mailbox` is the value as typed; the store
    /// decides how to match it.
    InMailbox {
        /// Mailbox name or name fragment, as typed.
        mailbox: String,
        /// `-in:NAME`: exclude messages in that mailbox.
        negated: bool,
    },
    /// `is:FLAG`: the message has (or with `negated`, lacks) the flag.
    Is {
        /// The flag tested.
        flag: Flag,
        /// `-is:FLAG`: exclude messages with the flag.
        negated: bool,
    },
    /// `in:all`, `in:anywhere` or `in:*`: search every mailbox, including
    /// Trash and Spam, which the store may skip by default.
    AllMailboxes,
}

/// A parsed query.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ParsedQuery {
    /// All of these must match.
    pub must: Vec<Clause>,
    /// None of these may match.
    pub must_not: Vec<TextTerm>,
    /// Immutable non-text filters, executed by Tantivy.
    pub filters: Filters,
    /// Mutable-state filters, for the store to turn into an allow-list.
    pub state_filters: Vec<StateFilter>,
}

impl ParsedQuery {
    /// Whether the query has a positive text clause.
    ///
    /// Returns false for filter-only or empty queries.
    pub fn has_text(&self) -> bool {
        !self.must.is_empty()
    }

    /// Whether the query has anything Tantivy must evaluate: positive text,
    /// exclusions or immutable filters.
    ///
    /// Returns false for empty and state-filter-only queries.
    pub fn has_index_constraints(&self) -> bool {
        self.has_text() || !self.must_not.is_empty() || self.filters.is_restrictive()
    }

    /// The positive text of the query, for semantic embedding and highlighting.
    ///
    /// Returns every positive term's text joined by spaces.
    pub fn free_text(&self) -> String {
        self.positive_terms().into_iter().map(|t| t.text.as_str()).collect::<Vec<_>>().join(" ")
    }

    /// All positive terms, flattening `OR` groups.
    ///
    /// Returns references in query order.
    pub fn positive_terms(&self) -> Vec<&TextTerm> {
        let mut out = Vec::new();
        for clause in &self.must {
            match clause {
                Clause::Term(t) => out.push(t),
                Clause::Or(ts) => out.extend(ts.iter()),
            }
        }
        out
    }
}

/// A lexical token of the query string.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Token {
    /// Preceded by `-`.
    negated: bool,
    /// Lower-cased operator before `:`, if any.
    prefix: Option<String>,
    /// The value (without quotes).
    value: String,
    /// The value was double-quoted.
    quoted: bool,
    /// Where the value is written in the input, quotes included: the
    /// positions of its first character and one past its last, counted in
    /// characters.
    span: (usize, usize),
}

/// Split the query into tokens, honoring double quotes (also after `field:`)
/// and a leading `-` for negation.
///
/// Returns the tokens in order.
fn tokenize(input: &str) -> Vec<Token> {
    let chars: Vec<char> = input.chars().collect();
    let mut i = 0;
    let mut out = Vec::new();
    while i < chars.len() {
        if chars[i].is_whitespace() {
            i += 1;
            continue;
        }
        let mut negated = false;
        if chars[i] == '-' && i + 1 < chars.len() && !chars[i + 1].is_whitespace() {
            negated = true;
            i += 1;
        }
        // Read an optional `prefix:`.
        let mut prefix = None;
        let start = i;
        let mut j = i;
        while j < chars.len() && (chars[j].is_alphanumeric() || chars[j] == '_') {
            j += 1;
        }
        if j > start && j + 1 < chars.len() && chars[j] == ':' && !chars[j + 1].is_whitespace() {
            prefix = Some(chars[start..j].iter().collect::<String>().to_lowercase());
            i = j + 1;
        }
        let value_start = i;
        let (value, quoted) = if chars[i] == '"' {
            let mut k = i + 1;
            while k < chars.len() && chars[k] != '"' {
                k += 1;
            }
            let v: String = chars[i + 1..k].iter().collect();
            i = (k + 1).min(chars.len());
            (v, true)
        } else {
            let mut k = i;
            while k < chars.len() && !chars[k].is_whitespace() {
                k += 1;
            }
            let v: String = chars[i..k].iter().collect();
            i = k;
            (v, false)
        };
        out.push(Token { negated, prefix, value, quoted, span: (value_start, i) });
    }
    out
}

/// Rewrite the folder named by every `in:` and `folder:` term of a query.
///
/// Inputs: the query as typed and a function that takes a term's folder
/// name (without quotes) and returns its replacement, or `None` to keep it.
/// The query is read with the same tokenizer as [`parse_query`], so a name
/// in quotes (`in:"Old Projects"`) is one term and a word that merely
/// contains the name is not touched; `in:all` (and its synonyms) is left,
/// as it names every mailbox. A replacement is written in quotes when the
/// term was quoted or the new name has a space in it; one with a double
/// quote cannot be written in a query, and its term is kept. Everything
/// else in the query stays as typed. Returns the new query, or `None` when
/// no term changed.
pub fn rewrite_mailbox_terms(input: &str, rename: &dyn Fn(&str) -> Option<String>) -> Option<String> {
    let mut chars: Vec<char> = input.chars().collect();
    let mut changed = false;
    // From the end, so earlier spans stay where they are.
    for token in tokenize(input).into_iter().rev() {
        let names_folder = match token.prefix.as_deref() {
            Some("in") => token.negated || !matches!(token.value.to_lowercase().as_str(), "all" | "anywhere" | "*"),
            Some("folder") => true,
            Some(_) | None => false,
        };
        if !names_folder {
            continue;
        }
        let Some(new) = rename(&token.value) else { continue };
        if new.contains('"') || new.is_empty() {
            continue;
        }
        let written = if token.quoted || new.chars().any(char::is_whitespace) { format!("\"{new}\"") } else { new };
        let (start, end) = token.span;
        chars.splice(start..end, written.chars());
        changed = true;
    }
    changed.then(|| chars.into_iter().collect())
}

/// Parse a query string.
///
/// Never fails: unknown operators and invalid values are treated as text.
/// Returns the [`ParsedQuery`], with state operators in
/// [`ParsedQuery::state_filters`].
pub fn parse_query(input: &str) -> ParsedQuery {
    parse_query_at(input, DayClock::utc_now())
}

/// What "today" means for relative dates (`after:today`, `before:7d`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DayClock {
    /// The current time, Unix seconds.
    pub now: i64,
    /// The user's offset from UTC in seconds (east is positive), so that
    /// "today" starts at their local midnight.
    pub utc_offset: i32,
}

impl DayClock {
    /// The system clock, with days starting at UTC midnight.
    pub fn utc_now() -> Self {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |elapsed| elapsed.as_secs() as i64);
        Self { now, utc_offset: 0 }
    }

    /// Unix seconds at which the user's current day started.
    fn start_of_today(&self) -> i64 {
        let offset = i64::from(self.utc_offset);
        (self.now + offset).div_euclid(86_400) * 86_400 - offset
    }
}

/// Parse a query string, resolving relative dates against a given day.
///
/// As [`parse_query`], with the clock that decides what `today`,
/// `yesterday` and `7d` mean.
pub fn parse_query_at(input: &str, clock: DayClock) -> ParsedQuery {
    let mut q = ParsedQuery::default();
    let tokens = tokenize(input);
    let mut pending_or = false;
    for tok in tokens {
        if tok.prefix.is_none() && !tok.quoted && !tok.negated && tok.value == "OR" {
            pending_or = !q.must.is_empty();
            continue;
        }
        let term = match tok.prefix.as_deref() {
            None => Some(TextTerm { field: TextField::Any, text: tok.value.clone(), phrase: tok.quoted }),
            Some(p) => match TextField::from_prefix(p) {
                Some(field) => Some(TextTerm { field, text: tok.value.clone(), phrase: tok.quoted }),
                None => {
                    if apply_filter(&mut q.filters, &mut q.state_filters, p, &tok.value, tok.negated, clock) {
                        None
                    } else {
                        // Unknown operator, e.g. a URL `https://x`: plain text.
                        Some(TextTerm { field: TextField::Any, text: format!("{p}:{}", tok.value), phrase: tok.quoted })
                    }
                }
            },
        };
        let Some(term) = term else {
            pending_or = false;
            continue;
        };
        if term.text.trim().is_empty() {
            continue;
        }
        if tok.negated {
            q.must_not.push(term);
            pending_or = false;
            continue;
        }
        if pending_or {
            pending_or = false;
            let last = q.must.pop().expect("pending_or implies a previous clause");
            let mut alts = match last {
                Clause::Term(t) => vec![t],
                Clause::Or(ts) => ts,
            };
            alts.push(term);
            q.must.push(Clause::Or(alts));
        } else {
            q.must.push(Clause::Term(term));
        }
    }
    q
}

/// Apply a non-text operator to `filters` or `state`.
///
/// `prefix` is the lower-cased operator, `value` its argument and `negated`
/// whether it was preceded by `-`. Returns false if `prefix` is not a known
/// filter operator or its value is invalid (it is then treated as text). The
/// operator is arbitrary user text, so the final arm is a deliberate fallback
/// for an open domain.
fn apply_filter(
    filters: &mut Filters,
    state: &mut Vec<StateFilter>,
    prefix: &str,
    value: &str,
    negated: bool,
    clock: DayClock,
) -> bool {
    let lower = value.to_lowercase();
    match prefix {
        "has" if matches!(lower.as_str(), "attachment" | "attachments" | "att") => {
            filters.has_attachment = Some(!negated);
            true
        }
        "after" | "since" => match parse_date_value(value, clock) {
            Some((start, _)) => {
                filters.after = Some(start);
                true
            }
            None => false,
        },
        "before" | "until" => match parse_date_value(value, clock) {
            Some((start, _)) => {
                filters.before = Some(start);
                true
            }
            None => false,
        },
        "date" | "on" => match parse_date_value(value, clock) {
            Some((start, end)) => {
                filters.after = Some(start);
                filters.before = Some(end);
                true
            }
            None => false,
        },
        "in" if !negated && matches!(lower.as_str(), "all" | "anywhere" | "*") => {
            state.push(StateFilter::AllMailboxes);
            true
        }
        "folder" | "in" => {
            state.push(StateFilter::InMailbox { mailbox: value.to_string(), negated });
            true
        }
        "is" => match Flag::from_value(&lower) {
            Some(flag) => {
                state.push(StateFilter::Is { flag, negated });
                true
            }
            None => false,
        },
        "account" => {
            if negated {
                filters.not_accounts.push(lower);
            } else {
                filters.accounts.push(lower);
            }
            true
        }
        _ => false,
    }
}

/// Parse a date operator's value: a relative day or an absolute date.
///
/// Relative forms, resolved in the user's time zone: `today`, `yesterday`,
/// and `Nd` for the day N days ago (`7d`, `30d`). Otherwise as
/// [`parse_date_range`]. Returns the half-open interval `[start, end)` of
/// that day (or month, or year) in Unix seconds, or `None`.
pub fn parse_date_value(value: &str, clock: DayClock) -> Option<(i64, i64)> {
    let lower = value.trim().to_lowercase();
    let days_ago = match lower.as_str() {
        "today" => Some(0),
        "yesterday" => Some(1),
        other => other.strip_suffix('d').and_then(|n| n.parse::<i64>().ok()).filter(|n| (0..=36_500).contains(n)),
    };
    match days_ago {
        Some(days) => {
            let start = clock.start_of_today() - days * 86_400;
            Some((start, start + 86_400))
        }
        None => parse_date_range(value),
    }
}

/// Parse `YYYY`, `YYYY-MM` or `YYYY-MM-DD` (also with `/` or `.`).
///
/// Returns the half-open UTC interval `[start, end)` in Unix seconds, or
/// `None` if `value` is not such a date.
pub fn parse_date_range(value: &str) -> Option<(i64, i64)> {
    let parts: Vec<&str> = value.split(['-', '/', '.']).collect();
    let num = |s: &str| s.parse::<i64>().ok();
    match parts.as_slice() {
        [y] if y.len() == 4 => {
            let y = num(y)?;
            Some((ymd_to_unix(y, 1, 1), ymd_to_unix(y + 1, 1, 1)))
        }
        [y, m] if y.len() == 4 => {
            let (y, m) = (num(y)?, num(m)?);
            if !(1..=12).contains(&m) {
                return None;
            }
            let (ny, nm) = if m == 12 { (y + 1, 1) } else { (y, m + 1) };
            Some((ymd_to_unix(y, m, 1), ymd_to_unix(ny, nm, 1)))
        }
        [y, m, d] if y.len() == 4 => {
            let (y, m, d) = (num(y)?, num(m)?, num(d)?);
            if !(1..=12).contains(&m) || !(1..=31).contains(&d) {
                return None;
            }
            let start = ymd_to_unix(y, m, d);
            Some((start, start + 86_400))
        }
        _ => None,
    }
}

/// Days-from-civil (Howard Hinnant).
///
/// Returns Unix seconds at 00:00 UTC of `y-m-d`.
fn ymd_to_unix(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    (era * 146_097 + doe - 719_468) * 86_400
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Build an any-field single-term clause.
    fn any(text: &str) -> Clause {
        Clause::Term(TextTerm { field: TextField::Any, text: text.into(), phrase: false })
    }

    /// Plain words become required any-field terms.
    #[test]
    fn relative_dates_follow_the_users_day() {
        // 2026-11-30 02:30 UTC is still 29 November in New York (UTC-5) and already 30 November in Singapore (UTC+8).
        let now = 1_796_005_800;
        let singapore = DayClock { now, utc_offset: 8 * 3600 };
        let new_york = DayClock { now, utc_offset: -5 * 3600 };
        let day = 86_400;
        let sg_today = 1_795_968_000; // 2026-11-30T00:00+08:00
        assert_eq!(parse_date_value("today", singapore), Some((sg_today, sg_today + day)));
        assert_eq!(parse_date_value("Yesterday", singapore), Some((sg_today - day, sg_today)));
        assert_eq!(parse_date_value("7d", singapore), Some((sg_today - 7 * day, sg_today - 6 * day)));
        let ny_today = 1_795_928_400; // 2026-11-29T00:00-05:00
        assert_eq!(parse_date_value("today", new_york), Some((ny_today, ny_today + day)));
        assert_eq!(parse_date_value("2026-11", singapore), parse_date_range("2026-11"));
        assert_eq!(parse_date_value("soon", singapore), None);
        assert_eq!(parse_date_value("-3d", singapore), None);

        let q = parse_query_at("invoice after:7d before:today", singapore);
        assert_eq!((q.filters.after, q.filters.before), (Some(sg_today - 7 * day), Some(sg_today)));
        assert_eq!(q.free_text(), "invoice");
    }

    #[test]
    fn plain_words_are_required_any_field_terms() {
        let q = parse_query("invoice  anna");
        assert_eq!(q.must, vec![any("invoice"), any("anna")]);
        assert!(q.must_not.is_empty());
        assert_eq!(q.free_text(), "invoice anna");
        assert!(q.has_text() && q.has_index_constraints());
    }

    /// Field operators, phrases and negations are recognised.
    #[test]
    fn field_operators_phrases_and_negation() {
        let q = parse_query(r#"from:anna subject:"quarterly report" -spam -from:noreply"#);
        assert_eq!(
            q.must,
            vec![
                Clause::Term(TextTerm { field: TextField::From, text: "anna".into(), phrase: false }),
                Clause::Term(TextTerm { field: TextField::Subject, text: "quarterly report".into(), phrase: true }),
            ]
        );
        assert_eq!(
            q.must_not,
            vec![
                TextTerm { field: TextField::Any, text: "spam".into(), phrase: false },
                TextTerm { field: TextField::From, text: "noreply".into(), phrase: false },
            ]
        );
    }

    /// `OR` groups adjacent terms into one clause.
    #[test]
    fn or_groups_adjacent_terms() {
        let q = parse_query("flight OR train OR bus tokyo");
        assert_eq!(q.must.len(), 2);
        match &q.must[0] {
            Clause::Or(ts) => {
                assert_eq!(ts.iter().map(|t| t.text.as_str()).collect::<Vec<_>>(), ["flight", "train", "bus"])
            }
            Clause::Term(t) => panic!("expected OR, got {t:?}"),
        }
        assert_eq!(q.must[1], any("tokyo"));
    }

    /// Immutable filters go to `filters`, mailbox operators to `state_filters`.
    #[test]
    fn filters_are_parsed() {
        let q =
            parse_query("has:attachment after:2024-01-31 before:2024-03 folder:Inbox account:gmail -folder:archive");
        assert!(!q.has_text());
        let f = &q.filters;
        assert_eq!(f.has_attachment, Some(true));
        assert_eq!(f.after, Some(1_706_659_200)); // 2024-01-31T00:00:00Z
        assert_eq!(f.before, Some(1_709_251_200)); // 2024-03-01T00:00:00Z
        assert_eq!(f.accounts, vec!["gmail"]);
        assert!(f.is_restrictive());
        assert_eq!(
            q.state_filters,
            vec![
                StateFilter::InMailbox { mailbox: "Inbox".into(), negated: false },
                StateFilter::InMailbox { mailbox: "archive".into(), negated: true },
            ]
        );
    }

    /// `in:`, `folder:` (alias) and `is:` become state filters, with negation.
    #[test]
    fn state_filters_with_negation_and_alias() {
        let q = parse_query("report in:INBOX -in:spam folder:Work is:unread -is:starred is:flagged is:READ");
        assert_eq!(q.must, vec![any("report")]);
        assert_eq!(
            q.state_filters,
            vec![
                StateFilter::InMailbox { mailbox: "INBOX".into(), negated: false },
                StateFilter::InMailbox { mailbox: "spam".into(), negated: true },
                StateFilter::InMailbox { mailbox: "Work".into(), negated: false },
                StateFilter::Is { flag: Flag::Unread, negated: false },
                StateFilter::Is { flag: Flag::Starred, negated: true },
                StateFilter::Is { flag: Flag::Starred, negated: false },
                StateFilter::Is { flag: Flag::Read, negated: false },
            ]
        );
        assert!(q.must_not.is_empty(), "negated state filters are not text exclusions");
    }

    /// A query of only state filters has no index constraints.
    #[test]
    fn state_only_query_has_no_index_constraints() {
        let q = parse_query("in:inbox is:unread");
        assert!(!q.has_text());
        assert!(!q.has_index_constraints());
        assert_eq!(q.state_filters.len(), 2);
    }

    /// Every flag round-trips through its operator value.
    #[test]
    fn every_flag_parses_from_its_name() {
        for flag in Flag::ALL {
            let q = parse_query(&format!("is:{}", flag.as_str()));
            assert_eq!(q.state_filters, vec![StateFilter::Is { flag, negated: false }]);
        }
    }

    /// Unknown `is:` values stay text.
    #[test]
    fn unknown_is_value_is_text() {
        let q = parse_query("is:important");
        assert_eq!(q.must, vec![any("is:important")]);
        assert!(q.state_filters.is_empty());
    }

    /// `date:` covers a whole period; bad periods are rejected.
    #[test]
    fn date_operator_covers_whole_period() {
        let q = parse_query("date:2024");
        assert_eq!(q.filters.after, Some(1_704_067_200));
        assert_eq!(q.filters.before, Some(1_735_689_600));
        assert_eq!(parse_date_range("2024-12"), Some((1_733_011_200, 1_735_689_600)));
        assert_eq!(parse_date_range("2024-13"), None);
        assert_eq!(parse_date_range("yesterday"), None);
    }

    /// Unknown operators and bad dates are searched as text.
    #[test]
    fn unknown_operators_and_bad_dates_become_text() {
        let q = parse_query("https://example.com after:soon");
        assert_eq!(q.must, vec![any("https://example.com"), any("after:soon")]);
    }

    /// `in:all` is a state filter; Cyrillic text and `-has:` work.
    #[test]
    fn in_all_and_cyrillic_works() {
        let q = parse_query("in:all договор -has:attachment");
        assert_eq!(q.state_filters, vec![StateFilter::AllMailboxes]);
        assert_eq!(q.filters.has_attachment, Some(false));
        assert_eq!(q.must, vec![any("договор")]);
    }

    /// Folder terms are rewritten through the tokenizer: quoted names,
    /// negation and the `folder:` alias, and nothing else in the query.
    #[test]
    fn folder_terms_are_rewritten_and_the_rest_is_kept() {
        let rename = |name: &str| match name {
            "Projects" => Some("Clients".to_string()),
            "Projects/2026" => Some("Clients/2026".to_string()),
            "Old Work" => Some("Счета".to_string()),
            "Счета" => Some("Paid bills".to_string()),
            "All" => Some("Everything".to_string()),
            "Odd" => Some("say \"hi\"".to_string()),
            _ => None,
        };
        let cases = [
            ("report in:Projects", Some("report in:Clients")),
            ("-in:Projects is:unread", Some("-in:Clients is:unread")),
            ("folder:Projects/2026 OR in:Projects", Some("folder:Clients/2026 OR in:Clients")),
            ("in:\"Old Work\"  договор", Some("in:\"Счета\"  договор")),
            ("in:Счета", Some("in:\"Paid bills\"")),
            ("Projects subject:Projects in:Projects2", None),
            ("in:all", None),
            ("-in:All", Some("-in:Everything")),
            ("in:Odd", None),
            ("", None),
        ];
        for (query, expected) in cases {
            assert_eq!(rewrite_mailbox_terms(query, &rename).as_deref(), expected, "{query}");
        }
        // What the rewrite wrote parses back to the new folder.
        let rewritten = rewrite_mailbox_terms("in:Счета", &rename).unwrap();
        assert_eq!(
            parse_query(&rewritten).state_filters,
            vec![StateFilter::InMailbox { mailbox: "Paid bills".into(), negated: false }]
        );
    }

    /// A dangling `OR` and a lone dash do not break parsing.
    #[test]
    fn dangling_or_and_lone_dash_are_harmless() {
        let q = parse_query("OR - foo OR");
        assert_eq!(q.must, vec![any("-"), any("foo")]);
    }
}
