# rimu-store

Rimu's local store: a SQLite database for metadata and a tree of raw message
files for everything else.

```
<dir>/rimu.db                         accounts, mailboxes, messages, copies, threads
<dir>/messages/ab/cd/<blake3 hex>.eml  one file per unique message
<dir>/recovery/                        only while a damaged database is replaced
<dir>/damage-seen                      damage was met; the next open checks everything
```

- A message is one row and one file, however many mailboxes or labels hold it.
  Each server-side copy is a `mailbox_message` row (mailbox, UID, flags).
- Message row ids are dense and never reused. They are the `DocId`s of the
  search indexes, and `mailbox_docs` / `flagged_docs` return them as `DocSet`
  allow-lists for `in:` and `is:` filters.
- Threads are built at ingest from `Message-ID`, `References` and
  `In-Reply-To`; threads merge when a late message links them.
- `remove_copy` only forgets a copy. `purge_orphans(account)` deletes that
  account's messages with no copies left and returns their ids, so the
  caller can drop them from the indexes. Run it at the end of the account's
  sync pass. `retire_mailboxes` deletes
  mailboxes the server no longer has with their copies (not one with queued
  work or a placeholder copy in it); their messages also wait for
  `purge_orphans`.
- Writes go through one connection; reads use pooled read-only connections
  (WAL), so lists stay responsive while sync writes.
- Migrations are numbered files in `migrations/`, applied by
  `PRAGMA user_version`. Add a new file and list it in `src/schema.rs`.
- What exists only in the database (accounts, rules, templates, drafts, ...)
  can be written to a file and put back: `back_up_if_due`, `export_backup`,
  `restore_backup`. `recover` replaces a damaged database;
  `StoreError::problem` says whether it is damaged or something else is
  wrong. A new table or column must be backed up or named as left out in
  `src/backup/snapshot_tests.rs`. See "Backup and recovery" in
  `docs/architecture.md`.

```rust
let store = Store::open(dir)?;
let account = store.add_account("me@example.com", "Me")?;
let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox))?;
let parsed = rimu_mime::parse_message(raw, &rimu_mime::no_extract).unwrap();
let done = store.ingest(&Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None }, raw, &parsed)?;
let rows = store.list_mailbox(inbox, 0, 50)?;
```

## Tests

```
cargo test -p rimu-store
```
