//! Splitting the query string into tokens.
//!
//! `NOT` and groups in parentheses are resolved here, into the same tokens as
//! the longer spelling where there is one: `NOT from:anna` reads as
//! `-from:anna`, and `from:(anna OR bob)` as `from:anna OR from:bob`. A group
//! that has none stays one ([`Item::Group`]). Parentheses that are no group
//! (not closed, empty, with an `OR` at an end, with an operator inside
//! `from:(…)`) are punctuation, and their words are read one by one.

use crate::query::TextField;

/// A lexical token of the query string.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Token {
    /// Preceded by `-` or `NOT`.
    pub(crate) negated: bool,
    /// Lower-cased operator before `:`, if any.
    pub(crate) prefix: Option<String>,
    /// The value (without quotes). Several words for a group whose words are
    /// all required (`from:(anna lee)`).
    pub(crate) value: String,
    /// The value was double-quoted.
    pub(crate) quoted: bool,
    /// Where the value is written in the input, quotes included: the
    /// positions of its first character and one past its last, counted in
    /// characters.
    pub(crate) span: (usize, usize),
}

impl Token {
    /// Whether this is the bare word `word` (`OR`, `NOT`): upper-case,
    /// unquoted, without an operator or a `-`.
    ///
    /// Returns true for that word alone.
    fn is_bare(&self, word: &str) -> bool {
        self.prefix.is_none() && !self.quoted && !self.negated && self.value == word
    }

    /// Whether this is the `OR` between two alternatives.
    ///
    /// Returns true for a bare `OR`.
    pub(crate) fn is_or(&self) -> bool {
        self.is_bare("OR")
    }
}

/// One part of a query: a term, or a group in parentheses that stands for
/// itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Item {
    /// A term, or the `OR` between two parts.
    Token(Token),
    /// A group that cannot be written without its parentheses.
    Group {
        /// Preceded by `-` or `NOT`.
        negated: bool,
        /// What is inside, not empty and without an `OR` at either end.
        items: Vec<Item>,
    },
}

impl Item {
    /// Whether this is the `OR` between two alternatives.
    ///
    /// Returns true for a bare `OR`.
    fn is_or(&self) -> bool {
        match self {
            Item::Token(token) => token.is_or(),
            Item::Group { .. } => false,
        }
    }

    /// The exclusions that a negated group of alternative words is as long
    /// as no `OR` stands beside it: `-(a OR b)` is `-a -b`.
    ///
    /// Returns `None` for a term and for any other group.
    pub(crate) fn exclusions(&self) -> Option<Vec<Token>> {
        let Item::Group { negated: true, items } = self else { return None };
        let words = positive_words(items)?;
        are_alternatives(&words).then(|| {
            let words = words.into_iter().filter(|t| !t.is_or());
            words.map(|t| Token { negated: true, ..t.clone() }).collect()
        })
    }

    /// Whether this is a group with a meaning only parentheses can give, so
    /// that an `OR` beside it joins whatever stands on its other side.
    ///
    /// Returns false for a term and for a group of exclusions.
    pub(crate) fn is_real_group(&self) -> bool {
        match self {
            Item::Token(_) => false,
            Item::Group { .. } => self.exclusions().is_none(),
        }
    }

    /// The same part behind the operator of the group around it.
    ///
    /// Input: the operator. Returns the part with the operator before every
    /// word that has none.
    fn behind(self, prefix: &str) -> Self {
        match self {
            Item::Token(token) if token.is_or() => Item::Token(token),
            Item::Token(token) => {
                Item::Token(Token { prefix: token.prefix.or_else(|| Some(prefix.to_string())), ..token })
            }
            Item::Group { negated, items } => {
                Item::Group { negated, items: items.into_iter().map(|item| item.behind(prefix)).collect() }
            }
        }
    }

    /// Put the terms in it into `out`, in order.
    fn tokens_into(self, out: &mut Vec<Token>) {
        match self {
            Item::Token(token) => out.push(token),
            Item::Group { items, .. } => items.into_iter().for_each(|item| item.tokens_into(out)),
        }
    }
}

/// Most groups inside each other; the parentheses of a deeper one are read
/// as punctuation.
const MAX_DEPTH: usize = 20;

