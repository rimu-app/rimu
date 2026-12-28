# rimu-search

Rimu's keyword index (Tantivy), its query language, and search that mixes
matches by word with matches by meaning (`rimu-embed`).

**What can change is not in the index.** A message is one document, keyed by its
`DocId`. Folders, labels and flags stay in the store. `in:`, `label:`, `is:` and
`has:` are parsed into `ParsedQuery::state_filters`, the store turns them into a
`DocSet`, and the search returns only messages in that set.

**Order.** By relevance, every message that matches the words comes before every
message found by meaning alone, and of about equally good matches the newer comes
first. By date, messages found by meaning alone are listed only when nothing
matches the words.

**Results explain themselves.** They name the words actually searched, for
highlighting, and which typed word was corrected to what.

```rust
use rimu_search::{parse_query, SearchIndex};

let index = SearchIndex::open(dir)?;
index.add(&doc)?;                             // replaces a document with the same id
index.commit()?;

let q = parse_query("from:anna invoice in:inbox -is:read");
let allow: Option<DocSet> = store.resolve(&q.state_filters); // the caller's job; None: no restriction
let results = index.search(&q, allow.as_ref(), Some((&embedder, &vectors)), 50, 0)?;
```

A query without text lists the matching messages, newest first.

`SearchIndex::search_among` takes the same query and sets, and says which of some
messages the search finds without reading its results.

`search` returns an error for a state filter that belongs to a group, as in
`(budget OR is:starred)`. When `ParsedQuery::group_states()` is not empty, resolve
each of them to a `DocSet` of its own and call `SearchIndex::search_grouped`.

## Query syntax

### Words

| Syntax | Finds |
|--------|---------|
| `invoice anna` | Messages with all the words, in any field |
| `"exact phrase"` | The words in this order. In names, addresses and file names the order does not count |
| `invoice OR receipt` | Either word |
| `-draft`, `NOT draft` | Messages without the word |

The last word also matches as the start of a longer one, from two letters on,
unless it is quoted.
Words of 4 or more characters tolerate one typo, and those of 8 or more two.
Words with a digit, email addresses and domains tolerate none.

English words also match in their other forms, such as "invoices" for "invoice".
Words of other languages match as written. Chinese, Japanese, Korean, Thai and
similar languages match inside longer text.

### People, text and files

| Syntax | Finds |
|--------|---------|
| `from:anna`, `cc:anna` | The sender, people in Cc |
| `to:anna` | People in To or Cc |
| `bcc:anna` | Hidden recipients, which nothing else finds |
| `subject:budget`, `body:budget` | Words in the subject or the text |
| `has:attachment` | Messages with files, not counting pictures shown in the text |
| `filename:report` | Words in the names of files |
| `attachment:report` | Words in the names or the text of files |
| `larger:5m`, `smaller:200k` | Messages by size. `size:5m` is the same as `larger:5m` |

### Dates

| Syntax | Finds |
|--------|---------|
| `after:2026-11`, `before:2026-11-20` | Messages from that date on, or before it |
| `date:yesterday` | Messages of that day, month or year |
| `newer_than:7d`, `older_than:3m` | By age in days, weeks, months or years (`d`, `w`, `m`, `y`) |

`since:` and `newer:` are the same as `after:`, and `until:` and `older:` the
same as `before:`.

A date is a year, a month or a day (`2026`, `2026-11`, `2026-11-20`), `today`,
`yesterday` or an age such as `7d`. It can also have the year last. With dots
the day comes first (`20.11.2023`), with slashes the month (`11/20/2023`),
unless the first number is above 12.

### Folders and marks

| Syntax | Finds |
|--------|---------|
| `in:projects`, `folder:projects` | A folder, by its role or a part of its name |
| `in:all`, `in:anywhere` | All folders, with Trash and Spam |
| `label:work` | A Gmail label or a folder with this name, not a part of it |
| `account:gmail` | Accounts that contain this text |
| `is:unread`, `is:read`, `is:starred` | Messages by mark |
| `is:answered`, `is:forwarded`, `is:snoozed` | Messages you answered, forwarded or snoozed |

In a label's name, write `-` for a space and `/` for a label inside another. The
last part of such a name is enough. `is:flagged`, `is:replied` and `in:snoozed`
work too.

### Combining

Everything side by side must hold. A `-` or `NOT` before an operator excludes
it, as in `-from:anna`. `NOT` and `OR` count only in upper case.

Parentheses make groups, which can hold words, filters and other groups:

| Example | Finds |
|--------|---------|
| `from:(anna OR ben)` | Mail from either |
| `(from:anna OR is:starred) report` | Reports from Anna, and starred ones |
| `-(is:read label:work)` | All but read mail with the label "work" |

`a OR b c` means `(a OR b) c`. Outside parentheses `OR` joins words only. Beside
a filter it is dropped and both must hold, so `from:anna OR is:starred` finds
starred mail from Anna.

After a text operator, a group holds only words and groups of words. A group
that is not closed or is empty is read as punctuation. Unknown operators and
invalid values are searched as text.

Operators, exclusions and quoted phrases also restrict the messages found by
meaning. Hiding Trash and Spam by default is up to the store, not the index.

## Limits

Body text is indexed up to 100,000 characters per message and attachment text
up to 200,000. When a filter leaves more than 200,000 messages, search by
meaning looks only at its best 200 candidates.

## Tests

```bash
cargo test -p rimu-search
cargo test --release -p rimu-search --test speed -- --ignored --nocapture   # timing, 300,000 messages
```
