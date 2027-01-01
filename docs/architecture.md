# Architecture

Rimu is a mail client with a Rust core and a native app on top. The core does
everything about mail: IMAP and SMTP, storage, search, rendering, encryption.
The app draws the windows and uses what only the system offers, such as the
Keychain, Spotlight, text recognition and notifications.

This page explains how the parts fit together and the decisions that are not
obvious from the code. Each crate documents its own details. The Mac app has a
[guide](../apps/macos/README.md) and a page on
[developing it](macos-development.md).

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
| Async, TLS | `tokio`, `rustls` | One runtime and one TLS stack, no OpenSSL |
| IMAP, SMTP | `async-imap`, `mail-send` | Used widely against real servers |
| MIME | `mail-parser`, `mail-builder` | Copes with broken mail and old charsets |
| Metadata | SQLite through `rusqlite` | Reads never wait for writes |
| Message bodies | One compressed file per message | The database stays small |
| Keyword search | `tantivy` | Typo tolerance and good ranking |
| Search by meaning | multilingual-e5-small through `fastembed` | Runs on the device |
| Vectors | Own append-only file, scanned whole | Fast enough for a million messages |
| HTML | `ammonia` | An allow-list on a real HTML5 parser |
| Compose format | Markdown (`pulldown-cmark`) | Doubles as the plain-text part |
| Rust to Swift | `uniffi` | Swift types are generated from the Rust code |
| OpenPGP | `pgp` (rPGP) | Pure Rust, no GnuPG needed |
| S/MIME | macOS Security framework | Uses the Mac's certificates and smart cards |
| OAuth | Own PKCE flow with a local redirect | Small, and only two providers need it |
| App updates | Sparkle, except in the App Store build | Replacing a running signed app is hard |

## Rules for dependencies

Use a library for protocols and formats with many real-world quirks, such as
IMAP, MIME, HTML and TLS. Write small, specific things ourselves, such as
threading, the query language and the vector store.

Take one library per job, and keep heavy ones in crates of their own
(`rimu-embed`, `rimu-extract`, `rimu-bergamot`).

## Store