/// Read a query as its parts, honoring double quotes (also after `field:`),
/// a leading `-` or a `NOT` before a term for negation, and groups in
/// parentheses.
///
/// `NOT` at the end, before `OR` or before a group that cannot be read is a
/// word like any other. Returns the parts in order.
pub(crate) fn read_items(input: &str) -> Vec<Item> {
    let chars: Vec<char> = input.chars().collect();
    read_sequence(&chars, 0, Place { depth: 0, words_only: false }).unwrap_or_default()
}

/// Split a query into its terms, those inside groups included.
///
/// Returns the terms in order, with every `OR`. What the groups mean is
/// lost, so this is for finding terms ([`read_items`] is for searching).
pub(crate) fn tokenize(input: &str) -> Vec<Token> {
    let mut out = Vec::new();
    read_items(input).into_iter().for_each(|item| item.tokens_into(&mut out));
    out
}

/// Cut a query into the parts that must all hold, each a list of
/// alternatives.
///
/// Input: the parts of a query or a group. An `OR` joins the part before it
/// and the one after; one with nothing on a side is dropped. Returns the
/// lists in order, none of them empty.
pub(crate) fn chains(items: Vec<Item>) -> Vec<Vec<Item>> {
    let mut out: Vec<Vec<Item>> = Vec::new();
    let mut after_or = false;
    for item in items {
        if item.is_or() {
            after_or = true;
            continue;
        }
        match out.last_mut() {
            Some(chain) if after_or => chain.push(item),
            Some(_) | None => out.push(vec![item]),
        }
        after_or = false;
    }
    out
}

/// Where in the query a sequence of parts is read.
#[derive(Debug, Clone, Copy)]
struct Place {
    /// How many groups are around it.
    depth: usize,
    /// It is in a group behind an operator (`from:(…)`), where another
    /// operator has no meaning.
    words_only: bool,
}

/// Read the parts from `i` to the end of `chars`.
///
/// Inputs: the query up to where the sequence ends, the position it starts
/// at and its place. Returns the parts, or `None` when only words may stand
/// there and something else does.
fn read_sequence(chars: &[char], mut i: usize, place: Place) -> Option<Vec<Item>> {
    let mut out: Vec<Item> = Vec::new();
    while let Some(start) = skip_space(chars, i) {
        let after_or = out.last().is_some_and(Item::is_or);
        let (word, end) = read_word(chars, start);
        if word.is_bare("NOT") {
            if let Some((items, end)) = read_negated(chars, end, after_or, place) {
                out.extend(items);
                i = end;
                continue;
            }
        }
        match read_group(chars, start, false, after_or, place) {
            Group::Read(items, end) => {
                out.extend(items);
                i = end;
            }
            Group::Unreadable if place.words_only => return None,
            Group::None | Group::Unreadable => {
                out.push(Item::Token(word));
                i = end;
            }
        }
    }
    let only_words = |item: &Item| match item {
        Item::Token(token) => token.prefix.is_none(),
        // Read in the same place, so there are only words in it.
        Item::Group { .. } => true,
    };
    (!place.words_only || out.iter().all(only_words)).then_some(out)
}

/// The position of the first character from `i` on that is not a space.
///
/// Returns `None` when there is none.
fn skip_space(chars: &[char], i: usize) -> Option<usize> {
    (i..chars.len()).find(|&k| !chars[k].is_whitespace())
}

/// Read the term or group that a `NOT` negates.
///
/// Inputs: the query, the position after the `NOT`, whether an `OR` stands
/// before it and the place. Returns the parts, negated (one with a `-` of
/// its own is not), and the position after them, or `None` when no term
/// follows or it is a group that cannot be read.
fn read_negated(chars: &[char], i: usize, after_or: bool, place: Place) -> Option<(Vec<Item>, usize)> {
    let start = skip_space(chars, i)?;
    match read_group(chars, start, true, after_or, place) {
        Group::Read(items, end) => Some((items, end)),
        Group::Unreadable => None,
        Group::None => {
            let (word, end) = read_word(chars, start);
            (!word.is_or()).then(|| (vec![Item::Token(Token { negated: !word.negated, ..word })], end))
        }
    }
}

