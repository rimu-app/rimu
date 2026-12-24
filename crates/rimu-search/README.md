# rimu-search

Keyword index, query language and hybrid (keyword + semantic) search for Rimu.
Tantivy 0.27 schema, query parser, fuzzy/prefix/stem term expansion, `DisjunctionMax` scoring, snippets, and RRF
(k = 60) fusion with the `rimu-embed` vector store.

Differences from `ts-index`:

- One Tantivy document per message (`IndexDoc`), keyed by its `DocId` and never
  rewritten. Re-adding a `doc_id` replaces the document. No folders, offsets,
  Message-IDs or query-time de-duplication; no mbox scanning.
- Mutable state is not in the index. `in:`/`folder:`, `label:` and `is:` are
  parsed into `ParsedQuery::state_filters`; the store resolves them into a
  `DocSet` allow-list that `search` applies to both keyword and semantic
  hits. Those inside a group that keeps its parentheses are in
  `ParsedQuery::group_states()` and need a set each (`search_grouped`).

## API

```rust
use rimu_search::{parse_query, SearchIndex, SearchOptions, StateFilter};

let index = SearchIndex::open(dir)?;          // is_fresh(): re-add everything
index.add(&doc)?;                             // replaces an existing doc_id
index.delete(doc_id)?;
index.commit()?;                              // durable + visible to searches
index.contains(doc_id)?; index.len();

let q = parse_query("from:anna invoice in:inbox -is:read");
// q.state_filters == [InMailbox { "inbox", false }, Is { Read, negated: true }]
let allow: Option<DocSet> = store.resolve(&q.state_filters); // caller's job
let res = index.search(&q, allow.as_ref(), Some((&embedder, &vectors)), 50, 0)?;
for hit in res.hits { hit.doc_id; hit.score; hit.snippet; /* Vec<Fragment> */ }
// The terms searched, per place they are highlighted in, and a matcher for them.
let words = res.highlight.terms(HighlightScope::Subject);
let pieces = res.highlight.highlighter(HighlightScope::Subject).mark("Invoices for November");

// Mode (Hybrid / Lexical / Semantic) and sort (Relevance / Date):
index.search_with(&q, allow.as_ref(), None, &SearchOptions::default())?;

// Groups with state filters in them: a set for each, and what to hide where none names a mailbox.
let q = parse_query("budget (is:starred OR from:anna)");
let groups = GroupSets { states /* HashMap<StateFilter, Arc<DocSet>> */, hidden: None };
index.search_grouped(&q, allow.as_ref(), &groups, None, &SearchOptions::default())?;

// Background embedding, newest first, interruptible (holds the store for the whole pass):
rimu_search::embed_missing(&index, &embedder, &mut vectors, &progress, &cancel, deadline)?;
// Or a few messages at a time beside searches: the store (a Mutex) is locked only briefly,
// the step stops when `search_waiting()` says so, and the vectors are flushed before it returns.
let step = rimu_search::embed_step(&index, &embedder, &vectors, 16, &search_waiting)?;
```

A query without text returns matching (or all allowed) messages newest first,
so a state-filter-only query such as `in:inbox is:unread` lists the allowed
messages by date. An empty allow-list gives no results; `None` means no
restriction.

## Query syntax

| Syntax | Meaning | Runs in |
|--------|---------|---------|
| `invoice anna` | All words, any field. 4+ chars tolerate one typo, 8+ two; words with a digit, e-mail addresses and domains none. Last word also matches as a prefix (2+ chars), whatever the number of completions. English stemming; other words match as written, by prefix and with typos. Chinese, Japanese, Korean, Thai, Lao, Khmer and Burmese words match inside longer text, as written; Russian ё is е. | Tantivy |
| `"exact phrase"`, `a OR b`, `-word`, `-from:x` | Phrase, alternatives, exclusion. `NOT x` is `-x`. | Tantivy |
| `from:(a OR b)`, `subject:(a b)`, `-from:(a OR b)`, `NOT (a OR b)` | The text operator, or the exclusion, for every word inside: either one, or both. | Tantivy |
| `(from:anna OR is:starred) -(is:read label:work)` | Groups of words, filters and other groups; see below. | both |
| `from:`, `to:` (To+Cc), `cc:`, `bcc:`, `subject:`, `body:`, `attachment:`, `filename:` | Field-restricted text. Only `bcc:` finds hidden recipients. | Tantivy |
| `has:attachment`, `after:` (`since:`, `newer:`), `before:` (`until:`, `older:`), `date:` (dates below) | Immutable filters. | Tantivy |
| `newer_than:2d`, `older_than:3m` | Days, weeks, months, years (`d`, `w`, `m`, `y`) back from today; `newer_than:7d` is `after:7d`. | Tantivy |
| `larger:5m` (`size:5m`), `smaller:200k` | Size of the whole message: more than, less than. Bytes, `k`/`kb` (1,000) or `m`/`mb` (1,000,000). | Tantivy |
| `account:gmail` | Account contains this text (case-insensitive). | Tantivy |
| `in:NAME`, `folder:NAME`, `-in:spam` | `StateFilter::InMailbox { mailbox, negated }` (value as typed; the store matches a folder's role or part of its name). | store |
| `in:all`, `in:anywhere`, `in:*` | `StateFilter::AllMailboxes` (include Trash/Spam). | store |
| `label:NAME` | `StateFilter::Label { label, negated }`: a Gmail label or a folder with that name (not a piece of it), in any case, with `-` for a space and `/` for nesting; the last part of a nested name is enough. | store |
| `is:unread`, `is:read`, `is:starred` (`is:flagged`), `is:answered` (`is:replied`), `is:forwarded`, `is:snoozed` (`in:snoozed`), `-is:…` | `StateFilter::Is { flag, negated }`. | store |

Every operator, exclusion and quoted phrase also restricts the hits found by
meaning; only plain words may be matched by meaning alone.

Dates are `YYYY`, `YYYY-MM`, `YYYY-MM-DD` (`/` and `.` work too), `today`,
`yesterday`, `7d` (seven days ago), or with the year last: with dots the day is first
(`20.11.2023`), with slashes the month (`11/20/2023`). A slash date whose
first number is above 12 can only start with the day (`20/11/2023`); one that
could be read both ways has the month first, so `3/4/2023` is March 4.

`NOT` counts only in upper case and before a term. A group in parentheses can
hold words, filters and other groups (20 deep), be excluded and stand beside
an `OR`; what stands side by side must all hold, and `a OR b c` is
`(a OR b) c`, inside groups as outside. An excluded group excludes what
matches all of it. After a text operator a group holds only words and groups
of words. Parentheses that are not closed at the end of a word, are empty,
start or end with `OR`, or hold another operator after a text operator, are
read as punctuation, word by word.

Outside parentheses `OR` joins words only: beside a filter or an exclusion it
is dropped, and both hold (`from:anna OR is:starred` finds starred mail from
Anna; `(from:anna OR is:starred)` finds either).

Unknown operators and invalid values are searched as text. Hiding Trash and
Junk by default belongs to the store, not to the index.

## Limits

Body text is capped at 100,000 characters and attachment text at 200,000
characters per message at index time. The writer uses a 128 MiB heap. The
semantic scan is restricted to the allowed set when it has at most 200,000
messages; larger sets post-filter the top 200 candidates.

## Tests

```sh
cargo test -p rimu-search
cargo clippy -p rimu-search --all-targets -- -D warnings
```

Semantic tests use the deterministic `HashEmbedder`; no model download.

How long searches take in a synthetic mailbox of 300,000 messages:

```sh
cargo test --release -p rimu-search --test speed -- --ignored --nocapture
```
