//! Parser for the user-facing query syntax (see the crate `README.md`).
//!
//! The parser is pure: it turns a string into a [`ParsedQuery`] AST. Turning
//! the AST into Tantivy queries happens in [`crate::build`].
//!
//! Operators on what the store keeps (`in:`, `folder:`, `label:`, `is:`,
//! `has:`) are not executed by the index. They are returned in
//! [`ParsedQuery::state_filters`] for the store to resolve into a
//! [`rimu_model::DocSet`] allow-list, and those inside a group that keeps its
//! parentheses in [`ParsedQuery::group_states`], a set each.

pub use crate::dates::DayClock;
use crate::dates::{parse_age, parse_date_value};
use crate::lexer::{chains, read_items, tokenize, Item, Token};
use crate::sizes::parse_size;
use crate::tree::{alternatives, Node};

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
    /// `Bcc` only, which plain words and `to:` do not search.
    Bcc,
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
    pub(crate) fn from_prefix(prefix: &str) -> Option<Self> {
        Some(match prefix {
            "subject" | "s" => Self::Subject,
            "body" => Self::Body,
            "from" | "f" => Self::From,
            "to" | "t" => Self::To,
            "cc" => Self::Cc,
            "bcc" => Self::Bcc,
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
    /// Half-open intervals, Unix seconds, a date must not be in (`-date:2024`).
    pub not_within: Vec<(i64, i64)>,
    /// Account substrings (lower-case); the account must contain one.
    pub accounts: Vec<String>,
    /// Account substrings (lower-case) to exclude.
    pub not_accounts: Vec<String>,
    /// Smallest size of the raw message, in bytes.
    pub min_size: Option<u64>,
    /// The raw message must be smaller than this, in bytes.
    pub below_size: Option<u64>,
}

impl Filters {
    /// Whether any restriction is set.
    ///
    /// Returns true when at least one filter narrows the result set.
    pub fn is_restrictive(&self) -> bool {
        self.after.is_some()
            || self.before.is_some()
            || !self.not_within.is_empty()
            || !self.accounts.is_empty()
            || !self.not_accounts.is_empty()
            || self.min_size.is_some()
            || self.below_size.is_some()
    }

    /// Whether an account is named, to be in or not.
    pub(crate) fn names_accounts(&self) -> bool {
        !self.accounts.is_empty() || !self.not_accounts.is_empty()
    }

    /// Add the restrictions written after these.
    ///
    /// Input: the later ones. A bound replaces the one there was;
    /// periods to leave out and accounts are added.
    pub(crate) fn add(&mut self, later: Filters) {
        let Filters { after, before, not_within, accounts, not_accounts, min_size, below_size } = later;
        self.after = after.or(self.after);
        self.before = before.or(self.before);
        self.not_within.extend(not_within);
        self.accounts.extend(accounts);
        self.not_accounts.extend(not_accounts);
        self.min_size = min_size.or(self.min_size);
        self.below_size = below_size.or(self.below_size);
    }
}

/// A state of a message that the store tracks and the `is:` operator tests.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Flag {
    /// `is:unread`: not marked seen.
    Unread,
    /// `is:read`: marked seen.
    Read,
    /// `is:starred` (alias `is:flagged`): starred or flagged.
    Starred,
    /// `is:answered` (alias `is:replied`): a reply was sent.
    Answered,
    /// `is:forwarded`: a forward was sent.
    Forwarded,
    /// `is:snoozed` (also `in:snoozed`): in the Snoozed list.
    Snoozed,
}

impl Flag {
    /// Every flag, for exhaustive tests and UI listings.
    pub const ALL: [Flag; 6] =
        [Flag::Unread, Flag::Read, Flag::Starred, Flag::Answered, Flag::Forwarded, Flag::Snoozed];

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
            "answered" | "replied" => Some(Self::Answered),
            "forwarded" => Some(Self::Forwarded),
            "snoozed" => Some(Self::Snoozed),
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
            Flag::Answered => "answered",
            Flag::Forwarded => "forwarded",
            Flag::Snoozed => "snoozed",
        }
    }
}

