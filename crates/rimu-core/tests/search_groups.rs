//! Searches with groups that mix words and filters, and the operators the
//! store answers, from the typed query to the messages found.

use std::collections::BTreeSet;

use rimu_core::{AssumedFlags, Core, DayClock, MoveParent, SortOrder};
use rimu_embed::Embedder;
use rimu_model::DocId;
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole, MessageSummary, SavedSearchSort};

/// An embedder that finds every text equally close to every other, so each
/// message is found by meaning unless a filter keeps it out.
struct AllAlike;

impl Embedder for AllAlike {
    /// Returns the vector size, 1.
    fn dim(&self) -> usize {
        1
    }

    /// Returns the same vector for every passage.
    fn embed_passages(&self, texts: &[String]) -> anyhow::Result<Vec<Vec<f32>>> {
        Ok(texts.iter().map(|_| vec![1.0]).collect())
    }

    /// Returns the vector every passage has.
    fn embed_query(&self, _query: &str) -> anyhow::Result<Vec<f32>> {
        Ok(vec![1.0])
    }

    /// Returns a fixed name.
    fn model_id(&self) -> &str {
        "all-alike"
    }
}

/// The next number of a fixed pseudo-random sequence (SplitMix64) below
/// `limit`; `state` moves on.
fn next(state: &mut u64, limit: u64) -> u64 {
    *state = state.wrapping_add(0x9E37_79B9_7F4A_7C15);
    let mut z = *state;
    z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    (z ^ (z >> 31)) % limit
}

/// Words of the bodies: too short for typos, none the start of another.
const WORDS: [&str; 3] = ["sun", "map", "ink"];

/// What a test message is.
#[derive(Debug, Clone, Copy)]
struct Traits {
    /// Which of [`WORDS`] are in it.
    words: [bool; 3],
    from_anna: bool,
    read: bool,
    starred: bool,
    large: bool,
    in_work: bool,
    in_trash: bool,
}

/// A store with an account, its mailboxes and messages.
struct Fixture {
    _dir: tempfile::TempDir,
    core: Core,
    account: AccountId,
    inbox: MailboxId,
    work: MailboxId,
    trash: MailboxId,
}

impl Fixture {
    /// Open a core with an embedder and an account without mail.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open_with_embedder(dir.path(), Box::new(AllAlike)).unwrap();
        let store = core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let work = store.upsert_listed_mailbox(account, "Old Work/Plans", None, Some('/')).unwrap();
        let trash = store.upsert_mailbox(account, "Trash", Some(MailboxRole::Trash)).unwrap();
        Self { _dir: dir, core, account, inbox, work, trash }
    }

    /// Store a message whose UID is `uid` in each of the mailboxes.
    fn put(&self, mailboxes: &[MailboxId], uid: u32, flags: Flags, head: &str, body: &str) -> DocId {
        let raw = format!("Message-ID: <{uid}@x>\r\nTo: me@example.com\r\n{head}\r\n\r\n{body}\r\n");
        let store = |&mailbox: &MailboxId| {
            let location = Location { mailbox, uid, flags, modseq: None };
            self.core.ingest(&location, raw.as_bytes()).unwrap().doc_id
        };
        mailboxes.iter().map(store).max().unwrap()
    }

    /// Index and embed what was stored.
    fn index(&self) {
        while self.core.index_pending(50).unwrap() > 0 {}
        self.core.embed_pending(None).unwrap();
    }

    /// The messages a query finds, by words only or by meaning too. Asked
    /// about some messages, the search must find the same of them.
    fn found(&self, query: &str, by_meaning: bool) -> BTreeSet<DocId> {
        self.core.set_semantic_active(by_meaning);
        let page = self.core.search(query, 1_000, 0).unwrap();
        assert_eq!(page.total, page.rows.len(), "{query}");
        let found: BTreeSet<DocId> = page.rows.into_iter().map(|row| row.summary.doc_id).collect();
        let highest = self.core.store().all_docs().unwrap().iter().max().unwrap_or(0);
        for step in [1, 3] {
            let asked: Vec<DocId> = (1..=highest + 3).rev().step_by(step).collect();
            let expected: Vec<DocId> = asked.iter().copied().filter(|id| found.contains(id)).collect();
            assert_eq!(self.among(query, &asked), expected, "{query}, by meaning: {by_meaning}");
        }
        found
    }

    /// Which of some messages a query finds, in the order asked.
    fn among(&self, query: &str, ids: &[DocId]) -> Vec<DocId> {
        let found = self.core.search_among(query, SortOrder::Relevance, DayClock::utc_now(), ids, &[]).unwrap();
        found.into_iter().map(|summary| summary.doc_id).collect()
    }
}

