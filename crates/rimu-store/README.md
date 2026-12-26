# rimu-store

Rimu's local store: a SQLite database for metadata and one file per message.

```
<dir>/rimu.db                              accounts, mailboxes, messages, copies, threads, queues
<dir>/messages/ab/cd/<blake3 hex>.eml.zst  one raw message, compressed with zstd
<dir>/recovery/                            only while a damaged database is replaced
<dir>/damage-seen                          damage was met; the next open checks everything
```

A message file is named by the BLAKE3 hash of the uncompressed message, and
`zstd -d` gives the message back. Plain `.eml` files, which older versions wrote,
are read too and compressed in the background.

- **One message, many copies.** A message is one row and one file, however many
  mailboxes or labels hold it. Each copy on the server is a `mailbox_message`
  row with its mailbox, UID and flags. `remove_copy` forgets a copy only;
  `purge_orphans` deletes messages with no copies left, at the end of a sync.
- **Row ids are the search indexes' `DocId`s**: dense and never reused.
  `mailbox_docs`, `flagged_docs` and the like return sets of them, which is how
  `in:`, `label:` and `is:` filters reach the search.
- **Threads** are built from `Message-ID`, `References` and `In-Reply-To`, and
  merge when a late message links them.
- **User actions** wait in the `action` table until the server has them.
  Actions on many messages are queued, sent and undone as one batch. Deleting
  for good takes only the copies the user confirmed, from Trash and Spam.
- **Reads never wait for sync**: writes go through one connection, reads use
  pooled read-only ones (WAL).

```rust
let store = Store::open(dir)?;
let account = store.add_account("me@example.com", "Me")?;
let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox))?;
let parsed = rimu_mime::parse_message(raw, &rimu_mime::no_extract).unwrap();
let done = store.ingest(&Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None }, raw, &parsed)?;
let rows = store.list_mailbox(inbox, 0, 50)?;
```

## Changing the schema

Migrations are numbered files in `migrations/`, applied by
`PRAGMA user_version`: add a file and list it in `src/schema.rs`. What exists
only in the database (accounts, rules, templates, drafts, ...) is
[backed up](../../docs/architecture.md#backup-and-recovery), so a new table or
column must be backed up or named as left out in
`src/backup/snapshot_tests.rs`.

## Tests

```bash
cargo test -p rimu-store
```
