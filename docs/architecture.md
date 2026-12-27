# Architecture

Rimu is a mail client with a Rust core and a native app on top. The core does
everything about mail: IMAP and SMTP, storage, search, rendering, encryption.
The app draws the windows and uses what only the system offers (Keychain,
Spotlight, text recognition, notifications).

This page explains how the parts fit together and the decisions that are not
obvious from the code. Details live next to the code: each crate has its own
documentation, and the Mac app has a [README](../apps/macos/README.md).

- **Overview**: [Shape](#shape), [Main choices](#main-choices),
  [Rules for dependencies](#rules-for-dependencies)
- **Data**: [Store](#store), [Backup and recovery](#backup-and-recovery),
  [Search](#search), [System search](#system-search)
- **Servers**: [Sync](#sync), [Finding the servers](#finding-the-servers),
  [Sending](#sending), [Folder management](#folder-management),
  [Rules](#rules), [Snooze](#snooze)
- **Reading**: [Rendering](#rendering), [Tracker list](#tracker-list),
  [Sender logos](#sender-logos), [Translation](#translation),
  [Calendar invites](#calendar-invites), [Unusual messages](#unusual-messages)
- **Writing**: [Replies and forwards](#replies-and-forwards),
  [Answered and forwarded marks](#answered-and-forwarded-marks)
- **Encryption**: [Signed mail](#signed-mail),
  [Encrypted mail](#encrypted-mail),
  [Signing outgoing mail](#signing-outgoing-mail)
- **App and tests**: [Bridge](#bridge), [Testing](#testing)

## Shape

```
apps/macos (SwiftUI, WKWebView)
        |  commands down, change events up
rimu-ffi            UniFFI bindings, the only crate Swift sees
rimu-core           facade: commands, queries, wiring
   |-- rimu-sync      IMAP, SMTP, OAuth, replay of offline actions
   |-- rimu-store     SQLite metadata and raw message files
   |-- rimu-mime      parse mail, build outgoing mail
   |-- rimu-calendar  read invitations, build the answers
   |-- rimu-crypto    OpenPGP and S/MIME
   |-- rimu-search    keyword index, query language, ranking
   |-- rimu-embed     embedding model and vector store
   |-- rimu-extract   text of attachments (PDF, Office, iWork, zip, ...)
   |-- rimu-render    HTML sanitizer, Markdown, quote folding
   |-- rimu-translate translation models, language detection
   |     `-- rimu-bergamot  the C++ translation engine (feature `engine`)
   |-- rimu-logo      sender logos, small DNS client
   |-- rimu-trackers  refresh of the known-tracker list
   `-- rimu-net       HTTPS requests with checks of the destination
rimu-model          shared types, no I/O
rimu-cli            `rimu`, a command line tool for development
```

The app never opens the database, a message file or a connection to a mail
server. It calls the core, and reads again what is on screen when the core
says that something changed.

## Main choices

| Area | Choice | Why |
| --- | --- | --- |
| Async, TLS | `tokio`, `rustls` with the system's trust store | One runtime and one TLS stack, no OpenSSL |
| IMAP, SMTP | `async-imap`, `mail-send` | Used widely against real servers. Rimu reads the final answer of several IMAP commands itself, because the library does not report a refusal |
| MIME | `mail-parser`, `mail-builder` | Copes with broken mail and old charsets |
| Metadata | SQLite through `rusqlite` | One write connection and a few readers; migrations are numbered SQL files |
| Message bodies | Files named by their BLAKE3 hash, zstd-compressed | A message in several folders is stored once and the database stays small |
| Keyword search | `tantivy` | Typo tolerance and good ranking, which SQLite's own search lacks |
| Search by meaning | multilingual-e5-small through `fastembed` | Runs on the device; the model is downloaded only when the user asks |
| Vectors | Own append-only file of int8 vectors, scanned whole | Fast enough for a million messages, with no index to rebuild |
| HTML | `ammonia` | An allow-list on a real HTML5 parser |
| Compose format | Markdown (`pulldown-cmark`) | The plain-text part of a sent message is the Markdown itself |
| Rust to Swift | `uniffi` | Swift types and errors are generated from the Rust code |
| OpenPGP | `pgp` (rPGP) | Pure Rust with a permissive licence; Rimu needs no GnuPG |
| S/MIME | macOS Security framework | Uses the Mac's certificates and keys, smart cards included |
| OAuth | Own PKCE flow with a local redirect | Two requests for two providers; client ids are not in the repository |
| App updates | Sparkle, except in the build for the App Store | Replacing a running signed app has many edge cases |

## Rules for dependencies

1. Use a library for protocols and formats with many real-world quirks (IMAP,
   MIME, HTML, TLS).
2. Write small, specific things ourselves (threading, the query language, the
   vector store, a DNS client that asks three kinds of question).
3. One library per job.
4. Keep heavy dependencies in crates of their own (`rimu-embed`,
   `rimu-extract`, `rimu-bergamot`).

## Store

`rimu-store` keeps metadata in `store/rimu.db` and each raw message in
`messages/ab/cd/<hash>.eml.zst`. Passwords and private keys are never in either;
the app keeps them in the Keychain.

- **A message and its copies.** `message` has one row per unique message,
  `mailbox_message` one per copy on a server. That is how a Gmail message with
  five labels is shown once. The id of a `message` row is also its id in both
  search indexes.
- **Ids are never reused.** SQLite may hand out the id of a deleted last row
  again. The app remembers ids of mailboxes and accounts (open tabs, undo), so
  the store keeps the highest id ever given (`mailbox_id_floor`,
  `account_id_floor`).
- **A lost message file** is noted when something needs it and downloaded again
  by the next sync. The message keeps its row and its conversation.
- **Files are shared by content**, so one is deleted only when no message,
  draft or outbox entry uses it.
- **Removing an account** keeps its unfinished drafts and unsent mail as drafts
  without an account.

### Offline actions

Archiving, starring, moving and labelling change the local rows at once and add
an `action` to a queue, which is replayed to the server after the undo window.
What the server refuses is rolled back.

- Undo before the action is sent just restores the rows. After that, the
  opposite action is queued. It touches only the very copy the first action
  made, which the server names in its answer (`COPYUID`). When the server does
  not name it, a move or an added label cannot be undone any more: a guess could
  hit another client's copy.
- An undo given while the action is being sent waits for that answer, and is
  given up if the copy is not named, is gone or was replaced.
- An undo that was accepted but cannot be carried out is noted in `lost_undo`
  and handed to the app once, at the end of a sync or a delivery. If it is not
  clear yet whether anything was lost, the note waits until the mailboxes were
  read again. It is dropped when a later action of the user that was carried
  out settles where the message belongs; adding some other label does not.
  Undone stars and read marks are not noted.
- A moved message shows in its new folder immediately through a placeholder
  copy with a negative UID, which gives way to the real one.
- An action remembers the mailbox's UIDVALIDITY. If the server has renumbered
  the mailbox, the action is dropped instead of hitting another message.
- A temporary refusal is retried for a day with growing pauses.

### Actions on many messages

"Mark all as read" and "Empty Trash" are batches (`action_batch`): ordinary
actions with a common id, sent in large groups and undone together.

Deleting for good works only in Trash and Junk, cannot be undone once it was
sent, and has two steps. The store
first returns a plan with the exact messages, whose number the app shows in its
question; then it deletes that plan and nothing that arrived since. Rimu never
sends a plain `EXPUNGE`, which would also remove what other clients marked. On a
server without UIDPLUS the messages stay there, marked as deleted.

### Drafts

Drafts are saved locally while the user types and mirrored to the server's
Drafts folder. Other mail clients save their version under the same Message-ID,
so Rimu records which server copies are its own (`draft_copy`) and replaces or
deletes only those. A draft changed in two places becomes two drafts.

### Overlapping passes

A full sync, the live inbox connection and a delivery can work on one account
at the same time, for hours during a first download, so none of them holds a
lock. Instead each takes a *fence* (`fence.rs`) when it starts, and every write
checks that the account and the mailbox are still the same. A pass whose fence
is broken stores nothing more.

### Sidebar counts

The numbers in the sidebar are counters kept by SQL triggers, in the same
transaction as each change, so no code that writes copies has to think of them.
`smart_member` counts a message once however many copies it has. Snoozed
conversations are subtracted when the counters are read.
`Store::recount_counts` rebuilds everything from the copies; the app runs it
once at launch as a safety net.

## Backup and recovery

Mail can be downloaded again, but some data exists only in the database. Rimu
backs that up daily and before each schema change, can export and import it, and
restores it when the database is damaged.

| In a backup | Tables |
| --- | --- |
| Accounts, without secrets | `account`, `account_address` |
| Folder names, which rules refer to | `mailbox` |
| Rules | `rule`, `rule_condition`, `rule_action` |
| Snoozes | `snooze`, `waiting_snooze`, `waiting_snooze_message` |
| Answers to invitations | `invite_answer` |
| Drafts and their files | `draft`, `draft_attachment`, `draft_copy`, `waiting_draft_link`, `left_draft`, `left_draft_attachment` |
| Unsent mail | `outbox`, `outbox_file` |
| Templates | `template`, `template_file` |
| Saved searches | `saved_search` |
| Blocked, trusted and unsubscribed senders | `blocked_sender`, `remote_sender`, `unsubscribe_request` |
| "Search encrypted mail" | `setting` |
| OpenPGP public keys added from a file | `pgp_key`, `pgp_key_id`, `pgp_key_address` |

Mail, everything derived from it and downloaded data are left out. So are
queued actions, because repeating an old delete could undo what happened since.
`snapshot_tests.rs` compares the list with the schema: a new table or column
fails the test until someone decides whether it belongs in a backup.

A backup holds drafts and unsent mail in plain text, like the database, and is
readable by its owner only. App settings and imported themes are not in it.

**The file** (`.rimubackup`) is one zstd stream with a header, JSON, the
attached files and a hash of it all. A file that is cut short or changed is
refused as a whole. Databases are matched by addresses, folder names and
Message-IDs, never by row ids. A new field needs a default for older files; any
other change needs a new format version and a step in `format::STEPS`.
`tests/fixtures/backup-v1.rimubackup` must stay readable forever.

**Import** merges, and what is already there wins. The file is not trusted:

- An added account is stored without servers. The ones in the file are only
  suggested, so a password is never sent to a host the user has not seen.
- Unsent mail is restored as failed, because it may have been delivered. Only
  the user can send it again.

**Damage.** Opening the database includes a quick check. If SQLite reports a
damaged page later, a marker file makes the next start run a full check.

**Recovery** builds a new database from what can still be read, and fills the
gaps from the newest good backup. Drafts, rules, snoozes, templates and unsent
messages have a random permanent key, so that the two sources are matched
exactly and something the user deleted does not come back. A draft and a
template also list their files in their own row (`files`, JSON, kept by
triggers), so that a damaged table of files does not put a file where it does
not belong; a file of which this is not certain is reported as lost. A rule that
cannot be restored with certainty comes back switched off. The damaged files are
moved aside, never deleted. Message files already on the disk are used again:
sync matches them by size and Message-ID instead of downloading them.

## Search

A search combines keyword matches (Tantivy) with matches by meaning (vectors),
merged by reciprocal-rank fusion. Every keyword match comes before the messages
found by meaning alone. The query language is described in the
[README of `rimu-search`](../crates/rimu-search/README.md).

- **The index holds only what never changes**: text, people, attachments, date.
  Folder, labels, read and starred are filters the store turns into sets of
  message ids, so moving a million messages re-indexes nothing.
- **The index can always be rebuilt** from the store, and is when it is damaged
  or its schema changed. The name of the text analyzer (`ANALYZER` in
  `schema.rs`) is part of the schema: change it whenever text is split into
  words differently.
- **Languages without spaces** (Chinese, Japanese, Thai and others) are indexed
  by character and pairs of characters.
- **Typos** are corrected only in plain words. Numbers and addresses are matched
  as typed, since one digit off is another order.
- **Highlighting** marks exactly the words the search looked for, corrections
  and completions included.
- **Embedding runs in the background**, newest mail first, on one core, and
  pauses on battery. Search works by words until it catches up.
- **Indexes are written after the store**, so they can hold text a message no
  longer has. `stale_index` records that in the same transaction as the change,
  and every search skips those entries.
- The Mac app has its own reader of the query language for filter chips and
  hints (`SearchQueryReader.swift`). A change of the grammar needs both.

### Text in scans

Pictures and PDFs without text are found by the words on their pages. The app
recognizes the text with the system's Vision framework; the core decides what is
worth reading, keeps the queue and stores the result by the file's hash, so one
file is read once.

A message is indexed at once and again when its scans have been read. Logos and
signature pictures are left out: an inline picture that appears in more than
three conversations does not count as a scan. A file that crashes the app twice
is given up.

### Search model

The model is almost 500 MB. It is downloaded from Hugging Face only after the
user turns on search by meaning, from one pinned commit, and each file is
checked against a size and hash in the code. A marker written after the check
(`rimu-verified`) saves hashing the files again at every start. The model is
loaded from the checked files, so the machine learning libraries never reach the
network. To move to another commit, change the commit, sizes and hashes in
`model_files.rs` together.

## System search

Mail is also listed in Spotlight. The core keeps the books (what was handed
over, what must be removed) and the app moves messages into the system's index.
A token is stored on both sides: when they differ, the system's index was lost
or belongs to another data directory, and everything is fed again. Messages in
Trash and Junk are not listed, and neither is the text of attachments.

## Sync

Each account has one connection that waits for new mail in the Inbox (IMAP IDLE)
and others that open for full passes and deliveries. A pass starts with the
Inbox and takes the newest mail of each folder first, so recent mail is usable
within seconds.

- **The algorithm is simple on purpose**: compare the lists of UIDs, download
  what is missing, remove what is gone, refresh the flags. It works on every
  server. A mailbox is skipped when the server's counters (`HIGHESTMODSEQ` and
  others) prove that nothing changed.
- **Mail is removed only on proof.** A copy goes only after the server answered
  a complete search with OK. A mailbox that cannot be opened keeps its mail, and
  the pass goes on with the others.
- **Messages are deleted at the end of a pass**, so a message moved from one
  folder to another is neither downloaded nor indexed twice.
- **Gmail** shows a message in every label folder. Its Gmail id is checked
  before downloading, and a known message is only linked. A label is removed
  through a copy of the message in another folder; inside the label's own folder
  Gmail answers OK and does nothing.
- **Servers without MOVE** get a copy followed by a deletion. The copy is noted
  first, so an interrupted move does not leave a duplicate that Rimu could have
  known about.
- **A folder renamed elsewhere** looks like a deleted one and a new one. Its
  messages are matched with those already stored.
- **Dates.** A message without a date, or dated in the future, is listed by the
  time it arrived.
- **Connections are always encrypted**, either from the start or by STARTTLS. A
  server that does not offer STARTTLS, or sends anything unexpected before
  encryption starts, is refused.
- **Sign-in** with Google and Microsoft uses the browser. Google must be given
  the redirect address `127.0.0.1` and Microsoft `localhost`. Microsoft replaces
  the refresh token at every use, so the app stores the new one after each sync.

### Finding the servers

For a new account Rimu tries, in this order:

1. the providers it knows;
2. the domain's MX records, for domains hosted by Google or Microsoft;
3. the domain's own configuration file (autoconfig);
4. the domain's SRV records;
5. Mozilla's provider database;
6. a guess, `imap.<domain>` and `smtp.<domain>`.

The domain's own sources are asked at the same time, for at most 3 seconds, and
Mozilla only if they had no answer. Requests name the domain, never the address.
The answer only fills in the form: DNS is not signed and a file can name any
host, so the user sees the servers before a password is sent.

## Sending

A message goes to the outbox first, with an undo delay or a time the user
chose, and is sent by SMTP from there.

- **No duplicates.** If the connection breaks after the whole message was handed
  over, nobody knows whether the server took it. The message is then kept as
  failed with "May have been delivered" and only the user can send it again. The
  moment of handing over is written to disk before the last bytes go out, so
  this also holds after a crash.
- **Temporary refusals** are retried; permanent ones stay in the outbox with the
  reason.
- **Send Later** needs the app: a message whose time passed while Rimu was
  closed goes out at the next start. Its `Date` is the time it was sent.
- **The copy in Sent** is uploaded by Rimu, except for Gmail and Microsoft, which
  file it themselves. It is shown before the server has it.
- **Undo of a send** turns the message back into a saved draft in the same
  transaction that takes it out of the outbox.

## Folder management

Creating, renaming, moving and deleting folders (labels on Gmail) happens on the
server right away; nothing is queued for later.

- Folders with a role (Inbox, Sent, Trash and so on) and Gmail's system labels
  cannot be renamed, moved or deleted, and neither can a folder with changes that
  are still being sent.
- A move is a rename to a full name under another parent, so both share one path
  in the code. On Gmail nothing moves into a special folder.
- A rename keeps the ids of the folder and those below it. Rules keep working,
  nothing is downloaded again, and saved searches with `in:`, `folder:` or
  `label:` are rewritten.
- IMAP has no order of folders. The user's own order, like the closed levels, is
  kept in the app's preferences by account and path, and the app carries it
  along when a folder is renamed or moved. So reordering works offline, and "Sort
  A to Z" drops the order. In a level the user ordered, new folders come last;
  the others stay A to Z. The Move and Label pickers use the same order.
- Dropped on the middle of a row, a folder moves into it; near an edge, it goes
  between two rows. Where several levels end there, the pointer's horizontal
  position picks the level.
- A sync that overlaps a rename would see the old names in the store and the new
  ones on the server. It notices the change and leaves the list of folders to
  the next pass.
- **Mailbox ids** and **Account ids** are never issued twice; see
  [Store](#store).
- Folders under a server's personal namespace (`INBOX.` on some servers) and
  subscriptions are not handled specially. "Top level" is the server's own top,
  outside such a namespace.

## Rules

A rule belongs to one account and has conditions and actions. It runs once per
message, when new mail first reaches the Inbox; mail that was there before the
account was added is left alone. Its actions go through the same queue as the
user's own.

- All matching rules run in order. Flags and labels add up; of several moves only
  the first is made.
- A rule never runs in part. If its folder is gone it is skipped and reported;
  if it asks about something Rimu cannot read yet, the message waits.
- Whether a message is new is stored with it, so a crash delays rules but does
  not skip them.
- **Blocked senders** are handled before the rules: new mail from them goes to
  Junk. The address alone counts, not the display name.
- **Unsubscribe** uses the message's `List-Unsubscribe` header: a one-click
  request, an email or a web page. If the mail provider did not confirm the
  sender, the app warns first. Rimu does not check that a DKIM signature covers
  the header, as RFC 8058 asks.

## Snooze

Snoozing is local to this Mac: nothing moves on the server, and other mail
programs still show the conversation in the Inbox. A snoozed conversation is
hidden from Inbox lists and counts only; search, labels and All Mail still have
it. It comes back at its time, or at the next start if Rimu was closed, and at
once when a new message arrives in it. Moving the conversation ends the snooze.

## Rendering

HTML in mail is treated as hostile. Three layers protect the reader, and each of
them alone stops scripts:

1. The sanitizer keeps an allow-list of tags and attributes.
2. The document's Content-Security-Policy allows no scripts and no network
   access. "Load remote content" adds images and nothing else.
3. The web view has JavaScript turned off, keeps no data, and opens every link
   in the browser.

**Remote images** are blocked by default. "Always for this sender" works only
for messages whose sender the mail provider confirmed, read from its
`Authentication-Results` header. Only the topmost header that carries the
provider's own name counts, since a sender can add others
(`rimu-core/src/sender_trust.rs` lists the providers). The same check guards
sender logos and learning of keys.

**Trackers** that Rimu recognizes never load, also when images are allowed:
known ones by the [tracker list](#tracker-list), others when they are invisible
or one pixel in size. Links lose known tracking parameters (`utm_…`, `fbclid`)
when they are opened. Redirects are never unwrapped.

**Dark mode.** The core only says whether a mail supports dark colours
(`ColorSupport`). For mail made for a light page the app runs its own script in
an isolated world, which turns light surfaces dark, keeps the hue of colours and
lightens dark logos. Printing always uses the original.

**Background.** A `WKWebView` always paints one, and the switch that turns it
off is private. So the page itself gets the colour of the pane it lies on, under
any background the mail sets (`PageBackground`).

**Quotes** of earlier messages are folded with `<details>`, which needs no
script. An answer written between quoted lines, and a forwarded message, stay
open.

**Simplified layout** drops the sender's design and keeps headings, lists, links
and real tables. Text the sender hid is removed.

**List previews** leave out HTML tags that some senders put into plain text, but
only those that can be nothing else, so `List<string>` stays.

**Accessibility labels** of the mail are kept when they only describe content.

## Tracker list

The list of known email trackers is a text file in a format of its own, parsed
by `crates/rimu-render/src/trackers/parse.rs`:

```text
# comments
rimu-tracker-list 1
revision 2026120100
updated 2026-12-01

vendor Mailchimp
match list-manage.com/track/open
match mandrillapp.com/track/open contains id=
```

- The first line is the format and its version. `revision` only grows.
- `match` is a host suffix that covers subdomains, an optional path prefix and
  an optional `contains <text>` for the rest of the address. There are no
  regular expressions, so a downloaded list cannot make matching slow.
- A list with any error is refused as a whole.

The bundled list (`crates/rimu-render/trackers/trackers.txt`) is made from
[Trocker](https://github.com/trockerapp/trocker)'s by
`scripts/trackers/seed_from_trocker.py`. `rimu-trackers` can download a newer
one once a day. `TRACKER_LIST_URL` is not set yet, so for now only
`RIMU_TRACKER_LIST_URL` turns this on. A download with fewer than half of the
bundled vendors is refused.

## Sender logos

Company senders get their logo, people get initials.

**What leaves the machine:** the domain of the sender's address, never the
address itself. Rimu asks DNS for the domain's BIMI record, then fetches the
logo it names or `https://<domain>/favicon.ico`.

- The domain is cut to its registered part first. Otherwise a sender could use
  one subdomain per recipient to see who opened the mail.
- Only a sender confirmed by the mail provider gets a logo, so a forged address
  cannot borrow one.
- Personal mail providers (Gmail, iCloud and others) are never looked up.
- Results are cached: logos for 30 days, misses for 7.

All requests of this kind (logos, tracker list, models, server lookup,
unsubscribe) go through `rimu-net`: HTTPS only, public addresses only, checked
again when connecting to defeat DNS rebinding, no cookies and a generic user
agent.

## Translation

Mail is translated on the device with Bergamot, the engine Firefox uses. Its
sources are git submodules under `crates/rimu-bergamot/vendor`, built with CMake
when the cargo feature `engine` is on. Without the feature the workspace needs no
C++ toolchain, and the app offers no translation.

- On macOS the engine is linked into one object that exports only its own
  functions. It brings a copy of protobuf that would otherwise clash with the one
  in ONNX Runtime and crash search by meaning.
- `crates/rimu-translate/catalog.json` lists Mozilla's models with their hashes.
  Each translates to or from English, so other pairs take two steps. The files
  come from a mirror (`rimu-app/translation-models`), so that their addresses
  stay valid, and only when the user asks for a language.
- Translation works on the sanitized HTML block by block, so everything under
  [Rendering](#rendering) applies to it. Translated text is kept in memory only.

## Calendar invites

A message with an invitation shows a card with the event and, if the user is
invited, Yes, Maybe and No. The card is worked out from the message each time;
only the user's answer is stored.

- `rimu-calendar` reads the few fields a card needs and refuses a file it cannot
  read safely. The message then shows the plain attachment.
- The card is read-only when the user is not among the guests, when the message
  is in Junk, or when the mail provider did not confirm the sender.
- Only the newest version of an event can be answered. Rimu remembers the
  versions it has seen, so an old invitation shows that it was changed or
  cancelled.
- An answer goes to the organizer by email. Rimu does not read or write the
  Mac's calendars; "Add to Calendar" hands over the file.

## Unusual messages

- **`winmail.dat`** (Outlook's TNEF format) is unpacked in memory, and its files
  show as ordinary attachments. All reading of a message's parts goes through
  `with_message` in `rimu-mime`, so nothing else has to know about it.
- **Photos between paragraphs**, as Apple Mail sends them, count as attachments
  unless the HTML really shows them.
- **Names** of senders and files lose the characters that reverse text direction,
  which could disguise a name.
- **Messages opened from an `.eml` file** are kept in memory under ids that no
  stored message has, and are treated as mail from an unconfirmed sender.

The stored message is never changed by any of this.

## Replies and forwards

The user writes Markdown. The original message travels beside it as HTML
(`QuotedOriginal`), because tables and layouts would not survive a conversion to
Markdown. When a message is taken back from the outbox, comments in its HTML
(`<!--rimu-quoted-->`) tell the two apart again.

- The core works out who a reply goes to (`reply/recipients.rs`), so every way to
  reply agrees.
- Remote images in a quoted original stay, trackers are removed.
- A reply to an encrypted message leaves out the original and its subject, since
  the reply itself is not encrypted. The user can choose to include them.
- Before sending, Rimu looks for words such as "attached" in eight languages when
  there is no attachment. Only the user's own text counts, not quotes or the
  signature.

## Answered and forwarded marks

A message is marked when the reply or forward was really sent, not when it was
written. The server stores the mark as `\Answered` or `$Forwarded`, so other
programs see it and theirs show in Rimu. Some servers do not accept
`$Forwarded`; the mark then stays on this Mac. A conversation shows the mark of
its newest *received* message: a new message in an answered conversation is
unanswered again.

## Signed mail

`rimu-crypto` checks OpenPGP and S/MIME signatures. A valid signature proves who
holds the key, not who the sender is, so Rimu also compares the signer with the
`From` address and says when they differ.

- Only a signature over the whole message counts, not one on a part inside it.
- **OpenPGP keys** are learned from `Autocrypt` headers, but only of mail whose
  sender the provider confirmed: the header is not covered by the signature.
  Users can add keys from a file. A key counts only for the address that
  announced it or that the user added it for.
- What a key was allowed to do is judged at the time of the signature. Updates
  of a key are merged and nothing is dropped, so an old message cannot undo a
  revocation. MD5 and SHA-1 never count.
- **S/MIME** certificates are trusted when the Mac trusts them. Nothing is
  fetched while checking, because a certificate could name an address that tells
  the sender when the mail was opened. So revocation is not checked.
- Not supported: signatures inside plain text (inline PGP), key servers, and
  S/MIME outside macOS.

## Encrypted mail

Rimu opens OpenPGP and S/MIME mail. It cannot send encrypted mail yet.

- **Keys.** Each account can have one OpenPGP key, made in Rimu or imported.
  S/MIME keys stay in the Keychain or on a smart card, which does the decryption
  step itself.
- **Nothing decrypted is stored** unless the user turns on "Search encrypted
  mail". When it is turned off again, lists and searches hide the text from that
  moment, before the slower cleaning of the indexes has finished.
- **Remote content** never loads by an "always" rule in encrypted mail. In
  S/MIME mail without an integrity check it never loads at all, because an
  attacker could change such a message to send its own text out (EFAIL).
- OpenPGP data without an integrity check is refused.

## Signing outgoing mail

Signing is a setting of the account. A message that should be signed is never
sent unsigned: it stays in the outbox with the reason.

- The decision is made when the message is queued, the signature when it is sent,
  after its `Date` is final.
- If the keys could not be read completely, Rimu does not take that for "there is
  no key" and refuses to queue the message.
- S/MIME signatures are made by the system with the key in the Keychain.
- A key or certificate must name the sending address. Addresses are compared as
  mailboxes (`rimu_model::mailbox_key`): the domain in one form, a non-ASCII
  local part exactly.
- The public key is not attached to sent mail.

## Bridge

`rimu-ffi` exposes one object, `Rimu`. Almost all of its methods block, so the
app calls them off the main thread.

- Lists are read in windows (offset and count), so a mailbox of any size opens
  quickly. Mailboxes list conversations, search lists messages.
- Every row names the mailbox to act on, so actions also work from search and
  from combined mailboxes.
- Message bodies cross as complete, sanitized documents.
- Events say that something changed, not what. The app reads again what is on
  screen.
- Errors are cases the app can tell apart, not just texts. Enums are converted
  with exhaustive matches, so a new case does not compile until the bridge
  handles it.

## Testing

- `cargo test --workspace` runs the core's tests. Sync and sending run against
  IMAP and SMTP servers inside the test process
  (`crates/rimu-sync/tests/fake_imap`, `fake_smtp`); there are no tests against a
  real server. Tests marked `#[ignore]` take minutes, measure speed or need the
  search model; one of them wrote the frozen backup file and is not run again.
- The Mac app has XCTest suites for its models and views: `./build-core.sh`, then
  `swift test`, both in `apps/macos`. No tests drive the running app.
- Tests never read the user's Keychain: S/MIME tests use a temporary one.