`rimu-store` keeps metadata in a SQLite database and each raw message in a file
named by its hash. Passwords and private keys are in neither: the app keeps them
in the Keychain. In development OpenPGP keys and passwords can be
[files beside them](macos-development.md#where-secrets-are).

A message is stored once, with one `mailbox_message` row for each copy on the
server. That is how a Gmail message with five labels is shown once. A file is
deleted only when no message, draft or outbox entry uses it. If a message file
is lost, the next sync downloads it again.

Ids of messages, mailboxes and accounts are never reused, because search
indexes, open tabs and Undo remember them. SQLite alone does not promise this,
so the store keeps the highest id it ever gave (`mailbox_id_floor`,
`account_id_floor`).

Removing an account keeps its unfinished drafts and unsent mail, as drafts
without an account.

### Offline actions

Archiving, starring, moving and labelling change the local rows at once. The
action waits in a queue and is sent to the server after the undo window. What
the server refuses is rolled back, and a temporary refusal is retried for a day.

**Undo** before the action is sent just restores the rows. After that, the
opposite action is queued. It touches only the copy that the first action made,
which the server names in its answer (`COPYUID`). If the server does not name
it, a move or an added label cannot be undone: a guess could hit another copy.

An Undo is accepted at once, so while it waits for the server it can still fail.
One that fails is noted in `lost_undo`, and the app tells the user. Stars and
read marks are not noted.

**A moved message** shows in its new folder at once, through a placeholder copy
with a negative UID. An action also remembers the mailbox's UIDVALIDITY. If the
server has renumbered the mailbox, the action is dropped instead of hitting
another message.

### Actions on many messages

"Mark all as read" and "Empty Trash" are batches (`action_batch`): ordinary
actions with a common id, sent in large groups and undone together.

Deleting for good works only in Trash and Junk, and cannot be undone once it was
sent. The store first returns a plan with the exact messages, and the app shows
their number in its question. Then only that plan is deleted, not what arrived
since.

Rimu never sends a plain `EXPUNGE`, which would also remove what other clients
marked. On a server without UIDPLUS, deleted messages stay there, marked as
deleted.

### Drafts

Drafts are saved locally while the user types and mirrored to the server's
Drafts folder. Other mail clients save their version under the same Message-ID.
So Rimu records which server copies are its own (`draft_copy`), and replaces or
deletes only those. A draft changed in two places becomes two drafts.

### Overlapping passes

A full sync, the live Inbox connection and a delivery can work on one account at
the same time, so none of them holds a lock. Instead each takes a *fence*
(`fence.rs`) when it starts. Every write checks that the account and the mailbox
are still the same, and a pass whose fence is broken stores nothing more.

### Sidebar counts

The numbers in the sidebar are counters kept by SQL triggers, so code that
writes copies does not have to think of them. `smart_member` counts a message
once however many copies it has. `Store::recount_counts` rebuilds everything at
launch, as a safety net.

## Backup and recovery

Mail can be downloaded again, but some data exists only in the database. Rimu
backs that up daily and before each schema change. It can also export and import
a backup, and restores one when the database is damaged.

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

Mail, app settings and imported themes are left out. So are queued actions,
because repeating an old delete could undo what happened since. A new table or
column fails `snapshot_tests.rs` until someone decides whether it belongs in a
backup.

A backup holds drafts and unsent mail in plain text, like the database, and is
readable by its owner only. That includes encrypted ones, with the text and files
of an encrypted original in them, also when encrypted mail is not searchable.

**The file** (`.rimubackup`) is one compressed stream with a hash of its
content. One that is cut short or changed is refused as a whole. A new field
needs a default for older files. Any other change needs a new format version and
a step in `format::STEPS`. `tests/fixtures/backup-v1.rimubackup` must stay
readable forever.

**Import** merges, and what is already there wins. The file is not trusted. Its
servers are only suggested, so a password is never sent to a host the user has
not seen. Unsent mail is restored as failed, because it may have been delivered,
and only the user can send it again.

**Recovery** builds a new database from what can still be read, and fills the
gaps from the newest good backup. The two are matched by random permanent keys,
so something the user deleted does not come back. A rule that cannot be restored
with certainty comes back switched off, and a file that may belong elsewhere is
reported as lost. The damaged files are moved aside, never deleted.

Opening the database includes a quick check. If SQLite reports a damaged page
later, the next start runs a full one.

## Search

A search combines keyword matches (Tantivy) with matches by meaning (vectors).
By relevance every keyword match comes before the messages found by meaning
alone. By date those are left out when anything matches by word: the closest
messages in meaning can be unrelated, and between the others nothing would tell
them apart. The query language is described
[with `rimu-search`](../crates/rimu-search/README.md).

**The index holds only what never changes**: text, people, attachments, date.
Folders, labels and flags are filters that the store turns into sets of message
ids. So moving a million messages re-indexes nothing. `has:attachment` is
answered by the store as well, to agree with the paperclip in the lists.

**The index can always be rebuilt** from the store, and is when it is damaged or
its schema changed. The name of the text analyzer (`ANALYZER` in `schema.rs`) is
part of the schema: change it whenever text is split into words differently.

**Typos** are corrected only in plain words. Numbers and addresses are matched
as typed, since one digit off is another order. Languages without spaces, such
as Chinese, Japanese and Thai, are indexed by character and pairs of characters.

**Embedding** runs in the background on one core, newest mail first, and pauses
on battery. Search works by words until it catches up.

**Stale entries.** Indexes are written after the store, so they can hold text a
message no longer has. `stale_index` records that together with the change, and
every search skips those entries.

The Mac app has its own reader of the query language for filter chips and hints
(`SearchQueryReader.swift`). A change of the grammar needs both.

### Text in scans

Pictures and PDFs without text are found by the words on their pages. The app
recognizes the text with the system's Vision framework. The core decides what is
worth reading and stores the result by the file's hash, so one file is read
once.

A message is indexed at once, and again when its scans have been read. Logos and
signature pictures are left out: an inline picture in more than three
conversations does not count as a scan. A file that crashes the app twice is
given up.

### Search model

The model is almost 500 MB. It is downloaded from Hugging Face only after the
user turns on search by meaning. It comes from one pinned commit, and each file
is checked against a size and hash in the code. After that the machine learning
libraries load the checked files and never reach the network.

To move to another commit, change the commit, sizes and hashes in
`model_files.rs` together.

## System search

Mail is also listed in Spotlight, except messages in Trash and Junk and the text
of attachments. The core keeps track of what was handed over and what must be
removed, and the app moves messages into the system's index.

A token is stored on both sides. When they differ, the system's index was lost
or belongs to another data directory, and everything is handed over again.

## Sync

Each account has one connection that waits for new mail in the Inbox (IMAP IDLE)
and others that open for full passes and deliveries. A pass starts with the
Inbox and takes the newest mail of each folder first, so recent mail is usable
within seconds.

**The algorithm is simple on purpose**, so it works on every server. It compares
the lists of UIDs, downloads what is missing, removes what is gone and refreshes
the flags. A mailbox is skipped when the server's counters, such as
`HIGHESTMODSEQ`, prove that nothing changed.

**Mail is removed only on proof**: after the server answered a complete search
with OK. A mailbox that cannot be opened keeps its mail. Messages are deleted at
the end of a pass, so one that moved to another folder is not downloaded twice.

**Gmail** shows a message in every label folder, so a message is recognized by
its Gmail id and downloaded once. A label is removed through a copy in another
folder, because inside the label's own folder Gmail answers OK and does nothing.

**Servers without MOVE** get a copy followed by a deletion. The copy is noted
first, so an interrupted move leaves no unknown duplicate.

**Connections are always encrypted**, either from the start or by STARTTLS. A
server that does not offer STARTTLS, or sends anything unexpected before
encryption starts, is refused.

**Sign-in** with Google and Microsoft uses the browser. Google must be given the
redirect address `127.0.0.1` and Microsoft `localhost`. Microsoft replaces the
refresh token at every use, so the app stores the new one after each sync.

### Finding the servers

For a new account Rimu tries, in this order:

1. the providers it knows;
2. the domain's MX records, for domains hosted by Google or Microsoft;
3. the domain's own configuration file (autoconfig);
4. the domain's SRV records;
5. Mozilla's provider database;
6. a guess, `imap.<domain>` and `smtp.<domain>`.

Requests name the domain, never the address, and Mozilla is asked only if the
domain itself had no answer. The result only fills in the form. DNS is not
signed and a file can name any host, so the user sees the servers before a
password is sent.

## Sending

A message goes to the outbox first, with an undo delay or a time the user chose,
and is sent by SMTP from there. Undo turns it back into a saved draft.

**No duplicates.** If the connection breaks after the whole message was handed
over, nobody knows whether the server took it. The message is then kept as
failed with "May have been delivered", and only the user can send it again. The
moment of handing over is written to disk before the last bytes go out, so this
also holds after a crash.

**Send Later** needs the app. A message whose time passed while Rimu was closed
goes out at the next start.

**The copy in Sent** is uploaded by Rimu, except for Gmail and Microsoft, which
file it themselves.

## Folder management

Folders (labels on Gmail) are created, renamed, moved and deleted on the server
right away. Nothing is queued for later.

Folders with a role, such as Inbox, Sent and Trash, and Gmail's system labels
cannot be renamed, moved or deleted. Neither can a folder with changes that are
still being sent.

**A move is a rename** to a full name under another parent, so both share one
path in the code. On Gmail nothing moves into a special folder. A server can
have several hierarchies, each with its own separator; a folder with subfolders
is not moved from one to another with a different separator. The ids of the
folder and those below it stay the same. So rules keep working, nothing is
downloaded again, and saved searches with `in:`, `folder:` or `label:` are
rewritten.

A sync that overlaps a rename would see the old names in the store and the new
ones on the server. It notices the change and leaves the list of folders to the
next pass.

Folder changes of one account wait for each other, from working out the names
until the store has the result. A sync never waits for them.

**The server's list decides.** A change of a folder, and creating one inside
another, first records the server's current list. The change goes on only when
the folder and its new parent are in it, with the separator and the roles they
have there; also a special container below a folder keeps it where it is. Only a
parent given as a path, which need not be a folder, may be missing. A folder
that is gone from the server can still be deleted here, with those the server
lists below it. Other folders that are gone wait for the next sync, which takes
a folder renamed on another device for a deleted one and a new one.

**A delete takes only what the user approved.** An empty folder goes without a
question, any other after a confirmation of what is in it. That summary goes with
the delete, which compares it with the store and the server right before the
first command. If there is another folder, another rule, or mail in what was
empty, nothing is deleted and the app asks again with the new contents. The same
goes for another mailbox in the place of a confirmed one: the summary has each
folder's UIDVALIDITY, and the server is asked for it, one folder after the other
(`STATUS`, or `EXAMINE` where that is refused). A folder no sync has opened yet
has none in the summary, and is deleted only while it is empty. A server that
does not tell stops the delete. The server's number is the newer one while the
store stays as it was; when a sync records another one meanwhile, neither is
known to be, and the server is asked again.

The number of conversations in the confirmation is not exact. It is what the
last sync stored. When the app asks again, each message found on the server that
the store lacks adds one, though several can be one conversation. Of a mailbox
that another one replaced nothing is counted.

More mail in a folder confirmed with mail does not stop a delete. Undo of a new
folder deletes it only while it is empty. IMAP cannot delete on a condition, so
mail that arrives between the look and the command is lost with the folder. A
rule made for the folder while the delete command runs loses its target.

**The user's own order** exists on this Mac only, because IMAP has no order of
folders. It is kept in the app's preferences by account and path, as are the
closed levels, and follows a folder that is renamed or moved. Reordering works
offline, and "Sort A to Z" drops the order. In a level the user ordered, new
folders come last. The Move and Label pickers use the same order.

**Dragging.** Dropped on the middle of a row, a folder moves into it. Near an
edge, it goes between two rows. Where several levels end there, the pointer's
horizontal position picks the level.

**Mailbox ids** and **Account ids** are never issued twice, as [Store](#store)
explains.

**Personal namespaces.** Some servers keep every folder under `INBOX.`. This and
subscriptions are not handled specially, so "Top level" is the server's own top,
outside such a namespace.

## Rules

A rule belongs to one account and has conditions and actions. It runs once per
message, when new mail first reaches the Inbox. Mail that was there before the
account was added is left alone. A rule's actions go through the same queue as
the user's own.

All matching rules run in order. Flags and labels add up, but of several moves
only the first is made. A rule never runs in part: if its folder is gone, it is
skipped and reported. Whether a message is new is stored with it, so a crash
delays rules but does not skip them.

**Blocked senders** are handled before the rules, and new mail from them goes to
Junk. The address alone counts, not the display name.

**Unsubscribe** uses the message's `List-Unsubscribe` header: a one-click
request, an email or a web page. If the mail provider did not confirm the
sender, the app warns first. Rimu does not check that a DKIM signature covers
the header, as RFC 8058 asks.

## Snooze

Snoozing is local to this Mac. Nothing moves on the server, and other mail
programs still show the conversation in the Inbox. In Rimu it is hidden from
Inbox lists and counts only: search, labels and All Mail still have it.

A conversation comes back at its time, or at the next start if Rimu was closed.
A new message in it brings it back at once, and moving it ends the snooze.

## Rendering

HTML in mail is treated as hostile. Three layers protect the reader, and each of
them alone stops scripts:

1. The sanitizer keeps an allow-list of tags and attributes.
2. The document's Content-Security-Policy allows no scripts and no network
   access. "Load remote content" adds images and nothing else.
3. The web view has JavaScript turned off, keeps no data, and opens every link
   in the browser.

**Remote images** are blocked by default. "Always for this sender" works only
for messages whose sender the mail provider confirmed in its
`Authentication-Results` header. Only the topmost header with the provider's own
name counts, since a sender can add others (`rimu-core/src/sender_trust.rs`).
The same check guards sender logos and learning of keys.

**Trackers** that Rimu recognizes never load, also when images are allowed. It
knows them from the [tracker list](#tracker-list), or because they are invisible
or one pixel in size. Links lose known tracking parameters, such as `utm_…`,
when they are opened.

**Dark mode.** For mail made for a light page, the app runs its own script in an
isolated world that the mail cannot reach. It turns light surfaces dark and
keeps the hue of colours. Printing always uses the original.

**Quotes** of earlier messages are folded with `<details>`, which needs no
script. An answer written between quoted lines, and a forwarded message, stay
open.

**Simplified layout** drops the sender's design and keeps headings, lists, links
and real tables. Text the sender hid is removed.

**Copy as Markdown** leaves out the quoted messages the reading view folds and
keeps those that are open there, as quotes. Both fold the same body with the
same code (`crates/rimu-render/src/quotes.rs`), so the copy needs to know how
the message is shown: layout, remote images, search marks, translation. When a
whole conversation is copied, a folded message that is nowhere in it stays,
once, at the oldest message that quotes it. A quote with another word or picture
than the message counts as another message. Whatever Markdown would read as more
than text is escaped, and each piece is read back to check that it still says
the same.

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

The first line is the format and its version, and `revision` only grows. A
`match` is a host suffix that covers subdomains, an optional path prefix and an
optional `contains <text>` for the rest of the address. There are no regular
expressions, so a downloaded list cannot make matching slow. A list with any
error is refused as a whole.

The bundled list (`crates/rimu-render/trackers/trackers.txt`) is made from
[Trocker](https://github.com/trockerapp/trocker)'s by
`scripts/trackers/seed_from_trocker.py`. `rimu-trackers` can download a newer
one once a day, but no address is set yet (`TRACKER_LIST_URL`). To try it, set
`RIMU_TRACKER_LIST_URL`. A download with fewer than half of the bundled vendors
is refused.

## Sender logos

Company senders get their logo, people get initials.

**What leaves the machine** is the domain of the sender's address, never the
address itself. Rimu asks DNS for the domain's BIMI record, then fetches the
logo it names or `https://<domain>/favicon.ico`. Logos are cached for 30 days,
misses for 7.

The domain is cut to its registered part first. Otherwise a sender could use one
subdomain per recipient to see who opened the mail. Only a sender confirmed by
the mail provider gets a logo, so a forged address cannot borrow one. Personal
mail providers, such as Gmail and iCloud, are never looked up.

**All requests of this kind** (logos, tracker list, models, server lookup,
unsubscribe) go through `rimu-net`. It allows HTTPS to public addresses only,
checks the address again when connecting to defeat DNS rebinding, and sends no
cookies and a generic user agent.

## Translation

Mail is translated on the device with Bergamot, the engine Firefox uses. Its
sources are Git submodules under `crates/rimu-bergamot/vendor`, built with CMake
when the cargo feature `engine` is on. Without the feature the workspace needs
no C++ toolchain, and the app offers no translation.

`crates/rimu-translate/catalog.json` lists Mozilla's models with their hashes.
Each translates to or from English, so other pairs take two steps. A model is
downloaded only when the user asks for its language, from a mirror whose
addresses stay valid (`rimu-app/translation-models`). Traditional and Simplified
Chinese have a model each.

Translation works on the sanitized HTML, so everything under
[Rendering](#rendering) applies to it. Translated text is kept in memory only.

On macOS the engine is linked into one object that exports only its own
functions. Its copy of protobuf would otherwise clash with the one in ONNX
Runtime and crash search by meaning.

## Calendar invites

A message with an invitation shows a card with the event and, if the user is
invited, Yes, Maybe and No. An answer goes to the organizer by email. Rimu does
not read or write the Mac's calendars: "Add to Calendar" hands over the file.

The card is read-only when the user is not among the guests, when the message is
in Junk, or when the mail provider did not confirm the sender. Only the newest
version of an event can be answered. An old invitation shows that it was changed
or cancelled.

`rimu-calendar` refuses a file it cannot read safely, and the message then shows
the plain attachment.

## Unusual messages

The stored message is never changed by any of this.

**`winmail.dat`**, Outlook's TNEF format, is unpacked in memory, and its files
show as ordinary attachments. All reading of a message's parts goes through
`with_message` in `rimu-mime`, so nothing else has to know about it.

**Photos between paragraphs**, as Apple Mail sends them, count as attachments
unless the HTML really shows them.

**Names** of senders and files lose the characters that reverse text direction,
which could disguise a name.

**Messages opened from an `.eml` file** are kept in memory only, and are treated
as mail from an unconfirmed sender.

## Replies and forwards

The user writes Markdown. The original message travels beside it as HTML
(`QuotedOriginal`), because tables and layouts would not survive a conversion to
Markdown. Its trackers are removed, and its remote images stay.

A reply to an encrypted message is encrypted too when everyone it goes to has a
key. Otherwise it leaves out the original and its subject, and the user can
choose to include them. A forward always starts that way. Opening the lock on an
answer takes the original out again in the same step.

An encrypted draft opened on another Mac keeps its original apart too. When it
is not certain which parts of a draft came from an encrypted original, as in one
that another mail program changed, the draft is marked (`may_hold_original`),
and the lock opens only after the user was asked to check it. A field inside the
encryption (`X-Rimu-Original`) carries this to the server and through the
Outbox. It is removed when the message is sent.

The core works out who a reply goes to (`reply/recipients.rs`), so every way to
reply agrees. Before sending, it looks for words such as "attached" when there
is no attachment. Only the user's own text counts, not quotes or the signature.

**Vim mode** has an engine of its own (`Compose/Vim` in the Mac app), so the
text stays in the Mac's own text view, with its input methods, image chips and
Markdown styling. The engine takes a key, the text and the cursor and answers
with edits. It knows nothing of the view, so its tests run without one and
another editor can use it.

## Answered and forwarded marks

A message is marked when the reply or forward was really sent, not when it was
written. The server stores the mark as `\Answered` or `$Forwarded`, so other
programs see it and theirs show in Rimu. Some servers do not accept
`$Forwarded`, and the mark then stays on this Mac.

A conversation shows the mark of its newest *received* message. So a new message
in an answered conversation makes it unanswered again.

## Signed mail

`rimu-crypto` checks OpenPGP and S/MIME signatures. A valid signature proves who
holds the key, not who the sender is. So Rimu also compares the signer with the
`From` address and says when they differ. Only a signature over the whole
message counts, not one on a part inside it.

**OpenPGP keys** are learned from `Autocrypt` headers, but only of mail whose
sender the provider confirmed, because the signature does not cover the header.
Users can also add keys from a file. A key counts only for the address that
announced it or that the user added it for.

What a key was allowed to do is judged at the time of the signature. Updates of
a key are merged and nothing is dropped, so an old message cannot undo a
revocation. MD5 and SHA-1 never count.

**S/MIME certificates** are trusted when the Mac trusts them. Nothing is fetched
while checking, because a certificate could name an address that tells the
sender when the mail was opened. So revocation is not checked.

Not supported are signatures inside plain text (inline PGP), key servers, and
S/MIME outside macOS.

## Encrypted mail

Rimu opens and [sends](#encrypting-outgoing-mail) OpenPGP and S/MIME mail.

Each account can have one OpenPGP key, made in Rimu or imported. S/MIME keys
stay in the Keychain or on a smart card, which does the decryption step itself.

**Nothing decrypted is stored** of received mail unless the user turns on
"Search encrypted mail". A draft or a waiting message is stored readable, with
what it quotes of encrypted mail, even when it will be sent encrypted. When the
search is turned off again, lists and searches hide the text at once, before the
slower cleaning of the indexes has finished. Until the database has that choice,
the file `search-opt-out` in the data folder notes it, or the preferences while
the folder takes no new file. The next launch then turns
the search off before it shows mail. So it survives a quit, and is tried again
at each launch if the database could not store it. Turning the search on is not
noted, so an old note can only ever turn it off.

Previewing or opening an attachment writes a readable temporary copy. A copy for
Quick Look goes when Quick Look closes or shows another file, and one that is
opened in an app when Rimu quits. Quick Look can itself open its file in an app
and does not say so. So the copy stays until Rimu quits too when, two seconds
after Quick Look closed, another app is in front or still starting, whatever the
reason (`PreviewFiles.swift`). A crash leaves the copies until the next launch.

**Remote content** never loads by an "always" rule in encrypted mail. In S/MIME
mail without an integrity check it never loads at all, because an attacker could
change such a message to send its own text out (EFAIL). OpenPGP data without an
integrity check is refused.

## Signing outgoing mail

Signing is a setting of the account. A message that should be signed is never
sent unsigned: it stays in the outbox with the reason.

The decision is made when the message is queued, and the signature when it is
sent, after its `Date` is final. If the keys could not be read completely, Rimu
does not take that for "there is no key" and refuses to queue the message.

A key or certificate must name the sending address. S/MIME signatures are made
by the system with the key in the Keychain.

Mail from an address with an OpenPGP key carries the public key in an
`Autocrypt` header, signed or not. The header is left out when mail cannot be
encrypted to the key now, when the address is not ASCII, and when the key does
not fit the format: five packets and 10 KiB. A separate subkey for signing is
not in it, so a reader who has the key only from there cannot check signatures
made with that subkey. A primary key that may not sign is not sent at all.

## Encrypting outgoing mail

The writer closes a lock on one message; there is no setting. A message that is
to be encrypted never goes readable instead, and never to only some of its
recipients: it stays in the editor or the outbox with the reason.

**The kind** (OpenPGP or S/MIME) is fixed when the message is queued, the keys
when it is sent. So a key revoked in between is not used. Until then the outbox
holds the readable message, so it can become a draft again.

**A recipient's key** is one the user added from a file, else the one their
newest mail announced. S/MIME certificates come from signed mail and must be
trusted by the Mac. Nothing is looked up on the network.

**Encrypted mail is always signed**, inside the encryption, and always encrypted
to the sender too. Bcc is refused, because the message shows how many keys it is
for and which.

**The subject** is `[...]` outside, and the real header fields are inside (RFC
9788). Once the message is sent, the outbox too keeps only what was sent.

**Drafts** go to the server as they are while the lock is open. With the lock
closed the copy is encrypted to the user alone, with the subject and Bcc hidden.
If the user has no key for that now, the draft stays on this Mac, and a readable
copy from before the lock was closed stays on the server. It stays until a sync
has uploaded the encrypted one and the server has removed the old one. Two copies
that differ only in the lock are two versions.

## Bridge

`rimu-ffi` exposes one object, `Rimu`. Almost all of its methods block, so the
app calls them off the main thread.

Lists are read in windows (offset and count), so a mailbox of any size opens
quickly. Every row names the mailbox to act on, so actions also work from search
and from combined mailboxes. Message bodies cross as complete, sanitized
documents.

Events say what kind of thing changed, such as new mail and how much of it, or a
sign-in that failed. They carry no messages: the app reads again what is on
screen.

Errors are cases the app can tell apart, not just texts. Enums are converted
with exhaustive matches, so a new case does not compile until the bridge handles
it.

## Testing

`cargo test --workspace` runs the core's tests. Sync and sending run against
IMAP and SMTP servers inside the test process
(`crates/rimu-sync/tests/fake_imap`, `fake_smtp`). There are no tests against a
real server.

Tests marked `#[ignore]` take minutes, measure speed or need the search model.
One of them wrote the frozen backup file and must not be run again.

The Mac app has XCTest suites for its models and views ([how to run
them](macos-development.md#tests)). No tests drive the running app. Tests never
read the user's Keychain: S/MIME tests use a temporary one.