/// A filter on what the store keeps of a message, resolved by it rather than
/// the index.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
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
    /// `label:NAME`: the message has (or with `negated`, lacks) the label, or
    /// is in the folder, with that whole name. The value is as typed; the
    /// store knows the ways a name can be written.
    Label {
        /// The label's name, as typed.
        label: String,
        /// `-label:NAME`: exclude messages with that label.
        negated: bool,
    },
    /// `is:FLAG`: the message has (or with `negated`, lacks) the flag.
    Is {
        /// The flag tested.
        flag: Flag,
        /// `-is:FLAG`: exclude messages with the flag.
        negated: bool,
    },
    /// `has:attachment`: the message has (or with `negated`, lacks) files
    /// beside those its text shows. The store knows, as the lists do.
    HasAttachment {
        /// `-has:attachment`: exclude messages with files.
        negated: bool,
    },
    /// `in:all`, `in:anywhere` or `in:*`: search every mailbox, including
    /// Trash and Spam, which the store may skip by default.
    AllMailboxes,
}

impl StateFilter {
    /// Whether it asks for the mail of a mailbox, which is then searched
    /// even if it is Trash or Junk.
    ///
    /// Returns true for `in:` and `label:` that are not negated.
    pub fn names_mailbox(&self) -> bool {
        match self {
            StateFilter::InMailbox { negated, .. } | StateFilter::Label { negated, .. } => !negated,
            StateFilter::Is { .. } | StateFilter::HasAttachment { .. } | StateFilter::AllMailboxes => false,
        }
    }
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
    /// Groups that only parentheses can express, such as alternatives with a
    /// filter among them. All of these must hold too.
    pub groups: Vec<Node>,
    /// The last word to be found is in the last of `groups`, not in `must`.
    pub ends_in_group: bool,
}

impl ParsedQuery {
    /// Whether the query has a positive text clause.
    ///
    /// Returns false for filter-only or empty queries.
    pub fn has_text(&self) -> bool {
        !self.must.is_empty() || self.groups.iter().any(Node::has_text)
    }

    /// Whether the query has anything Tantivy must evaluate: positive text,
    /// exclusions, immutable filters or groups.
    ///
    /// Returns false for empty and state-filter-only queries.
    pub fn has_index_constraints(&self) -> bool {
        self.has_text() || !self.must_not.is_empty() || self.filters.is_restrictive() || !self.groups.is_empty()
    }

    /// The positive text of the query, for semantic embedding and highlighting.
    ///
    /// Returns every positive term's text joined by spaces.
    pub fn free_text(&self) -> String {
        self.positive_terms().into_iter().map(|t| t.text.as_str()).collect::<Vec<_>>().join(" ")
    }

    /// All positive terms, flattening `OR` groups.
    ///
    /// Returns references in query order, those in [`ParsedQuery::groups`]
    /// after the others.
    pub fn positive_terms(&self) -> Vec<&TextTerm> {
        let mut out = Vec::new();
        for clause in &self.must {
            match clause {
                Clause::Term(t) => out.push(t),
                Clause::Or(ts) => out.extend(ts.iter()),
            }
        }
        out.extend(self.groups.iter().flat_map(|group| group.positive_terms(false)).map(|(term, _)| term));
        out
    }

    /// The state filters inside the groups, which hold for a part of the
    /// query only.
    ///
    /// Returns them in query order; one written twice is there twice.
    pub fn group_states(&self) -> Vec<&StateFilter> {
        let leaves = self.groups.iter().flat_map(Node::leaves);
        leaves
            .filter_map(|node| match node {
                Node::State(state) => Some(state),
                Node::All(_) | Node::Any(_) | Node::Text { .. } | Node::Filter(_) => None,
            })
            .collect()
    }

    /// Whether an `account:` is written anywhere in the query.
    pub(crate) fn names_accounts(&self) -> bool {
        let names = |node: &Node| match node {
            Node::Filter(filters) => filters.names_accounts(),
            Node::All(_) | Node::Any(_) | Node::Text { .. } | Node::State(_) => false,
        };
        self.filters.names_accounts() || self.groups.iter().flat_map(Node::leaves).any(names)
    }

