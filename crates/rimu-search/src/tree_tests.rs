//! How groups are read.

use super::Node;
use crate::query::{parse_query, StateFilter};

/// A tree on one line: `&` and `|` with parentheses, `-` for what is
/// excluded.
fn line(node: &Node) -> String {
    let join = |parts: &[Node], sign: &str| {
        format!("({})", parts.iter().map(line).collect::<Vec<_>>().join(sign))
    };
    let sign = |negated: bool| if negated { "-" } else { "" };
    match node {
        Node::All(parts) => join(parts, " & "),
        Node::Any(parts) => join(parts, " | "),
        Node::Text { term, excluded } => format!("{}{:?}:{}", sign(*excluded), term.field, term.text),
        Node::Filter(filters) => match (filters.has_attachment, filters.accounts.is_empty()) {
            (Some(has), true) => format!("{}attachment", sign(!has)),
            (None, false) => format!("account:{}", filters.accounts.join("|")),
            (Some(_), false) | (None, true) => format!("{filters:?}"),
        },
        Node::State(StateFilter::InMailbox { mailbox, negated }) => format!("{}in:{mailbox}", sign(*negated)),
        Node::State(StateFilter::Label { label, negated }) => format!("{}label:{label}", sign(*negated)),
        Node::State(StateFilter::Is { flag, negated }) => format!("{}is:{}", sign(*negated), flag.as_str()),
        Node::State(StateFilter::AllMailboxes) => "in:all".into(),
    }
}

/// The groups of a query, each on one line.
fn groups(query: &str) -> Vec<String> {
    parse_query(query).groups.iter().map(line).collect()
}

/// Alternatives with filters among them stay a group; what stands beside it
/// goes where it always went.
#[test]
fn alternatives_with_filters_make_a_tree() {
    assert_eq!(groups("(from:anna OR is:starred) budget"), ["(From:anna | is:starred)"]);
    assert_eq!(groups("(in:work OR label:home OR has:attachment)"), ["(in:work | label:home | attachment)"]);
    assert_eq!(groups("(a OR (b is:read))"), ["(Any:a | (Any:b & is:read))"]);
    assert_eq!(groups("a OR (b is:read)"), ["(Any:a | (Any:b & is:read))"]);
    assert_eq!(groups("(a \"b c\") OR d"), ["((Any:a & Any:b c) | Any:d)"]);
    assert_eq!(groups("(is:read OR is:starred) (in:a OR in:b)").len(), 2);
    let q = parse_query("(from:anna OR from:tom) has:attachment -(is:read label:work)");
    assert_eq!((q.must.len(), q.filters.has_attachment, q.state_filters.len()), (1, Some(true), 0));
    assert_eq!(q.groups.iter().map(line).collect::<Vec<_>>(), ["(-is:read | -label:work)"]);
}

/// An excluded group excludes what holds together, down to its terms.
#[test]
fn exclusions_reach_the_terms() {
    assert_eq!(groups("NOT (in:spam x)"), ["(-in:spam | -Any:x)"]);
    assert_eq!(groups("NOT (a b OR c)"), ["(-Any:a | (-Any:b & -Any:c))"]);
    assert_eq!(groups("-(a -is:read)"), ["(-Any:a | is:read)"]);
    assert_eq!(groups("(a OR -(b OR c))"), ["(Any:a | (-Any:b & -Any:c))"]);
    assert_eq!(groups("(a OR -(b c))"), ["(Any:a | -Any:b c)"]);
    assert_eq!(groups("-((a is:read) OR (b is:starred))"), [
        "(-Any:a | -is:read)",
        "(-Any:b | -is:starred)"
    ]);
    assert_eq!(groups("x -(in:all y)"), ["(-in:all | -Any:y)"]);
}

/// An operator goes to every word of the groups inside.
#[test]
fn an_operator_reaches_inner_groups() {
    assert_eq!(groups("x OR from:(a \"b\")"), ["(Any:x | (From:a & From:b))"]);
    assert_eq!(groups("-from:(a (b OR c))"), ["(-From:a | (-From:b & -From:c))"]);
    assert_eq!(groups("from:(a OR -(b OR c))"), ["(From:a | (-From:b & -From:c))"]);
}

/// Filters that hold together act as one: any of the accounts named.
#[test]
fn filters_beside_each_other_are_one() {
    assert_eq!(groups("x OR (account:a account:b)"), ["(Any:x | account:a|b)"]);
}

/// The word being typed is the last one to be found, in a group or not.
#[test]
fn the_last_word_is_known() {
    let last = |query: &str| {
        let q = parse_query(query);
        let in_group = q.groups.last().map(|g| g.positive_terms(q.ends_in_group)).unwrap_or_default();
        in_group.into_iter().filter(|(_, last)| *last).map(|(t, _)| t.text.clone()).collect::<Vec<_>>()
    };
    assert_eq!(last("x (a OR (b c is:read))"), ["a", "c"]);
    assert!(last("(a OR is:read) x").is_empty());
    assert!(last("x (is:read OR is:starred)").is_empty());
    assert_eq!(parse_query("x (a OR is:read)").free_text(), "x a");
    assert_eq!(parse_query("(a OR is:read) -(b is:read)").free_text(), "a");
}

/// Deep and broken parentheses are read in time, whatever they mean.
#[test]
fn many_parentheses_are_read_quickly() {
    let started = std::time::Instant::now();
    for (open, inside, close) in [
        ("(", "a", ")"),
        ("( ", "a", " OR )"),
        ("from:( ", "to:a", " )"),
        ("from:(( ", "to:a", " ))"),
        ("-(x OR ", "is:read", ")"),
        ("NOT ( ", "", ""),
        ("(\"", "a", ""),
    ] {
        for depth in [5, 19, 21, 300] {
            parse_query(&format!("{}{inside}{}", open.repeat(depth), close.repeat(depth)));
        }
    }
    assert!(started.elapsed().as_secs() < 5, "{:?}", started.elapsed());
}
