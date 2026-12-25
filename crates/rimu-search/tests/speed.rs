//! How long searches take in a large synthetic mailbox. Not run by default:
//!
//! ```sh
//! cargo test --release -p rimu-search --test speed -- --ignored --nocapture
//! ```

use std::sync::Arc;
use std::time::{Duration, Instant};

use rimu_model::{Address, DocSet, IndexDoc};
use rimu_search::{parse_query, GroupSets, SearchIndex, SearchMode, SearchOptions, SortOrder};

/// Messages in the index.
const MESSAGES: u64 = 300_000;
/// Words the bodies are made of.
const VOCABULARY: u64 = 120_000;
/// Words per body.
const BODY_WORDS: usize = 60;

/// The next number of a fixed pseudo-random sequence (SplitMix64); `state`
/// moves on. Returns a number spread over all of `u64`.
fn next(state: &mut u64) -> u64 {
    *state = state.wrapping_add(0x9E37_79B9_7F4A_7C15);
    let mut z = *state;
    z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    z ^ (z >> 31)
}

/// Word number `n` of the vocabulary: two to five syllables of letters.
fn word(n: u64) -> String {
    const SYLLABLES: [&str; 20] = [
        "in", "vo", "re", "ta", "con", "mi", "ler", "pa", "so", "ne", "di", "ka", "tru", "be", "lo", "ma", "sti", "fe",
        "gu", "hy",
    ];
    let mut state = n;
    let count = 2 + next(&mut state) % 4;
    (0..count).map(|_| SYLLABLES[(next(&mut state) % 20) as usize]).collect()
}

/// A body whose words are the more common the lower their number, as in real
/// text.
fn body(state: &mut u64) -> String {
    let mut out = String::new();
    for _ in 0..BODY_WORDS {
        let unit = (next(state) >> 11) as f64 / (1u64 << 53) as f64;
        out.push_str(&word((VOCABULARY as f64).powf(unit) as u64));
        out.push(' ');
    }
    out
}

/// The fastest of five runs of a search, and how many messages it counted.
fn time(index: &SearchIndex, query: &str, sort: SortOrder, offset: usize) -> (Duration, usize) {
    let parsed = parse_query(query);
    let opts = SearchOptions { mode: SearchMode::Lexical, sort, limit: 100, offset, ..SearchOptions::default() };
    (0..5)
        .map(|_| {
            let started = Instant::now();
            let results = index.search_with(&parsed, None, None, &opts).unwrap();
            assert_eq!(results.hits.len(), results.total.saturating_sub(offset).min(100), "{query} at {offset}");
            (started.elapsed(), results.total)
        })
        .min()
        .unwrap()
}

/// Print the time of first and late pages, and of words being typed.
#[test]
#[ignore = "a measurement; builds an index of 300,000 messages"]
fn searches_in_a_large_mailbox() {
    let tmp = tempfile::tempdir().unwrap();
    let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
    let mut state = 1;
    for id in 1..=MESSAGES {
        index
            .add(&IndexDoc {
                doc_id: id,
                account: "me@example.com".into(),
                date: Some(1_500_000_000 + (next(&mut state) % 300_000_000) as i64),
                subject: format!("{} order {}", word(next(&mut state) % 2_000), 10_000_000 + id),
                from: vec![Address {
                    name: Some(word(id % 5_000)),
                    email: Some(format!("u{}@example.com", id % 5_000)),
                }],
                to: Vec::new(),
                cc: Vec::new(),
                bcc: Vec::new(),
                size: id * 7_919 % 10_000,
                body: body(&mut state),
                attachments: Vec::new(),
            })
            .unwrap();
    }
    index.commit().unwrap();

    for (query, sort) in [("", SortOrder::Relevance), ("order", SortOrder::Date), ("order", SortOrder::Relevance)] {
        for offset in [0, 1_900, 20_000, 100_000, 299_900] {
            let (took, total) = time(&index, query, sort, offset);
            println!("{query:>10?} {sort:?} at {offset:>6}: {took:>10.1?} of {total}");
        }
    }
    for query in ["i", "in", "inv", "invo", "invota", "co", "10", "100", "1000", "10000", "from:in", "invota order"] {
        let (took, total) = time(&index, query, SortOrder::Relevance, 0);
        println!("{query:>14}: {took:>10.1?}, {total} found");
    }

    // Every other message, for the filters the store answers.
    let half: Arc<DocSet> = Arc::new((1..=MESSAGES).step_by(2).collect());
    for query in [
        "smaller:5k",
        "larger:5k order",
        "(from:in OR smaller:5k)",
        "(from:in OR is:starred)",
        "order -(is:read is:starred)",
        "(in:work OR from:in) (is:read OR (order larger:5k))",
    ] {
        let parsed = parse_query(query);
        let states = parsed.group_states().into_iter().map(|state| (state.clone(), Arc::clone(&half))).collect();
        let hidden = query.contains("in:work").then(|| Arc::clone(&half));
        let sets = GroupSets { states, hidden };
        let opts = SearchOptions { mode: SearchMode::Lexical, limit: 100, ..SearchOptions::default() };
        let run = || {
            let started = Instant::now();
            let total = index.search_grouped(&parsed, None, &sets, None, &opts).unwrap().total;
            (started.elapsed(), total)
        };
        let (took, total) = (0..5).map(|_| run()).min().unwrap();
        println!("{query:>52}: {took:>10.1?}, {total} found");
    }
}