/// The sign and the operator at the start of a term.
struct Head {
    /// Preceded by `-`.
    negated: bool,
    /// Lower-cased operator before `:`, if any.
    prefix: Option<String>,
    /// Position of the value.
    value_start: usize,
}

/// Read an optional `-` and an optional `prefix:` at `start`, which is not a
/// space.
///
/// Returns them with the position of the value, which is not empty.
fn read_head(chars: &[char], start: usize) -> Head {
    let mut i = start;
    let negated = chars[i] == '-' && i + 1 < chars.len() && !chars[i + 1].is_whitespace();
    if negated {
        i += 1;
    }
    let mut j = i;
    while j < chars.len() && (chars[j].is_alphanumeric() || chars[j] == '_') {
        j += 1;
    }
    let mut prefix = None;
    if j > i && j + 1 < chars.len() && chars[j] == ':' && !chars[j + 1].is_whitespace() {
        prefix = Some(chars[i..j].iter().collect::<String>().to_lowercase());
        i = j + 1;
    }
    Head { negated, prefix, value_start: i }
}

/// Read one token at `start`, which is not a space: up to the closing quote
/// for a quoted value, else up to the next space.
///
/// Returns the token and the position after it.
fn read_word(chars: &[char], start: usize) -> (Token, usize) {
    let Head { negated, prefix, value_start } = read_head(chars, start);
    let quoted = chars[value_start] == '"';
    let (value, end) = if quoted {
        let close = (value_start + 1..chars.len()).find(|&k| chars[k] == '"').unwrap_or(chars.len());
        (&chars[value_start + 1..close], (close + 1).min(chars.len()))
    } else {
        let end = (value_start..chars.len()).find(|&k| chars[k].is_whitespace()).unwrap_or(chars.len());
        (&chars[value_start..end], end)
    };
    (Token { negated, prefix, value: value.iter().collect(), quoted, span: (value_start, end) }, end)
}

/// What stands where a group may be.
enum Group {
    /// No group is written here.
    None,
    /// Something in parentheses that is no group.
    Unreadable,
    /// What the group stands for and the position after it.
    Read(Vec<Item>, usize),
}

/// Read a group in parentheses at `start`, which is not a space.
///
/// A group is `(…)`, or `field:(…)` with a text operator; it is closed by
/// a parenthesis at the end of a word. Others are punctuation, as in any
/// text. Inputs: the query, the position, whether a `NOT` stands before the
/// group, whether an `OR` does and the place. Returns the parts the group
/// stands for.
fn read_group(chars: &[char], start: usize, not: bool, after_or: bool, place: Place) -> Group {
    let head = read_head(chars, start);
    let negated = head.negated != not;
    let is_group = head.prefix.as_deref().is_none_or(|prefix| TextField::from_prefix(prefix).is_some());
    if chars[head.value_start] != '(' || !is_group {
        return Group::None;
    }
    // Everything that makes a group unreadable is looked at before what is
    // inside, or is met there at once: a query of parentheses only must not
    // be read again and again.
    if place.depth == MAX_DEPTH || (place.words_only && head.prefix.is_some()) {
        return Group::Unreadable;
    }
    let Some(close) = closing_parenthesis(chars, head.value_start) else { return Group::Unreadable };
    if !is_whole(&chars[head.value_start + 1..close]) {
        return Group::Unreadable;
    }
    let inside = Place { depth: place.depth + 1, words_only: place.words_only || head.prefix.is_some() };
    let Some(items) = read_sequence(&chars[..close], head.value_start + 1, inside) else { return Group::Unreadable };
    let end = close + 1;
    let before_or = skip_space(chars, end).is_some_and(|next| read_word(chars, next).0.is_or());
    Group::Read(spell_out(items, head.prefix.as_deref(), negated, after_or || before_or), end)
}

/// The parenthesis that closes the one at `open`; one inside quotes is text.
///
/// Returns its position, or `None` when it is missing or does not end the
/// word.
fn closing_parenthesis(chars: &[char], open: usize) -> Option<usize> {
    let mut quoted = false;
    let mut depth = 0usize;
    for (k, &c) in chars.iter().enumerate().skip(open) {
        match (c, quoted) {
            ('"', _) => quoted = !quoted,
            ('(', false) => depth += 1,
            (')', false) if depth > 1 => depth -= 1,
            (')', false) => return chars.get(k + 1).is_none_or(|c| c.is_whitespace()).then_some(k),
            // Any other character, and a parenthesis inside quotes, is part of a word.
            _ => {}
        }
    }
    None
}