/// What a term asks of a message.
type Test = fn(&Traits) -> bool;

/// A query as a tree, to be written down and to be answered without Rimu.
enum Expr {
    /// The term as typed, what it asks of a message, and whether it names a
    /// mailbox.
    Leaf(&'static str, Test, bool),
    Not(Box<Expr>),
    And(Vec<Expr>),
    Or(Vec<Expr>),
}

/// The terms queries are made of.
const LEAVES: [(&str, Test, bool); 12] = [
    ("sun", |t| t.words[0], false),
    ("map", |t| t.words[1], false),
    ("\"ink\"", |t| t.words[2], false),
    ("body:sun", |t| t.words[0], false),
    ("from:anna", |t| t.from_anna, false),
    ("is:read", |t| t.read, false),
    ("is:unread", |t| !t.read, false),
    ("is:starred", |t| t.starred, false),
    ("larger:2k", |t| t.large, false),
    ("in:plans", |t| t.in_work, true),
    ("label:old-work/plans", |t| t.in_work, true),
    ("in:trash", |t| t.in_trash, true),
];

impl Expr {
    /// A random query of at most `depth` levels.
    fn random(state: &mut u64, depth: u32) -> Self {
        let kind = if depth == 0 { 0 } else { next(state, 6) };
        let mut parts = |n: u64| (0..n + 2).map(|_| Expr::random(state, depth - 1)).collect();
        match kind {
            0 | 1 => {
                let (text, test, names) = LEAVES[next(state, LEAVES.len() as u64) as usize];
                Expr::Leaf(text, test, names)
            }
            2 => Expr::Not(Box::new(Expr::random(state, depth - 1))),
            3 => Expr::And(parts(1)),
            4 => Expr::And(parts(0)),
            _ => Expr::Or(parts(0)),
        }
    }

    /// The query as typed, with parentheses around everything joined.
    fn text(&self) -> String {
        let join =
            |parts: &[Expr], by: &str| format!("({})", parts.iter().map(Expr::text).collect::<Vec<_>>().join(by));
        match self {
            Expr::Leaf(text, _, _) => text.to_string(),
            Expr::Not(inner) => match **inner {
                Expr::Not(_) => format!("-({})", inner.text()),
                Expr::Leaf(..) => format!("NOT {}", inner.text()),
                Expr::And(_) | Expr::Or(_) => format!("-{}", inner.text()),
            },
            Expr::And(parts) => join(parts, " "),
            Expr::Or(parts) => join(parts, " OR "),
        }
    }

    /// Answer the query for one message.
    ///
    /// Inputs: the message, whether the opposite is asked, and whether plain
    /// words count as found by meaning. Returns whether it matches, and
    /// whether it does by an alternative that names a mailbox.
    fn matches(&self, t: &Traits, negated: bool, by_meaning: bool) -> (bool, bool) {
        match self {
            Expr::Leaf(text, _, _) if by_meaning && !negated && matches!(*text, "sun" | "map") => (true, false),
            Expr::Leaf(_, test, names) => {
                let holds = test(t) != negated;
                (holds, holds && *names && !negated)
            }
            Expr::Not(inner) => inner.matches(t, !negated, by_meaning),
            Expr::And(parts) | Expr::Or(parts) => {
                let each: Vec<(bool, bool)> = parts.iter().map(|part| part.matches(t, negated, by_meaning)).collect();
                let together = matches!(self, Expr::And(_)) != negated;
                let holds = if together { each.iter().all(|m| m.0) } else { each.iter().any(|m| m.0) };
                (holds, holds && each.iter().any(|m| m.1))
            }
        }
    }

