# rimu-search

Rimu's keyword index (Tantivy), its query language, and search that mixes
matches by word with matches by meaning (`rimu-embed`).

- **What can change is not in the index.** A message is one document, keyed by
  its `DocId`. Folders, labels and flags stay in the store: `in:`, `label:` and
  `is:` are parsed into `ParsedQuery::state_filters`, the store turns them into
  a `DocSet`, and the search returns only messages in that set. Marking or
  moving mail never touches the index.
- **Order.** By relevance, every message that matches the words comes before
  every message found by meaning alone. Of about equally good matches the
  newer comes first.
- **Results explain themselves**: the words actually searched (stems,
  completions, corrections) for highlighting, and which typed word was
  corrected to what.

```rust
use rimu_search::{parse_query, SearchIndex};

let index = SearchIndex::open(dir)?;
index.add(&doc)?;                             // replaces a document with the same id
index.commit()?;

let q = parse_query("from:anna invoice in:inbox -is:read");
let allow: Option<DocSet> = store.resolve(&q.state_filters); // the caller's job; None: no restriction
let results = index.search(&q, allow.as_ref(), Some((&embedder, &vectors)), 50, 0)?;
```

A query without text lists the matching messages, newest first. A state filter
inside a group, as in `(budget OR is:starred)`, holds for a part of the query
only: resolve each one of `ParsedQuery::group_states()` to a `DocSet` of its own
and call `SearchIndex::search_grouped`, since `search` returns an error for it.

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

Body text is indexed up to 100,000 characters per message and attachment text
up to 200,000. When a filter leaves more than 200,000 messages, search by
meaning looks only at its best 200 candidates.

## Tests

```bash
cargo test -p rimu-search
cargo test --release -p rimu-search --test speed -- --ignored --nocapture   # timing, 300,000 messages
```