    /// Add a part that must hold too, to the lists where it fits one.
    ///
    /// Input: the part's tree. What a query without groups can express goes
    /// where such a query has it, so both are searched the same way.
    fn require(&mut self, node: Node) {
        match node {
            Node::All(parts) => parts.into_iter().for_each(|part| self.require(part)),
            Node::Any(parts) => {
                let word = |part: &Node| match part {
                    Node::Text { term, excluded: false } => Some(term.clone()),
                    Node::Text { excluded: true, .. }
                    | Node::All(_)
                    | Node::Any(_)
                    | Node::Filter(_)
                    | Node::State(_) => None,
                };
                if let Some(words) = parts.iter().map(word).collect() {
                    self.must.push(Clause::Or(words));
                    self.ends_in_group = false;
                } else {
                    let group = Node::Any(parts);
                    self.ends_in_group |= group.has_text();
                    self.groups.push(group);
                }
            }
            Node::Text { term, excluded: false } => {
                self.must.push(Clause::Term(term));
                self.ends_in_group = false;
            }
            Node::Text { term, excluded: true } => self.must_not.push(term),
            Node::Filter(filters) => self.filters.add(filters),
            Node::State(state) => self.state_filters.push(state),
        }
    }
}

/// Whether an `in:` value stands for something else than a mailbox's name:
/// every mailbox, or the snoozed mail.
///
/// Inputs: the value as typed and whether it is excluded (`-in:all` is a
/// folder named so).
fn is_place_word(value: &str, negated: bool) -> bool {
    match value.to_lowercase().as_str() {
        "all" | "anywhere" | "*" => !negated,
        "snoozed" => true,
        // Any other text names a mailbox.
        _ => false,
    }
}

/// Rewrite the folder named by every `in:` and `folder:` term of a query.
///
/// Inputs: the query as typed and a function that takes a term's folder
/// name (without quotes) and returns its replacement, or `None` to keep it.
/// The query is read with the same tokenizer as [`parse_query`], so a name
/// in quotes (`in:"Old Projects"`) is one term and a word that merely
/// contains the name is not touched; `in:all` (and its synonyms) is left,
/// as it names every mailbox, and so is `in:snoozed`. A replacement is
/// written in quotes when the term was quoted or the new name has a space or
/// a parenthesis in it; one with a double
/// quote cannot be written in a query, and its term is kept. Everything
/// else in the query stays as typed. Returns the new query, or `None` when
/// no term changed.
pub fn rewrite_mailbox_terms(input: &str, rename: &dyn Fn(&str) -> Option<String>) -> Option<String> {
    let names_folder = |token: &Token| match token.prefix.as_deref() {
        Some("in") => !is_place_word(&token.value, token.negated),
        Some("folder") => true,
        Some(_) | None => false,
    };
    rewrite_values(input, &names_folder, rename)
}

/// Rewrite the label named by every `label:` term of a query.
///
/// Inputs and result as for [`rewrite_mailbox_terms`]; the function is given
/// the label as it is written in the query (`old-projects`).
pub fn rewrite_label_terms(input: &str, rename: &dyn Fn(&str) -> Option<String>) -> Option<String> {
    rewrite_values(input, &|token| token.prefix.as_deref() == Some("label"), rename)
}

