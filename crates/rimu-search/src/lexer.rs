//! Splitting the query string into tokens.
//!
//! `NOT` and groups in parentheses are resolved here, into the same tokens as
//! the longer spelling: `NOT from:anna` reads as `-from:anna`, and
//! `from:(anna OR bob)` as `from:anna OR from:bob`. What cannot be spelled
//! out that way is not a group, and its words are read one by one.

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
    /// characters. For a token from a group, the whole group.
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

/// Split the query into tokens, honoring double quotes (also after `field:`),
/// a leading `-` or a `NOT` before a term for negation, and groups in
/// parentheses after a text operator or a negation.
///
/// `NOT` at the end, before `OR` or before a group that cannot be read is a
/// word like any other. Returns the tokens in order.
pub(crate) fn tokenize(input: &str) -> Vec<Token> {
    let chars: Vec<char> = input.chars().collect();
    let mut i = 0;
    let mut out: Vec<Token> = Vec::new();
    while let Some(start) = skip_space(&chars, i) {
        let after_or = out.last().is_some_and(Token::is_or);
        let (word, end) = read_word(&chars, start);
        if word.is_bare("NOT") {
            if let Some((tokens, end)) = read_negated(&chars, end, after_or) {
                out.extend(tokens);
                i = end;
                continue;
            }
        }
        match read_group(&chars, start, false, after_or) {
            Group::Read(tokens, end) => {
                out.extend(tokens);
                i = end;
            }
            Group::None | Group::Unreadable => {
                out.push(word);
                i = end;
            }
        }
    }
    out
}

/// The position of the first character from `i` on that is not a space.
///
/// Returns `None` when there is none.
fn skip_space(chars: &[char], i: usize) -> Option<usize> {
    (i..chars.len()).find(|&k| !chars[k].is_whitespace())
}

/// Read the term that a `NOT` negates.
///
/// Inputs: the query, the position after the `NOT` and whether an `OR`
/// stands before it. Returns the term's tokens, negated (one with a `-` of
/// its own is not), and the position after them, or `None` when no term
/// follows or it is a group that cannot be read.
fn read_negated(chars: &[char], i: usize, after_or: bool) -> Option<(Vec<Token>, usize)> {
    let start = skip_space(chars, i)?;
    match read_group(chars, start, true, after_or) {
        Group::Read(tokens, end) => Some((tokens, end)),
        Group::Unreadable => None,
        Group::None => {
            let (word, end) = read_word(chars, start);
            (!word.is_or()).then(|| (vec![Token { negated: !word.negated, ..word }], end))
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
    /// Something in parentheses that is no group the query can express.
    Unreadable,
    /// The group's tokens and the position after it.
    Read(Vec<Token>, usize),
}

/// Read a group in parentheses at `start`, which is not a space.
///
/// A group is `field:(…)` with a text operator, or `(…)` when it is negated;
/// other parentheses are punctuation, as in any text. Inputs: the query, the
/// position, whether a `NOT` stands before the group and whether an `OR`
/// does. Returns the tokens the group stands for.
fn read_group(chars: &[char], start: usize, not: bool, after_or: bool) -> Group {
    let head = read_head(chars, start);
    let negated = head.negated != not;
    let is_group = match &head.prefix {
        Some(prefix) => TextField::from_prefix(prefix).is_some(),
        None => negated,
    };
    if chars[head.value_start] != '(' || !is_group {
        return Group::None;
    }
    let Some(close) = closing_parenthesis(chars, head.value_start) else { return Group::Unreadable };
    let end = close + 1;
    let before_or = skip_space(chars, end).is_some_and(|next| read_word(chars, next).0.is_or());
    let inner: String = chars[head.value_start + 1..close].iter().collect();
    match spell_out(tokenize(&inner), head.prefix, negated, after_or || before_or) {
        Some(tokens) => {
            Group::Read(tokens.into_iter().map(|t| Token { span: (head.value_start, end), ..t }).collect(), end)
        }
        None => Group::Unreadable,
    }
}

/// The parenthesis that closes the one at `open`; one inside quotes is text.
///
/// Returns its position, or `None` when it is missing, does not end the word
/// or has another group inside.
fn closing_parenthesis(chars: &[char], open: usize) -> Option<usize> {
    let mut quoted = false;
    for k in open + 1..chars.len() {
        match (chars[k], quoted) {
            ('"', _) => quoted = !quoted,
            ('(', false) => return None,
            (')', false) => return chars.get(k + 1).is_none_or(|c| c.is_whitespace()).then_some(k),
            // Any other character, and a parenthesis inside quotes, is part of a word.
            _ => {}
        }
    }
    None
}

/// Write a group as tokens without parentheses.
///
/// Inputs: the tokens inside, the operator before the group, whether the
/// group is negated and whether an `OR` stands beside it. Alternatives become
/// one token each (`-from:(a OR b)` is `-from:a -from:b`), words that are all
/// required one token with all of them, which can also be negated or be an
/// alternative; any other mix is taken over as it is where nothing outside
/// applies to it as a whole. Returns `None` when the group cannot be written
/// out: it is empty, starts or ends with `OR`, has operators inside that a
/// text group cannot have, or is a mix that is negated or beside an `OR`.
fn spell_out(inner: Vec<Token>, prefix: Option<String>, negated: bool, beside_or: bool) -> Option<Vec<Token>> {
    if inner.first().is_none_or(Token::is_or) || inner.last().is_none_or(Token::is_or) {
        return None;
    }
    let is_text = |inside: &Option<String>| match inside {
        Some(inside) => prefix.is_none() && TextField::from_prefix(inside).is_some(),
        None => true,
    };
    if !inner.iter().all(|t| is_text(&t.prefix)) {
        return None;
    }
    let mut tokens: Vec<Token> = inner
        .into_iter()
        .map(|t| if t.is_or() { t } else { Token { prefix: t.prefix.or_else(|| prefix.clone()), ..t } })
        .collect();

    let none_negated = tokens.iter().all(|t| !t.negated);
    let alternatives = none_negated && tokens.iter().enumerate().all(|(i, t)| t.is_or() == (i % 2 == 1));
    let words = none_negated && tokens.iter().all(|t| !t.is_or() && !t.quoted && t.prefix == tokens[0].prefix);
    if alternatives {
        if negated {
            tokens.retain(|t| !t.is_or());
            tokens.iter_mut().for_each(|t| t.negated = true);
        }
        Some(tokens)
    } else if words {
        let value = tokens.iter().map(|t| t.value.as_str()).collect::<Vec<_>>().join(" ");
        Some(vec![Token { negated, value, ..tokens.swap_remove(0) }])
    } else {
        (!negated && !beside_or).then_some(tokens)
    }
}