    /// Whether a word must occur somewhere in it, given whether the opposite
    /// is asked.
    fn has_text(&self, negated: bool) -> bool {
        match self {
            Expr::Leaf(text, _, _) => !negated && matches!(*text, "sun" | "map" | "\"ink\"" | "body:sun" | "from:anna"),
            Expr::Not(inner) => inner.has_text(!negated),
            Expr::And(parts) | Expr::Or(parts) => parts.iter().any(|part| part.has_text(negated)),
        }
    }
}

/// Hundreds of random queries find exactly the messages they describe, by
/// words and by meaning, with Trash hidden where no alternative asks for a
/// mailbox.
#[test]
fn random_groups_mean_what_they_say() {
    let f = Fixture::new();
    let mut state = 7;
    let mut mail: Vec<(DocId, Traits)> = Vec::new();
    for uid in 1..=120 {
        let mut coin = || next(&mut state, 2) == 0;
        let t = Traits {
            words: [coin(), coin(), coin()],
            from_anna: coin(),
            read: coin(),
            starred: coin(),
            large: coin(),
            in_work: coin(),
            in_trash: coin() && coin(),
        };
        let mut mailboxes = vec![];
        mailboxes.extend(t.in_work.then_some(f.work));
        mailboxes.extend(t.in_trash.then_some(f.trash));
        if mailboxes.is_empty() {
            mailboxes.push(f.inbox);
        }
        let mut flags = Flags::default();
        flags = if t.read { flags.with(Flags::SEEN) } else { flags };
        flags = if t.starred { flags.with(Flags::FLAGGED) } else { flags };
        let words: Vec<&str> = WORDS.iter().zip(t.words).filter(|(_, there)| *there).map(|(word, _)| *word).collect();
        let padding = if t.large { "X-Padding: ".to_string() + &"x ".repeat(1_500) } else { "X-Padding: none".into() };
        let from = if t.from_anna { "anna@x.org" } else { "tom@x.org" };
        let head = format!("From: {from}\r\n{padding}\r\nSubject: note {uid}");
        mail.push((f.put(&mailboxes, uid, flags, &head, &words.join(" and ")), t));
    }
    f.index();

    let mut found_some = 0;
    for _ in 0..400 {
        let query = Expr::random(&mut state, 3);
        // Parentheses around it all, as `OR` outside them joins words only.
        let text = format!("({})", query.text());
        for by_meaning in [false, true] {
            let meaning_counts = by_meaning && query.has_text(false);
            let expected: BTreeSet<DocId> = mail
                .iter()
                .filter(|(_, t)| {
                    let (holds, by_mailbox) = query.matches(t, false, meaning_counts);
                    holds && (by_mailbox || !t.in_trash)
                })
                .map(|(doc, _)| *doc)
                .collect();
            assert_eq!(f.found(&text, by_meaning), expected, "{text}, by meaning: {by_meaning}");
            found_some += usize::from(!expected.is_empty() && expected.len() < mail.len());
        }
    }
    assert!(found_some > 400, "the queries tell messages apart: {found_some}");
}

/// An alternative that names Trash shows Trash for itself only.
#[test]
fn trash_is_shown_by_the_alternative_that_asks_for_it() {
    let f = Fixture::new();
    let anna = f.put(&[f.inbox], 1, Flags::default(), "From: anna@x.org", "one");
    let annas_trash = f.put(&[f.trash], 2, Flags::default(), "From: anna@x.org", "two");
    let toms_trash = f.put(&[f.trash], 3, Flags::SEEN, "From: tom@x.org", "three");
    f.index();
    for by_meaning in [false, true] {
        let cases: [(&str, &[DocId]); 6] = [
            ("from:anna", &[anna]),
            ("(from:anna OR is:read)", &[anna]),
            ("(from:anna OR (in:trash is:read))", &[anna, toms_trash]),
            ("(in:trash OR from:anna)", &[anna, annas_trash, toms_trash]),
            ("in:all (from:anna OR is:read)", &[anna, annas_trash, toms_trash]),
            ("(from:anna OR (in:all from:tom))", &[anna, toms_trash]),
        ];
        for (query, expected) in cases {
            assert_eq!(f.found(query, by_meaning), expected.iter().copied().collect(), "{query} {by_meaning}");
        }
    }
}

/// `label:` takes a whole name, `in:` a piece of one.
#[test]
fn labels_are_found_by_their_name() {
    let f = Fixture::new();
    let plans = f.put(&[f.work], 1, Flags::default(), "From: anna@x.org", "one");
    let inbox = f.put(&[f.inbox], 2, Flags::default(), "From: anna@x.org", "two");
    f.index();
    let cases: [(&str, &[DocId]); 9] = [
        ("label:old-work/plans", &[plans]),
        ("label:\"Old Work/Plans\"", &[plans]),
        ("label:old-work-plans", &[plans]),
        ("label:Plans", &[plans]),
        ("in:plan", &[plans]),
        ("label:plan", &[]),
        ("label:inbox", &[inbox]),
        ("-label:plans", &[inbox]),
        ("(label:plans OR label:inbox)", &[plans, inbox]),
    ];
    for (query, expected) in cases {
        assert_eq!(f.found(query, false), expected.iter().copied().collect(), "{query}");
    }
}

/// Sizes, hidden recipients, and the states of a message.
#[test]
fn sizes_recipients_and_states() {
    let f = Fixture::new();
    let large = f.put(&[f.inbox], 1, Flags::default(), "From: a@x.org", &"many words here. ".repeat(500));
    let hidden = f.put(&[f.inbox], 2, Flags::ANSWERED, "From: a@x.org\r\nBcc: Zoe <zoe@y.org>", "two");
    let snoozed = f.put(&[f.inbox], 3, Flags::FORWARDED, "From: a@x.org", "three");
    f.index();
    let thread = f.core.store().summaries(&[snoozed]).unwrap()[0].thread;
    assert!(f.core.store().snooze_thread(thread, i64::MAX).unwrap());
    let cases: [(&str, &[DocId]); 14] = [
        ("larger:5k", &[large]),
        ("size:5k", &[large]),
        ("smaller:5k", &[hidden, snoozed]),
        ("-larger:5k", &[hidden, snoozed]),
        ("bcc:zoe", &[hidden]),
        ("zoe", &[]),
        ("to:zoe", &[]),
        ("-bcc:zoe", &[large, snoozed]),
        ("is:answered", &[hidden]),
        ("is:replied", &[hidden]),
        ("is:forwarded", &[snoozed]),
        ("in:snoozed", &[snoozed]),
        ("-is:snoozed", &[large, hidden]),
        ("(is:snoozed OR (is:answered bcc:zoe))", &[hidden, snoozed]),
    ];
    for (query, expected) in cases {
        assert_eq!(f.found(query, false), expected.iter().copied().collect(), "{query}");
    }
}

/// `has:attachment` finds the messages whose rows show a paperclip: a file
/// the text does not show, not the logo in a newsletter.
#[test]
fn has_attachment_agrees_with_the_rows() {
    let f = Fixture::new();
    let page = "Content-Type: text/html\r\n\r\n<p>note</p><img src=\"cid:logo\">";
    let logo = "Content-Type: image/png; name=logo.png\r\nContent-Disposition: inline; filename=logo.png\r\n\
                Content-ID: <logo>\r\n\r\npng";
    let list = "Content-Type: text/csv; name=list.csv\r\nContent-Disposition: attachment; filename=list.csv\r\n\r\na,b";
    let put = |mailbox: MailboxId, uid: u32, subject: &str, parts: &[&str]| {
        let head = format!(
            "From: a@x.org\r\nSubject: {subject}\r\nMIME-Version: 1.0\r\nContent-Type: multipart/related; boundary=b"
        );
        let body: String = parts.iter().map(|part| format!("--b\r\n{part}\r\n")).collect();
        f.put(&[mailbox], uid, Flags::default(), &head, &format!("{body}--b--"))
    };
    let plain = put(f.inbox, 1, "note", &[page]);
    let shown = put(f.inbox, 2, "note", &[page, logo]);
    let file = put(f.inbox, 3, "note", &[page, list]);
    let both = put(f.inbox, 4, "other", &[page, logo, list]);
    let trashed = put(f.trash, 5, "note", &[page, list]);
    f.index();
    for doc in [plain, shown, file, both, trashed] {
        let paperclip = f.core.store().summaries(&[doc]).unwrap()[0].has_attachments;
        assert_eq!(paperclip, [file, both, trashed].contains(&doc), "{doc}");
    }
    let cases: [(&str, &[DocId]); 9] = [
        ("has:attachment", &[file, both]),
        ("-has:attachment", &[plain, shown]),
        ("in:all has:attachment", &[file, both, trashed]),
        ("has:attachment subject:note", &[file]),
        ("subject:note -has:attachment", &[plain, shown]),
        ("(has:attachment OR in:trash)", &[file, both, trashed]),
        ("(subject:other OR -has:attachment)", &[plain, shown, both]),
        ("-(has:attachment subject:other)", &[plain, shown, file]),
        ("filename:logo.png", &[shown, both]),
    ];
    for (query, expected) in cases {
        for by_meaning in [false, true] {
            assert_eq!(f.found(query, by_meaning), expected.iter().copied().collect(), "{query} {by_meaning}");
        }
    }
}

/// By date, a search lists what matches by meaning alone only when nothing
/// matches by word, and says the same when it is asked about messages.
#[test]
fn a_date_order_does_not_mix_in_what_only_means_the_same() {
    let f = Fixture::new();
    let report = f.put(&[f.inbox], 1, Flags::default(), "From: a@x.org\r\nSubject: Report", "numbers");
    let budget = f.put(&[f.inbox], 2, Flags::default(), "From: a@x.org\r\nSubject: Budget", "June");
    f.index();
    f.core.set_semantic_active(true);
    let clock = DayClock::utc_now();
    let cases: [(&str, SortOrder, &[DocId]); 5] = [
        ("budget", SortOrder::Relevance, &[report, budget]),
        ("budget", SortOrder::Date, &[budget]),
        ("budget", SortOrder::DateAscending, &[budget]),
        ("elsewhere", SortOrder::Date, &[report, budget]),
        ("budget in:trash", SortOrder::Date, &[]),
    ];
    for (query, sort, expected) in cases {
        let page = f.core.search_sorted(query, sort, clock, 10, 0).unwrap();
        let listed: BTreeSet<DocId> = page.rows.iter().map(|row| row.summary.doc_id).collect();
        assert_eq!((listed, page.total), (expected.iter().copied().collect(), expected.len()), "{query} {sort:?}");
        let among = f.core.search_among(query, sort, clock, &[report, budget], &[]).unwrap();
        assert_eq!(among.iter().map(|row| row.doc_id).collect::<Vec<_>>(), expected, "{query} {sort:?}");
    }
}

/// Words in a group are corrected and highlighted like any other.
#[test]
fn words_in_groups_are_corrected_and_highlighted() {
    let f = Fixture::new();
    f.put(&[f.inbox], 1, Flags::SEEN, "From: a@x.org\r\nSubject: Invoice", "The invoice for June.");
    f.index();
    let page = f.core.search("(invoise OR is:starred) june", 10, 0).unwrap();
    assert_eq!(page.rows.len(), 1);
    let corrected: Vec<(&str, &str)> = page.corrections.iter().map(|c| (c.typed.as_str(), c.used.as_str())).collect();
    assert_eq!(corrected, [("invoise", "invoice")]);
    let marked: Vec<&str> = page.rows[0].snippet.iter().filter(|part| part.hl).map(|part| part.text.as_str()).collect();
    assert_eq!(marked, ["invoice", "June"]);
    let page = f.core.search("(-invoice OR is:read)", 10, 0).unwrap();
    assert!(!page.rows[0].snippet.iter().any(|part| part.hl), "an excluded word is not marked");
}

/// Saved searches follow a renamed folder in `in:` and `label:`, also
/// inside groups.
#[test]
fn saved_searches_follow_a_renamed_folder() {
    let f = Fixture::new();
    let store = f.core.store();
    let query = "(in:\"Old Work/Plans\" OR label:old-work/plans) sun";
    store.save_search("Plans", query, SavedSearchSort::Relevance).unwrap();
    let plan = f.core.plan_rename(f.account, f.work, "Ideas").unwrap();
    assert_eq!(f.core.record_rename(&plan).unwrap().saved_searches, 1);
    let renamed = "(in:\"Old Work/Ideas\" OR label:\"Old Work/Ideas\") sun";
    assert_eq!(store.saved_searches().unwrap()[0].query, renamed);
}

/// Saved searches follow a folder moved into another one and back to the
/// top level, in `in:`, `folder:` and `label:`, also inside groups and for
/// the folders below it.
#[test]
fn saved_searches_follow_a_moved_folder() {
    let f = Fixture::new();
    let store = f.core.store();
    let june = store.upsert_listed_mailbox(f.account, "Old Work/Plans/June", None, Some('/')).unwrap();
    let year = store.upsert_listed_mailbox(f.account, "2026", None, Some('/')).unwrap();
    let doc = f.put(&[june], 1, Flags::default(), "From: a@x.org", "sun");
    f.index();
    let queries = |place: &str| {
        [
            format!("(in:\"{place}Plans\" OR -(folder:\"{place}Plans/June\" sun)) map"),
            format!("(label:\"{place}Plans/June\" OR is:starred) sun"),
            format!("folder:\"{place}Plans/June\""),
        ]
    };
    for query in queries("Old Work/").iter().chain(&["in:trash".to_string(), "label:\"Old Work\"".to_string()]) {
        store.save_search(query, query, SavedSearchSort::Relevance).unwrap();
    }
    let saved = || -> Vec<String> { store.saved_searches().unwrap().into_iter().map(|s| s.query).collect() };
    for (parent, place) in [(MoveParent::Mailbox(year), "2026/"), (MoveParent::TopLevel, "")] {
        let plan = f.core.plan_move(f.account, f.work, &parent).unwrap();
        assert_eq!(f.core.record_rename(&plan).unwrap().saved_searches, 3, "{place}");
        assert_eq!(store.mailbox(june).unwrap().name, format!("{place}Plans/June"));
        assert_eq!(saved()[..3], queries(place));
        assert_eq!(saved()[3..], ["in:trash", "label:\"Old Work\""], "others stay");
        for query in &saved()[1..3] {
            assert_eq!(f.found(query, false), BTreeSet::from([doc]), "{query}");
        }
    }
}

/// A search asked about some messages names those it finds, for each kind of
/// term, and nothing for messages that do not exist or without any.
#[test]
fn a_search_is_asked_about_some_messages() {
    let f = Fixture::new();
    let budget = f.put(&[f.inbox], 1, Flags::SEEN, "From: a@x.org\r\nSubject: Budget", "The invoices for June.");
    let starred = f.put(&[f.work], 2, Flags::FLAGGED, "From: b@x.org\r\nSubject: Lunch", "Pizza, with an invoice.");
    let trashed = f.put(&[f.trash], 3, Flags::default(), "From: c@x.org\r\nSubject: Budget", "An old one.");
    f.index();
    let all = [trashed, starred, budget];
    let cases: [(&str, &[DocId]); 14] = [
        ("budget", &[budget]),
        ("budget in:all", &[trashed, budget]),
        ("in:trash", &[trashed]),
        ("-budget", &[starred]),
        ("-lunch", &[budget]),
        ("is:unread", &[starred]),
        ("in:inbox", &[budget]),
        ("in:inbox lunch", &[]),
        ("(budget OR is:starred)", &[starred, budget]),
        ("(budget OR in:trash)", &[trashed, budget]),
        ("invoise", &[starred, budget]),
        ("invoi", &[starred, budget]),
        ("\"invoices for june\"", &[budget]),
        ("", &[starred, budget]),
    ];
    for by_meaning in [false, true] {
        for (query, expected) in cases {
            let found = f.found(query, by_meaning);
            if !by_meaning {
                assert_eq!(f.among(query, &all), expected, "{query}");
            }
            for id in all {
                assert_eq!(f.among(query, &[id]).len(), usize::from(found.contains(&id)), "{query} {id}");
            }
            assert!(f.among(query, &[]).is_empty(), "{query}");
            assert!(f.among(query, &[0, 9_999, DocId::MAX]).is_empty(), "{query}");
        }
    }
}

/// A search asked about messages with other flags than they have finds what
/// it finds once they have them, and gives their real flags.
#[test]
fn a_search_is_asked_about_messages_with_other_flags() {
    let f = Fixture::new();
    let budget = |mailbox, uid| f.put(&[mailbox], uid, Flags::default(), "From: a@x.org\r\nSubject: Budget", "June");
    let (kept, trashed) = (budget(f.work, 1), budget(f.trash, 2));
    f.index();
    let queries = [
        "budget",
        "is:unread",
        "-is:unread",
        "is:read",
        "-is:read budget",
        "is:starred",
        "-is:starred",
        "budget (is:starred OR is:unread)",
        "(lunch OR -is:read)",
        "(is:read is:starred)",
        "-(is:read is:starred)",
        "is:unread in:plans",
        "in:trash is:starred",
        "in:all is:read",
    ];
    let states: [Flags; 4] = [Flags::default(), Flags::SEEN, Flags::FLAGGED, Flags(Flags::SEEN.0 | Flags::FLAGGED.0)];
    let set = |flags: Flags| {
        f.core.store().set_flags(f.work, 1, flags, None).unwrap();
        f.core.store().set_flags(f.trash, 2, flags, None).unwrap();
    };
    let has = |flags: Flags, flag: Flags| flags.0 & flag.0 == flag.0;
    let ask = |query: &str, assumed: &[AssumedFlags]| {
        f.core.search_among(query, SortOrder::Relevance, DayClock::utc_now(), &[kept, trashed], assumed).unwrap()
    };
    let ids = |rows: Vec<MessageSummary>| rows.into_iter().map(|row| row.doc_id).collect::<Vec<DocId>>();
    for by_meaning in [false, true] {
        f.core.set_semantic_active(by_meaning);
        for query in queries {
            for to in states {
                set(to);
                let expected = ids(ask(query, &[]));
                for from in states {
                    set(from);
                    let (read, starred) = (has(to, Flags::SEEN), has(to, Flags::FLAGGED));
                    // A flag that is the same may be left out.
                    let read = (read != has(from, Flags::SEEN)).then_some(read);
                    let starred = (starred != has(from, Flags::FLAGGED)).then_some(starred);
                    let found = ask(query, &[kept, trashed].map(|doc| AssumedFlags { doc, read, starred }));
                    assert!(found.iter().all(|row| row.flags == from), "{query}");
                    assert_eq!(ids(found), expected, "{query}, {from:?} as {to:?}, by meaning: {by_meaning}");
                }
            }
        }
    }
    // What is said of one message, or of none there is, changes no other.
    set(Flags::default());
    let read = |doc| AssumedFlags { doc, read: Some(true), starred: None };
    assert_eq!(ids(ask("in:all is:read", &[read(trashed)])), [trashed]);
    assert_eq!(ids(ask("in:all is:unread", &[read(trashed)])), [kept]);
    assert!(ask("in:all is:read", &[read(0), read(9_999), read(DocId::MAX)]).is_empty());
}

/// A label written Gmail's way (`old-work/plans`) follows a move.
#[test]
fn a_label_in_gmails_spelling_follows_a_moved_folder() {
    let f = Fixture::new();
    let store = f.core.store();
    store
        .save_search("Plans", "(label:old-work/plans OR -label:old-work/plans/june)", SavedSearchSort::Relevance)
        .unwrap();
    let plan = f.core.plan_move(f.account, f.work, &MoveParent::TopLevel).unwrap();
    assert_eq!(f.core.record_rename(&plan).unwrap().saved_searches, 1);
    assert_eq!(store.saved_searches().unwrap()[0].query, "(label:Plans OR -label:Plans/june)");
}