/// Whether the inside of a group has something in it and no `OR` without an
/// alternative at either end.
///
/// Input: the text between the parentheses. Returns false for a group that
/// is not finished.
fn is_whole(inside: &[char]) -> bool {
    let is_or = |word: Option<&[char]>| word.is_some_and(|word| word == ['O', 'R']);
    let words = || inside.split(|c| c.is_whitespace()).filter(|word| !word.is_empty());
    words().next().is_some() && !is_or(words().next()) && !is_or(words().next_back())
}

/// Whether a term is looked for in the text, as opposed to a filter.
///
/// Returns true for a word without an operator or behind a text operator.
fn is_text(token: &Token) -> bool {
    token.prefix.as_deref().is_none_or(|prefix| TextField::from_prefix(prefix).is_some())
}

/// The terms of a list of parts, when all are words to be found.
///
/// Returns the terms with every `OR`, or `None` when a filter, an exclusion
/// or a group is among them.
fn positive_words(items: &[Item]) -> Option<Vec<&Token>> {
    items
        .iter()
        .map(|item| match item {
            Item::Token(token) => (is_text(token) && !token.negated).then_some(token),
            Item::Group { .. } => None,
        })
        .collect()
}

/// Whether terms are alternatives only: an `OR` between every two.
///
/// Returns true for a single term as well.
fn are_alternatives(words: &[&Token]) -> bool {
    words.iter().enumerate().all(|(i, t)| t.is_or() == (i % 2 == 1))
}

/// Write a group without its parentheses, where that means the same.
///
/// Inputs: the parts inside, the operator before the group, whether the
/// group is negated and whether an `OR` stands beside it. Alternative words
/// become one term each (`-from:(a OR b)` is `-from:a -from:b`); words that
/// are all required one term with all of them, which can also be negated or
/// be an alternative. Where nothing outside applies to the group as a whole,
/// what is inside stands for itself. Returns the parts, or else the group.
fn spell_out(items: Vec<Item>, prefix: Option<&str>, negated: bool, beside_or: bool) -> Vec<Item> {
    let items: Vec<Item> = match prefix {
        Some(prefix) => items.into_iter().map(|item| item.behind(prefix)).collect(),
        None => items,
    };
    let alone = !negated && !beside_or;
    if let Some(words) = positive_words(&items) {
        if are_alternatives(&words) {
            if !negated {
                return items;
            }
            if words.len() == 1 || !beside_or {
                let excluded = words.into_iter().filter(|t| !t.is_or());
                return excluded.map(|t| Item::Token(Token { negated: true, ..t.clone() })).collect();
            }
            return vec![Item::Group { negated, items }];
        }
        let first = words[0];
        let all_required = words.iter().all(|t| !t.is_or() && !t.quoted && t.prefix == first.prefix);
        if all_required && (!alone || prefix.is_some()) {
            let value = words.iter().map(|t| t.value.as_str()).collect::<Vec<_>>().join(" ");
            let span = (first.span.0, words[words.len() - 1].span.1);
            return vec![Item::Token(Token { negated, value, span, ..first.clone() })];
        }
    }
    // Behind an operator there are no filters, and an `OR` beside an
    // exclusion has always been dropped there.
    let as_before = prefix.is_some() && items.iter().all(|item| matches!(item, Item::Token(_)));
    if alone && (as_before || alternatives_are_words(&items)) {
        items
    } else {
        vec![Item::Group { negated, items }]
    }
}

/// Whether no `OR` in a list of parts would lose its meaning outside
/// parentheses, where it only joins words: beside a filter or an exclusion
/// it is dropped there, unless one of the alternatives is a group.
///
/// Returns true when the parts can stand without parentheses.
fn alternatives_are_words(items: &[Item]) -> bool {
    chains(items.to_vec()).iter().all(|chain| {
        chain.len() == 1
            || chain.iter().any(Item::is_real_group)
            || positive_words(chain).is_some()
    })
}