/// Rewrite the values of some terms of a query.
///
/// Inputs: the query, which terms, and the function that gives a value's
/// replacement. Returns as [`rewrite_mailbox_terms`].
fn rewrite_values(
    input: &str,
    applies: &dyn Fn(&Token) -> bool,
    rename: &dyn Fn(&str) -> Option<String>,
) -> Option<String> {
    let mut chars: Vec<char> = input.chars().collect();
    let mut changed = false;
    // From the end, so earlier spans stay where they are.
    for token in tokenize(input).into_iter().rev().filter(applies) {
        let Some(new) = rename(&token.value) else { continue };
        if new.contains('"') || new.is_empty() {
            continue;
        }
        let needs_quotes = new.chars().any(|c| c.is_whitespace() || matches!(c, '(' | ')'));
        let written = if token.quoted || needs_quotes { format!("\"{new}\"") } else { new };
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

/// Parse a query string, resolving relative dates against a given day.
///
/// As [`parse_query`], with the clock that decides what `today`,
/// `yesterday` and `7d` mean.
pub fn parse_query_at(input: &str, clock: DayClock) -> ParsedQuery {
    let mut q = ParsedQuery::default();
    let mut pending_or = false;
    for chain in chains(read_items(input)) {
        if chain.iter().any(Item::is_real_group) {
            if let Some(node) = alternatives(chain, false, clock) {
                q.require(node);
            }
            pending_or = false;
            continue;
        }
        for (i, item) in chain.into_iter().enumerate() {
            if i > 0 {
                pending_or = !q.must.is_empty();
            }
            let tokens = match item.exclusions() {
                Some(tokens) => tokens,
                None => match item {
                    Item::Token(token) => vec![token],
                    // Looked for above.
                    Item::Group { .. } => unreachable!("a real group is read as a tree"),
                },
            };
            for token in tokens {
                require_token(&mut q, &token, &mut pending_or, clock);
            }
        }
    }
    q
}

/// Add a term outside groups to a query.
///
/// Inputs: the query so far, the term, whether an `OR` before it waits for
/// an alternative (it does not afterwards, unless the term is empty) and the
/// clock. An `OR` joins words only: before a filter or an exclusion it is
/// dropped, and both hold.
fn require_token(q: &mut ParsedQuery, token: &Token, pending_or: &mut bool, clock: DayClock) {
    let Some(term) = read_term(token, clock) else { return };
    let joins = std::mem::take(pending_or);
    match term {
        Term::Filter(filters) => q.filters.add(filters),
        Term::State(state) => q.state_filters.push(state),
        Term::Text(term) if token.negated => q.must_not.push(term),
        Term::Text(term) => {
            q.ends_in_group = false;
            let last = if joins { q.must.pop() } else { None };
            q.must.push(match last {
                None => Clause::Term(term),
                Some(Clause::Term(first)) => Clause::Or(vec![first, term]),
                Some(Clause::Or(mut alts)) => {
                    alts.push(term);
                    Clause::Or(alts)
                }
            });
        }
    }
}

/// What a single term of a query is.
pub(crate) enum Term {
    /// Words to look for, or to leave out.
    Text(TextTerm),
    /// A restriction on what never changes, turned around if excluded.
    Filter(Filters),
    /// A restriction on what can change, with its own `negated`.
    State(StateFilter),
}

/// Read a term.
///
/// Inputs: its token and the clock for relative dates. An unknown operator
/// (a URL such as `https://x`) or a value the operator does not know makes
/// it text. Returns `None` for an empty text.
pub(crate) fn read_term(token: &Token, clock: DayClock) -> Option<Term> {
    let text = |field: TextField, text: String| {
        let term = TextTerm { field, text, phrase: token.quoted };
        (!term.text.trim().is_empty()).then_some(Term::Text(term))
    };
    let Some(prefix) = token.prefix.as_deref() else { return text(TextField::Any, token.value.clone()) };
    if let Some(field) = TextField::from_prefix(prefix) {
        return text(field, token.value.clone());
    }
    read_filter(prefix, &token.value, token.negated, clock)
        .or_else(|| text(TextField::Any, format!("{prefix}:{}", token.value)))
}

/// Read a non-text operator.
///
/// `prefix` is the lower-cased operator, `value` its argument and `negated`
/// whether it was preceded by `-` or `NOT`. Returns `None` if `prefix` is not a known
/// filter operator or its value is invalid (it is then treated as text). The
/// operator is arbitrary user text, so the final arm is a deliberate fallback
/// for an open domain.
fn read_filter(prefix: &str, value: &str, negated: bool, clock: DayClock) -> Option<Term> {
    let lower = value.to_lowercase();
    let none = Filters::default();
    // A period or a size has two ends; what lies beyond one is before the other.
    let from = |start: i64| Filters { after: Some(start), ..Filters::default() };
    let until = |start: i64| Filters { before: Some(start), ..Filters::default() };
    let at_least = |bytes: u64| Filters { min_size: Some(bytes), ..Filters::default() };
    let below = |bytes: u64| Filters { below_size: Some(bytes), ..Filters::default() };
    let filters = match prefix {
        "has" if matches!(lower.as_str(), "attachment" | "attachments" | "att") => {
            return Some(Term::State(StateFilter::HasAttachment { negated }));
        }
        "after" | "since" | "newer" => {
            let (start, _) = parse_date_value(value, clock)?;
            if negated {
                until(start)
            } else {
                from(start)
            }
        }
        "before" | "until" | "older" => {
            let (start, _) = parse_date_value(value, clock)?;
            if negated {
                from(start)
            } else {
                until(start)
            }
        }
        "newer_than" => {
            let start = parse_age(value, clock)?;
            if negated {
                until(start)
            } else {
                from(start)
            }
        }
        "older_than" => {
            let start = parse_age(value, clock)?;
            if negated {
                from(start)
            } else {
                until(start)
            }
        }
        "date" | "on" => {
            let (start, end) = parse_date_value(value, clock)?;
            if negated {
                Filters { not_within: vec![(start, end)], ..none }
            } else {
                Filters { after: Some(start), before: Some(end), ..none }
            }
        }
        "larger" | "size" => {
            let above = parse_size(value)?.checked_add(1)?;
            if negated {
                below(above)
            } else {
                at_least(above)
            }
        }
        "smaller" => {
            let bytes = parse_size(value)?;
            if negated {
                at_least(bytes)
            } else {
                below(bytes)
            }
        }
        "account" if negated => Filters { not_accounts: vec![lower], ..none },
        "account" => Filters { accounts: vec![lower], ..none },
        "in" if lower == "snoozed" => return Some(Term::State(StateFilter::Is { flag: Flag::Snoozed, negated })),
        "in" if is_place_word(value, negated) => return Some(Term::State(StateFilter::AllMailboxes)),
        "folder" | "in" => {
            return Some(Term::State(StateFilter::InMailbox { mailbox: value.to_string(), negated }));
        }
        "label" => return Some(Term::State(StateFilter::Label { label: value.to_string(), negated })),
        "is" => return Some(Term::State(StateFilter::Is { flag: Flag::from_value(&lower)?, negated })),
        _ => return None,
    };
    Some(Term::Filter(filters))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dates::parse_date_range;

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

    /// Filters of the index go to `filters`, those of the store to `state_filters`.
    #[test]
    fn filters_are_parsed() {
        let q =
            parse_query("has:attachment after:2024-01-31 before:2024-03 folder:Inbox account:gmail -folder:archive");
        assert!(!q.has_text());
        let f = &q.filters;
        assert_eq!(f.after, Some(1_706_659_200)); // 2024-01-31T00:00:00Z
        assert_eq!(f.before, Some(1_709_251_200)); // 2024-03-01T00:00:00Z
        assert_eq!(f.accounts, vec!["gmail"]);
        assert!(f.is_restrictive());
        assert_eq!(
            q.state_filters,
            vec![
                StateFilter::HasAttachment { negated: false },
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

    /// `in:all` and `-has:` are state filters; Cyrillic text works.
    #[test]
    fn in_all_and_cyrillic_works() {
        let q = parse_query("in:all договор -has:attachment");
        assert_eq!(q.state_filters, vec![StateFilter::AllMailboxes, StateFilter::HasAttachment { negated: true }]);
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
            ("NOT in:Projects", Some("NOT in:Clients")),
            ("from:(a OR b) in:Projects", Some("from:(a OR b) in:Clients")),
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

    /// What a query means, for comparing two spellings of it.
    fn same(left: &str, right: &str) {
        let clock = DayClock { now: 1_796_005_800, utc_offset: 0 };
        assert_eq!(parse_query_at(left, clock), parse_query_at(right, clock), "{left} | {right}");
    }

    /// `NOT` before a term is `-`; elsewhere it is a word.
    #[test]
    fn not_is_a_minus() {
        same("invoice NOT draft", "invoice -draft");
        same("NOT \"annual report\" budget", "-\"annual report\" budget");
        same(
            "NOT from:anna NOT in:spam NOT is:read NOT has:attachment",
            "-from:anna -in:spam -is:read -has:attachment",
        );
        same("NOT account:gmail  NOT   in:all", "-account:gmail -in:all");
        same("a OR NOT b", "a OR -b");
        same("NOT -draft", "draft");
        assert_eq!(parse_query("not draft").must, vec![any("not"), any("draft")]);
        assert_eq!(parse_query("why NOT").must, vec![any("why"), any("NOT")]);
        assert_eq!(parse_query("\"NOT\" x").must.len(), 2);
        assert_eq!(parse_query("NOT OR x").must.len(), 1, "alternatives, as before");
        assert_eq!(parse_query("in:NOT x").must, vec![any("x")]);
    }

    /// A negated date is the other side of it, or everything outside the period.
    #[test]
    fn negated_dates_are_the_other_side() {
        same("-after:2024", "before:2024");
        same("NOT before:2024-03", "after:2024-03");
        let q = parse_query("NOT date:2024 invoice");
        assert_eq!((q.filters.after, q.filters.before), (None, None));
        assert_eq!(q.filters.not_within, vec![(1_704_067_200, 1_735_689_600)]);
        assert!(q.filters.is_restrictive());
    }

    /// An operator before parentheses applies to every word inside.
    #[test]
    fn an_operator_applies_to_a_group() {
        same("from:(anna OR bob) budget", "from:anna OR from:bob budget");
        same("from:(anna)", "from:anna");
        same("subject:( \"annual report\" OR budget )", "subject:\"annual report\" OR subject:budget");
        same("F:(anna OR bob OR carol)", "from:anna OR from:bob OR from:carol");
        same("x OR from:(anna OR bob)", "x OR from:anna OR from:bob");
        same("from:(anna -bob)", "from:anna -from:bob");
        same("from:(anna NOT bob)", "from:anna -from:bob");
        same("from:(anna OR bob -carol)", "from:anna OR from:bob -from:carol");
        same("subject:(\"a (b)\" OR c)", "subject:\"a (b)\" OR subject:c");
        // Both words, as one term, so that it can be excluded or be an alternative.
        let both = |field: TextField| TextTerm { field, text: "anna lee".into(), phrase: false };
        assert_eq!(parse_query("from:(anna lee)").must, vec![Clause::Term(both(TextField::From))]);
        assert_eq!(parse_query("x OR to:(anna lee)").positive_terms()[1], &both(TextField::To));
        assert_eq!(parse_query("-from:(anna lee)").must_not, vec![both(TextField::From)]);
    }

    /// A negated group excludes each alternative.
    #[test]
    fn a_negated_group_excludes_what_is_inside() {
        same("budget -from:(anna OR bob)", "budget -from:anna -from:bob");
        same("budget NOT from:(anna OR bob)", "budget -from:anna -from:bob");
        same("budget NOT (from:anna OR draft)", "budget -from:anna -draft");
        same("budget -(draft OR \"old plan\")", "budget -draft -\"old plan\"");
        same("budget NOT -from:(anna OR bob)", "budget from:anna OR from:bob");
        assert_eq!(parse_query("NOT (anna lee)").must_not[0].text, "anna lee");
    }

    /// Parentheses that make no group are read as before: word by word.
    #[test]
    fn other_parentheses_are_punctuation() {
        let texts = |query: &str| -> Vec<String> {
            let q = parse_query(query);
            let excluded = q.must_not.iter().map(|t| format!("-{}", t.text));
            q.positive_terms().into_iter().map(|t| t.text.clone()).chain(excluded).collect()
        };
        assert_eq!(texts("from:(anna bob"), ["(anna", "bob"]);
        assert_eq!(texts("(anna OR bob"), ["(anna", "bob"]);
        assert_eq!(texts("from:()"), ["()"]);
        assert_eq!(texts("()"), ["()"]);
        assert_eq!(texts("from:(anna),"), ["(anna),"]);
        assert_eq!(texts("call(anna) f(a b)"), ["call(anna)", "f(a", "b)"]);
        assert_eq!(texts("from:(to:a OR b)"), ["(to:a", "b)"]);
        assert_eq!(texts("from:(a OR)"), ["(a", "OR)"]);
        assert_eq!(texts("(a OR)"), ["(a", "OR)"]);
        assert_eq!(texts("NOT (a"), ["NOT", "(a"]);
        assert_eq!(parse_query("in:(old)").state_filters.len(), 1, "a folder named so");
    }

    /// Parentheses around plain words join them, wherever they stand.
    #[test]
    fn groups_of_words_are_the_longer_spelling() {
        same("(anna OR bob) plan", "anna OR bob plan");
        same("plan (anna OR bob)", "plan anna OR bob");
        same("(anna bob) plan", "anna bob plan");
        same("(anna) (\"annual report\" -draft)", "anna \"annual report\" -draft");
        same("((anna OR bob) (plan))", "anna OR bob plan");
        same("(anna OR (bob OR carol))", "anna OR bob OR carol");
        same("-(-anna)", "anna");
        same("-(anna OR (bob OR carol))", "-anna -bob -carol");
        same("from:((anna OR bob) carol)", "from:anna OR from:bob from:carol");
        let q = parse_query("from:(a OR (b c))");
        let from = |text: &str| TextTerm { field: TextField::From, text: text.into(), phrase: false };
        assert_eq!(q.must, vec![Clause::Or(vec![from("a"), from("b c")])]);
    }

    /// Filters in parentheses that must all hold are filters like any other.
    #[test]
    fn groups_of_required_filters_are_the_longer_spelling() {
        same("(in:inbox is:unread) report", "in:inbox is:unread report");
        same("(from:anna has:attachment after:2024)", "from:anna has:attachment after:2024");
        same("NOT (is:read)", "-is:read");
        same("-(is:read OR in:work OR from:tom)", "-is:read -in:work -from:tom");
        same("-(-is:read)", "is:read");
        same("(is:unread (in:work (from:anna)))", "is:unread in:work from:anna");
    }

    /// Without parentheses an `OR` joins words only, as it always did.
    #[test]
    fn an_or_beside_a_filter_is_dropped_outside_parentheses() {
        same("from:anna OR is:starred", "from:anna is:starred");
        same("in:work OR in:home", "in:work in:home");
        same("x OR -(a OR b)", "x -a -b");
        assert!(parse_query("from:anna OR is:starred").groups.is_empty());
        assert_eq!(parse_query("(from:anna OR is:starred)").groups.len(), 1);
        assert_eq!(parse_query("is:starred OR (from:anna is:unread)").groups.len(), 1);
    }

    /// Ages and sizes have two ends, and an exclusion is the other one.
    #[test]
    fn ages_and_sizes() {
        same("older:2024", "before:2024");
        same("newer:2024-03", "after:2024-03");
        same("newer_than:7d", "after:7d");
        same("older_than:7d", "before:7d");
        same("-older_than:2w", "newer_than:14d");
        same("NOT newer_than:1y", "older_than:12m");
        same("size:5m", "larger:5mb");
        same("size:5m", "larger:5000k");
        let sizes = |query: &str| {
            let filters = parse_query(query).filters;
            assert!(filters.is_restrictive(), "{query}");
            (filters.min_size, filters.below_size)
        };
        assert_eq!(sizes("larger:200k"), (Some(200_001), None));
        assert_eq!(sizes("-larger:200k"), (None, Some(200_001)));
        assert_eq!(sizes("smaller:200k"), (None, Some(200_000)));
        assert_eq!(sizes("-smaller:200k"), (Some(200_000), None));
        assert_eq!(sizes("larger:1m smaller:2m"), (Some(1_000_001), Some(2_000_000)));
        for text in ["larger:big", "smaller:5x", "size:XL", "older_than:3", "newer_than:soon", "older:soon"] {
            assert_eq!(parse_query(text).must, vec![any(text)]);
        }
    }

    /// Labels, the new states and `bcc:`.
    #[test]
    fn labels_states_and_bcc() {
        let label = |label: &str, negated| StateFilter::Label { label: label.into(), negated };
        assert_eq!(
            parse_query("label:Old-Work -label:\"a b\"").state_filters,
            [label("Old-Work", false), label("a b", true)]
        );
        same("is:replied", "is:answered");
        same("in:snoozed", "is:snoozed");
        same("-in:Snoozed", "-is:snoozed");
        let folder = StateFilter::InMailbox { mailbox: "snoozed".into(), negated: false };
        assert_eq!(parse_query("folder:snoozed").state_filters, [folder]);
        let q = parse_query("bcc:anna -bcc:(bob OR carol)");
        assert_eq!((q.positive_terms()[0].field, q.must_not[1].field), (TextField::Bcc, TextField::Bcc));
    }

    /// Names are rewritten inside groups too, labels by their own operator.
    #[test]
    fn names_inside_groups_are_rewritten() {
        let rename = |name: &str| (name == "Work").then(|| "Jobs (old)".to_string());
        assert_eq!(
            rewrite_mailbox_terms("(from:a OR (in:Work -folder:Work)) label:Work", &rename).as_deref(),
            Some("(from:a OR (in:\"Jobs (old)\" -folder:\"Jobs (old)\")) label:Work")
        );
        assert_eq!(
            rewrite_label_terms("in:Work -(label:Work x)", &rename).as_deref(),
            Some("in:Work -(label:\"Jobs (old)\" x)")
        );
        assert_eq!(rewrite_mailbox_terms("in:snoozed", &|_| Some("x".into())), None);
    }

    /// A dangling `OR` and a lone dash do not break parsing.
    #[test]
    fn dangling_or_and_lone_dash_are_harmless() {
        let q = parse_query("OR - foo OR");
        assert_eq!(q.must, vec![any("-"), any("foo")]);
    }
}
