# Rimu: architecture and library choices

Nov 28, 2026. Companion to the [product brief](brief.md). This file records
what the code is built from and why. Update it when a choice changes.

## Contents

- **Foundations**: [Rules for dependencies](#rules-for-dependencies),
  [Shape](#shape), [Choices](#choices), [Bridge](#bridge),
  [Testing](#testing), [Build order](#build-order)
- **Data**: [Store](#store), [Backup and recovery](#backup-and-recovery),
  [Search](#search), [Search model](#search-model),
  [System search](#system-search), [List previews](#list-previews),
  [Charsets](#charsets)
- **Servers**: [Sync](#sync), [finding the servers](#finding-the-servers),
  [Folder management](#folder-management), [Rules](#rules), [Snooze](#snooze),
  [Scheduled send](#scheduled-send)
- **Writing**: [Signatures](#signatures),
  [Reply recipients](#reply-recipients), [Forwarding](#forwarding),
  [Answered and forwarded marks](#answered-and-forwarded-marks),
  [Missing attachment warning](#missing-attachment-warning),
  [Templates](#templates)
- **Showing mail**: [Rendering](#rendering), [Tracker list](#tracker-list),
  [Link cleaning](#link-cleaning), [Names in mail](#names-in-mail),
  [winmail.dat](#winmaildat),
  [Files in the text of a message](#files-in-the-text-of-a-message),
  [Sender logos](#sender-logos), [Translation](#translation),
  [Accessibility](#accessibility), [Calendar invites](#calendar-invites)
- **Signing and encryption**: [Signed mail](#signed-mail),
  [Encrypted mail](#encrypted-mail),
  [Signing outgoing mail](#signing-outgoing-mail)
- **Files**: [Saving attachments](#saving-attachments),
  [Message source and message files](#message-source-and-message-files)

## Rules for dependencies

1. Take a library when the problem is a protocol or a format with a long tail
   of real-world quirks (IMAP, MIME, HTML parsing, TLS, SQLite, ONNX).
2. Write it ourselves when the job is small and specific to Rimu (threading,
   the query language, the vector store, migrations, OAuth PKCE, HTML to
   text). A few hundred tested lines beat a framework.
3. One library per job, one async runtime (Tokio), one TLS stack (rustls).
4. Heavy dependencies sit behind a trait in their own crate, so they can be
   swapped or switched off (`rimu-embed`, `rimu-extract`).
5. Search code is ported from an earlier mail search tool by the same author
   (MIT), not rewritten. It is copied in, because Rimu owns its store and
   does not need that tool's mbox scanning half.

## Shape

```
apps/macos (SwiftUI, WKWebView)          later: apps/linux (Rust-native UI)
        |  commands down, change events up
rimu-ffi        UniFFI bindings (the only crate Swift sees)
rimu-core       facade: commands, queries, change events, wiring
   |-- rimu-sync     IMAP sync, SMTP send, OAuth, offline action queue
   |-- rimu-store    SQLite metadata + raw message files
   |-- rimu-mime     parse raw mail (winmail.dat included), build outgoing mail, threading keys
   |-- rimu-calendar read meeting invitations (iCalendar), build the iTIP REPLY
   |-- rimu-crypto   check OpenPGP and S/MIME signatures on mail, open encrypted mail, sign outgoing mail
   |-- rimu-search   Tantivy index, query language, hybrid ranking
   |-- rimu-embed    embedding model + vector store
   |-- rimu-extract  attachment text (PDF, OOXML, ODF, legacy Office, iWork, zip, RTF, HTML)
   |-- rimu-render   HTML sanitizer, content policy, Markdown to HTML
   |-- rimu-translate model catalog, model downloads, language detection (used by rimu-ffi)
   |     `-- rimu-bergamot  the Bergamot engine behind a C interface (feature `engine`)
   |-- rimu-logo     sender avatars: BIMI and favicon lookup, cached
   |-- rimu-trackers daily refresh of the known-tracker list
   |-- rimu-net      HTTPS GET with destination checks (logos, tracker list, search model, mail setup) and the one-click unsubscribe POST
rimu-model      plain shared types, no I/O
rimu-cli        headless `rimu` binary: add account, sync, search (dev tool)
```

The UI never opens a socket, the database, or a message file. It calls
`rimu-core` through `rimu-ffi` and redraws on change events.

## Choices

| Area | Choice | Why | Rejected |
| --- | --- | --- | --- |
| Async runtime | `tokio` | Every mail crate below supports it. | async-std (unmaintained) |
| TLS | `rustls` via `tokio-rustls`, `rustls-platform-verifier`, `ring` provider | No OpenSSL build; certificates are checked against the macOS / Linux system trust store. | native-tls |
| IMAP | `async-imap` 0.12 (`runtime-tokio`) | Maintained by Delta Chat and used in production against Gmail, Outlook, Dovecot and odd servers. Has IDLE, CONDSTORE select, MOVE, XOAUTH2, `MODSEQ`, Gmail `X-GM-MSGID` / `X-GM-THRID` / `X-GM-LABELS`. Its parser (`imap-proto`) already understands `VANISHED`, and the session exposes raw commands, so QRESYNC is a small addition in `rimu-sync`. | `imap-codec` / `imap-next`: the cleanest design, but stable 1.0 marks CONDSTORE/QRESYNC "unfinished" and has no Gmail extensions, and `imap-next` depends on a 2.0 alpha. Revisit when 2.0 ships. `imap` (jonhoo): blocking, last stable release is old. |
| SMTP | `mail-send` 0.7 (no DKIM, no MD5 auth features) | About 2k lines, Tokio + rustls, PLAIN / LOGIN / XOAUTH2 / OAUTHBEARER. Same family as the parser and builder. | `lettre`: larger, brings its own message builder and transports we do not need. |
| MIME parsing | `mail-parser` 1.0 with `full_encoding` | Zero-copy, handles broken mail and 40+ charsets; the feature adds the Chinese, Japanese and Korean ones through `encoding_rs`, which `rimu-extract` uses too. Already proven on 33 GB of mail in the earlier search tool. | `mailparse`, `eml-codec` |
| iCalendar (invitations) | Own reader and writer (`rimu-calendar`), time zones with `chrono-tz` 0.10 (MIT OR Apache-2.0, on `chrono` 0.4, MIT OR Apache-2.0) | The card needs one event, its times, people and repeat rule, and the answer is one short `REPLY`; a few hundred tested lines read the content lines leniently and refuse anything that would make a wrong card. `chrono-tz` compiles the IANA database in, so an invitation's zone resolves the same on every Mac; Windows zone names (Outlook) are a built-in table, anything else comes from the file's own `VTIMEZONE`. See "Calendar invites". | A general iCalendar library: far more model than one card and one answer need |
| MIME building | `mail-builder` 2.0 | Tiny; multipart/alternative with inline images and attachments is all compose needs. | lettre's builder |
| Metadata DB | `rusqlite` 0.43, bundled SQLite, WAL | Synchronous SQLite on one writer thread plus a few readers is the fastest and simplest fit for a local app. Migrations are numbered SQL files applied by `PRAGMA user_version` (own code, ~50 lines). | `sqlx` (async overhead, compile-time DB), ORMs, migration frameworks |
| Raw messages | Own content-addressed files | `messages/ab/cd/<blake3>.eml.zst`: the raw message compressed with zstd level 3 (measured 1.7x on a real mailbox, about 1 GB/s to read), named by the hash of the raw bytes, written to a temp file and renamed. Plain `.eml` files from before compression are still read and are converted in the background at launch. A message in several folders is stored once. | Maildir (no dedup, flag-in-filename renames), blobs in SQLite (bloats the DB) |
| Keyword search | `tantivy` 0.27 + `rust-stemmers` | Ported from the earlier search tool: typo, prefix and stem expansion, operators, snippets. | SQLite FTS5: no typo tolerance, weaker ranking |
| Semantic search | `fastembed` 7 (ONNX Runtime) with multilingual-e5-small, behind the `Embedder` trait | Ported from the earlier search tool. Runs locally, covers English and Russian, 384 dims. The app downloads the model itself, pinned and verified, only after the user turned search by meaning on (see "Search model"). It is the heaviest dependency, so it is isolated in `rimu-embed` and can be compiled out. | candle (slower on CPU today), Apple NLEmbedding (macOS only, vectors would differ per platform) |
| Vector store | Own int8 append-only log, brute-force scan (ported) | 1M messages is about 390 MB in RAM and scans in tens of milliseconds. Crash-safe, no index to rebuild. | `usearch` / HNSW, `sqlite-vec`: add when measurements ask for it |
| Ranking | Reciprocal-rank fusion of keyword and semantic lists (ported) | Needs no score calibration. | Learned rankers |
| Mail server configurations | `quick-xml`, already used for attachment text | The files are small XML from strangers; it expands no entities and reports a document type, which refuses the file. | A DOM parser (`roxmltree`: one more crate) |
| Attachment text | `zip`, `quick-xml`, `pdf-extract` (ported); own readers for the legacy Office compound files and for iWork (Snappy blocks of protocol buffers) | Small, pure Rust, panic-isolated; what is read of `.doc`, `.xls` and `.ppt` is a few structures, so a few hundred lines of our own with caps we control replace `cfb` and `calamine` (which allocates whole sheet ranges from the file's cell addresses), and the two small decoders iWork needs replace `snap` and `prost`. A zip is read one level deep and never its PDFs; a PDF parse that overruns 30 s cannot be stopped, so at most one parser thread runs and PDFs are refused while an overrun one is still busy; a message whose PDF was refused that way stays waiting for the index and is indexed again once the parser is free. One message hands the extractor at most 20 attachments, 30 MiB, and none after its 200,000 characters of text (see `crates/rimu-extract/README.md`). | Tika, Pandoc |
| Rust to Swift | `uniffi` 0.33, proc-macro mode | Generates Swift async functions, records, enums, errors and callback interfaces from annotated Rust. Kotlin comes free if Android ever happens. Shipped as an XCFramework inside a local Swift package. | `swift-bridge` (little activity), hand-written C ABI |
| Markdown | `pulldown-cmark` 0.13 (tables, strikethrough, task lists, footnotes) | Small pull parser; we own the HTML writer so output can carry email-safe inline styles. The plain-text part is the Markdown source itself. | `comrak`: full GFM but several times the size |
| HTML sanitizing | `ammonia` 4 (html5ever) | Allow-list sanitizer on a real HTML5 parser, so it sees what a browser sees. See "Rendering" for the full defence. | `lol_html`: fast rewriter but not a sanitizer; regex stripping |
| HTML to text | Own (ported from the earlier search tool) | 170 lines, only feeds the index and snippets. | `html2text` |
| Secrets | `keyring` 4, `v1` API (Keychain on macOS, Secret Service on Linux) | One API for both platforms. Only the CLI links it today; the core takes the password as an argument, so the app can use the platform keychain directly. | Storing secrets in the database |
| OAuth2 | Own PKCE + loopback redirect, HTTP via `ureq` 3 | Two requests (code exchange, refresh) for two providers, Google and Microsoft (`OAuthProvider::google`, `::microsoft`). Google's installed-app client has a secret, which is sent along; Microsoft's is a public client (an id, no secret, and none is sent), its endpoints are the `common` tenant's (`login.microsoftonline.com/common/oauth2/v2.0`), so personal Outlook.com and work accounts both sign in, and its scopes are `https://outlook.office.com/IMAP.AccessAsUser.All`, `https://outlook.office.com/SMTP.Send` and `offline_access`. The listener is on `127.0.0.1` for both; the redirect names it `http://127.0.0.1:<port>` to Google and `http://localhost:<port>` to Microsoft, whose portal registers `http://localhost`, ignores the port and refuses `http://127.0.0.1`. Access tokens are cached until their wall-clock expiry (the monotonic clock stops while a Mac sleeps); one a server still refuses is dropped and the login tried once more with a fresh one (`with_credential`), so only a refused refresh token or a second refusal reaches the user as "Sign-in expired". Microsoft returns a new refresh token with every refresh and expects the old one to be discarded: the source keeps the newer one (`OAuthCredentials::refresh_token`), the bridge tells it when asked (`Rimu::rotated_secret`), and the app stores it in the Keychain after the sign-in check and after every sync round. The client ids come from a file in the data directory (`google-oauth-client.json`, `microsoft-oauth-client.json`) or are compiled in at packaging (`RIMU_GOOGLE_CLIENT_ID` / `_SECRET`, `RIMU_MICROSOFT_CLIENT_ID`); none is in the repository. | `oauth2` crate + `reqwest` (large tree for two POSTs) |
| App updates (macOS) | Sparkle 2 (Swift package, binary framework, about 2.5 MB in the bundle) | Replacing a running, signed app safely is a job with a long tail of cases (permissions, quarantine, signature and key checks, relaunch); Sparkle is the standard for Mac apps outside the App Store. The app reaches it only through `UpdateService`. Updates are EdDSA-signed; the feed is `https://rimu.email/appcast.xml`, archives are release assets of this repository (`rimu-app/rimu`). | Own updater; the Mac App Store |
| Tracker list | Own line-based format, matched by host suffix and path prefix in `rimu-render`; seeded from Trocker (Apache 2.0) | Diff-friendly, parsed in ~150 lines with hard limits, no pattern language read from downloaded data. | Regex lists (a regex engine over untrusted patterns), Disconnect / Tracker Radar / AdGuard and other lists without a clear licence compatible with MIT bundling |
| OpenPGP | `pgp` 0.22 (rPGP; MIT OR Apache-2.0), without its optional compression codecs, in `rimu-crypto` | Pure Rust, RFC 9580 and RFC 4880, permissive licence, and it lets Rimu keep its own key store. It checks single signatures and leaves a key's validity (user ids, expiry, revocation, subkey bindings) to the caller: `rimu-crypto/src/pgp_key.rs` holds those rules. See "Signed mail". Decryption uses the same crate (`decrypt_the_ring`), see "Encrypted mail". | Sequoia (LGPL-2.0-or-later, Nettle by default); linking or calling GnuPG (a second program to install, its own key store and agent) |
| S/MIME | The macOS Security framework (CMS decoding, certificate trust) through `security-framework` 3.7 (MIT OR Apache-2.0); `x509-cert` 0.3 (Apache-2.0 OR MIT) reads a certificate's dates, issuer and key usage. In `rimu-crypto`, macOS only | The system already holds the roots, the user's certificates and (later) their private keys, smart cards included; a signature is trusted exactly when the Mac trusts it. Other systems get no S/MIME until a backend is written for them. Decryption reads the CMS envelope with Rimu's own small BER reader and the RustCrypto ciphers (`aes`, `cbc`, `des`, `aes-gcm`); only the private-key step goes to the Keychain (`SecKey`), so a key on a smart card never leaves it. See "Encrypted mail". | RustCrypto `cms` (pre-release, no chain building or trust store), `smime-tree` (young), OpenSSL (a C library to ship and keep patched) |
| Sender logos | Own DNS TXT client over UDP (`rimu-logo`), HTTPS via `ureq` 3 (shared with the tracker list in `rimu-net`) | One question type (TXT) and one HTTPS GET per hop; about 250 tested lines of DNS beat a resolver framework, and `ureq` is already used for OAuth. | `hickory-resolver` (large async tree for one TXT query), `reqwest` (large tree, follows redirects itself) |
| MX and SRV lookup | The own DNS client in `rimu-logo` (`UdpResolver::mx`, `UdpResolver::srv`), called from `rimu-sync` on a blocking thread | Recognises Google-hosted and Microsoft-hosted domains during account setup (one MX question per provider to the system's nameservers, 3 s limit, any failure means "no") and finds published servers ([Finding the servers](#finding-the-servers)). Each type was about 40 lines on top of the TXT client, and no crate is added. | `hickory-resolver` (14 more crates for a few question types); a second DNS client in `rimu-sync` (duplicate code) |
| Hashing | `blake3` | Content addresses and document ids. | sha2 |
| Errors, logs | `thiserror` in libraries, `anyhow` only in the CLI; `tracing` | Typed errors cross the FFI as Swift enums. | |

Linux UI toolkit and the Gmail API / JMAP back ends are out of scope here. The
sync layer is written against a `Backend` trait so they can be added later.

## Store

SQLite holds metadata only; bodies stay in the raw files.

The data directory and its `store` directory are created with mode 0700 on
Unix and set to it when opened more open; their contents are not walked.

The app was called Shide until 2026-12-03 and Kitte until 2026-12-04.
`rimu_core::legacy` renames a default data directory still under a former
name (the newer one when both exist) before anything opens it (the app and
the CLI both go through it), and the store renames `kitte.db` or `shide.db`
to `rimu.db` with its write-ahead log. One stored spelling keeps the first
name on purpose and for good: synthetic message ids
(`shide-<hash>@synthetic`, generated unchanged so stored mail keeps its
ids). Two more are read in every former spelling and written in the new one:
draft `Message-ID`s (`kitte-draft-`, `shide-draft-`) and the quoted-original
markers (`<!--kitte-quoted-->`, `<!--shide-quoted-->` and their `-original-`
counterparts). A later rename
adds its name to the lists in `legacy.rs`, `db.rs`, `drafts.rs`,
`quoted.rs`, the CLI's `secrets.rs`, and on the Mac to
`LegacyMigration.formerNames`, `ThemeFile.legacyVersionKeys` and
`package.sh`.

- `account`, `mailbox` (name, role, UIDVALIDITY, HIGHESTMODSEQ, sync cursor,
  and the hierarchy delimiter the server's LIST gives it, migration 0034;
  see "Folder management"). Mailbox ids are never issued twice
  (`mailbox_id_floor`, migration 0035; see "Mailbox ids" under "Folder
  management"), nor are account ids (`account_id_floor`, migration 0036;
  see "Account ids" there).
  An account also keeps its signature and the choices for it
  (`SignatureOptions`, migration 0023): a checkbox each for new mail, replies
  and forwards, and the place in a reply or forward (after the user's text,
  or at the very end); see "Signatures". It has two names: `display_name`
  is written into the From header of sent mail, and `label` (migration 0028,
  empty by default) is what the app calls the account in its sidebar, lists,
  pickers, notifications and Activity. With no label the app shows the
  display name, else the address (`Account::shown_name`, `AccountText.name`
  on the Mac), so accounts saved before the column look as they did.
- `message`: one row per unique message (content hash, Message-ID, thread,
  date, from, subject, preview, size, has-attachment). Row ids are dense
  integers and are the document ids used by both search indexes. Every
  downloaded message is looked up by its Message-ID (is it the server's copy
  of mail filed here after sending?), through an index of its own (migration
  0050). `query_plans.rs` tests that such statements, and the first list the
  app shows, find their rows through an index.
- `mailbox_message`: one row per copy on the server (mailbox, UID, flags,
  MODSEQ). This is what makes "shown once" work for Gmail labels.
- `thread` and `thread_ref` (Message-ID to thread), `attachment` (name, type,
  size, Content-ID).
- `action`: the offline queue. A user action is applied to the local rows
  first and replayed to the server on the next sync, after its undo window.
  Undo before sending restores the rows; an action the server refuses is
  rolled back the same way. Right before its first command an action is
  claimed (`claim_action`, `action.claimed`), in one statement that finds it
  still queued: one undone up to then is not sent. Undone after that, the
  message shows as before at once and the opposite is queued behind the
  action, which the server may carry out (`undo_action`). A claim blocks
  nothing: an action whose answer was lost, or that was under way when the
  app quit, is due as before and sent again, then its opposite. An opposite
  names the action it reverses by its id (`action.reverses`, migration 0075),
  since several copies of one message may be on the way between the same
  mailboxes. The opposite
  of a move or an added label acts on the copy that action made and on no
  other (`made_copies.rs`), whose UID is not known yet: it
  is queued with UID 0, is not due, and gets the UID and UIDVALIDITY that the
  server names in the answer to that very command (`COPYUID`; also in the
  answer to an earlier attempt's COPY) once the action has ended
  (`settle_undone_actions`). Nothing else says which copy it is, and no copy
  is searched: a new one in the destination may be another client's. So
  without `COPYUID`, or with one that cannot be read, has a 0 or a UID twice in
  a set (whichever message that is about), or names a copy that was
  known there before the command (`KnownUids`), the undo is given up at once:
  the move or the label stands and counts among `actions_rejected`. The undo
  of an action that is done (`reverse_action`) is too late then. That holds
  for every move and label on a server without UIDPLUS once it was sent, and
  for what was done before migration 0080, as earlier versions kept a copy
  they had found like one that was named. An undo that was queued on such a
  copy already waits again since migration 0083, and is given up in the next
  pass. Every other undo too acts on the copy its
  action was about, by UID and UIDVALIDITY (`exact_copy`), and is too late
  when that is gone, whatever other copies there are: flags go back on the
  copy they were changed on, and only those that were changed; a label goes
  back through the copy it was taken off through (`action.via_uid`,
  migration 0077). A move that is refused in the end may have made a named
  copy before. Whether its original is still there, so that there is nothing
  to move back, only a sync can say that opened both mailboxes after the
  refusal and read them to the end (see "Order" under "Sync"); the undo waits
  for it. An accepted undo that comes to nothing in one of these ways, whose
  opposite the server refuses, or that is dropped when its mailbox is
  renumbered, is noted in the same transaction (`lost_undo`, migration 0092,
  `lost_undos.rs`), with the message's subject and the name of the mailbox it
  was to go back to. `take_lost_undos` hands each out once, at the end of a
  round or a delivery that succeeded (`lost_undos` in `SyncSummary` and
  `DeliverySummary`): at once when it is clear that the undone
  action stands, else when the mailboxes concerned were read. It is dropped
  untold when the message is as the undo wanted it, when only an attempt
  without an answer speaks for the undone action and the message is not where
  that would have put it, or when the user has moved the message since. Undone
  flag changes are not noted. A refusal that may pass (`refusals.rs`: a
  response code such as `UNAVAILABLE` or `INUSE`, or words like "try again")
  leaves the action queued instead: it is sent again after a pause that grows
  from a minute to an hour (`postpone_action`, `action.refused_since`,
  migration 0054), later changes to the same message wait for it, and after
  a day it is rolled back. A refusal ends the claim only when it was of the
  action's first command and no earlier attempt went unanswered; undone after
  that, or after half of a flag change, the opposite is still sent. When the
  server refuses the other half for good, the half it may have taken is
  changed back there in the same flush (`reject_sent_action`). After an
  attempt without an answer it may have taken both: the message's flags are
  read first, and both are changed back as far as they show that
  (`Action::takes_back`, migration 0068). That change takes the id of the
  refused one, so it is sent before a move queued since, and the copy that
  move makes gets the right flags; flags changed later stay. A moved
  message shows in its destination at once
  through a placeholder copy with a negative UID, replaced by the real UID
  from `COPYUID` when the UIDVALIDITY `COPYUID` names is the one stored for
  the destination (recorded then if the destination has none and no copy
  with a server UID), decided in the transaction that records it
  (`complete_copied_action`); otherwise the placeholder is dropped and the
  next sync of the destination finds the copy. Sync leaves copies with a
  queued action alone.
  An action records the UIDVALIDITY of its copy's mailbox when it is queued
  (`action.uidvalidity`, migration 0026: a plain added column, NULL for
  actions queued before it). It is sent only while the server reports that
  UIDVALIDITY for the mailbox it selects: after the server renumbers it, the
  action is rolled back as refused without any command, and the mailbox's
  reset drops its queued actions in the same transaction. Right before it
  is sent, the action is read again with everything the command needs in
  one snapshot (`action_to_send`): one undone or dropped since the flush
  read the queue is not sent, and one read before another pass reset its
  mailbox still carries the old UIDVALIDITY, which the server no longer
  reports. An action without a recorded one (queued before migration 0026,
  or on copies an earlier version left without one) is compared with the
  one stored for its mailbox, read in that snapshot; a removed label is sent
  through another copy, compared with that copy's mailbox's. Sync stores the
  UIDVALIDITY before the first copy of a download, so this holds during a
  first download that has not finished (or was interrupted), and actions on
  its copies are sent. A mailbox with copies but no UIDVALIDITY was left by
  an earlier version (which stored it only when a download finished) during
  a first download that did not finish: its actions are held, queued and
  unsent, until the next sync of the mailbox has checked the copies against
  the server (see "Sync") and stored the UIDVALIDITY or dropped them with
  their actions. A SELECT answer without a UIDVALIDITY (async-imap gives
  one when the connection closes during SELECT) ends the flush with an
  error and leaves the action queued, as a lost connection does; it is
  never taken for a renumbering. The flush reads the tagged answer of
  every command it sends (`UID STORE` and `UID EXPUNGE` through
  `run_command_and_check_ok`, `CAPABILITY` in `commands.rs`): a flag
  change, `\Deleted` or label removal the server answers NO or BAD is
  rolled back as refused, and a connection that closes before the answer
  leaves the action queued. A refused `CAPABILITY` sends actions without
  MOVE, UIDPLUS or Gmail labels.
  The same words tell a refused sign-in from a server that cannot sign
  anyone in just now (also a 4xx reply from SMTP, and a 5xx or 429 from the
  token endpoint): only the first is `SyncError::Login`, which stops live
  updates and asks for the sign-in again.
  On Gmail a flag change shows on every copy of the message at once, and
  sync leaves them all alone until it is sent (`change_gmail_copies`).
  Two more kinds work on labels there: `add_label` keeps the copy acted on
  and puts a placeholder in the label's mailbox; `remove_label` acts on the
  copy in the label's mailbox and drops only that copy. Each is undone by the
  other once sent. A label that a sync found on the message before its turn
  came is not added again (`Claim::HasLabel`), and an undo leaves it: another
  client added it.
  Gmail takes a label off the message, whichever copy stands for it. So
  before the undo of an added label is sent, also again after a refusal, the
  label's mailbox is asked for the copy that label made
  (`ActionTarget::label_copy`, `label_still_there`). With another copy in its
  place the undo is given up; without any the label is off already. The undo
  then waits for the mailbox it is sent through, so what a sync recorded in the
  label's mailbox meanwhile is looked at once more at the claim
  (`Claim::LabelReplaced`).
- `action_batch` (migration 0060): actions on many messages at once ("mark
  all as read"). The batch is what the app shows and undoes; its actions are
  ordinary `action` rows with `batch_id`, one per copy, written with the
  local change in one transaction by a few statements over the whole set
  (`batches.rs`). So only messages in the list at that moment are covered,
  and everything above (UIDVALIDITY, copies sync leaves alone, dropping at a
  renumbering, later changes waiting) holds for them. Mark all as read uses
  the same condition as the list (`Scope::listing`), so an Inbox leaves
  snoozed conversations out; a Gmail message is sent once and changes under
  every label. A copy still waiting for its UID after a move is left out and
  counted (`QueuedBatch::skipped`).
  The flush (`rimu-sync`, `batches.rs`) sends neighbouring actions of a batch
  on one mailbox together, up to 500 UIDs in a command, and records the
  answer for each group before the next, so a broken connection resumes with
  the rest. The UID set has a range only where every UID in it was given.
  Right before its commands a group is claimed (`action.claimed`): an action
  undone up to then is not sent, and a claimed one is not taken back but
  reversed, because the server may have it already. The claim ends when the
  server refuses the command for now, not when the connection breaks or the
  mailbox could not be opened. A refusal rolls
  back the group and is kept on the batch with its reason
  (`action_batch.refused`, `last_error`). Undoing a batch takes back what was
  not sent and queues the opposite, as a batch of its own, for the rest, for
  a day. A batch without actions left is forgotten after a day.
  In the app: `BatchService`, `AppModel+MailboxActions`, and an undo offer
  that keeps the batch's id apart from the ids of single actions
  (`UndoOffer.Kind.markedAllRead`, `deletedForGood`).
- Deleting for good (`deletions.rs` in the store and in `rimu-sync`; action
  and batch kind `delete`) works only on copies in a mailbox whose role is
  Trash or Junk; the store refuses any other (`StoreError::NotDeletable`)
  and the flush checks the role again. It cannot be undone once sent, so it
  goes in two steps: `deletion_plan` returns the exact copies (mailbox,
  UIDVALIDITY, UIDs) with their number and size for the question, and
  `enqueue_deletion` takes that plan back. Mail that arrived in between is not
  in it, and a mailbox renumbered in between is passed over. A message with a
  placeholder copy, and a Gmail message with an unconfirmed move or label, is
  left out and counted.
  The copies leave the lists at once. The message, its file, index entries
  and so on stay until the server has deleted it: `delete_orphans` keeps a
  message with a pending deletion, and the purge at the end of the next sync
  pass takes it afterwards when it has no other copy, as for mail deleted
  elsewhere. Until then `being_deleted` hides it from conversations, search
  and the system's search.
  On the server, for each group: `UID SEARCH` tells which of the messages are
  still there (one that is gone counts as deleted, so a deletion whose answer
  was lost is simply repeated), the group is claimed, then `UID STORE
  +FLAGS.SILENT (\Deleted)` and `UID EXPUNGE` name only its UIDs. If the
  server refuses the expunge the marks are taken off and the messages come
  back with the reason. Without UIDPLUS a plain EXPUNGE is never sent, because
  it would also remove what other clients marked: the messages stay marked, as
  after a move there. They are gone in Rimu, and the server frees them when
  some client expunges the mailbox.
  On Gmail a message is one thing with labels, so before deleting, the server
  is asked about every other mailbox the message was last seen in (`EXAMINE`,
  `UID SEARCH`): one still there is refused and kept, and one the server
  cannot answer for waits like any temporary refusal. A label another client
  adds right between that question and the EXPUNGE cannot be seen. Google's
  public documentation does not say in so many words that expunging in
  `[Gmail]/Trash` or `[Gmail]/Spam` deletes for good. Descriptions by others
  say that it does; the tests here run against a fake server only.
- `snooze` (migration 0031): the conversations snoozed on this device and
  those back from a snooze; see "Snooze".
  Each row has a random permanent key (`snooze.key`, migration 0090), which it
  keeps while the conversation is snoozed.
- `outbox`: mail waiting to be sent, with its undo-send delay or a time the
  user chose (`scheduled`, migration 0032; see "Scheduled send"). The raw
  message sits in the same content-addressed files. States: queued, sending
  (claimed by a send pass, see "Sending"), sent (awaiting its copy in Sent),
  failed (refused by the server, or possibly delivered, kept for the user to
  retry, edit or discard; the state is plain text, so `sending` needed no
  migration). Queuing a message deletes the saved draft it was written in
  within the same transaction (`enqueue_outgoing_replacing`, `send`'s
  `savedDraftId` across the bridge), and Edit or Cancel in the Outbox
  removes the entry and saves the draft in one transaction
  (`take_outgoing_as_draft`): either both happen or neither. Files left
  unused by such a step are deleted after its commit, and a failure there
  is only logged: the step is done, and an error would have the app queue
  the message again. Such a file stays behind (nothing collects it later).
  An entry that another Cancel or a send pass takes between the look at its
  state and the reading of its message is gone or being sent, not unreadable:
  the state is looked at again before a read error is reported.
  Cancel, Edit
  and Retry act only on queued or failed entries. A reply or forward keeps `thread_anchor`, the
  Message-ID of its original, and `preview`, the start of its text; its
  conversation is looked up through `thread_ref` when read, so later thread
  merges still match. While it is queued or failed, the conversation lists
  it (`outgoing_in_thread`, bridged as `threadOutgoing`; also while it is
  being sent) and its
  conversation row sorts by the send time, shows that time and text and
  counts it; read state is unchanged. Undo or Cancel deletes the entry, so
  both revert. Once the SMTP server accepts it, it is filed in the
  account's Sent mailbox locally as a read placeholder copy with a UID at or
  below `-2^40` (`-(2^40 + outbox id)`, apart from the `-action id`
  placeholders of moves; sync ignores both). The server's copy takes over
  when downloaded: the same bytes join that message, other bytes with the
  same Message-ID replace its file (Gmail's own Sent copy), and so does a
  copy the server filed under a Message-ID of its own that names ours in
  `X-Microsoft-Original-Message-ID` (Outlook.com; the message then takes the
  server's id, which also becomes a reference of its thread); the placeholder
  is then dropped, so it is shown once. Mail that starts a conversation has
  no anchor and shows only in the Outbox until delivered.
- `draft` and `draft_attachment`: drafts being written, saved locally as the
  user types, with attachment bytes in the same content-addressed files. Each
  has a random permanent key (`draft.key`, migration 0087, given by a trigger),
  as an unsent message has in `outbox`: it stays when the draft is edited,
  loses its account or gets another one, backups note it, and it is how a
  recovery knows a draft again. The draft's own row lists its files too
  (`draft.files`, JSON, migration 0091, kept by triggers), for when
  `draft_attachment` is damaged; everything else reads the table. NULL there
  means that the table was damaged before the list was made. A
  forward also keeps its original apart from the Markdown (`quoted_html`,
  `quoted_text`, migration 0022; see "Forwarding").
  An image's "Reduce file size" choice is stored per attachment
  (`draft_attachment.reduce_file_size`, migration 0043). The core only
  remembers it: the draft keeps the original bytes, and the macOS app
  makes the smaller copy (ImageIO) and hands that to `send` in its place,
  with the original beside it (`DraftFile.original`). A message in the
  outbox keeps what it does not say about its files itself (`outbox_file`,
  migration 0082, `attached_files.rs`): the original of such a picture, the
  choice to reduce one, and the name of a picture in the text. The draft it
  becomes when it is taken back has the files as they were attached; the
  rows and their files go when the message was sent or is discarded. The
  smaller copies stay on that draft (`draft_sent_copy`) while nothing in it
  changes, for Undo of Cancel.
  A draft is saved only once it differs from what its window or quick
  reply started with (`ComposeModel.isUntouched`; for a quick reply the
  start follows its mode and message, so switching those alone saves
  nothing). A saved reply or forward that is back to that start (nothing
  typed, same recipients, From and subject, no file added) is deleted when
  its window or box closes (`isEmptiedAnswer`); a new message is kept.
  Saved drafts are mirrored to the server's Drafts mailbox at each sync
  (`rimu-sync/src/drafts.rs`): a changed draft (`dirty`) is appended under
  its stable Message-ID and its older copies are removed; a sent, discarded
  or deleted draft leaves a `draft_tombstone` and its copies are removed. A
  delivery pass removes those copies too (`remove_deleted_drafts`, no
  uploads), in the IMAP session of its actions or one opened for it, so a
  sent draft leaves the server when its message goes; a failure there is
  logged and the next round does it. When the server expunged the copies
  (UIDPLUS), the copies stored here from that mailbox are forgotten at once
  (`draft_copies_deleted`). The
  Drafts mailbox is the one the pass's LIST gives that role, never a stored
  one the listing lacks. Each step's refusal by the server (SELECT, APPEND
  before or after the message went, the search for copies, STORE, UID
  EXPUNGE) is logged and leaves the work for the next pass: the draft stays
  `dirty`, and a tombstone is cleared only after a search answered OK found
  its copies and their deletion was answered OK. A round and a delivery pass
  that overlap take turns (a lock per account, held from before the pending
  work is read), and right before a deletion the tombstone and its copies are
  read again (`pending_draft_removal`): if they changed, by another process,
  nothing is deleted in this pass. Only a lost connection or
  a time limit ends the pass there. Each
  save counts up the draft's `revision` (migration 0025), and an upload
  clears `dirty` only if the draft is still at the revision it uploaded, so
  a save during the upload, even within the same second, is uploaded next
  time; `updated_at` is only for display. A draft whose From moves to
  another account leaves a tombstone on the old account (and drops one the
  new account had, when it moves back), so its copy leaves the old server
  and the new account uploads it under the same Message-ID. An upload loads
  the draft for the account being synced only, so a draft moved after the
  listing is skipped there. The draft row and its attachment rows are read
  in one read transaction, so they are always the same version; an
  attachment file deleted by a newer save before it is read skips the draft
  for this pass (it is marked for upload again anyway), and the editor
  reads the newer version instead.
- `draft_copy` (migration 0052, `draft_copies.rs`): the server copies that
  are a local draft's own, by hash and, while they exist, by mailbox,
  UIDVALIDITY and UID: the copy it was opened from and every upload (the
  hash is stored before the APPEND, the UID after it, from `APPENDUID` or a
  search). Other mail clients save their version of a draft under the same
  Message-ID, so that id alone says nothing: only own copies are hidden from
  lists behind the local draft (never one in Sent or the Inbox,
  `shown_as_local_draft`), replaced by an upload and removed with the draft.
  What another client did to a draft:
  - changed here and there: the upload finds a version that is not the
    draft's own, gives the local draft a new Message-ID (`separate_draft`)
    and leaves that version alone; both are listed;
  - changed only there: the local draft is dropped and the newer version is
    listed, and opened, in its place;
  - sent there (its Message-ID is in Sent): the sent message shows; the
    local draft is dropped, or kept under a new Message-ID when it was
    saved or uploaded after the message's date;
  - deleted there, or saved under a new Message-ID: the local draft is
    dropped unless it was changed here, in which case it is uploaded again.
  Drafts are dropped only when unchanged since their upload, right after the
  Drafts mailbox was synced (`settle_drafts`, `SyncReport::drafts_settled`),
  and for a missing copy only once the server confirms that it is gone. A
  dropped draft may be open in a window: its id and key stay in `draft_dropped`,
  and saving under it creates the draft again with a Message-ID of its own.
  Sending or discarding it ends that. A draft from before migration 0052 has
  no copies known (`copies_unrecorded`, migration 0065, on the draft and its
  tombstone; without that mark "no copies" means that none is its own, and
  nothing is deleted; with it, everything under its Message-ID goes when it is
  sent or discarded; it holds for that account only, not for one the draft is
  moved to): the next sync compares the server's version with it
  (`recognise_draft_copies`), takes one that says the same for its own, and
  otherwise keeps both.
- `address`: people seen in mail, with how often the user wrote to them and
  heard from them and when last. Recipient suggestions rank by those counts
  (sent weighs four times received), halved every 180 days of silence.
- `sender_logo`: company logos for sender avatars by lookup domain (image
  bytes, type, source), and misses with the time they were looked up. See
  "Sender logos".
- `tracker_list`: one row: the downloaded tracker list (text, revision,
  download time, `ETag` / `Last-Modified`), the URL and time of the last
  check, and the last failure (time, reason) until a check succeeds. See
  "Tracker list".
- `rule`, `rule_condition` and `rule_action` (migration 0024): the mail
  rules of each account, in running order, with their conditions and actions
  as child rows whose kinds are stored by name. Each has a random permanent
  key (`rule.key`, migration 0089, given by a trigger), by which a recovery
  knows it, and a random `rule.revision`, which triggers replace whenever a
  condition, an action or the name of a folder it uses changes.
  `message.rules_state` marks
  the mail the rules still have to look at and `message.quiet` the mail a
  rule said not to notify about. See "Rules".
- `saved_search` (migration 0027): the searches the user named for the
  sidebar: name, query as typed, the order of the results (stored by name)
  and the sidebar position. One row per query and order (`UNIQUE (query,
  sort)`), names free. Local only; nothing about it reaches a mail server.
- `garbled_text` (migration 0051): messages to read again once, because their
  stored text may have been read in the wrong charset, because they are
  listed with a `winmail.dat` (migration 0056), because their preview may show
  HTML tags (migration 0086) or because they may have a file
  in the text that was not listed (migration 0064); only ever gets shorter. See
  "Charsets", "winmail.dat" and "Files in the text of a message".
- `scan` and `recognized_text` (migration 0063): the attachments that may be
  scans, with what is left to do for each, and the text recognized in them,
  one row per file (BLAKE3 of the decoded bytes) however many messages have
  it. A `scan` row refers to its `attachment` row and goes with it, and a
  trigger deletes a file's text with the last `scan` row that refers to it:
  when the message is purged or its account removed, and when an encrypted
  message is listed anew without its content. A message listed anew with the
  same files keeps its `attachment` rows (`write_files` in
  `rimu-store/src/encrypted_mail.rs`). See "Text in scans".
- `message.indexed` and `message.embedded` mark what the search indexes have
  already taken in, so indexing resumes after a crash. A message whose PDF
  found the parser busy is added to the index but keeps `indexed = 0`; the
  core skips it (in memory) until the parser is free, then indexes it again.
- `stale_index` (migration 0071): the messages, some of them deleted, of which
  the search indexes may hold an old text. See "Stale index entries" below.
- `message.system_search`, `system_search_removed` and `system_search`: the
  books of the feed into the operating system's search. See "System search".
- A message whose last copy was expunged is deleted only at the end of its
  account's sync pass (`purge_orphans(account)`, which looks at that
  account's messages only, since other accounts sync at the same time), so
  a move seen as "expunge here, appear there" never re-downloads or
  re-indexes. A message with a queued action stays until that is settled, one
  the server moved until the mailbox it went to was read since,
  and after a pass that could not read every mailbox to the end so does one
  that waits for the rules or a mark (`purge_orphans_so_far`). A message row
  and its first copy are written in one transaction, so the purge never
  takes a message being stored.
- A content-addressed file is deleted only when no message, outbox entry or
  draft attachment uses it, checked and deleted under the write lock
  (`remove_blob_if_unused`). The launch conversion of plain `.eml` files
  makes the same check after it put each compressed file in place, so a
  message purged while its file was being converted leaves no file behind.
  A writer stores its file before the
  transaction and makes sure it is still there inside it, before the row
  that refers to it commits, so a file deleted as unused in between (another
  account's purge of the same bytes) is written again.
- A message file that is missing or damaged (it does not decompress, or
  holds other bytes than its name says) is noted when the index queue or a
  mail rule needs it (`Store::message_file`, `unreadable_files.rs`) and
  logged. The message is then left out of `Store::unindexed`, so the rest of
  the mail is indexed, and the next sync of a mailbox with a copy of it
  downloads it again (see "Sync"). That writes the file again and nothing
  else: same row, same conversation, no rules, no notification. No row is
  deleted for it, since that would take the message out of the lists and
  bring it back as new mail. Mail with no copy on the server only stays out
  of the index, and so does a message whose file is unreadable again after
  the download or that the server did not send. The notes are in memory: a
  restart tries each such message once more. Trouble that is not one file's
  (the database, a full disk, too many open files, the `messages` directory
  itself) is an error as before. A message indexed before its file was
  damaged is not noticed until something queues it again.
- Removing an account deletes its copies, its messages and the account row
  (with everything that cascades from it) in one transaction, then the files
  no one else uses and the search entries. When the search index cannot be
  written then, the account is removed all the same: every deleted message is
  noted in the deletion's own transaction (see "Stale index entries"), and
  the next indexing, also after a restart, removes what is left. Before it deletes anything the bridge (`Rimu::remove_account`,
  `crates/rimu-ffi/src/account_work.rs`) stops the account's sync round,
  delivery pass and live connection, each dropped at its next network wait
  (the store writes in between are synchronous, so none is cut in half),
  and waits until they have ended; until the removal is over, new ones for
  the account fail with `NotFound`. A delivery pass is not dropped at once:
  it begins no further message (`Core::stop_sending`), and the removal
  waits up to 10 seconds for the one it is sending. The transaction that
  deletes the account reads its outbox first, and `remove_account` returns
  it: a message that was surely not handed to the server as a draft
  (`RemovedAccount.unsent`), one the server may have with its subject and
  what is known (`undelivered`). One that was sent is not mentioned.
  The same transaction keeps those drafts, and the saved ones that do not go
  with the account, as drafts without an account (`left_draft`,
  `left_draft_attachment`, migration 0081; `left_drafts.rs`). They have their
  own tables, which no list, sync, upload or search reads, and keep the id,
  the key and the list of files they had in `draft`. One leaves in the transaction that saves it in an
  account, queues it or throws it away (`Store::save_draft`, the outbox's
  `enqueue`, `Store::delete_draft`, each called with that id), so after a
  crash it is in one place. Its files count as used (`BLOB_IN_USE`).
  `Store::drafts_going_with` says which saved drafts go, before the removal
  waits for anything: one made or saved again after that stays, and so
  does one opened meanwhile (`OpenedDrafts` in the bridge). The user can
  choose to delete one that has no account already with the next account; it
  goes in that transaction. The app names the drafts that have an editor
  (`AppModel+LeftDrafts.swift`), stores what is typed in them later
  (`Rimu::keep_left_draft`), and opens those no editor has had
  (`Rimu::left_drafts`) at every start and after an import.
  A sync of that account still running
  meanwhile stores nothing more and fails with `NotFound`. Account ids are
  reused by SQLite (no `AUTOINCREMENT`; mailbox ids were too before
  migration 0035), so this does not rest on the rows being gone: see
  "Fences" below. A mailbox the server no longer lists is deleted by the
  sync the same way: its copies first, its messages by that purge (see
  "Sync").
- Stale index entries (`stale_index` in the store, `stale_index.rs` in the
  store and in the core). The keyword index and the vectors are written after
  the store, so they can hold a text a message no longer has: it was deleted
  (a trigger notes that), or an encrypted message, one with garbled text, a
  sender or an HTML preview was listed anew. The note is a row written in the
  transaction of the change, one flag for each index, so it cannot be lost.
  From then on every search passes over what that index holds of the message,
  and the embedding backlog counts it. A word that a search gives back (a
  correction, a word to highlight) counts only when a message the search may
  use has it in that field, and of two such words the one more of those
  messages have goes first: `expand.rs` asks the postings, as the term
  dictionary also has the words of passed-over and deleted mail. Relisting, the garbled-text pass and
  each `index_pending` remove the old entries and clear the flags; a clear
  names the change it is about, so a later one stays noted. A vector made
  from a text read before such a removal is thrown away. A core without an
  embedder (the CLI by default) cannot open the vectors: their flags stay
  until one with an embedder has followed them, also when it cannot be told
  whether there are vectors (only a directory that is missing, or was read
  and is empty, has none). An encrypted message whose file cannot be read
  when search of its inside is turned off loses subject and preview in the
  list until a later relisting can read it. An index deletion noted by no
  row (versions before migration 0071) is looked for once, by comparing the
  ids in the indexes with the store's.
- Fences (`fence.rs`). Sync passes of an account overlap (a full pass, the
  live inbox watch, a delivery pass) and run on after reading their rows. A
  pass takes a `PassFence` on its account before it reads anything
  (`fence_account`; the app's sync and delivery rounds and the inbox watch
  also check the address, so an id given to a new account after a removal
  is not taken for the old one), and one per mailbox it downloads
  (`fence_mailbox`: the row of that id must be of the account and have the
  name the pass knows; it is read with the fence and holds its stored
  UIDVALIDITY). Its writes run inside `Store::fenced`, and every write
  transaction opened there (also the core's ingest) first checks, under the
  write lock, that the account was not removed and the mailbox not retired
  since the fence was taken (the store counts removals in memory with an
  epoch; passes do not outlive the process) and that the mailbox row still
  has that account, name and UIDVALIDITY. A write that finds the fence
  broken stores nothing. The pass then leaves a mailbox another pass
  renumbered or retired to that pass, and ends with `NotFound` when the
  account was removed. The pass moves its mailbox fence along with the
  reset and the UIDVALIDITY it stores itself. No lock is held across a pass:
  a first import takes hours, and the inbox watch and deliveries go on
  beside it.

One writer thread owns the write connection; readers use a small pool. Every
write transaction returns a change set that becomes a UI change event.

### Sidebar counts

The sidebar's numbers are counters, not counts made on demand: counting
scanned every copy for each smart mailbox, and the sidebar refreshes on every
change during a sync. Migration 0020 adds the tables and the triggers that
keep them in step with `mailbox_message` inside the same transaction as each
change, so no code that writes copies has to remember them.

- `mailbox_count`: copies and unread copies per mailbox.
- `smart_rule`: which copies a counted kind gathers (a role, or "flagged
  outside Trash and Junk"). The kinds are the seven smart mailboxes.
- `smart_member`: per message and kind, how many of its copies belong and how
  many of those are unread. This is what counts a message once however many
  copies it has (a starred Gmail message in Inbox and All Mail) and makes it
  unread when any of them is.
- `smart_count`: messages and unread messages per kind, kept by triggers on
  `smart_member`.

`role_counts`, `flagged_counts` and `mailbox_counts` read these; a set of
roles without a counter is counted from the copies in its mailboxes, and
flags without one from all copies.
`recursive_triggers` is on for every connection so that a copy replaced with
`INSERT OR REPLACE` fires its delete trigger. A mailbox's copies are removed
by a trigger before the mailbox row goes, while its role can still be read;
a changed role re-derives the kinds of the messages in that mailbox.

The lists of a role ("All inboxes", Archive, Snoozed) name the mailboxes
with that role by id in their SQL (`in_mailboxes_with`), so SQLite reads
those mailboxes' copies; a condition on the joined mailbox's role made it
read every copy in the store.

The counts of Inbox mail leave out snoozed conversations: their copies are
subtracted when the counters are read, not by the triggers (see "Snooze").

`Store::recount_counts` works everything out again from the copies and
repairs only the rows that differ. The app runs it once at launch on a
background thread (about a second for 370,000 copies) as a safety net against
a mistake in the triggers; it is not part of a sync.

## Backup and recovery

Mail is on the server and in the raw message files. Some data is only in
`store/rimu.db`: this is backed up, can be exported and imported, and is put
back when the database is damaged. Code: `crates/rimu-store/src/backup/`
(format, reader, restore, automatic backups, recovery), `damage.rs`,
`kept_files.rs`, `waiting.rs`; `rimu-core/src/backup.rs`;
`rimu-sync/src/kept_files.rs`; `rimu-ffi/src/backup.rs`.

### What exists only on this Mac

A backup has these tables (all in `snapshot.rs`, `tables`):

| Data | Tables | Left out of them |
| --- | --- | --- |
| Accounts: address, name, label, user name, sign-in method, servers, signature and its options, default sender, signing | `account`, `account_address` | |
| Folder names, roles, delimiter (what rules refer to) | `mailbox` | sync state |
| Rules | `rule`, `rule_condition`, `rule_action` | |
| Snoozes, those waiting for mail too | `snooze`, `waiting_snooze`, `waiting_snooze_message` | |
| Answers to invitations | `invite_answer` | |
| Drafts with their files, and the uploaded versions they are known by | `draft`, `draft_attachment`, `draft_copy`, `waiting_draft_link` | revision; what a cancelled message was built with; where a copy is on the server |
| Drafts without an account, with their files | `left_draft`, `left_draft_attachment` | |
| Outbox, with the raw messages and the originals of pictures they have smaller | `outbox`, `outbox_file` | times and "Send Later": a restored message is held; the message it answers or forwards, so that one gets no mark when it is sent after all |
| Templates with their files | `template`, `template_file` | |
| Saved searches | `saved_search` | |
| Blocked, trusted and unsubscribed senders | `blocked_sender`, `remote_sender`, `unsubscribe_request` | |
| "Search encrypted mail" | `setting` | marks of repairs that ran |
| OpenPGP public keys the user added from a file | `pgp_key`, `pgp_key_id`, `pgp_key_address` | keys learned from mail |

Everything else is left out on purpose: mail and what is derived from it
(`message`, `mailbox_message`, `thread`, `thread_ref`, `attachment`,
`address`, `invite_version`, `smime_certificate`, `scan`, `recognized_text`,
counters, index queues), with the marks for answered and forwarded mail that
only this Mac has when a server cannot keep them;
what is fetched again (`sender_logo`, `tracker_list`); what is noted about
the search indexes (`stale_index`); and queued changes of
mail (`action`, `action_batch`, `copied_move`, `lost_undo`, `draft_tombstone`), because repeating a delete or a move on
the word of an old file could undo what happened since. A message deleted or
a draft discarded just before the damage may therefore be back.

The keys of removed templates (`template_removed`) are not in a backup
either; a recovery reads them from the damaged database and puts them into the
new one, since the next recovery may read the same backup.

A draft without an account (its account was removed) is put back without one,
once: an import adds none that is equal to a draft an account has by then. It counts as a draft in the summary and the reports. The message
it answers is linked again only when that is stored already.

`snapshot_tests.rs` compares both lists with the schema: a new table or column
fails the test until it is backed up or named as left out.

**Secrets.** Passwords, tokens and private keys are in the Keychain and never
in the database, so not in a backup. OpenPGP *public* keys: those the user
added are backed up; those learned from `Autocrypt` headers, like S/MIME
certificates, come back with the mail. A backup has drafts, signatures and
unsent mail in plain text, like the database, and like it can be read by its
owner only (0600 in a 0700 directory).

**Outside the database** and so untouched by its damage and not in the file:
the app's settings (UserDefaults), imported themes (`<data>/themes/`), the
activity log.

### File

`RIMUBKUP`, the format version (u32), then one zstd stream: a header line
(time, versions, sizes, highest row ids), the data as JSON (`data.rs`), each
file once under its BLAKE3 hash, and a last line with the hash of all of it and
how many files were left out, by reason. A
file that is cut short or changed anywhere is refused as a whole. Row ids are
not used across databases: accounts go by address, folders by server name
(then role), messages by `Message-ID`, files by hash.

A field may be added at any time (older files read with its default). Any other
change needs a new format version and a step in `format::STEPS` that turns the
older JSON into the newer. `tests/fixtures/backup-v1.rimubackup` is frozen and
must always be readable. A file of a newer format is refused with that reason.

Limits: 100 MiB a file, 1 GiB and 10 000 files in all, 64 MiB of JSON. A file
over a limit, gone from the disk or unreadable is left out and counted
(`missing_files`), by reason (`OmittedFiles`; an earlier version noted no
reasons). A template's file that cannot be read has no known hash and is named
by a mark instead (`TemplateFileData::missing`). Only the result of the export
that made it also names these files (`omitted_files`: a filename with the
draft's subject or the template's name as `owner`, once for each of them that
has the file, or an unsent message's subject); the file has no such list and
the log gets no names. A draft or template comes back without
such a file and a message of the outbox not at all; the summary of a file says
how many there are (`without`), and the reports of an import and a recovery
which were lost (`LostFile`). Those are counted by draft, by account and
message, and by template, not by file: several may have shared one. Rimu's own
backup is completed with files still on this Mac, and in a recovery with those
of the automatic backups, so only what is in none of these is lost.

### Automatic backups

A thread of `rimu-ffi` looks two minutes after the start and every hour. When
the newest backup in `<data>/backups/` is 20 hours old and the data changed, it
writes `rimu-YYYYMMDD-HHMMSS.rimubackup`; the newest 7 stay. Before a schema
migration `Store::open_with_backups` writes one ending in `-before-update`; the
newest 2 stay. The data is read in one read transaction on a read-only
connection, so writes go on. The file is written under a temporary name, read
back and checked, and only then renamed and older ones deleted. When a table
cannot be read no backup is made: one with holes would push out a whole one. An
empty store makes none either.

### Export and import

An export is the same file. An import merges, in one transaction, after an
automatic backup of the present state. What is there always wins: only empty
names and signatures are filled, entries the store has are skipped, a template whose
name is taken becomes "Name (2)", a rule whose name is taken by a different one
that was there before is added switched off. A draft is equal by its `Message-ID`, or by recipients,
subject, text and files; an unsent message by its raw message, sender and
recipients. Two entries of one file are two, however equal they are: each entry
of the store stands for one of them only. A file that a draft has twice comes
back twice, in its place and with its content id each time. Importing a file twice adds nothing; files of templates
that neither the store nor the file has are reported each time. Templates are
equal only when their files are, by name and by hash; a backup may know the hash
of bytes it lacks, and a file that is gone on either side still has its name.
Among "Name", "Name (2)" and so on, one with all the files comes before one
that lacks some.

An imported file is untrusted. Besides the limits: addresses, host names,
message ids, file names and MIME types are checked or cleaned, and rules are
kept whole or not at all (`validate.rs`); files are stored under their own hash
or a random key, never under a name from the file; quoted HTML of drafts is
sanitized as for sending; OpenPGP keys are added as if by hand. **An account
the file adds has no servers.** They are only returned
(`accounts_to_sign_in`), because a password typed or found for that address
would otherwise go to whatever host the file names. A draft keeps its
`Message-ID` only if it is one Rimu gives to drafts and the store has nothing
under it, so a file cannot make Rimu replace a message on the server.

**The outbox is held.** Restored messages, whatever state they were in, are
failed ones whose error starts with `MAY_HAVE_BEEN_DELIVERED`: nothing sends
them but the user. One whose `Message-ID` is stored already (its copy in Sent)
is skipped.

**Ties to mail.** A snooze or a draft's reply target whose message is not
stored waits in `waiting_snooze` or `waiting_draft_link` (migration 0062) and
is tied by ingest. A snooze that waits 30 days past its time is dropped. A
reply sent before its original is back still names it in `In-Reply-To`.

### Damage

`StoreError::problem()` and `CoreError::problem()` tell apart: damaged, written
by a newer Rimu, no permission, disk full, in use (the search index's lock is
what one process at a time holds). Only the first is a case for recovery.

The check at every open takes milliseconds on any size: the database is missing
or empty although there is mail; header, page count and schema; every row of
the tables above; the first and last rows of `message` and `mailbox_message`.
It does **not** catch a bad page in the middle of the mail tables, in an index
or in a derived table, nor a changed value that is still a valid one. SQLite
reports most of these when it reads the page (`SQLITE_CORRUPT`, `NOTADB`): the
store notes it (`Store::damage_seen`) and leaves `store/damage-seen`, and the
next open runs `PRAGMA integrity_check`. The mark goes when that finds nothing.

### Recovery

`rimu_core::recover(dir)`, with nothing having the directory open:

1. Copy the damaged database into `store/recovery/` and work on the copy. The
   full check runs; without damage recovery stops, having changed nothing.
2. Read the local-only data from the copy, each table on its own and from both
   ends, and write it as a backup file. Tables with missing rows are noted.
   What was written is not replaced as long as it can be read. When an earlier
   version began the recovery, its plan may say less of the templates, and
   only that is read from the copy again; where the copy says less by now, the
   files that the plan lists (`stray_template_files`) are used.
3. Build a new database beside it: first the salvaged data, then, for the noted
   tables only, the newest automatic backup that is whole. What the user
   deleted since that backup stays deleted wherever the table could be read;
   from a table that could not be read whole, deleted entries may come back.
   Drafts are known by their permanent key, in an account and without one
   (`recovery_drafts.rs`): one that is not among those read stays away with its
   files, unless its own table could not be read whole. One that was read has
   the files its own row lists (`draft.files`), whether or not their table
   could be read; a backup only gives bytes that are not on this Mac. Where a
   row has no list (the table was damaged before migration 0091), a file of
   the backup goes back only into the same draft, by its key or, from before
   the keys, its `Message-ID`, if that was last saved before the second of the
   backup and not since, and the bytes are still on this Mac. Any other file is
   told as lost, of no particular draft (`LostFile::DraftAttachment`); no draft
   is given files because it has the same text.
   Everything read from one database goes in, equal or not; only a permanent
   key says that a row of the backup is there already.
   Where the row of an account could not be read, all that belongs to it is
   read all the same (`UnreadRows`) and the backup says whose it is, by the id
   of the account.
   Unsent messages go the same way, account by account
   (`recovery_outbox.rs`); from before the keys one is known by its raw
   message, sender and recipients in its account.
   Rules act on mail, so one runs again only if it is certain to be what the
   user left (`recovery_rules.rs`). The permanent key says which rule of the
   backup is meant; one that is not among those read stays away, unless the
   table `rule` could not be read whole. Its name and its switch are as they
   were read. Conditions, actions and folders that could not be read come from
   the backup, and the rule is whole only if both have the same
   `rule.revision`. Otherwise, always when there are no keys, and when its
   folder is not there, it comes back switched off with what is known
   of it. One of which no condition or no action is known cannot be stored
   and is counted as unusable. A rule whose own row could not be read comes back as
   the backup has it, in its place in the running order.
   A snooze is known by its permanent key too (`recovery_parts.rs`): with the
   mail unreadable the row still says until when, and the backup which
   conversation. One without a row was ended and stays so. The default sender is
   the one in the account's row. An OpenPGP key the user added stays away if
   the list of addresses, or without that the list of keys, does not have it.
   Templates are two tables, put together by the permanent key that both have
   and the backup too (`recovery_templates.rs`). One that was read has the
   files its own row lists (`template.files`), as a draft. Where a row has no
   list, nobody can tell whether the template still had the files of the
   backup, since it does not say when it was saved: they are told as lost.
   One that was not read comes back from the backup with the files still listed
   for it, unless `template_removed` says that the user removed it. No two are merged, however equal they are, as an
   import does it: each keeps its key and its name. Only when one from the
   backup has the name of one that was read, it gets a number after it. The
   files listed for one the backup does not know are told as lost. In a
   database or a backup from before the keys, without the list of templates,
   files go back only to the one with
   exactly the files listed when no other had any of them. Every other file is
   told as lost and its template comes back without it: a file must not end up
   in a template it did not belong to.
   A file that a draft, an unsent message or a template of either still names
   and that is gone or damaged on this Mac is taken from the newest automatic
   backup that has it (`fetch_files`): by its hash, or for a template's file by
   its random key, which backups note since the hash went with the file. The
   file keeps that key when it is put back, and templates that shared one go
   on sharing it, so that the same backup can give it back again; an import always gives new keys. Only
   bytes are taken this way, no rows. The exception is a template's file that
   can be read but has wrong bytes: nothing on this Mac knows its right hash,
   so it stays as it is, without a word.
4. Move the damaged files to `<data>/damaged/<time>/`, delete the search index
   and the vectors (they name messages by row id), put the new database in
   place.

Each step can be repeated, and until the last one the store reports `Damaged`
instead of making an empty database. The damaged files are never changed or
deleted, and no backup is.

Accounts keep their ids and servers here, as the data is Rimu's own. All other
new ids start above the old ones (`account_id_floor`, `mailbox_id_floor`,
`message_id_floor`, with a margin), because the app remembers some outside the
database.

**Little is downloaded again.** The new database lists the message files on
disk (`kept_file`: hash, size, `Message-ID`). Sync asks for `RFC822.SIZE` as
always and, where a size fits, for the `ENVELOPE`; when size and `Message-ID`
fit exactly one file, the message is stored from it (`SyncReport::kept`).
Messages without a `Message-ID` are downloaded. Files nobody took are deleted
after 60 days. Rules do not run on this mail, as on any first download.

## Search

- A Tantivy document is written once per message and never rewritten. It holds
  only immutable content: subject, body, addresses, attachment names and text,
  date, account, has-attachment, size, and the message row id as a fast
  field. Hidden recipients have a field of their own that only `bcc:`
  searches; adding it and the size changed the schema, so an index from
  before is built again once.
- The index can always be built again from the store. When it opens with
  another schema than this build's, or damaged (a missing, cut or garbage
  file, or one in a format this Tantivy cannot read; `damage.rs`),
  `SearchIndex::open` empties its directory and creates it anew. Whenever an
  opened index holds no message, `Core::open` queues every message for it
  again, so a start that ended between the two is made good by the next.
  The directory is emptied only under Tantivy's writer lock, and never for
  an error that is not damage (the lock held by another process, no
  permission, a full disk): that one is returned. Damage inside a file whose
  end is intact is not looked for, since that means reading the whole index.
- The name of the text analyzer (`ANALYZER` in `rimu-search/src/schema.rs`,
  now `words-2`) is the version of the way text is cut into terms. It is
  part of the stored schema, so raising it makes every existing index be
  built again as above. Raise it whenever the analyzer gives other terms for
  the same text.
- The app indexes what is waiting on a background thread at launch, 100
  messages at a time (`crates/rimu-ffi/src/index_refill.rs`), so an emptied
  index fills again without a connection. The queue starts with the mail
  stored last. While that thread works, a sync round or new mail takes one
  batch and goes on, instead of waiting for the whole mailbox; a search
  meanwhile finds what is indexed so far.
- Words (`rimu-search/src/words.rs`): text is cut at everything that is
  neither a letter nor a digit, lower-cased, Latin diacritics folded and ё
  written as е. Chinese, Japanese, Korean, Thai, Lao, Khmer and Burmese have
  no spaces around every word, so their characters are indexed one by one
  and in overlapping pairs, and a word of the query is a phrase of its pairs
  (請求書 is 請求, 求書), a single character itself. Such a word is found
  inside any longer text and takes no typos or completions. Where a field
  has no word positions (people, attachment names) all pairs must occur.
  Index, query and highlighting cut text with the same code. A line break
  inside a word separates it.
- Mutable state (folder, labels, read, starred, answered, forwarded,
  snoozed) is not in the index.
  `in:`, `label:`, `is:unread` and similar filters are resolved by the store into a
  bitset of message ids, kept in memory per mailbox and updated on change
  events. The Tantivy collector and the vector scan both take that bitset as
  an allow-list. Moving or flagging a million messages never re-indexes.
  `in:` finds a folder by its role and by its name: a word for a role
  (`MailboxRole::named`: "spam", "junk", "bin", "archive") finds the folder
  with that role whatever the server calls it, and any folder with the text
  in its name matches too. In an account without an archive folder,
  `in:archive` is All Mail without the inbox (`filters.rs` in `rimu-core`).
  `label:` takes a whole name in Gmail's spelling (`rimu-store/src/labels.rs`).
  Renaming a folder rewrites both in saved searches, inside groups too.
- Groups (`rimu-search/src/tree.rs`): a query is a list of things that must
  all hold, and each goes to the list for its kind, as fast as before:
  words, exclusions, filters, and state filters that make the one
  allow-list. A group that says the same without its parentheses is written
  out there. What only parentheses can say (alternatives with a filter or
  a group among them, the exclusion of several things together) becomes a
  tree of "all of" and "any of"; "not" is carried down to the terms, so
  `-(is:read label:work)` is "unread, or without the label".
  A state filter in a tree cannot be part of the allow-list. The store
  resolves each to a set of its own (`GroupSets`), and a query over the
  message id (`allowed.rs`) puts the set where the filter stands
  (`group_query.rs`). Filters in a tree give no score.
  In 300,000 messages a group with one or two sets takes 10 to 20 ms
  (`rimu-search/tests/speed.rs`).
  For messages found by meaning the same tree is read with every plain word
  as true: `(budget is:starred) OR from:anna` keeps the starred ones and
  Anna's, whatever their words.
  Trash and Junk: a mailbox named outside a tree shows them, as ever. One
  named in an alternative shows them for that alternative only
  (`GroupSets::hidden`): `(in:trash OR from:anna)` is all of Trash, and
  Anna's mail elsewhere.
- Indexing runs as mail downloads: sync writes the raw file and rows, then
  queues the message. Keyword indexing is immediate, embedding runs
  newest-first at low priority: `Core::embed_step` embeds a few messages
  (subject plus about the first 700 characters) and flushes the vector
  store, so the pass can stop at any step and continues after a restart.
  A message purged while it is being indexed or embedded does not come
  back: `index_pending` checks its batch against the store after adding it
  and deletes what is gone before it commits (a purge after that check
  queues its own deletion after the additions, and the one index writer
  orders them), and an embedding step writes vectors, under the vector
  store's lock, only for messages still in the committed index (a purge
  commits its index deletion before it removes vectors under that lock).
  The macOS app drives it in the background (`AppModel+MeaningIndex`): one
  step of 16 messages at a time on a utility-priority thread, with the
  model run on that thread on one core (about 20 messages a second on an
  M1 Max, against about 120 with every core busy), paused on battery, in
  Low Power Mode and under thermal pressure. The vector store is locked
  only to list what is missing and to write a step's vectors, and the model
  takes one message at a time; a search raises a flag that ends the step
  after the message it is on, so a search waits about 50 ms at most. A
  message without text gets a zero vector, which marks it done and never
  matches.
- The embedding model is loaded on first use (`LazyEmbedder`), not when
  the core opens. A search over a store without vectors does not embed
  its query, so it never loads the model.
- Query language, expansion weights, RRF and snippets follow the earlier
  search tool the code was ported from. The language is described in the
  README of `rimu-search`; `lexer.rs` turns `NOT` and groups
  (`from:(a OR b)`) into the tokens of the longer spelling where there is
  one, so the parser and the rewriting of folder names see one form. The
  macOS app reads the same grammar for its filter chips and hints
  (`SearchQueryReader.swift`, `SearchHintWord.swift`); a change to the lexer
  needs one there. A date such as 3/4/2023
  that could start with the day or the month starts with the month.
- Ranking by relevance has two strict groups: keyword hits (anything the
  keyword query matches, including typo expansions, also when found by
  meaning too) before meaning-only hits, with the RRF order (keyword rank
  plus meaning rank) kept inside each group, so a word match that is also
  close in meaning rises. Before fusing, each ranking puts the newer
  message first among near ties (`prefer_recent_among_near_ties`: keyword
  scores within 10% of the best of a run, similarities within 0.01), and
  equal fused scores go to the newer message. While mail is still being
  embedded, a message without an embedding has no meaning rank yet and can
  sit below an identical older one that has. A semantic candidate missing from the keyword top list is
  checked against the keyword query, so it is never mislabelled
  meaning-only. The first 2000 keyword hits of a relevance search are ranked
  this way whatever page is asked for, and the hits after them follow in
  plain keyword order, so pages are stable across the group boundary and
  reach every match.
  Date orders stay one mixed list; every hit carries `meaning_only`.
  Equal dates are ordered by message id inside the index as well, so the
  pages of a date order (and of a search with only filters, which is newest
  first) never skip or repeat a message. A page costs one pass over the
  matches: in 300,000 matching messages about 5 ms for the first and 100 ms
  for the last (`rimu-search/tests/speed.rs`, an ignored test). What
  narrows a search holds for the hits found by meaning too: the state,
  date, attachment, size and account filters, exclusions, groups, words behind a text
  operator (`from:`, `to:`, `subject:` and the others) and quoted phrases
  (`restriction_clauses`). Only plain words are replaced by meaning, so
  `from:anna OR budget`, with one plain alternative, narrows nothing. The
  total is the keyword count plus the meaning-only candidates.
- Corrections (`rimu-search/src/correct.rs`, `Expander::correction`): a
  plain, unquoted one-token word is corrected when its exact term has no
  postings, no same-stem variant is indexed, it is not the prefix of an
  indexed term while being typed, and it has 4+ characters and no digit.
  Numbers (any word with a digit) and e-mail addresses and domains
  (`rimu-search/src/typos.rs`) are never searched with typos, whether they
  match or not: one digit off is another order. "Used" is the
  indexed term within the typo distance with the fewest Damerau-Levenshtein
  edits, then the same length as the typed word (`tset` is `test`, not
  `set`), then the most messages the search may use, then the lexicographically
  smallest: always one of the searched terms.
  Results return the (typed, used) pairs in query order; a quoted word is
  searched literally and never corrected.
- The word being typed (the last one, from two characters on) matches every
  indexed word that starts with it. The 24 best expansions are scored as
  terms of their own; when completions are left over, a dictionary range
  query (`rimu-search/src/prefix.rs`) matches all of them with one low score
  per field, so they are found and counted, newest first among themselves.
  A completion no more frequent than the ones left over is not singled out
  either. In 300,000 messages of made-up words a two-letter start takes
  about 85 ms, three letters under 20 ms, and the start "10" of 300,000
  different numbers 190 ms.
- Highlighting: the query builder records every index term it searches
  (`HighlightTerms` in `rimu-search/src/build.rs`: the typed word, its
  stems, completions and typo corrections; a quoted phrase also as a whole;
  `inv*` for a start whose completions were all searched without a list)
  with the field it was searched in. A term is highlighted only where it was
  looked for (`HighlightScope`: a plain word everywhere, `from:` words in
  the sender, `subject:` words in the subject, `attachment:`/`filename:`
  words in attachment names; recipients nowhere). `Highlighter` matches
  text against those exact terms, cutting words as the index analyzer does,
  so a match is always a whole word as written ("invoice" lights up
  "Invoices"), or the searched word inside a text without spaces. A search returns the lists per place (`SearchHighlight`);
  `mark_text` cuts app-drawn text (subject, sender, preview, file name) into
  matched and unmatched pieces, and `Core::render_message_marked` wraps the
  matches of a body in `<mark class="rimu-match">` (`rimu-render`'s
  `matches` module works on the sanitized HTML's text nodes only, never in
  tags, attributes, `<style>` or character references; a word split across
  tags is not matched). A meaning-only hit's excerpt is not highlighted.

### Text in scans

Pictures and PDFs made of pictures are found by the words on their pages.
The recognition is the system's (Vision) and done by the app; everything
else is in the core (`rimu-core/src/scans.rs`, `rimu-store/src/scans.rs`,
`rimu-extract/src/scan.rs`).

- Indexing never waits for it. `index_pending` puts a message's attachments
  that may be scans into the queue (`scan`) and indexes the message at once.
  `Core::recognize_step` works through the queue in the background, newest
  mail first: it reads the file from its message, hands it to the
  `TextRecognizer`, stores the text and indexes the message again. The text
  is added to the attachment's own (`att_text` in the index), so searching,
  excerpts and highlighting treat it like any attachment text, and it shares
  the message's 200,000 characters with it.
- What may be a scan: a PDF whose extraction gave no text, or fewer than 60
  letters in different words (scanning apps print a line of their own on
  each page). Not one that needs a password (`Extraction::Locked`), overran
  the parser's time or found it busy; the last comes again when its message
  does. A picture (JPEG, PNG, TIFF, HEIC, GIF, WebP, BMP) of 10 KiB to
  30 MiB with at least 200 pixels on the shorter side and 250,000 to 100
  million in all, read from the header (`picture.rs`); the type is told by
  the content. At most 20 attachments of a message, 30 pages of a file.
- Left out: a picture shown inside the text (inline or with a `Content-ID`)
  when one of the same type and size in bytes is in more than three
  conversations, which makes it part of a signature or a newsletter; and
  mail that is only in Trash or Spam, which stays in the queue and is read
  if it is moved out.
- Old mail: migration 0063 fills the queue from the `attachment` table by
  type, name and size, without reading a file. Whether an old PDF has text
  is not known then, so it is marked (`check_text`) and parsed when its turn
  comes. The migration also queues for the index the messages with a kind of
  file whose text was not read before (legacy Office, iWork, zip).
- One file is read once: the text is kept by the hash of the file, and a
  message whose file is known gets the text without recognition. A rebuilt
  index or a reindexed message takes the text from the store.
- A file that ends the app: `start_scan` counts the attempt and commits
  before the file is handed over. Without an answer the file waits behind
  all others (`scan.started`), and after the second time it is given up. The
  answer `Failed` counts the same way. `TryAgain` (the app quits, the Mac
  saves power) takes the attempt back and ends the step.
- Locks: one step runs at a time, and nothing of the store or the index is
  locked while a file is read. `index_gate` is held only for the two short
  writes that queue messages for the index (`start_scan`, `finish_scan`):
  otherwise a message being indexed without the text could be marked as
  indexed after it was queued. An answer for a message purged meanwhile
  finds no row and is dropped; the reindexing after it is checked against
  the store like any other (see above).
- Encrypted mail: its attachments get rows only while "Search encrypted
  mail" is on and the message opens, since only then are they listed at all.
  The setting is asked again before a file is handed over (`Core::keepable`).
  Turned off, relisting the message deletes its attachment rows and with
  them its scans and their text, also when the answer is still to come. A
  message whose key is not there now is passed over, in memory, until the
  keys or the setting change.
- Not read: pictures and PDFs inside zip files.

## List previews

The preview is the first 200 characters of the body text
(`preview_of` in `rimu-mime/src/text.rs`), stored in the message's row.

- Some senders put a whole HTML document in the `text/plain` part. When
  such a part starts with `<html` or `<!doctype html` (any letter case,
  after white space and invisible padding), `parse_message` converts it like
  an HTML part, so the preview, the search text and the plain-text part of a
  reply's quote hold no tags. `parse_message_uncapped`, which turns drafts
  and queued mail back into editable text, keeps the part as written, and
  the reader still shows it as the plain text it is declared to be.
- Others leave single tags in their plain text: a `<link rel=stylesheet …>`
  before the first word, a `<br>` for a line break, `<details>` in a notice
  written in Markdown. The preview leaves them out
  (`rimu-mime/src/stray_tags.rs`), with comments and the content of a style,
  a script or a title. Only names of HTML elements count, and tags go only from
  a text in which one of them can be nothing but markup: it has attributes,
  breaks the line, is a comment, or is one of a pair that touches the text it is
  around. Even there a tag that stands in its sentence like a word, with a space
  before it and a space or a full stop behind it, stays, unless its partner does
  not stand like that. So `<anna@example.com>`, `<https://…>`, `List<string>`,
  "put <html> first" and anything in backquotes stay (a code span may run over a
  line end within its paragraph), and so does `<b> $42 </b>`, which looks the
  same as "between <b> and </b> it is bold". A `<br>` always counts as a line
  break. The body text keeps every tag: the reader, the search text and
  quotes show what was sent. Text converted from HTML, whichever type it was
  sent as, is not touched: its brackets were written out (`&lt;`) to be read.
- Previews stored with such tags are corrected in the background: migration
  0086 puts each message with a possible tag in its preview on the list of
  messages to read again (see "Charsets").
- Previews of whole HTML documents stored before are put right once per store by `Core::open`
  (`rimu-core/src/stored_html_preview_repair.rs`, recorded in the setting
  `stored-html-preview-repair`). Only messages whose preview starts that way
  are read from disk; a changed one is queued for the keyword index and the
  system's search again. One that cannot be read is logged and not tried
  again. Encrypted mail is left to `relist_encrypted_mail`, because no key
  is loaded yet at that point. The vector for search by meaning is not
  recalculated: the vectors are not open yet then, and embedding passes
  over a message that has one.

## Charsets

Headers and file names are converted by `mail-parser`, and so is a text part
with a declared charset. `rimu-mime/src/charset.rs` adds three cases: an HTML
part whose `Content-Type` names no charset is read in the one its `<meta>` tag
names, unless the text is valid UTF-8 already; text in ISO-2022-KR or
HZ-GB-2312, which nothing here converts, is read as UTF-8 so its Latin letters
stay; and a text attachment is handed to the extractor in UTF-8 when its
declared charset says something (UTF-8, ASCII and Latin-1 are written by
programs that did not look, so those are still guessed from the bytes). Text
that is not UTF-8 and names no charset anywhere is not guessed in bodies and
headers.

Until migration 0051 the Chinese, Japanese and Korean charsets and code page
866 were read as UTF-8, so stored rows, the keyword index, the vectors and the
system's search held garbled text. Stored mail is corrected once:

- The migration lists candidates in `garbled_text` by one look at the rows, no
  files: a subject, sender's name, preview or attachment name with U+FFFD, with
  the ESC character (ISO-2022-JP is plain ASCII, so it had no U+FFFD), or with
  letters from U+0100 to U+03FF or U+0460 to U+07FF, which two bytes of Chinese
  or Korean make when they happen to be valid UTF-8. Ordinary mail in some
  alphabets (Polish, Greek, Arabic) is listed too, read once and left alone.
- `Core::repair_garbled_text_step` takes the newest few from the list, reads
  their files and compares. A message that differs leaves the keyword index and
  the vectors, then one short transaction corrects its row and the garbled names
  of its people in the address book, queues it for the indexes and the system's
  search, and takes it off the list. Flags, dates and threads stay. Cut short
  anywhere, the message is still on the list. One that cannot be read is logged
  and dropped from it.
- An encrypted message keeps its fixed preview; its outer subject and sender are
  corrected while "Search encrypted mail" is off. While it is on, the message is
  left to `relist_encrypted_mail`, which needs the keys and corrects the subject
  and preview but not the sender's name.
- The app runs the steps on a background thread at launch
  (`crates/rimu-ffi/src/garbled_text.rs`, 50 messages at a time), the CLI before
  it indexes after a sync. Lists on screen show the corrected rows at the next
  refresh.
- Not found: a message whose row looks fine and whose garbled text is only
  further down the body, in a recipient's name or in an attachment. It reads
  right when opened, but search holds its old text.

## System search

Mail is also listed in the operating system's search: Spotlight on macOS
(Core Spotlight). The core does not know the system's API. It keeps the
books and hands out work; the app moves messages into the system's index.

- What is listed: what a conversation shows. A message with a copy outside
  Trash and Junk that is not a draft (`hidden_from_threads`). Per message:
  subject, senders, `To` and `Cc` recipients, date, the account's address,
  the list preview and the body as plain text (the parser's cap, 100,000
  characters). Attachment text is not listed.
- Books (`crates/rimu-store/src/system_search.rs`): `message.system_search`
  is 1 once the app reported the message as handed over. `system_search_removed`
  holds ids the system must drop: a message deleted by `purge_orphans` (a
  server deletion or a removed account) while it was listed, and a listed
  message that became hidden (moved to Trash or Junk), which is noted and
  unmarked by `withdraw_hidden_from_system_search`. A message restored from
  Trash waits again on its own. An encrypted message whose row was rewritten
  (`relist_message`: "Search encrypted mail" or a key changed) is noted and
  unmarked too, so the entry with the old preview goes even if the message
  is trashed or deleted next. While a message has a note it does not wait
  and is not marked as listed: a batch read before the change and handed
  over after it is dropped at the next pass, and the message is fed again.
- The feed across the bridge: `systemSearchBatch(limit)` returns the next
  waiting messages, newest date first, read from their raw files (a message
  whose file cannot be read is returned with the store's subject, sender and
  preview, so the queue always drains); `markSystemSearchListed(ids)` after
  the system took them (an id deleted meanwhile gets a removal note instead);
  `systemSearchRemoved(limit)` and `forgetSystemSearchRemoved(ids)` for
  removals. Every step can be repeated after a crash.
- Token: the one-row table `system_search` holds a token the app also stores
  inside the system's index (Core Spotlight's client state). When they
  differ (the system's index was lost, the data directory was replaced or
  wiped), the app empties the index and calls `resetSystemSearch(token)`,
  which clears the books so everything is fed again. Switching the feature
  off empties the index and resets with no token.
- Opening a result: the system hands back the item's identifier,
  `message/<id>`; `messageRow(id)` gives the row to open, or nothing for a
  message that is gone.

## Sync

- Per account: one supervisor task, one IDLE connection on the inbox, one
  worker connection for everything else.
- A dropped IDLE connection reconnects after a growing wait (5 seconds
  doubling up to 5 minutes). "Receive Mail" (`refresh_push`) cuts the wait
  short and starts it over at 5 seconds; on a live connection it leaves IDLE
  and syncs the inbox again, which also finds a connection that died quietly.
  Every attempt is announced when it starts (`PushConnecting`), so the app
  shows "Connecting…" instead of a wait that has passed, and the app asks
  for a check whenever the computer wakes from sleep.
  An attempt that has not reached its first inbox sync is given up and started
  again at once: one that stalls (a connection that died while the computer
  slept) would otherwise wait out time limits of up to five minutes, which do
  not count time asleep, with nothing listening for the request.
- Every IMAP connection is encrypted before anything is said on it.
  `account.imap_security` (`ImapSecurity`) says how: `tls`, from the first
  byte, or `starttls`, for a server that offers TLS only so. It is stored,
  not worked out from the port each time, so a server on an unusual port can
  use either and accounts from before the column keep TLS whatever their
  port. Where only a port is known (`Store::set_imap_server`, a `ServerInfo`
  without `imap_security`, as the app's "host · port" fields give) 143 means
  STARTTLS and every other port TLS. SMTP has no such setting: 465 is TLS,
  every other port STARTTLS. All connections (rounds, delivery passes, the
  inbox watch, folder changes, the sign-in check, the CLI) go through
  `connect_tls`. With STARTTLS (`rimu-sync/src/starttls.rs`, own code) the
  client reads the greeting and sends `CAPABILITY` and `STARTTLS`, nothing
  else. A server that does not offer or refuses it, that greets with
  `PREAUTH` or `BYE`, or that sends anything after its OK in clear (response
  injection) is dropped with `ConnectProblem::NotSecure`; injected bytes that
  arrive later fail the TLS handshake. The certificate check and time limits
  are those of TLS from the first byte, and nothing said in clear is kept:
  capabilities are asked for again in the session.
- First sync is newest-first across all folders, so recent mail is searchable
  within seconds. Full bodies are fetched with `BODY.PEEK[]`.
- Messages are listed by their `Date`. One without a readable date, or
  dated more than a day ahead, gets the time the server received it
  instead (INTERNALDATE, asked for these alone; `date_by_arrival`), so it
  neither sinks to the bottom nor stays on top.
- A copy marked `\Deleted` counts as gone (`UID SEARCH UNDELETED`): a server
  without MOVE and UIDPLUS keeps moved mail in its old mailbox that way.
- Without MOVE a move is a COPY and then a deletion, and may stop in between:
  the answer is lost and the user undoes the move, or the deletion is refused.
  Each such COPY is noted before it is sent (`copied_move`, migration 0067),
  with the original's place, then with the UID the server names in the
  answer to it (`COPYUID`); the note goes when the move is done
  (`copied_moves.rs` in rimu-sync). Sent again, a move whose copy has a name
  goes on after the COPY, also when the server has MOVE by then. When it was refused for good, the next sync removes
  that copy, but only while the server still shows the original, not marked
  deleted: without it the move was done, and the copy is the message. A copy
  the server did not name is never removed, since nothing tells it from
  another client's: a duplicate is better than lost mail. The sync reports
  its mailbox once (`SyncReport::copies_left`), if a second copy is there
  that was not known in it before the COPY (`copied_move.known_uid`).
- Order: a flush and a sync of one account overlap, so what a sync did not
  find in a mailbox may have been put there since it opened it. Both take
  numbers from one counter in the store, not from the clock
  (`reading_order.rs` in rimu-store, `reading_clock`, migration 0069): a
  mailbox keeps the number its last whole reading (`Visit::Searched`) began
  with (`mailbox.read_at`), an action the number of the server's last word on
  it (`action.answered_at`). Whatever is concluded from a copy that is not
  there compares the two: an undo that waits, a copy left by a move, the
  purge, and mail that waits for the rules. For the same reason a sync drops
  only copies that were stored before it opened the mailbox. Drafts need no
  number, as the server is asked again before one is dropped.
- A mailbox's UIDVALIDITY is stored before the first copy of a download
  (`Store::begin_mailbox_generation`, with `uidnext` 0 marking the download
  unfinished, `Mailbox::download_finished`); the whole cursor is written
  when the download ran to the end and every FETCH of it was answered OK.
  async-imap 0.12 ends the answer of UID SEARCH, UID FETCH, UID STORE and
  UID EXPUNGE at the tagged line without reading its status, and at a
  closed connection as if the answer were complete, and reports an APPEND
  refused before the server asked for the message like a broken
  connection (`Error::Append`). So these commands are read in
  `rimu-sync/src/commands.rs` (and STORE and EXPUNGE go through
  `run_command_and_check_ok`), which insist on the tagged OK: a NO or BAD is
  a refusal, a closed connection `ConnectionLost`. Copies are removed only
  after a UID SEARCH answered OK (asked even when EXAMINE reports an empty
  mailbox). A refused SEARCH leaves the mailbox as it is; a refused FETCH
  keeps the messages that came whole before the NO (Gmail and Exchange
  answer NO when one message cannot be read) but not the cursor; either
  way the pass goes on with the next mailbox and the rest is asked for
  again next time. A stored copy whose message file is missing or damaged
  is fetched again even in a mailbox that did not change, and on Gmail its
  body is downloaded, not linked (`Store::copies_to_download_again`); a
  pass that got no body for it does not lead to another try. A mailbox the
  server refuses to open (EXAMINE answered NO or BAD: a shared folder
  without access, one that cannot be opened just now) waits for the next
  pass too: its mail and cursor stay as they are, it is logged by name and
  counted in `SyncReport::mailboxes_refused`, and the others are synced. A
  refused STATUS only leaves the mailbox out of the progress. When the
  Inbox is refused, or every mailbox, the others are still synced and the
  round then fails with that refusal, since the account is not up to date;
  the inbox watch, which has no mailbox to IDLE on, fails at once. Lost
  connections and time limits always end the round. A later pass that finds
  another UIDVALIDITY resets the mailbox (its copies and their queued actions go)
  whether or not its download had finished, and an interrupted download
  goes on without fetching again what it stored. Copies an earlier version
  left without a UIDVALIDITY (an unfinished first download) are dropped the
  same way when one has a UID at or above the server's UIDNEXT. Otherwise
  they are checked without downloading bodies: for every stored copy and
  every UID a queued action names, `UID FETCH (UID RFC822.SIZE ENVELOPE)`
  (with `X-GM-MSGID` on Gmail) must give the stored size, `Message-ID` and
  Gmail id (a copy the server no longer has is passed over, a UID an action
  names must be there), and the FETCH must be answered OK (it is read in
  `commands.rs` like the others, so a closed connection is an error). A
  refused check that showed no difference adopts nothing and drops nothing:
  the mailbox is left as it is for the next pass. When all match, the copies are
  taken as of the server's current UIDVALIDITY, which is
  stored, and their held actions go out on the next flush; any difference
  resets the mailbox (its actions are rolled back) and it is downloaded
  again (on Gmail mostly linked by Gmail id). Two different messages at a
  UID with the same size and `Message-ID` would pass; a server whose
  `ENVELOPE` or `RFC822.SIZE` differs from the stored message makes the
  check fail safe, at the price of a new download of that mailbox.
  When another pass changed the mailbox meanwhile, a pass's writes are
  refused (see "Fences" under "Store"): a full pass that took a FETCH answer
  under the old UIDVALIDITY stores neither those copies nor its cursor in a
  mailbox the inbox watch has reset and downloaded again under the new one.
- Resync uses QRESYNC when the server has it, CONDSTORE (`CHANGEDSINCE`) plus a
  UID list diff when it does not, and a flag scan as the last resort.
- Gmail over IMAP: every label folder is still walked, but before a body is
  downloaded the message's `X-GM-MSGID` is checked against the store, and a
  known message is only linked as another copy. Reading `X-GM-LABELS` from
  All Mail alone would save the folder walks too; not done yet.
- Gmail labels: adding one is `UID COPY` into the label's mailbox (Gmail
  gives the message the label and answers with `COPYUID`). Removing one is
  `UID STORE -X-GM-LABELS` on a copy of the message in another mailbox (All
  Mail first): inside the label's own mailbox Gmail answers OK and changes
  nothing, as checked against a real account. It is never `\Deleted` plus
  expunge, which deletes the message for good under some account settings. Servers without `X-GM-EXT-1` refuse a removal and it is
  rolled back.
- A new folder or label is `CREATE` over a short connection of its own
  (`create_mailbox`), with the name written in modified UTF-7 (own code); the
  store gets the mailbox at once so a move or label can follow. Creating
  inside another folder, renaming and deleting are in "Folder management".
- A folder or label deleted or renamed elsewhere is retired: after a
  successful `LIST "" "*"` (the same answer the pass syncs from), each
  stored mailbox it does not name is deleted with its copies
  (`Store::retire_mailboxes`, one transaction) before any mailbox is synced,
  and `SyncReport::mailboxes_retired` counts them. The messages stay until
  the purge at the end of the pass, so one that is still somewhere else
  (another folder, a renamed folder under its new name, All Mail on Gmail)
  keeps its row and its place in the search index; the rest leave the store
  and the indexes like any expunged message, and the sidebar counters follow
  by trigger. A rename is not detected: the new name is a new mailbox whose
  mail is linked by Gmail id (Gmail) or downloaded once more and matched to
  the stored message by its bytes (elsewhere). Nothing is retired when the
  LIST fails, when its answer has no Inbox (not the whole account), or for a
  mailbox read only after LIST was sent (a folder the app just created). A
  mailbox is kept while local work waits on it (a pending queued action
  from or into it, a placeholder copy) and goes on a later pass. The Inbox
  is never retired; a mailbox with another role (Sent, Drafts, Archive, All
  Mail, Junk, Trash) only when the answer gives that role to another
  mailbox, so a role folder hidden from IMAP keeps its mail while one the
  server renamed (or Gmail's names after a language change) is replaced.
  A rule whose label or folder was retired is skipped and reported (see
  "Rules"). Retiring and recording the listed mailboxes happen in one
  transaction (`Store::apply_listing`), which a folder rename or delete made
  by the app during the pass turns into an update of known rows only (see
  "Folder management").
- Mailbox names stay in the store as the server lists them (modified UTF-7),
  so commands send them back unchanged. The bridge decodes them for the app
  ("Счета", not `&BCEERwQ1BEIEMA-`), and `in:` matches the decoded name as
  well as the listed one (`rimu_store::decode_mailbox_name`).
- Threads come from `X-GM-THRID` when present, otherwise from
  `References` / `In-Reply-To` (own code).
- Sending goes through the outbox with an undo delay chosen by the caller
  (`send(draft, savedDraftId, undoSeconds)` across the bridge; the app's
  "Undo send" setting, 0 for none) or at a time the user chose
  (`send_scheduled`, see "Scheduled send"), then SMTP (always
  encrypted: implicit TLS on 465, mandatory STARTTLS otherwise; EHLO gives
  `[127.0.0.1]`, not the computer's name, which would reach every recipient
  in the Received header), then an
  append to Sent unless the server does that itself (Gmail, and Microsoft's
  `smtp-mail.outlook.com` and `smtp.office365.com`). The append, at
  the next sync pass, goes to the mailbox that pass's LIST gives the Sent
  role, never to a stored Sent the listing lacks (replaced, deleted or
  hidden; it stays while its placeholder waits): without a listed Sent the
  message waits for a later pass, and only an account that never had a
  Sent mailbox drops the copy. An append refused before or after the
  message went leaves it waiting for the next pass and the pass goes on,
  as does a message whose stored file is missing or damaged
  (`SyncReport::sent_copies_unreadable`; its entry stays in the outbox as
  sent); a lost connection or time limit ends the pass. Right before
  its SMTP transaction a message is claimed: queued becomes sending in one
  `UPDATE ... WHERE state = 'queued'`, and only the pass whose claim changed
  the row sends it; Cancel, Edit (`CoreError::AlreadySending`, no draft
  left) and Retry no longer take it, and recording the outcome
  (`mark_outgoing_sent`, `fail_outgoing`) acts only on a row still sending.
  The message is read only after the claim: one cancelled or taken back
  since the pass listed what is due is skipped, one whose file cannot be
  read fails on its own with the reason, and the pass goes on with the
  next; only a database failure ends the pass (and the round).
  The envelope (MAIL FROM, RCPT TO, DATA) is sent apart from the message
  data. A 5xx reply parks the message as failed; a 4xx reply, or a broken
  or stalled connection before the end of the data went out, puts it back
  to queued for a retry, since a server never keeps a message whose final
  dot it did not get. A server that hangs up during the data after a 5xx or
  4xx reply (552, too large), or then takes no more of it, is taken at its
  word (`cut_off`: its reply is read before the upload counts as failed, for
  at most a second when the upload just stood still), and so is one that hangs
  up right after such a reply or at the RSET that follows it: the message is
  settled by the reply, and the pass connects again for the messages it has
  not tried (`send_connecting`). Every such reply, to MAIL, RCPT, DATA or the
  final dot, is stored before the RSET goes out: a program that ends while it
  waits for that answer does not forget a refusal and send the message again.
  Messages tried less often
  go first, so one that breaks the connection every time does not hold up
  the others.
  A broken connection, time-out or senseless reply after the final dot
  went out and before the final reply leaves it unknown whether the server
  took it: the message is parked as failed with an error starting "May have
  been delivered; check Sent before retrying." (`MAY_HAVE_BEEN_DELIVERED`)
  and is not sent again unless the user retries. That the server may have it
  is a fact of its own (`outbox.delivery_doubt`, `OutboxItem::in_doubt`): when
  a later attempt is refused, put off or never gets through, the message
  stays in doubt and its error goes on saying so, until the server accepts it
  or the user takes it back. The data goes
  out without its end first; then `outbox.handed_over` is set, on the disk
  before the last bytes leave (`note_handed_over`), so it is known at any
  time whether the server can have the message. When that cannot be
  written, or the row is gone or claimed by another pass, the end does not
  go out. A delivery pass (and the CLI's send) first settles any message of
  its account still marked sending: with the account's send lock held, no
  send of this process owns one, so it was cut off by a crash. One that was
  handed over is parked as above, any other is queued again.
  When the SMTP server is not set, cannot be reached or refuses the login,
  the due mail stays queued with that error on it and is tried again on the
  next round or delivery pass; the IMAP part runs anyway, and the report
  carries the error (`send_error`, next to the counts of what was sent and
  refused before it, bridged in `SyncSummary` and
  `DeliverySummary`).
- Every network step has a time limit (30 s to connect and log in, 60 s per
  command, 5 min per download batch). A timeout drops the connection. An
  upload (a message sent over SMTP, an APPEND of a sent copy or a draft)
  has no limit on its whole length, only 60 s during which the connection
  takes nothing (`upload.rs`); then the server has 10 min to answer over
  SMTP (RFC 5321) and 5 min over IMAP. TLS holds back up to 64 KB at a time,
  so a line slower than about 1 KB/s can still fail.

### Finding the servers

`rimu_sync::find_servers` (`rimu-sync/src/discovery.rs`, bridged as
`findServers`, `rimu account servers` in the CLI) looks up the servers of a
new account's address. The first good answer in this order is taken:

1. the providers Rimu knows (`PROVIDERS` in `setup.rs`), without a lookup;
2. Gmail's or Outlook's servers when the domain's MX records are Google's or
   Microsoft's;
3. the domain's own configuration file, at the address the current draft
   (draft-ietf-mailmaint-autoconfig) requires,
   `https://autoconfig.<domain>/.well-known/client-autoconfig.xml`, then at
   the two older ones, `https://autoconfig.<domain>/mail/config-v1.1.xml` and
   `https://<domain>/.well-known/autoconfig/mail/config-v1.1.xml`;
4. the domain's SRV records (RFC 6186, RFC 8314): `_imaps._tcp` before
   `_imap._tcp`, `_submissions._tcp` before `_submission._tcp`;
5. Mozilla's provider database,
   `https://autoconfig.thunderbird.net/v1.1/<domain>`, and if the domain is
   not listed, the same for its best mail exchange: the host name without its
   first label, then its organisational domain;
6. the guess, `imap.<domain>` and `smtp.<domain>`.

- What the domain says itself (2 to 4) is looked up at the same time, for at
  most 3 seconds (`OWN_LIMIT`). An answer is taken once every better one of
  these sources has answered; when their time is up, the best that came.
- The database is asked only after that, when none of them gave usable
  servers or answered in time, with what is left of 5 seconds for everything
  (`LIMIT`). No failure is an error. A search nobody waits for any more makes
  no further request.
- It is a proposal: it fills the form and signs in nowhere. DNS answers are
  not signed, and a provider's file may name any host, so the result says
  where it came from (`ServersSource`) and whether a server is neither the
  domain nor under it (`outside_domain`, true for most hosted mail). The
  servers must be shown before a password is sent. The Mac app keeps this by
  putting every answer into the form's fields beside the password and leaving
  Connect off until the answer is there; it signs in with what the fields
  hold.
- What leaves the machine: DNS questions about the domain to the system's
  nameservers, and HTTPS GETs through `rimu-net` (public hosts only, generic
  user agent, no cookies, at most 3 redirects, each checked like the first,
  128 KiB) to the domain, its `autoconfig` host and Mozilla. All of them name
  the domain or its mail exchange's, never the address or its local part: the
  optional `emailaddress` parameter is not sent, and `%EMAILADDRESS%`,
  `%EMAILLOCALPART%` and `%EMAILDOMAIN%` in user names are filled in here.
  Mozilla sees a domain, and that of its mail exchange, only when the
  domain's own sources gave no usable servers in their 3 seconds. A domain
  whose own site is down or too slow counts as one that publishes nothing.
- The files are read with `quick-xml` (`discovery/config_file.rs`), which
  expands nothing; a document type, an entity XML does not define, and
  anything too deep, too long or incomplete refuses the file. The first IMAP
  and SMTP server listed with TLS (`SSL`) or `STARTTLS` and password sign-in
  (`password-cleartext`, sent through TLS) are taken; plain ones and those
  with only OAuth or a challenge-response scheme are skipped. Host names must
  be valid names of at least two labels, not IP addresses.
- As an SMTP server's port says how it is encrypted, a listed one on 465 with
  STARTTLS, or with TLS on another port, is skipped too.

## Folder management

Folders (labels on Gmail) are created, created inside another, renamed and
deleted from the app (`rimu-sync/src/mailboxes.rs` and
`mailboxes/{create,rename,delete}.rs`, `rimu-core/src/mailbox_admin.rs`,
`rimu-store/src/mailbox_admin.rs`). Each goes to the server over a short
connection of its own while the app is online; nothing is queued for later.

- Delimiter. `LIST "" "*"` gives each mailbox its hierarchy delimiter
  (`/` or `.`), stored in `mailbox.delimiter` (migration 0034, NULL until
  the next sync lists the mailbox, and for a server without hierarchy) and
  written on every pass, so rows from before the column get it and a
  changed one is followed. `Store::account_delimiter` is the Inbox's, else
  the most common one. A folder's own delimiter, else the account's, else
  `/`, splits its path (`delimiter_for`). A server that marks no archive, spam, Sent, Drafts or
  trash folder gets each from the usual names (`roles_by_name`: "Sent",
  "Sent Items", "Deleted Items", ...), which are compared with the last part
  of the path after the known delimiter, and after `/` or `.` only while it
  is unknown.
- Mailbox ids. `mailbox.id` is an `INTEGER PRIMARY KEY` without
  `AUTOINCREMENT`, so SQLite would give a new row the highest stored id plus
  one, and after the folder with the highest id is deleted (by the user, by
  a sync that no longer finds it, or with its account) the next folder would
  get its id while the app still holds it (an open tab, a selection, an undo
  offer, a done action). Migration 0035 adds `mailbox_id_floor`, one row
  holding the highest id ever issued, seeded with `MAX(id)`. Every insert
  (`upsert_mailbox`, `upsert_listed`, which the listing and
  `create_mailbox_in` use) gives the id `max(floor, MAX(id)) + 1` explicitly
  in its own transaction (`next_mailbox_id`), and the trigger
  `mailbox_id_issued` moves the floor up and aborts an insert whose id is not
  above it, so a future insert that leaves the id to SQLite fails at the
  first reuse instead of reusing quietly. An upsert that only updates a row
  fires nothing. The floor is in the file, so it holds across restarts. This
  was chosen over rebuilding the table with `AUTOINCREMENT`: migrations run
  in a transaction with foreign keys on, where `PRAGMA foreign_keys` cannot
  be turned off, so dropping the old table would cascade through
  `mailbox_message`, `mailbox_count`, `action` and `rule_action` and run the
  delete trigger; the counter rewrites no row, trigger or index and the
  migration reads one `MAX` over the primary key. The mailbox checks of the
  sync fences stay as a second line.
- Account ids. `account.id` has the same shape and the same problem: after
  the account with the highest id is removed, the next account added would
  get its id, and everything still keyed by it outside the store would
  pass to an unrelated account. Migration 0036 does what 0035 does:
  `account_id_floor` seeded with `MAX(id)`, `add_account` giving
  `max(floor, MAX(id)) + 1` explicitly (`next_account_id`; an address that
  is already there only updates its row and keeps its id), and the trigger
  `account_id_issued` aborting an insert at or below the floor. A removed
  account's id then names no account, so what is keyed by it elsewhere is
  left as an orphan instead of being inherited: on the Mac the account
  icon and shape (`accounts.icons`, `accounts.shapes`; the other per-account preferences, expansion,
  notifications and "New mail from", are cleared on removal), Activity
  entries already recorded, an open compose window's From (sending and
  saving fail with not found), and in the core the in-memory per-account
  maps (the fence removals, `MailboxAdminGuard`, the bridge's work and push
  tables). Secrets are keyed by e-mail address, not id, and are deleted on
  removal. The fences' check of the account's address stays as a second
  line.
- Create inside a parent (`create_mailbox_in`): the full name is the
  parent's name as the server lists it, the delimiter and the new name in
  modified UTF-7 (at the top level, the name alone); the delimiter is ASCII
  and the encoding keeps ASCII as it is, so the parts join without
  re-encoding. The old `create_mailbox` (the Move picker's, a path typed
  with its separators) is unchanged and refuses nothing new.
- Rename (`rename_mailbox`) keeps the parent: `RENAME old new` (servers move
  the folders below with it), then one store transaction
  (`Store::rename_mailbox_tree`) renames the row and every stored row below
  the old name (old name and delimiter at the start), and rewrites saved
  searches. Copies, the sync cursor, rules and queued actions keep pointing
  at the same row ids, so nothing is downloaded again and the counters do
  not move. A server that gives the renamed mailbox a new UIDVALIDITY is
  handled by the ordinary reset on the next sync, by the new name: its
  copies are dropped and the bodies come down again and join the stored
  messages by their bytes.
- Saved searches. Every saved query is read with the search tokenizer
  (`rimu_search::rewrite_mailbox_terms`): an `in:` or `folder:` term whose
  folder name is the renamed folder's full name (as people read it or as
  the server lists it; letter case ignored, like `in:` matching) or starts
  with it and the delimiter gets the new name; a quoted name stays quoted,
  and a new name with a space is quoted. `in:all` and words that only
  contain the name are left. A rewritten query that would equal another
  saved search with the same order is left as it was (`UPDATE OR IGNORE`).
  Saved searches are not per account, so `in:Projects` follows a rename of
  any account's "Projects". The count goes back to the app, which reloads
  its saved searches.
- Delete (`delete_mailbox`) asks the server for its folders first, so a
  container the store does not keep (`\Noselect`) is deleted too, and
  deletes every folder below before its parent, the deepest first
  (`DELETE` leaves the folders below in place, and some servers refuse one
  that has any). A folder the server says does not exist (`NONEXISTENT`)
  counts as deleted. The stored rows that are gone go through the sync's
  retire path (`Store::retire_mailboxes`): copies removed with their
  counter triggers, fences of passes working on them broken, rules' targets
  set to NULL by the foreign key (the rule is then skipped and reported),
  and the messages that were only there purged at the end of the next sync
  pass, as after a deletion elsewhere (so a concurrent pass's move keeps its
  message). When the server refuses one folder, those deleted before stay
  deleted and are retired. `mailbox_delete_summary` (store only) gives the
  confirmation its numbers: conversations with a copy in the folder or
  below, the subfolders as paths below it in tree order, and the rules that
  file into any of them.
- Protection. Checked against the store before anything is sent
  (`Core::plan_create`, `plan_rename`, `plan_delete`), and read again from
  the server's NO: a folder with a role (Inbox, Sent, Drafts, Trash, Junk,
  Archive, All Mail), a folder with one below it, Gmail's `[Gmail]` /
  `[Google Mail]` and the folders directly in it (its system labels) are
  neither renamed nor deleted (`FolderRefusal::Protected`; the server's
  `CANNOT` or `NOPERM` reads the same). On Gmail (Google's IMAP host, or a
  mailbox under `[Gmail]`) nothing is created inside a folder with a role;
  elsewhere the server decides. A name is refused when it is empty, has a
  control character or the delimiter (`/` while unknown) in it
  (`NameInvalid`), or when a stored folder has the full name or lies below
  it, or it is `INBOX` in any letter case at the top level, on every
  account (`Exists`; the server's `ALREADYEXISTS` reads the same). Names are
  compared exactly as the server lists them, since IMAP folder names are
  case-sensitive on most servers, except on Gmail, whose label names are
  not: there both are decoded from modified UTF-7 and Unicode-lowercased
  (`NameComparison`), so "projects" beside "Projects" or "СЧЕТА" beside
  "Счета" is refused before anything is sent. "On Gmail" here and for
  creating inside a special folder is `Account::uses_labels` (Google
  sign-in, or a password account whose IMAP host is `gmail.com` or
  `googlemail.com` or a host under either, compared by whole labels with
  case and a trailing dot ignored, so `imap.notgmail.com` and
  `gmail.com.evil.example` are not Gmail (`rimu_store::is_gmail_host`,
  also used for the SMTP host that files its own sent copy and by the CLI);
  the same predicate gives the app its label wording) or
  a stored mailbox under `[Gmail]`. A rename leaves out the folder and the
  folders below it, which move with it, so renaming a label to its own
  name in another case (Projects to projects) is sent; whether Gmail
  accepts that has not been tried, and its refusal reads as `Exists`.
  `NONEXISTENT` on a rename is `NotFound`.
- Busy. A folder is not renamed or deleted while it or a folder below it
  has a pending queued action as source or destination, or holds a
  placeholder copy (UID at or below zero: a move or label waiting, sent
  mail waiting for its server copy): `FolderRefusal::Busy` ("this folder has
  changes that are still being sent"; the server's `INUSE` reads the
  same). Nothing is dropped; the user tries again once the work is sent. An
  action queued after the check (a move into the folder during the rename)
  may still reach the server under the old name and be refused and rolled
  back like any refused action; a delete leaves such a folder's row until a
  later sync retires it.
- The race with sync. A sync pass reads the stored mailboxes, sends `LIST`,
  then retires what the answer lacks and records what it names. A pass whose
  reading and listing straddle a rename would retire the renamed rows (its
  stored names are the old ones, its listing has the new ones) and add the
  new names as new folders, or, with a listing from before, add the old
  names back and then fail to open them; a delete has the same problem the
  other way. Every rename and delete therefore runs under a
  `MailboxAdminGuard` (`Store::begin_mailbox_admin`), taken before the first
  command and let go after the store has the result (also on failure). The
  store keeps, in memory and per account, how many changes are under way and
  an epoch that moves at every start and end. A pass notes the epoch before
  it reads its mailboxes (`mailbox_admin_epoch`), and `apply_listing`
  compares it, under the write lock, in the transaction that retires and
  records: while a change is under way, or when the epoch moved, the listing
  is stale and the pass retires nothing and adds nothing, only updating the
  role and delimiter of rows it finds under a listed name. It syncs only the
  mailboxes it found; the next pass lists again and is complete. Each
  mailbox download is also fenced by the row's name (see "Fences" under
  "Store"), so a pass downloading a folder renamed meanwhile stores nothing
  more in it, and an `EXAMINE` the server refuses because the name is gone
  is passed over when a change is under way or the fence no longer holds,
  instead of ending the pass. No lock is held across the network: the guard
  only makes the overlapping pass skip its retire and add step. The counts
  do not survive a restart, and passes do not either. A second process (the
  CLI beside the app) is not covered.
- Not done: the server's personal namespace (`NAMESPACE`, servers that keep
  every folder under `INBOX.`) is not read, so a top-level folder is created
  at the root, which such servers refuse or file elsewhere; subscriptions
  (`SUBSCRIBE`, `LSUB`) are neither read nor changed; a rename made by
  another program is still seen as a deleted folder and a new one (see
  "Sync"); moving a folder under another parent; names on other servers
  that ignore letter case (Exchange and Outlook.com among them) are checked
  exactly and left to the server's `ALREADYEXISTS`; and what Gmail does with
  nested labels, renames and deletes has not been tried against a real
  account (the fake server in the tests stands in for it).

## Rules

A rule belongs to one account: a name, a switch, a match mode (all
conditions, or any), one or more conditions, one or more actions and a
position. The types and their checks are in `rimu-store/src/rules.rs`; what
runs them is `rimu-core/src/rules.rs` with `matcher` (does a message match),
`apply` (carry the actions out) and `report` (what was done).

- A condition is a field, a test and a text. Fields: From (the sender shown
  in lists, name and address), To or Cc (every recipient), Subject, Body,
  Attachment name, Has attachment. Tests: "contains" and "does not contain"
  for every text field, also "is" (the whole address, ignoring case) for
  the two address fields, and yes / no for Has attachment
  (`RuleField::tests`). Matching is a substring test on Unicode-lowercased
  text: no stemming, no typo tolerance, nothing from the search index.
- Actions: add a label, skip the Inbox (archive, as the Archive command
  does), move to a folder, mark read, star, move to Trash, mark as spam,
  don't notify. All but the last go through the action queue with no undo
  delay, so they show at once and reach the server like the user's own
  actions; no IMAP command is special to rules. "Don't notify" only sets
  `message.quiet`, and `Store::inbox_messages_after`, which the new-mail
  notifier reads, leaves quiet messages out.
- Every enabled rule of the account that matches a message runs, by
  position. Flags, labels and the quiet mark of all of them are applied
  first, to the Inbox copy; then the first move among them is made and later
  moves are left out (counted as overridden in the report). A rule acts on
  the message that matched, not on its conversation.
- Kinds are stored by name, so new ones need no new layout. A stored name
  this build does not know is `StoreError::Corrupt`: rules are never loaded
  with a piece missing, and the rules step (and with it the sync pass)
  fails with that error until the rule is fixed. A rule that cannot be
  saved is refused with a `RuleProblem` (`RuleError::Invalid`).
- A rule's label or folder is a foreign key that becomes NULL when the
  mailbox is deleted (a sync deletes one the server no longer lists, see
  "Sync"), so it never points at another mailbox; the rule itself stays for
  the user to fix. A rule with such an action, or one that needs an
  Archive, Trash or Junk mailbox the account does not have, is skipped as a
  whole when it matches and reported (`RuleSkip::MailboxMissing`); it never
  runs with part of its actions.

When they run: once per message, when it first reaches the Inbox through
sync. `sync_mailbox` stores what it downloads with an `Arrival`: `Existing`
until a download of the mailbox ran to the end under the UIDVALIDITY the
server has (`Mailbox::download_finished`: the whole sync cursor is written
only then, so this covers the first download and one that was interrupted
and resumes) and after it was renumbered, `New` afterwards. The transaction that stores a new message found as `New`
in the Inbox also sets `rules_state` to pending, so a crash before the rules
ran only delays them. After every sync of the Inbox (the full pass and the
IDLE watch alike, also when nothing was downloaded) `Core::run_pending_rules`
handles what is pending, message by message, and each stops being pending
once handled. A message a rule must read and whose file is missing or
damaged is passed over, with every rule, and stays pending until it was
downloaded again; so is one whose row does not know what a rule asks
(`InboxMessage::is_unknown`, see "Encrypted mail"). Mail the first sync found, mail from before rules existed and
mail the user moves back into the Inbox are never pending.

On Gmail a new message can be downloaded from All Mail a moment before a
sync sees its Inbox copy (it arrived while a pass was between the two). A
new message stored outside the Inbox is therefore "fresh" (`rules_state` 1)
and becomes pending if its Inbox copy turns up; a full pass that read the
Inbox to the end settles the fresh messages that existed before it looked
and were not there, so an old message moved into the Inbox later is not taken for new
mail.

Mail sent to oneself is stored before the server shows it: the copy filed
after sending. The first server copy of such a message counts as its
arrival (`only_filed_after_sending`), so a note to self that reaches the
Inbox goes through the rules like any other mail, as checked against a real
Gmail account.

The rules step returns a `RulesReport` (per rule: messages matched, messages
acted on, per action how many it changed and how many moves were
overridden), carried in `SyncReport::rules` for the activity log. It has run
before the report is returned, so the notifier already sees the result. In a
full pass what the rules queued is sent right after the Inbox; after an IDLE
sync it waits for the next round or delivery pass, which the app starts as
soon as it is told that a rule changed mail (see "Bridge").

`Core::count_matching_in_inbox` counts the Inbox conversations a rule being
edited would match, and `Core::apply_rule_to_inbox` runs one rule (switched
on or not) on everything in the Inbox. Both read sender, subject and
attachments from the store's rows and open a message's raw file only for a
condition on the recipients or the body, and only when the other conditions
have not already decided (`verdict_from_rows`).

### Blocked senders

A blocked sender is an address in the `blocked_sender` table (migration 29,
`rimu-store/src/blocked_senders.rs`): trimmed and lower-cased, with the time
it was blocked, and global rather than per account. Unblocking returns the
removed entry and blocking again with its `added_at` puts it back as it was,
which is how the app undoes a removal (`Core::restore_blocked_sender`).

Blocking acts on arrival only, in the rules step and before the rules
(`rimu-core/src/rules/blocked.rs`): `Core::run_pending_rules` first takes the
pending messages whose `From` address (the address alone, ignoring case; the
display name never counts) is blocked, marks them quiet and queues a move of
the Inbox copy to the account's Junk mailbox, the same queued move with no
undo delay as the rule action "mark as spam". Those messages stop waiting
and the rules never see them. They are counted in `RulesReport::blocked`,
which `applied` includes, so a full pass sends the move right after the
Inbox and a live sync announces changed mail. An account without a Junk
mailbox keeps the message in the Inbox, quiet, and the rules still run on
it. Mail already stored is never moved by blocking, and
`Core::apply_rule_to_inbox` does not look at the list.

### The Spam folder

An account's Junk mailbox is the one the server lists with `\Junk`. When no
mailbox has that role, `junk_by_name` (`rimu-sync/src/roles.rs`) gives it to
the first roleless mailbox named Spam, Junk, Junk Email, Junk E-mail or Bulk
Mail, ignoring case, by its whole name first and then by the last part of
its path. "Move to Spam" and "Not Spam" are ordinary queued moves to the
Junk and Inbox roles (`spam`, `not_spam`, `spam_thread`, `not_spam_thread`
in the bridge, over `move_to_role` and `move_thread_to_role`); no `$Junk`
or `$NotJunk` keyword is set and nothing is reported to the server beyond
the move.

### Unsubscribe

A message's unsubscribe links are read from its raw file when the app asks
(`Core::unsubscribe_offer`, `rimu-core/src/unsubscribe.rs`); nothing is
stored per message, so there is no backfill and mail stored before this
feature is offered the same way. `rimu-mime/src/list_unsubscribe.rs` reads
`List-Unsubscribe` (RFC 2369) and `List-Unsubscribe-Post` (RFC 8058) from
the header block (unfolded, at most the first megabyte, like
`Authentication-Results`): each link inside `<...>`, comma-separated,
whitespace ignored, text outside the brackets ignored, the first 16 links
over all fields, a link over 2048 bytes dropped. Only `https:` and
`mailto:` links are kept; `http:` and every other scheme are ignored. An
`https:` link counts only when it is plain (`rimu_net::plain_https_url`: a
host name rather than an IP literal, no user name or password, the default
port). From a `mailto:` link only the first address of the path is taken
(`to`, `cc`, `bcc` and further addresses are ignored; one `@`, no spaces,
no characters with a meaning in an address header) with the first
`subject` and `body`, percent-decoded as UTF-8 (`+` stays a plus sign),
control and invisible or bidirectional formatting characters removed, line
breaks in the subject turned into spaces, the subject capped at 998
characters and the body at 16 KiB.

The method, in order: one-click when `List-Unsubscribe-Post` is exactly
`List-Unsubscribe=One-Click` (ignoring case and surrounding spaces) and
there is a plain `https:` link (the first one); else the first `mailto:`
link; else the first plain `https:` link as a web page for the browser;
else nothing.

Eligibility: an offer is made only when the message has exactly one `From`
field with exactly one address, no copy in Junk, Sent or Drafts, and a
sender that is none of the user's addresses (any account's address or
alias). The offer names the sender (lower-cased), the user's own address
the message was sent to (the first `To` or `Cc` address that belongs to
the holding account), or that account's default `From`, the method, and
`sender_verified`: whether the account's provider vouches for the sender
by the same check that guards remote images (see "Sender check" under
Rendering), applied whatever the body type, plain text included. A sender
the provider did not confirm is offered too (many real lists publish no
DMARC record, and the request is one the list itself asked for); the
flag only makes the app warn in its popover, between the sentence and
the button: "Your mail provider couldn’t confirm this message is from
<sender>." and then, for a one-click request or an e-mail, "Unsubscribing
shows the sender that your address is in use.", or for a web page "Check
the page’s address before you type anything there."
(`UnsubscribeText.senderWarning`, Figma "49 · Unsubscribe, unconfirmed
sender"). What an unconfirmed message can do with the offer is bounded by
the rest: the request goes only to a plain `https:` host or a `mailto:`
address of the message's own header, carries no cookie and nothing of the
user's but what the link itself holds, and mail in Junk is never offered.
The action functions accept an unconfirmed sender the same way. The
bridge passes the app the one-click host, the
e-mail address, or the page's URL and host; the one-click URL and the
message's subject and body stay in the core.

Acting never takes a link from the app: `Core::unsubscribe_one_click` and
`Core::unsubscribe_email` work the offer out again from the stored message
and refuse (`CoreError::NoUnsubscribe`) when it is not of their kind.

- One-click (`rimu-net/src/post.rs`, `UreqOneClick`): one POST with the
  body `List-Unsubscribe=One-Click` as
  `application/x-www-form-urlencoded`, under the rules of the GET client:
  `https:` only, the host resolved first and refused when any address is
  not public, the connection made through the public-only resolver,
  redirects not followed, no cookies, no `Referer` or credentials, no
  proxy, a generic user agent, 5 seconds, the platform's certificate
  verifier. A `2xx` answer is success; a redirect or any other status is
  an error carrying the status (`PostError::Status`), and a refused link
  or a network failure an error too. Only on success is the sender
  recorded. The bridge maps a failed request or status to
  `RimuError::Network` and a refused link to `RimuError::Invalid`.
- E-mail: the message goes through the outbox (`Core::send`, with the
  app's undo delay) from the holding account and the offer's own address,
  to the link's address only, no Cc or Bcc, no signature, the link's
  subject (`unsubscribe` when it gives none) and its body as the draft's
  Markdown. The plain-text part, which list software reads, is the body
  exactly; in the HTML part raw HTML shows as text and unsafe link schemes
  are blanked, and with no attachments a `cid:` image has nothing to show,
  so a link's body can add formatting at most, in a message that only the
  list's own address receives. The sender is recorded when the message is
  queued; undoing the send is the app's `cancel_send` followed by
  `set_unsubscribe_requested(address, false)`.

Recorded senders are kept in `unsubscribe_request` (migration 30,
`rimu-store/src/unsubscribe_requests.rs`): trimmed, lower-cased addresses
with the time, global rather than per account, the first time kept.

RFC 8058 says a one-click request should be made only when a valid DKIM
signature covers the `List-Unsubscribe` and `List-Unsubscribe-Post`
fields. That is not checked: Rimu does not read `DKIM-Signature` or
verify DKIM itself. The account provider's `Authentication-Results`
verdict about the sender (DMARC passed, or an aligned DKIM pass for
Yandex) says the message comes from the `From` domain but not which
header fields the signature covered, and since unconfirmed senders are
offered too it no longer gates the request at all: it decides only
whether the popover warns.

In the app the one-click request is reported in the popover it was
started from: `UnsubscribeModel.sending` holds the message while the core
is asked and `ReaderModel.unsubscribeFailed` says the open popover's
request failed (it is cleared whenever the popover closes or another
opens), and `UnsubscribeModel.popoverPhase` turns the two into what the
popover shows. A failure whose popover is gone goes to the notice bar.
The app does not tell a refused link, an unreachable host and a status
outside `2xx` apart: the popover has one sentence for all three.

The popover hangs below the sender row and outside its rectangle. SwiftUI
does not give a click to anything outside the content shape of an
ancestor, so the row's own click (collapse) must not put a content shape
on the row: `RowTap` puts the gesture on the row's content and covers the
gaps with a clear layer behind the row, and a popover card takes its own
clicks (`swallowsRowTap`) because it is still a descendant of the row.

The row's tooltip follows the same split. SwiftUI shows the outermost
`help` under the pointer, so a tooltip on the row replaces the tooltips of
the controls in it. `RowTap` puts the row's tooltip on the clear layer
(the gaps), and the row gives the same text to its parts that are not
controls (`rowTooltip`); the buttons, the recipients and the link are left
with their own.

### Snooze

Snoozing takes a conversation out of the Inbox until a time the user
chose, then puts it back at the top of the Inbox with a marker. It is
local to this Mac: nothing moves or changes on the server, and another
mail program keeps showing the mail in its Inbox.

- `snooze` (migration 31, `rimu-store/src/snooze.rs`): one row per
  conversation, keyed by `thread_id` (`ON DELETE CASCADE` from `thread`),
  with `until` (Unix seconds) and `returned_at`. `returned_at` NULL means
  snoozed; set, it means the conversation came back and keeps its marker.
  The row is deleted when the conversation becomes ordinary again.
- Only a conversation with a copy of a message in a mailbox with the Inbox
  role can be snoozed (`Core::snooze_thread`, `CoreError::NotInInbox`,
  `Invalid` across the bridge). Snoozing a snoozed or returned
  conversation sets the new time.
- Hiding works on copies: while a conversation is snoozed, the copies of
  its messages in Inbox mailboxes are invisible to Inbox lists and counts
  (`NOT_SNOOZED_INBOX_COPY`), so it leaves "All inboxes", each account's
  Inbox, the message list of All inboxes (`list_roles`) and a mailbox
  selection that includes an Inbox. Its other copies are listed as before:
  Archive and All Mail, labels, Starred, search, the Spotlight feed.
- Counts: the sidebar counters (see "Sidebar counts") stay as the
  triggers keep them, and the hidden copies are subtracted when they are
  read: for an Inbox mailbox the snoozed copies in it
  (`snoozed_in_mailbox`), for All inboxes the `smart_member` rows of the
  Inbox kind whose message is in a snoozed conversation
  (`snoozed_in_kind`). The subtraction starts from the few snoozed
  conversations, so it costs little, and it is right after every change
  (new mail, moves, flags, deletions, snoozing itself) without a trigger
  knowing about snoozes; `recount_counts` is unchanged. A role set
  without a counter is counted from the copies with the same condition.
- The Snoozed smart mailbox (`SmartMailbox::Snoozed`, after Starred):
  `Scope::Snoozed` lists the Inbox copies of snoozed conversations,
  soonest back first; it counts conversations (`snoozed_counts`: total,
  and those with an unread Inbox copy), not messages.
- Coming back: `return_due_snoozes(now)` marks every snooze with
  `until <= now` as returned at `now` and returns those conversations as
  Inbox rows (newest Inbox message and its mailbox) for a notification.
  The app calls it on a timer set from `next_snooze_due` and at launch,
  which brings back at once whatever fell due while it was closed. A
  conversation that has no Inbox copy left by then (archived by another
  mail program) does not come back and its row is deleted. In lists that
  show Inbox mail, conversations with the marker sort first, latest back
  first, then everything by the usual date order; the marker is computed
  only for a conversation listed through an Inbox copy, so Starred and
  Archive keep their order. `clear_returned` deletes the marker when the
  user opens the conversation.
- New mail: when a message becomes pending for the rules (new mail reaching
  the Inbox through sync, `note_arrival`; on Gmail also when its Inbox copy
  follows the All Mail one), the snooze or marker of its conversation is
  deleted in the same transaction, so the conversation is ordinary new mail
  again and is notified about as such. Mail stored as already there
  (`Arrival::Existing`), the user's own sent copy and drafts do not count.
- Moves: `enqueue_move` deletes the row of the moved message's
  conversation in the same transaction, so archiving, Move to Trash, Move
  to Spam and the Move picker end a snooze. Undoing the move does not
  snooze it again.
- Unsnooze (`unsnooze_thread`) deletes a snooze and returns its `until`,
  for the app's undo (which snoozes again with it).
- Thread ids never change in place and are never reused (`AUTOINCREMENT`).
  Two threads are merged in `assign_thread` (a message naming both) and in
  `rename_adopted` (Outlook's server id); there `follow_thread_merge`
  hands the snooze of the thread that goes to the one that stays, unless
  that one has its own. A purged thread takes its row with it.
- Across the bridge: `snooze_thread`, `unsnooze_thread`,
  `return_due_snoozes`, `next_snooze_due`, `clear_returned`
  (`rimu-ffi/src/snooze.rs`), and on every conversation row
  `MessageRow.snoozed_until` (while snoozed, in any conversation list) and
  `MessageRow.returned_at` (while the marker is on, in lists of Inbox
  mail). Message lists and search results leave both `None`.

### Scheduled send

"Send Later" is the outbox with a time the user chose instead of the
undo-send delay: `not_before` is that time, and `outbox.scheduled`
(migration 32) tells it apart from a message that only waits out its undo
delay.

- `Core::send_at(draft, saved, send_at, now)` builds and queues the
  message as `send` does (same validation, threading, deletion of the
  saved draft in the same transaction, copy in Sent) through
  `enqueue_outgoing_scheduled`. The message is dated with its send time,
  or with now when that time is already past (then it is simply due). Its
  conversation row and thread show it while it waits, as any queued reply.
- Delivery is unchanged: `due_outgoing` takes queued messages whose
  `not_before` has passed, so a scheduled message is not sent before its
  time, and one whose time passed while the app was closed goes at the
  next delivery pass.
- "Send now" (`send_outgoing_now`, `Core::send_now`) makes a queued message
  due at once (`not_before = 0`) and clears `scheduled`; it leaves a failed
  message alone (that is Retry). Edit (`outgoing_to_draft`) and Cancel act
  on a scheduled message as on any queued one.
- `scheduled` is cleared when the message is claimed for sending, made due
  by Send now, or retried: from then on it is an ordinary outgoing message,
  so a failure, a retry after a 4xx and a parked "may have been delivered"
  read as for any other.
- The `Date` header of a scheduled message is the time it is handed to
  the server, never the time it was scheduled for or written. Messages
  are built when they are queued, so the bytes of one queued with "Send
  Later" (`outbox.date_on_send`, set with `scheduled` and never cleared)
  are given a new `Date` right after the delivery pass claims them
  (`Core::date_for_sending`, `rimu_mime::redate`: only that header
  changes) and stored in place of the old ones
  (`replace_outgoing_raw`), before SMTP. A read that finds the old file
  gone goes on with the new one (`outgoing_raw`), so the message can be
  shown meanwhile. This covers a send at its time,
  an early one with Send now, a late one after the app was closed, and a
  retry, which is dated again. The local Sent row and the copy uploaded
  to Sent are made from the stored bytes, so they show the same date. If
  the new bytes cannot be stored the message goes as it was built. An
  ordinary message is not touched: it keeps the date it was written,
  which is before its undo-send delay.
- `next_outgoing_due(now)`: the earliest `not_before` after `now` among
  queued messages of all accounts (scheduled or inside the undo delay),
  for the app's delivery timer.
- Across the bridge (`rimu-ffi/src/scheduled_send.rs`): `send_scheduled`,
  `send_now`, `next_outgoing_due`, and `OutboxEntry.scheduled`, which also
  reaches a conversation's waiting rows (`thread_outgoing`).

## Signatures

One signature per account, in Markdown, with the account's choices
(`SignatureOptions` in `rimu-store`, `SignatureChoices` on the bridge): which
kinds of mail get it (`MailKind`: new, reply, forward; all three by default)
and where it goes in a reply or forward (`SignaturePlacement`: `AfterText`,
the default, or `AtEnd`).

- The editor writes the signature into the draft's Markdown, as a block of a
  blank line, the `-- ` line and the signature, so the user sees and can edit
  it: at the end of a new message; in a reply or a forward after the user's
  text (a reply saved by an earlier version quotes in its Markdown: there
  between the typing space and the quote, or after the quote when placed at
  the end). The app does this (`AccountInfo.draftSignature(for:)`,
  `ComposeDraft.placing`), since it owns the draft's text; the CLI's `send`
  does the same for new mail and replies.
- A reply or forward signed at the very end is the one case the editor
  cannot write: the original is not part of the Markdown (see
  "Forwarding"). The core adds that signature when it builds the message
  (`Core::signature_after_quoted`, `with_signature_after` in `quoted.rs`): in
  the HTML part after the original and the comment `<!--rimu-signature-->`,
  in the plain-text part after a blank line and the `-- ` line. A draft whose
  Markdown already carries the signature block is not signed twice. A
  draft can carry its own choice (`Draft::adds_signature`, the app's "Add
  signature" checkbox, stored with a saved draft in `draft.adds_signature`):
  `Some(false)` leaves the signature out, `Some(true)` adds it at the very
  end even when the account does not sign that kind of mail, `None` follows
  the account's switch for replies (a draft that answers a message) or for
  forwards. Everywhere else the choice is already in the Markdown. Taking
  such a message back from the outbox cuts the signature off again
  (`split_sent`), so sending it again signs it once.

## Reply recipients

Who a reply goes to is one pure function, `reply_recipients`
(`rimu-core/src/reply/recipients.rs`), called by `Core::reply_draft`. The
app never works recipients out itself: Reply, Reply All, the quick reply
(new, switched between reply and reply all, restored from a draft) and the
compose window all take the core's draft through `replyDraft`.

- The user's own addresses are every account's address and aliases
  (`Core::all_own_addresses`), compared trimmed and ignoring case. The
  sending address is still chosen from the answering account alone
  (`addressed_to`).
- A message someone else sent: a reply goes to `Reply-To`, else `From`.
  Reply all adds the original `To` and keeps its `Cc`, with own addresses
  left out of both.
- A message the user sent (`From` is an own address): a reply goes to the
  original `To` without own addresses, or to a `Reply-To` that names someone
  else; reply all keeps the original `Cc` as well.
- If `To` would be empty (a note sent only to oneself), the reply goes to
  `Reply-To`, else `From`, so it has a recipient.
- Nobody is listed twice, and nobody in `To` is repeated in `Cc`.

Opening the full editor from a quick reply moves the same `ComposeModel`
into a compose window, so recipients edited in the box are kept and the core
is not asked again.

## Forwarding

A forward and a reply keep their original whole: an HTML message (a table,
a layout) would be flattened on the way through Markdown, so the original
travels apart from the text the user types. A reply written by an earlier
version quotes in its Markdown and is sent as it is.

- The pair: `QuotedOriginal { html, text }` (`rimu-model`), an optional
  field of the core's `Draft`, the store's `DraftContent` and the bridge's
  `DraftInfo`. `forward_draft` and `reply_draft` set it.
- `reply_draft`: the Markdown is two empty lines to type in. `html` is a
  line saying who wrote the original and when ("On 16 Nov 2026 10:00 UTC,
  Anna <a@x.io> wrote:"; "Original message:" when neither is known), the
  comment `<!--rimu-original-->`, then the original as it is displayed
  (as in a forward, below) inside `<blockquote type="cite">` with a quote
  bar in its style, so other mail programs fold it as a quoted message.
  `text` is the same line and the message's plain text, every line behind
  `> `, uncut. The inline images its HTML shows are attached again; its
  regular attachments are not. A draft with an original is a reply when it
  answers a message (`in_reply_to`), else a forward.
- `forward_draft` (`rimu-core/src/reply.rs`, `quoted.rs`): the Markdown is
  two empty lines to type in. `html` is a "Forwarded message" header block
  (From, Date, Subject, To, escaped), the comment `<!--rimu-original-->`,
  then the original as it is displayed: its HTML through
  `sanitize_for_sending` (`rimu-render`), or its plain text escaped in a
  `white-space: pre-wrap` block. `text` is the same header as plain lines and
  the message's plain text.
- `sanitize_for_sending` is the display sanitizer in another mode: the same
  allow-list, known trackers and tracking pixels removed, other remote
  images left as they are (no placeholders), and `cid:` image sources kept
  as `cid:` (normalised and percent-encoded like the `rimu-cid:` ones)
  instead of rewritten. It returns the content ids it saw; each such inline
  part of the original is attached to the draft again as an inline image.
  Regular attachments are attached again as before.
- Sending (`outgoing_message`, so the outbox copy and the copy kept in the
  server's Drafts mailbox agree): the HTML part is the Markdown rendered,
  the comment `<!--rimu-quoted-->`, then `html`; the plain-text part is the
  Markdown as written, a blank line, then `text`. The message keeps the
  usual shape (multipart/alternative inside related and mixed as needed).
  Markdown escapes raw HTML and the sanitizer drops comments, so neither
  side of a marker can contain it.
- Taking a message back from the outbox (`outgoing_to_draft`, `split_sent`):
  the HTML part is cut at the first marker; the plain-text part is cut
  before the first line of the header block (a forward's "Forwarded message"
  line, a reply's line saying who wrote the original) whose preceding text
  renders to exactly the HTML before the marker (the first such line
  otherwise). A
  message without the marker is all Markdown, as before.
- Showing it. The app draws the header itself ("Forwarded message · sender ·
  date", or "Original message · sender · date" in a reply), so the
  documents for display leave the header block out and report its kind
  (`QuotedKind`: `Forwarded` or `Replied`, by the block's first line),
  sender and date instead (read back from the block); a reply's original
  is shown without the quote it is sent in. In the Outbox,
  `OutgoingView.document` is the user's text only and `quoted` the
  original as its own document (bridged as `quotedDocument`, `quotedKind`,
  `quotedNeedsLightPaper`, `quotedSender`, `quotedDate`). While a draft is
  written, `render_quoted(html, original)` (bridged as `renderQuoted`; the
  app passes the message forwarded, else the one answered) renders the
  pair's HTML with the display sanitizer, so `cid:` becomes `rimu-cid:`
  and the app serves the images from the draft's inline attachments;
  remote content is blocked unless that message's sender has an "always"
  rule and the message passes the sender check (see "Rendering"), and always
  for an original that was encrypted. The Outbox's documents always block remote
  content. Both say whether the original needs the
  light paper card in dark appearance.
- The drafts list preview is the Markdown followed by the start of `text`.

## Answered and forwarded marks

A message is marked once a reply to it, or a forward of it, made here was
really sent; the marks of other mail programs are read as well. The code is
`rimu-store/src/sent_marks.rs`, `rimu-sync/src/forwarded.rs` and one call in
`rimu-sync/src/smtp.rs`.

- **When.** The outbox entry names its original and the mark
  (`outbox.original_id`, `original_mark`, migration 0057; set by
  `Core::queue_message_with` from the draft's `in_reply_to` or `forward_of`).
  `send_due` sets the mark after the server accepted the message and the
  outbox entry was settled. A failure to store it is logged and nothing
  else, so marking cannot hold up a send, fail it or repeat it. An undone,
  refused or put off send marks nothing, and neither does one parked as
  "may have been delivered". An answer to an invitation is no reply and
  marks nothing.
- **Which messages.** The original by its id, in whichever account it is
  (a reply can go out from another one), or by its Message-ID when it was
  deleted and downloaded again. Every message of that account with the same
  Message-ID is marked: one's own copy and the mailing list's agree.
- **Where it is kept.** `message.sent_marks` is what this app sent. Nothing
  the server says takes it away: not a refusal, a server without the
  keyword, a new numbering or a sync that reports the message without it.
  The copies' flags are what the server knows, changed through the action
  queue like a star (one change for each server copy; on Gmail one for all)
  and refreshed by each sync, so a mark set *or taken back* in another
  program follows. A message is marked when either says so for any copy
  (`with_marks`), so all lists agree.
- **A message being moved** (answered, then archived before the reply went
  out) has no copy the server could be told about. The mark waits in
  `message.marks_waiting`, and each pass queues it once the copy is known
  (`Store::queue_waiting_marks`).
- **Server.** Answered is the system flag `\Answered`. Forwarded is the
  keyword `$Forwarded` (RFC 5788); it is read in any letter case and also as
  `Forwarded`. It is written only where the PERMANENTFLAGS of the SELECT
  name it or allow new keywords (`\*`), or are not given; elsewhere the mark
  stays local without the server being asked. Gmail is treated by what it
  answers, like any other server. The keyword was not read before
  migration 0057, which clears the stored MODSEQ of every mailbox: the next
  sync reads all flags once.
- **Conversation rows** show the marks of the newest message *received* in
  the list's mailboxes (`marks_sql`). The mark answers "did I deal with
  this?", so a new message in an answered conversation shows none until it
  is answered too, as Outlook does. One's own mail is passed over, or a
  reply next to its original in All Mail would hide the mark; in Sent,
  where nothing was received, the row shows whether the sent message itself
  was answered or forwarded.
- **Bridge.** `MessageRow.is_answered` and `is_forwarded`, in every list,
  conversation, thread and search row. The app draws them in its message
  rows (`RowMark`).
- **Search.** `is:answered` and `is:forwarded` find the same messages
  (`Store::marked_docs`).

## Missing attachment warning

The compose window warns when the user's text says a file is attached and
none is. The core finds the word; the app decides when to ask and shows
"You wrote “<word>”, but no file is attached."

- One pure call: `rimu_core::attachment_mention(subject, markdown,
  signature)` (`crates/rimu-core/src/attachment_mention/`), bridged as
  `Rimu.attachment_mention` (Swift `attachmentMention(subject:markdown:signature:)
  -> String?`). No store, no network. It returns the earliest word or phrase
  found in the body's own text, else in the subject, exactly as written
  ("Attached", "во вложении", "pièce jointe"), or `None`.
- Own text (`own_text.rs`). The draft's Markdown is read line by line and
  these are left out:
  - quoted lines: a line whose first character after spaces is `>`, at any
    depth;
  - the attribution above a quote: a line ending with ":" whose next
    non-blank line is quoted and that has a "wrote" word ("wrote",
    "schrieb", "a écrit", "escribió", "escreveu", "ha scritto", "schreef",
    "написал", "пишет", and a few more) or an `@` (Gmail's Russian
    attribution has only the date and the address). A colon line above a
    quote without either ("See the list:") stays the user's;
  - the signature: a line that is `--` (the `-- ` delimiter, trailing
    whitespace ignored) followed by the account's signature lines as the
    app wrote them marks just those lines, so text typed after the
    signature is read; a delimiter followed by anything else (the user
    edited the signature, or none was given) cuts to the next quote,
    attribution or forwarded header, or to the end; the signature's lines
    found as they are without the delimiter are left out too;
  - a forwarded message: a line that is, without the dashes and other
    decoration around it, one of the "Forwarded message" phrases the quote
    folding uses (`rimu_render::header_labels`), an Outlook "Original
    Message" line or Apple Mail's "Begin forwarded message" (in the same
    languages, a best effort), or an Outlook-style "From:" line with a
    "Date:", "Sent:" or "Subject:" line within the next six (the labels are
    the quote folding's); that line and everything after it;
  - inside the lines that are left: image references whole (`![name](…)`,
    `![name][id]`: a pasted image's name is not the user's words), link
    targets (the link's text is kept), and words that are web addresses
    (`://`, `www.`, `mailto:`, `cid:`, `file:`, `data:`, `tel:`) or e-mail
    addresses. Code spans and blocks are read like any text.
- Subject (`subject.rs`): read only for new mail. A subject whose first
  prefix is a reply or forward prefix (Re, AW, SV, Antw, Réf, Rif, R, Res,
  Odp, Отв, Ответ and counters like "Re[2]"; the reader's forward prefixes
  and Пересл) repeats someone else's subject and is not read.
- Words (`words.rs`, one table per language with its choices in comments):
  English, Russian, German, French, Spanish, Portuguese, Italian and Dutch,
  all scanned on every text, no language detection. Whole words only:
  letters, digits, `_` or a combining mark next to the match mean no match
  ("detached", "attaché", "Anhänger"); hyphens and apostrophes separate
  words ("PDF-Anhang", "l'allegato"); `/ \ @ =` on either side, `# & % + ~ $`
  before, or a dot between a letter and the word also mean no match
  (paths, tags, "file.attachment"). Letter case is ignored (Unicode lower
  case) except for "PJ" and "PFA", which match in capitals only; Russian
  "ё" reads as "е"; nothing else is folded. A space in a phrase takes any
  run of whitespace, a hyphen a hyphen or whitespace ("ci joint"). At a
  place the longest phrase wins ("en pièce jointe", "во вложении"), and the
  earliest place wins over a longer phrase later. Words that mostly mean
  something else are left out ("Anlage" alone, "приложение" alone,
  "приложить", "joint" alone, "toegevoegd") or kept only in a phrase
  ("вложенный файл", "in der Anlage"); some ambiguous ones are kept because
  they were asked for ("attached", "вложения", "вложил", "в приложении").
- Cost: one pass over the lines and one over the characters, with the
  entries grouped by their first two characters; 500 KB takes a few tens of
  milliseconds in a release build (a test bounds every pathological shape).
- Limits: an attribution wrapped over two lines leaves its first line in
  the user's text; a quote typed without `>` is read; separable verbs
  ("hänge … an", "voeg … bij") and words split across lines are not found;
  a line that is just `--` in the user's own text ends it like a signature;
  a forwarded header without one of the phrases or labels is read; no
  stemming, so an inflected form missing from a table is not found; the
  word lists have not been checked against real mail.
- The app side. `ComposeModel` holds an `AttachmentWarning` for the compose
  window, Zen and the quick reply. About a second after typing stops it asks
  the core off the main thread (the whole draft with the account's signature
  in a compose window, only what was typed in the quick reply) and drops an
  answer the text has outrun. A draft has a file when it has any attachment
  that is not an image shown in the text, so a file a forward carries counts
  and a pasted image does not. While a word is found and there is no file,
  an amber line names the word; Send is unchanged. `ComposeModel.send(at:)`
  asks again on the current text before it queues anything, so a word typed
  within that second is caught, and refuses the first press: the window
  shakes (`WindowShake`) or the quick reply's outline glows
  (`QuickReplyGlow`), the button reads "Send Anyway" ("Schedule Anyway",
  keeping the picked time), and a second press sends. A repeated key, a
  press within 400 ms of the refusal and a second task started by the same
  press do not count as that second press; editing the draft or adding a
  file ends the refusal. With Reduce Motion there is no shake or glow and
  the line has a soft background; the line is spoken when it appears and
  when Send is refused. The checkbox is "Warn about missing attachments" in
  Settings › General (`general.warnsAboutMissingAttachments`, on by
  default). Sends that do not pass through `ComposeModel.send` are not
  checked: invitation answers, the unsubscribe email, and Retry, Send Now
  and the undo of Cancel in the Outbox.

## Templates

A template is a row of `template` (migration 0037: name, `name_key`,
subject, Markdown) with its files in `template_file` (0038). Templates are
global and local: no account, no server.

- **Names.** `name_key` is the trimmed name in lower case under a unique
  index; `Store::save_template` answers `NameTaken` instead of failing, and
  the app shows that in the editor. Lists are ordered by `name_key`.
- **Permanent key.** `template.key` (0078) is random and stays when the
  template is renamed, edited, or removed and put back; each of its rows in
  `template_file` has it as `template_key`, and backups note it. It is how a
  recovery knows a template again, never by name, text or files. The
  template's row also lists its files (`template.files`, JSON, migration 0091,
  kept by triggers), only for a recovery whose `template_file` is damaged.
  `template_removed` keeps the key of a removed template under its id, which
  is not given out again, so that `restore_template` finds it. A template from
  a chosen file gets a new key.
- **Files.** The bytes are copies in `<data>/template-files/<random hex
  key>`, apart from the drafts' content-addressed files so that no other
  clean-up can delete them. `store_template_file` writes a copy before the
  template is saved; `save_template` takes the keys (and refuses more than
  25 MiB, measured on disk); `collect_template_files(keep)` deletes every
  copy that no row and no kept key refers to, under the store's write lock.
  The app calls it at launch and when the editor closes, keeping the keys
  of the open editor and of removed templates that Undo can still restore
  (`UndoModel.removedTemplateFileKeys`). `remove_template` returns the
  template so that `restore_template` can put it back under its id.
- **Fields.** `TemplateFields` (Swift) reads `{first name}` and the other
  five fields, ignoring case and inner spacing, fills them and gives the
  ranges `MarkdownEditor` colours. `TemplateFilling.fill` is the one place a
  template becomes message text.
- **Names of people.** `rimu_core::recipient_name(display_name, address,
  answered_markdown)` is the one function that decides how to address a
  person: the display name when it reads as a person's name, else the
  sign-off of the answered message (its own text by the rules of
  `attachment_mention::own_markdown`, accepted only when it agrees with the
  display name or the address), else the address's local part; role
  addresses and company-like names give nothing. The app passes a reply's
  quoted lines as the answered message, and looks the first To address up
  among the people written with for its display name, because the To field
  holds bare addresses.
- **Inserting.** `ComposeModel.insertTemplate` fills the fields, hands the
  text to the editor as an `EditorInsertion` (the editor inserts at the
  cursor as one undoable edit; the same path serves the compose window, Zen
  and the quick reply), sets an empty subject and attaches the files.
  Fields about the other person left because To was empty are filled by
  `templateDraftChanged` when To gets its first address. A palette entry
  holds the template as it is shown, not its id: that text and those files
  go in, whatever the store or the draft's own list has by then. The draft
  waits for the template from the moment it is chosen (`startInserting`).
- **The unfilled field.** `AttachmentWarning` holds a `SendWarningFinding`:
  a field in the user's own text (`own_markdown`) or in a new message's
  subject, checked first and not subject to the setting, or the attachment
  word. Line, refusal, motion and announcement are shared.
- **Opening Settings from a draft.** The compose window has no window model;
  `AppModel.wireAttachmentWarning` gives each draft's `ComposeTemplates` the
  closures for "Save as Template…" and "Edit Templates…", which select the
  pane and call `AppEnvironment.openSettings`.

## Rendering

Mail HTML is hostile input. Three layers, any one of which is enough to stop
scripts:

1. `ammonia` removes scripts, forms, embeds, event handlers and unsafe URL
   schemes, keeps layout tags, `style` attributes and `<style>` blocks, and
   rewrites `cid:` images to a local scheme served by the core.
2. The core wraps the result in a document with a Content-Security-Policy:
   `default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid:`.
   "Load remote content" re-renders with `https: http:` added to `img-src`
   (an `http:` image is loaded as it is, not upgraded). CSS
   `url()` and `@import` are covered by the same policy, so the sanitizer does
   not need to parse CSS.
3. WKWebView runs with JavaScript off, a non-persistent data store, and a
   navigation delegate that sends every link to the default browser.

The sanitizer keeps a small, value-checked set of accessibility attributes
(`rimu-render/src/aria.rs`) so VoiceOver does not read layout tables as data
tables: `role` with a fixed list of values (`presentation`, `none`, `img`,
`heading`, `list`, `listitem`, `separator`, `article`, `note`, `group`,
`region`, `banner`, `contentinfo`, `main`, `navigation`, `button`, `link`,
`table`, `row`, `cell`, `columnheader`, `rowheader`), `aria-hidden` with
`true` or `false`, `aria-label` as plain text of at most 500 characters (not on
links, so a spoken name never differs from the visible link text) and
`aria-level` from 1 to 6. They carry no URL, script or style and only change
what assistive technology reads; hiding text from VoiceOver stays possible, as
CSS already allows. `aria-describedby`, `aria-labelledby` (they point at `id`s)
and every other `aria-*` attribute are dropped.

Until remote content is allowed for a message, the policy in layer 2 is what
keeps it from loading anything from the network; there is no separate
WebKit content rule list.

Theming: plain text, Markdown previews and HTML with no colours of its own
(`ColorSupport::Unstyled`) get `<body class="rimu-text">`; other HTML keeps a
bare `<body>` and does not follow the app theme. The app may insert a `<style>`
defining `--rimu-text-primary`, `--rimu-border-strong`, `--rimu-bg-inset`,
`--rimu-text-tertiary`, `--rimu-icon-facet` and `--rimu-text-secondary`
right before `</head>`; every use falls back to the built-in colour, so
without it the document looks exactly as before.

Dark appearance: the core only classifies (`ColorSupport` in
`rimu-render/src/scheme.rs`); the app decides what to do with the verdict in
one place (`BodyPaper.treatment` in the macOS app). Mail that declares dark
support and mail without colours of its own are shown as they are. Dark
support means a `color-scheme` meta tag or property that includes `dark`, or
a `prefers-color-scheme: dark` rule that gives something a dark background
(no channel of the colour above 110; a value that cannot be judged, such as a
variable or a gradient, counts as dark). A dark rule that only swaps the logo
or recolours links, borders and buttons leaves the mail's white page and dark
text in place, so that mail is light-only and is darkened like the rest; its
dark rule still applies in the web view, so its light logo is the one shown.
HTML that
styles itself for a light page (`ColorSupport::LightOnly`) is darkened while
the app's colour set is a dark one: after the document has loaded and before
it is measured and shown, the app evaluates its own script (`DarkenScript`)
in the web view. The script reads every element's computed colours under the
light scheme the mail was written for, then writes inline overrides: white
and light greys go onto a short dark ramp that starts at the pane's colour
(white becomes the pane's colour and the root is made transparent, so the
pane shows through; a light grey panel keeps a visible step above it), a
pale tint (chroma of 0.012 or more: a light green "paid" note, a pale yellow
notice) becomes a dark tint of the same hue 0.08 to 0.12 of OKLCH lightness
above the darkened surface it lies on, with chroma 0.04 to 0.08, saturated,
mid-tone and dark fills are kept, text on a changed surface is flipped (greys)
or lifted only as far as contrast needs (colours, hue kept), light borders
follow, and text on a kept fill or over a background picture keeps its
colour. Every element that gets an override also gets `transition: none`, so
a mail's own colour transition cannot fade the overrides in. Blocked-image placeholders and search matches are left to the theme.
The script is app-injected like the link hover script: it runs in an
isolated content world of its own, page JavaScript stays off, and the
Content-Security-Policy is not changed (the overrides are set through the
CSSOM).

Pictures in a darkened mail: transparent artwork with dark grey ink (a black
logo, a dark wordmark beside a colour mark) has that ink lifted to light;
photos, opaque pictures, light artwork, JPEGs and animations stay as they
are. The rule: of about 20,000 sampled pixels more than 5% are transparent
(alpha below 128) and at least 5% of the opaque ones are dark greys (the mean
of the largest and smallest channel below 90, their difference below 60);
then every pixel that is not fully transparent gets `weight × (255 − (max +
min)) × 0.92` added to each channel, with `weight = clamp((110 − (max + min)
/ 2) / 40) × clamp((70 − (max − min)) / 30)`. WebKit lets a script read the
pixels of `data:` images only, so the script lifts those on a canvas and, for
the rest, only names candidates: images on a darkened surface, loaded, drawn
at least 24 × 24 CSS px, at most 4 megapixels, not `.jpg`/`.jpeg`, at most 40
per mail. The app lifts those natively off the main thread (`ImageLifter`,
`ImageLift`: ImageIO and Core Graphics, the same rule on un-premultiplied
RGBA) and the script puts the result in as a `data:` PNG of the same pixel
size and density, after the body is shown; the layout does not move. Bytes
come from the core for `rimu-cid:` images (no network). A remote image is
fetched a second time by the app, and only when the document shown already
allows remote images (its Content-Security-Policy lists `https:` under
`img-src`): one request per candidate, without cookies, cache or stored
credentials, 10 s without data and 20 s in all, at most 5 MB. With remote
content blocked nothing is fetched. Results (also "nothing to lift") are
kept in memory for the life of the app by a hash of the image's bytes, and
for remote images by address, so showing a mail again fetches and computes
nothing. With darkening off (the Appearance setting "Darken light emails",
on by default, or "Show Original" for one message, which lasts while the app
runs) light-only mail is shown unchanged on a light "paper" card instead. Printing always uses the original document, and nothing is lifted
on the paper card, in the light appearance or for print.

Quoted earlier messages: for reading (`Core::render_message`), the renderer
folds the messages a reply quotes below its own text
(`rimu-render/src/quotes.rs`, `Quotes::Fold`). After sanitizing and marking
search matches it scans the body and wraps each quoted message in a closed
`<details class="rimu-quote" data-rimu-level="N">` with a three-dot
`<summary>` the base style draws; N is the nesting depth, 1 for the message
being answered. It knows Gmail's `div.gmail_quote`, the `blockquote
type="cite"` of Apple Mail and Thunderbird (with Thunderbird's
`moz-cite-prefix` line), Outlook's header block ("From:", then "Sent:" or
"Date:", then "Subject:", in several languages; folded from the block to the end
of the element holding it, since Outlook does not wrap the quoted text), and
the containers of Yahoo, Proton and Outlook mobile. In plain text it folds
the `>` lines at the end with their "wrote:" line, deeper `>>` runs, and
everything from an "-----Original Message-----" line or a header block on.
Left alone: a forward (known by "Forwarded message" before the quote, by no
text of the sender's own before it, or by the mail's subject prefix, which
the core passes as `is_forward`; the forwarded message stays and the ones
quoted inside it are folded), and a quote with text after it (an answer
between or below the quoted lines). A quote holding a search match is
written open. The core does not know how many levels the user wants shown:
the app adds `open` to the tags of those levels (`QuoteFolding` in the macOS
app), the same split as for dark appearance. `data-rimu-level` cannot come
from a mail, because the sanitizer drops every `data-*` attribute. Opening
and closing needs no script (`<details>`), so page JavaScript stays off and
the Content-Security-Policy is unchanged. The Outbox, the forwarded original
in compose and outgoing mail are rendered with `Quotes::Keep`.

The sanitizer also reports whether remote content was present and how many
remote images there are, which drives the "remote content blocked" note.
Remote content is blocked by default; it loads for one rendering ("Load
once") or when the sender's address has a rule in the `remote_sender`
table ("Always for this sender") and the message passes the sender check.

Sender check (`Core::sender_rule` in `rimu-core/src/read.rs`, decided at
render time from the stored message; nothing is stored). The result is
`SenderTrust`, checked in this order:

- `NoSender`: no usable `From` address (and plain-text bodies).
- `Junk`: the message has a confirmed copy in a Junk mailbox.
- `Verified`: a copy in Sent or Drafts (the user's own mail), or a single
  `From` address whose domain the account's provider vouches for.
- `NotVerified`: anything else, including several `From` addresses.

An "always" rule loads remote content only for `Verified` messages.
Adding a rule never makes another message load.

The provider vouches through `Authentication-Results` (RFC 8601;
`rimu-mime/src/auth_results.rs` reads and parses the fields, comments,
quoted strings and folding included). The receiving server writes its own
name (authserv-id) first and removes fields that already carry it, so only
fields with the provider's name count, and of those only the topmost (the
most recent) one. It verifies when its first `dmarc` result is `pass` and
its `header.from`, if present, is the `From` domain. `fail`, `none`,
Microsoft's `bestguesspass` and no `dmarc` result do not verify; SPF or
DKIM alone do not either. `ARC-Authentication-Results` is not read. The
provider is chosen by the account's IMAP host (`rimu-core/src/sender_trust.rs`):

| IMAP host | Provider's authserv-id |
| --- | --- |
| `imap.gmail.com` | `mx.google.com` |
| `imap.fastmail.com` | under `messagingengine.com` |
| `imap.mail.me.com` | `dmarc.icloud.com` (iCloud writes one field per method) |
| `outlook.office365.com` | none (the field starts with `spf=`), or under `protection.outlook.com` / `prod.outlook.com` |
| `imap.mail.yahoo.com` | under `yahoo.com` |
| `imap.yandex.com` | under `mail.yandex.net` (writes no DMARC result: a `dkim=pass` whose `header.d` or `header.i` is the From domain, its parent or its child counts instead; SPF alone never does) |
| `imap.mail.ru` | under `mail.ru` |

On any other server the field counts when its authserv-id is the IMAP host
itself, or is under the host's parent domain (`mx.example.org` for
`imap.example.org`) when that parent has at least two labels and is not a
shared suffix such as `co.uk`. An account without an IMAP host never
verifies. Known limits: a field forged with the provider's own name is
believed when the provider writes none of its own and does not remove it
(the providers above always write one); a server that adds no
`Authentication-Results` at all never verifies; a provider whose receiving
servers are named under a different domain than its IMAP host never
verifies. Each provider entry has a switch to accept a `dkim=pass` aligned
with the `From` domain when there is no DMARC result (or `dmarc=none`); it
is on only for Yandex, which writes no DMARC result, and off for every
other provider.

Trackers never load. A pass over the sanitized body (`images.rs`) removes,
under either policy and so also after "Load once" and for "Always for this
sender":

- every remote `<img>` whose URL matches the known-tracker list (see
  "Tracker list"), and every `background` attribute that does;
- every URL in CSS (`style` attributes and `<style>` blocks) that matches the
  list: it becomes `data:,`, which loads nothing. CSS escapes are not
  decoded, so an escaped tracker URL is missed; the CSP blocks it unless
  remote content is allowed;
- tracking pixels: every other remote `<img>` that declares 1 px or less in
  a dimension or is hidden by its own `style`.

Each removed reference counts once in `trackers` (a listed pixel is not
counted twice). The rendering also reports `tracker_names`, the distinct
vendors in order of first appearance, and `blocked_trackers`, each distinct
(vendor, host) pair in order of first appearance, pixels without a list match
having no vendor. A tracker that is on no list and declares a normal size
still counts as an image.

While remote content is blocked, the same pass replaces every other remote
`<img>` with a placeholder box (`.rimu-blocked` in the base stylesheet): the
declared pixel size when both dimensions are declared, otherwise full width
and 48 px, captioned `<file name> · blocked from <host>`. WebKitGTK honours the same CSP on Linux.

### Simplified layout and the reader's font

`ContentPolicy::layout` (`Layout::AsSent` or `Layout::Simplified`) chooses
between the mail as its sender designed it and a plain reading version. The
simplify pass (`rimu-render/src/simplify.rs`) runs in
`render_html_translated` right after the tracker pass and before
translation, match marking and quote folding, so those work on its output
as on any body, and remote content and tracker counts are the same in both
layouts (remote CSS is looked for before the styles are dropped). It parses
the sanitizer's output into a small owned tree (no DOM dependency; nesting
deeper than 200 is flattened) and:

- removes what the sender hid, before any style is dropped: `display:none`,
  `visibility:hidden`, `opacity:0`, `mso-hide:all`, zero height or width
  with hidden overflow, zero font size, and elements whose class or id a
  top-level rule of the mail's own `<style>` hides (rules inside `@media`
  are not read, so the copy for small screens stays hidden);
- drops `<style>` elements, `style` and the presentation attributes
  (`bgcolor`, `align`, `width`, `face`, `border` and the like), and unwraps
  `<font>` and `<center>`; `class` and `id` stay, so quote folding still
  recognises a quote;
- removes spacer images (3 px or less in a dimension) and keeps the size of
  every other picture; a blocked picture's placeholder is kept as it is;
- turns layout tables into blocks, one `div.rimu-cell` per cell, and keeps
  tables of figures: a table with a border, or header cells, or at least two
  rows of the same width in which at least two rows have two filled cells
  and no cell holds blocks or long text;
- keeps headings, paragraphs, lists, links, block quotes and `<pre>`; text
  the sender set large (20 px or more) or bold gets `rimu-h` or `rimu-b`,
  so a heading made of a styled table cell still reads as one; a link never
  does (a button becomes a plain link).

The document's body is `<body class="rimu-text rimu-simple">`: the base
stylesheet draws it in the app's text colour, links in
`--rimu-text-accent`, in a column of at most 640 px with 12 px between
blocks. It reports `ColorSupport::Unstyled`, so it is never darkened or put
on the paper card. Cells of a kept table keep whole words; a table wider
than the pane is zoomed out by the app like any wide mail. Plain-text mail
is the same in both layouts (`RenderedMessage::is_html` is false and
`simplified` stays false). In the core the layout is an argument of
`Core::render_message_laid_out` and `render_message_translated`; the bridge
has `MessageLayout`, `Rimu::render_message_laid_out` and
`RenderedBody.is_html` / `.simplified`.

The base stylesheet's body rule reads `--rimu-font` and `--rimu-font-size`
(fallbacks: the system font and 15 px), which the app defines in a `<style>`
it inserts before `</head>`, beside its colours. A mail that sets its own
font keeps it; `pre` and `code` stay monospaced.

## Tracker list

Known email trackers come from a list in Rimu's own format, read by
`crates/rimu-render/src/trackers/parse.rs` (which documents it):

```text
# comments
rimu-tracker-list 1
revision 2026120100
updated 2026-12-01

vendor Mailchimp
match list-manage.com/track/open
match mandrillapp.com/track/open contains id=
```

- The first line is the format and its version; any other version is
  refused whole. `revision` only grows (by convention `YYYYMMDDNN`);
  `updated` is the list's date.
- `vendor` names a display name (1 to 80 characters); each `match` after it
  is a host suffix (lower-case ASCII, at least two labels, covering every
  subdomain), an optional path prefix from the first `/` (case-sensitive),
  and an optional `contains <text>` that must occur in the path and query.
- Limits: 512 KiB, 512 bytes a line, 5,000 vendors, 50,000 patterns, every
  vendor with a pattern. Anything else is an error; a list is used whole or
  not at all.
- Matching parses the image URL once (WHATWG rules: lower-cased IDNA host,
  dot segments resolved), looks each suffix of the host up in a hash map
  and compares the few rules found by plain prefix and substring tests. No
  pattern language (regex, globs) is read from the list, so a downloaded
  list cannot make matching slow. IP-literal hosts never match.

The bundled list (`crates/rimu-render/trackers/trackers.txt`, compiled in
with `include_str!`) is converted from Trocker's open-tracker list
(<https://github.com/trockerapp/trocker>, Apache License 2.0; attribution in
`THIRD_PARTY_NOTICES.md` and the list's header) by
`scripts/trackers/seed_from_trocker.py`, which reads Trocker's file as text
and never runs it: 20 vendors, 79 patterns. Only open trackers (images) are
taken; Trocker's click-tracker list is not used, because Rimu never unwraps
redirects. Trocker's vendor codes are replaced by display names; two codes
whose vendor is unknown are named by their host.

The list in use is held by `SharedTrackerList` (in the core, passed to
`render_html` through `ContentPolicy`), parsed once: the bundled list, or the
downloaded copy in the store when its revision is greater than the bundled
one's. A cached list older than (or as old as) the bundled one, as after an
app update, is ignored.

### Refresh

`rimu-trackers` checks the list online, at most once a day (the app asks at
launch and daily while its "update automatically" preference is on, the
default). The URL is the single constant `TRACKER_LIST_URL` in
`crates/rimu-trackers/src/config.rs`, `None` until the repository is
public; then it is the raw URL of `trackers.txt` in the repository. The
environment variable `RIMU_TRACKER_LIST_URL` overrides it for testing.
Without a URL a refresh does nothing and reports "not configured".

- What leaves the machine: one HTTPS GET of that URL through `rimu-net`
  (the logo client's rules: `https:` only, default port, host names only,
  every resolved address public, 5 s, a generic user agent, no cookies,
  `Referer`, credentials or proxy), conditional (`If-None-Match`,
  `If-Modified-Since`) when the stored copy came from the same URL; at most
  3 `https:` redirects; 512 KiB at most. Nothing about the user or their
  mail is sent.
- Acceptance: UTF-8, format 1, parses completely, and names at least half
  as many vendors as the bundled list (a truncated or emptied file is
  refused). Accepted lists are stored with their revision, download time
  and validators, and replace the list in use for later renders when newer
  than the bundled one.
- Outcomes (`TrackerListRefresh` across the bridge): updated (vendors,
  patterns, revision), unchanged (304, the same revision, or not newer than
  the bundled list), failed (reason), not due, not configured. A failure
  never changes the list in use and is recorded with its time until the next
  success. The app logs only "updated" and "failed" in Activity.
- `trackerListInfo()` gives the list in use: counts, revision, source
  (bundled or downloaded), when it was updated (the download time, or the
  bundled list's own date), the last check and the last failure.

## Link cleaning

Before the app opens a link clicked in a message, `clean_link`
(`crates/rimu-render/src/links.rs`, bridged as `cleanLink`) removes known
tracking query parameters: names (percent-decoded, ASCII case ignored) on
the fixed list there (`fbclid`, `gclid`, `dclid`, `msclkid`, `mc_eid`,
`mc_cid`, `_hsenc`, `_hsmi`, `mkt_tok`, `igshid`, `yclid`, `vero_id`,
`oly_enc_id`, `oly_anon_id`, `s_cid` and similar) or starting with `utm_`.
Only `http:` and `https:` links are touched; everything else in the link
(other parameters, their order and encoding, the fragment) stays byte for
byte, a link with nothing to remove is returned unchanged, and redirect
wrappers are never unwrapped. The parameter names are in code, not in the
downloadable list, so a list update cannot change where links go.

## Names in mail

A sender's and an attachment's name lose the characters that force a
direction on the text after them (U+202A to U+202E, U+2066 to U+2069) and
control characters when a message is parsed (`honest_name` in `rimu-mime`),
since with them a name can read as another one. Migration 0053 did the same
to names stored before. Direction marks and joiners stay: Arabic, Hebrew and
Persian names are written with them. Message files are never changed.

## winmail.dat

Outlook and Exchange can send a message's attachments, and sometimes its
formatted body, inside one part: `winmail.dat`, a TNEF stream. Its files are
shown as the message's own attachments.

- One place does it. Every function of `rimu-mime` that reads a message's
  parts goes through `with_message` (`rimu-mime/src/unwrapped.rs`), which
  writes the message again in memory with the files as ordinary MIME parts
  where the `winmail.dat` was, and reads that. An attachment is asked for by
  its position (stored rows, `Core::attachment`, the bridge, the app), so
  lists, opening, saving, forwarding, inline pictures, invitations and the
  search index need no rule of their own. The same bytes always give the same
  parts.
- The raw message is never changed: it is stored, exported and shown as its
  source as it came, and `signed.rs` and `encrypted.rs` check and open those
  bytes. In encrypted mail the content is rewritten after it was opened.
- A part is taken as TNEF by its type (`application/ms-tnef`,
  `application/vnd.ms-tnef`) or its name `winmail.dat`. One inside an attached
  message is left alone.
- Names come from the long file name, else the short one, else the older
  attributes; Unicode or the stream's code page. They go through
  `honest_name` ("Names in mail") and are cut to 255 characters. The MIME type
  is the one given, else `application/octet-stream`.
- The body inside is used only when the message has none or one blank text
  part: the HTML, else the HTML kept in the RTF, else the plain text, else the
  text of the RTF. A picture is inline when that HTML names its content id;
  otherwise it is a file.
- A message attached in Outlook's own form becomes an `.eml` file with its
  subject, date, people, body and files, up to three levels deep. An OLE
  object is listed with its bytes.
- When nothing is found, the `winmail.dat` stays as before; that includes one
  that holds only a body the message has already. When something in it cannot
  be shown (damage, a limit, an attachment that is only a link), it stays
  behind the files that were found.
- Limits (`rimu-mime/src/tnef/`): streams of 64 MiB, 8 per message, 1,000
  files, 500 recipients per attached message, 8 MiB of unpacked RTF and 8 MiB
  of compressed RTF in all attached messages together. Lengths are compared
  with what is there before use; checksums are ignored.
- Mail stored before: migration 0056 puts messages listed with a
  `winmail.dat` on the `garbled_text` list, and the pass described under
  "Charsets" reads them again and corrects rows, attachments, preview and
  indexes. Until it reaches a message, lists show the old row; the open
  message shows the files at once.
- Tests: `rimu-mime/tests/tnef.rs` (streams made by
  `tests/support/tnef_writer.rs`, cut off and damaged ones included) and
  `rimu-core/tests/winmail.rs`.

## Files in the text of a message

Apple Mail and the iPhone send photos and documents between two pieces of
text, marked `Content-Disposition: inline`, mostly without a `Content-ID`.
`mail-parser` follows RFC 8621 and counts such a photo as a piece of the body.

- `message_files` (`rimu-mime/src/files.rs`) is the one list of a message's
  files, in the order of the parts: the attachments, and the pictures, sounds
  and films among the texts. Lists, opening by position, saving, forwarding,
  invitations and the search index all take it from there.
- A file is `inline`, that is, hidden from the reader's list, only when it is
  marked so and the HTML names its `Content-ID` or `Content-Location`. What
  the headers ask for is not enough: a file that nothing shows would be lost.
- Not in the list at all: a nameless picture without a `Content-ID`, and the
  signature part of signed mail.
- `display_body` puts all texts of the body together, so what was written
  after a photo is shown too. A message that is nothing but files opens with
  an empty text.
- Mail stored before: migration 0064 puts on the `garbled_text` list the
  messages with a file marked inline, and those much larger than their text
  and files can explain. The pass described under "Charsets" corrects them;
  an open message is right at once.
- Tests: `rimu-mime/src/files.rs` and `rimu-core/tests/files_in_the_text.rs`.

## Sender logos

A sender at a company domain is shown with that company's logo; people get
initials. `crates/rimu-logo` does the lookup, the store caches it, and the
bridge exposes `sender_logo_domain`, `sender_logo` (cache only),
`fetch_sender_logo` and `store_sender_logo` (seeding for development and
snapshots).

- Initials and their colour are drawn by the app, not the core: the first
  letters of the first and last words of the display name (else the first
  letter of the address), on one of eight colours picked by FNV-1a (32-bit)
  of the trimmed, lower-cased address modulo 8 (blue, teal, green, amber,
  coral, pink, violet, slate). Another platform should use the same rule.
- What is looked up: only the domain of the sender's address, never the
  address. Personal mail providers (Gmail, iCloud, Outlook, Yahoo, Proton,
  GMX, Yandex, Mail.ru and others, listed once in
  `crates/rimu-logo/src/providers.rs`) are never looked up, nor IP literals
  or invalid names. International names are converted to ASCII first.
- Order: the sender's domain is first reduced to its organisational domain
  (the last two labels, or three under a country suffix like `co.uk`; not
  the Public Suffix List). Subdomains are never looked up, so a sender
  cannot use a different subdomain per recipient to learn who displayed
  their mail. For that domain the BIMI record `default._bimi.<domain>`
  (TXT) is read; its `l=` SVG is fetched when it names an `https:` URL (an
  empty `l=` means the domain declines). The logo's VMC certificate (`a=`)
  is not checked. Without a BIMI logo, `https://<domain>/favicon.ico` is
  fetched. The app
  can ask to skip BIMI when it cannot draw the SVG. The home page's
  `<link rel="icon">` is not looked up: parsing arbitrary HTML is not small
  or safe enough for an avatar.
- What leaves the machine: a DNS TXT query for `default._bimi.<domain>` to
  the nameservers in `/etc/resolv.conf` (own UDP client: random query id,
  answers checked against id and question, 5 s per lookup), and HTTPS GETs
  to the BIMI URL's host and to `<domain>`. Requests carry a generic user
  agent (`Mozilla/5.0 (compatible)`), `Accept: image/*`, no cookies, no
  `Referer`, no credentials, no proxy, nothing about the user.
- Who gets one: only a sender the account's provider vouches for
  (`is_sender_verified`, the check behind remote images, see "Sender
  check"), so a forged address shows initials and not the company's logo.
  Mail in Junk, messages opened from a file and accounts whose provider
  records no result that Rimu knows get initials.
- When: only when the app shows such a sender from a non-personal domain, the
  setting is on, and the cache has nothing or an old result. Concurrent
  requests for one domain run one lookup.
- Limits: `https:` only, default port, host names only (no IP literals); at
  most 3 redirects, each `https:`; 5 s per request; 512 KiB per image; a 2xx
  with an image type (`image/svg+xml` with an `<svg` tag in the first KiB
  for BIMI; ICO, PNG, SVG, GIF, JPEG, WebP for favicons). Before each
  request the host is resolved and refused if any address is not public
  (`rimu_net::is_public`): every special-purpose range of the IANA IPv4 and
  IPv6 registries (loopback, private, carrier-grade NAT, link-local,
  documentation, benchmarking, IETF protocol assignments, multicast,
  reserved), any IPv6 address outside global unicast 2000::/3, and an IPv4
  address carried in IPv6 (mapped, NAT64 `64:ff9b::/96`, 6to4 `2002::/16`)
  that is not public. NAT64 addresses of public IPv4 hosts pass, so
  IPv6-only networks with DNS64 still work. `ureq` resolves the
  name again to connect; its resolver is wrapped so that only public
  addresses are connected to, which stops a DNS answer that changes between
  the check and the connection (DNS rebinding).
- Cache: the `sender_logo` table. A logo is refreshed after 30 days (the old
  one is shown meanwhile), a miss is retried after 7 days. An HTTP failure
  counts as a miss; a DNS failure on the first query counts as offline and
  caches nothing. Rows are not purged when an account is removed (they
  describe domains, not mail) and their bytes are left out of
  `storageStats`.

## Search model

Search by meaning needs an embedding model, multilingual-e5-small, 487 MB
in five files (the ONNX model and its tokenizer files). It is not bundled
and never fetched unless the user asked for search by meaning.

- What and where from (`crates/rimu-embed/src/model_files.rs`, `E5_SMALL`):
  the files of `intfloat/multilingual-e5-small` on the Hugging Face Hub at
  one pinned commit, `https://huggingface.co/intfloat/multilingual-e5-small/resolve/<commit>/<file>`.
  An address that names a commit always serves the same bytes; each file
  also has its size and BLAKE3 hash in the code. To move to another commit,
  change the commit, sizes and hashes together.
- Download (`crates/rimu-embed/src/download.rs`, `verify_or_download_model`; `download_model` is the looser variant described below, no longer used by the app or the CLI): file by
  file into `<models>/<repo>/downloads/<file>.part`, continued with HTTP
  `Range` from the bytes already there, three tries per file. A complete
  part is hashed and only then moved to `snapshots/<commit>/<file>`; a part
  with the wrong content is deleted. A file already in the snapshot is
  hashed too before it is kept. `refs/main` (the commit's name) is written
  last, so the model counts as ready (`ModelSpec::is_ready`) only when every
  file is in place. That is the cache layout of `hf-hub`. `is_ready` (and
  `download_model`, which trusts it) also accepts a cache of another commit,
  as fastembed's own download in an older build left it; neither the app nor
  the CLI relies on it any more: both need the pinned commit verified, so a
  cache of another commit is replaced by a download of the pinned one.
- Record of checks (`<repo>/rimu-verified`, `ModelSpec::is_verified`): after
  every file matched its hash the download writes the commit and each file's
  size and modification time. A file that still has them is not hashed
  again, so the 487 MB are hashed once, not on every start; any other file is
  hashed before it is trusted. It guards against damaged or swapped files,
  not against someone who can write the cache and set file times back.
- Network (`rimu-net`, `UreqDownload`): the same rules as the other GETs
  (`https:` only, public hosts only, a generic user agent, no cookies, no
  credentials, no proxy), streamed to disk instead of held in memory. One
  hop per call; `download_model` follows up to four redirects itself, to
  `https:` only (the Hub answers with a redirect to its own cache or CDN).
  Nothing about the user or their mail is sent.
- Switch (`Core::set_semantic_active`, `Rimu::set_search_by_meaning`): a
  core opened with an embedder can have semantic search switched off and on
  while open. Off, nothing is embedded and searches match by words only;
  the vectors stay. The bridge switches it on only while the model is
  verified (`Rimu::search_model_ready`). The app opens the core able to
  search by meaning and decides by the user's choice (see the app's README,
  "Search by meaning").
- App (`crates/rimu-ffi/src/search_model.rs`): ready means verified. At open
  only the record is read (`is_verified`). `search_model_ready`, which the app
  calls off the main thread, verifies the pinned commit's files on disk when
  no record vouches for them (`verify_model_on_disk`: no network, hashed once,
  then recorded; a file with the wrong content is removed), so a model an
  earlier build downloaded is checked in a second or two instead of fetched
  again. A cache of another commit is not ready: the app's download, which
  runs only after the user turned search by meaning on, uses
  `verify_or_download_model` and fetches the pinned commit. The lazy embedder
  (`FastEmbedder::lazy`) loads only with `FastEmbedder::from_verified_cache`;
  nothing at run time goes through `hf-hub`.
- CLI (`crates/rimu-cli/src/model.rs`): `--semantic` runs
  `verify_or_download_model`, which insists on the pinned commit with every
  file verified (a complete, unrecorded cache is hashed once without any
  request; another commit's cache is replaced by a download of the pinned
  one), prints progress to stderr, and then loads the model with
  `FastEmbedder::from_verified_cache`, which builds it from the checked
  files' bytes, so `fastembed` and `hf-hub` never reach the network (nor
  follow `HF_HOME` or `HF_ENDPOINT`). The app's lazy embedder loads the same
  way. `hf-hub` is still compiled in (fastembed's default features) for
  `FastEmbedder::new`/`with_options`, which only the throughput test and a
  comparison test use.

## Translation

Mail is translated on the device, never by a service.

- Engine (`crates/rimu-bergamot`): Bergamot, the Marian-based translator
  Firefox uses, from the `inference` directory of `mozilla/translations`.
  It and the six libraries it is built with are git submodules under
  `vendor/`, each pinned to one commit. It is behind the cargo feature `engine`, off by
  default, so `cargo build` and `cargo test` need neither a C++ toolchain
  nor a network; without it `Engine::shared` answers `NotBuilt` and the app
  shows no translation UI. With it, the build copies the submodules' tracked
  files into `target/bergamot/<recipe>-<arch>/src` in the layout the engine
  expects, applies `patches/` to that copy (the submodules stay clean), and
  builds it with CMake together with `native/shim.cpp`, a C interface of six
  functions. A moved pin makes the copy anew. Needs `git`, `cmake` and the
  submodules checked out (`git submodule update --init --filter=blob:none`);
  no cross-compiling.
- Sealing: the engine brings its own protobuf-lite (inside SentencePiece),
  and ONNX Runtime (search by meaning) has another protobuf. Linked as plain
  static libraries the two merge and the search model crashes while loading.
  So on macOS the build merges the engine's libraries into one relocatable
  object that exports only `rimu_bergamot_*` (`build.rs`, `seal`).
- One engine per process (`Engine::shared`): Marian keeps a global logger,
  so a second engine fails. At most four models stay loaded.
- Models (`crates/rimu-translate/catalog.json`, written by
  `make-catalog.py` from Mozilla's model registry): 118 language pairs, each
  to or from English; another pair goes through English (`Catalog::route`).
  Every file has its path in Mozilla's storage (`baseUrl`), its packed and
  unpacked size and SHA-256 for both. The app does not download from
  Mozilla: `mirrorUrl` names a release of the public repository
  `rimu-app/translation-models` that holds every file unchanged under its
  own name (`Catalog::url`), so the addresses stay the same for as long as
  a build is in use. To move to newer models: regenerate the catalog, make
  a release named after the registry's date, copy the files there with
  `mirror-models.py`, and put the release's address in `mirrorUrl`.
- Download (`download.rs`): file by file, continued with HTTP `Range`,
  unpacked from gzip, both hashes checked, into
  `<data>/translation/<from>-<to>/`; the marker `rimu-verified` is written
  last and is what makes a model count as installed. The app's fetcher
  (`NetFetch` in `crates/rimu-ffi/src/translation.rs`) follows up to three
  redirects, each as a request of its own with the usual destination checks,
  because a release file on GitHub answers with one to its storage host.
  Nothing is fetched until the user asks for a language.
- Language of a message (`detect.rs`): `whatlang` on the message's text;
  only a reliable answer counts, anything else means no note.
- Rendering (`crates/rimu-render/src/translate.rs`,
  `Core::render_message_translated`): the translator is handed to the
  sanitizer, which gives it the text of each block as an HTML fragment and
  puts the answer back, so everything else (policy, trackers, quote folding,
  search marks, dark mode) is the same pass as for the original. The engine
  keeps inline tags in place (`Markup::Html`).
- Cache (`crates/rimu-ffi/src/translation.rs`): translated fragments are
  kept in memory, up to 8192, keyed by language pair and text. Nothing
  translated is written to disk, so there is no second copy of mail text.
- Preferences are the app's (`TranslationSettings`): the language to
  translate into (the system's first supported language), the languages
  the user reads (the system's languages) and the languages that are always
  translated (none at first; the reader asks for a translated render of
  such mail when its model is installed); the core is told the pair per
  call.

## Accessibility

The app draws its own lists, menus and popovers, so what assistive
technology reads is set by hand, in three shared pieces. `RowAccessibility`
composes a list row's one label from the row's data, and
`AppModel+RowAccessibility` offers the enabled lines of the row's own menu
as actions that act on that row alone, through the same path a right-click
takes, so the two cannot drift apart. `MenuAccessibility` makes an overlay
a labelled modal group, moves the accessibility focus in and back to the
opener, and speaks the highlighted line through `Announcer`, the one place
that posts an announcement (tests replace its `post` closure). `WindowOverlay`
lists every menu and popover of the main window; the window's shortcuts are
off while any is open, and a test opens each one in turn, so a new overlay
that is not listed fails it. SwiftUI builds no accessibility tree for a
hosted view in a test run, so the tests cover the pure parts (labels, the
action lists, spoken text) and the rest needs a person with VoiceOver.

Contrast is a property of the theme data, not of the views: the built-in
sets were brought to WCAG 2 targets by shifting OKLCH lightness only, hue
and chroma kept (`scripts/themes/contrast_fix.py`), and `ThemeContrastTests`
asserts every target for every set. Two tokens exist only for contrast:
`border/control` separates control outlines, the switch's off track and an
empty checkbox (3:1)
from the decorative `border/strong`, and `accent/button` lets a primary
button's fill be darker than `accent/default`, which also draws selection
bars, focus rings, the switch's on track, a checked checkbox and the caret; theme files that
predate them copy `border/strong` and `accent/default` (`ThemeFile`). The
colours of account shapes, `marker/<colour>`, are the initials colours
`avatar/<colour>-fg` (also for theme files without them), except for three
changed for contrast (Catppuccin Latte amber and pink, Solarized Dark pink);
all stand at 3:1 on `bg/sidebar`, `bg/window`, `bg/surface`, `bg/elevated`,
`bg/hover` and `bg/selected` (`AccountShapeTests`). A
row's faint text takes `text/secondary` on a selection fill
(`Palette.faintText`), since `text/tertiary` reaches 4.5:1 only on the
unselected surfaces. An initials avatar's fill is kept apart from the fills
it is drawn on in the theme data too, with no ring or other view rule: each
`avatar/<colour>-bg` stands at least 0.03 in OKLab (so hue counts, not only
lightness) from `bg/window`, `bg/surface`, `bg/elevated`, `bg/hover` and
`bg/selected` in every built-in set, by the same lightness-only shift
(`scripts/themes/avatar_fix.py`, asserted by `AvatarVisibilityTests`); Mono's
one avatar grey was the selection fill itself before that.

## Calendar invites

A meeting invitation gets a card in the reader with its details and,
when the user can answer, Yes / Maybe / No. Like the unsubscribe offer,
nothing is stored about the message itself: the card is worked out from the raw file
whenever the app asks (`Core::invite_card`, `rimu-core/src/invite.rs`),
and acting works it out again rather than taking anything from the app.

- Finding the event (`rimu-mime/src/calendar.rs`,
  `invitation_calendar`): the first `text/calendar` part of the message
  in any position (Outlook, Apple Mail and Fastmail send it as the last
  alternative of the body, Google also attaches it as `invite.ics`), else
  the first part of type `application/ics` or named `*.ics`. A forwarded
  message attached as `message/rfc822` is not looked into, and a part
  over 1 MiB is skipped. Text parts come out converted from their
  charset to UTF-8 by `mail-parser`.
- Reading it (`rimu-calendar`): a hand-written, lenient reader of RFC 5545
  content lines and the few value types a card needs (one event chosen
  from the file, `UID`, `SEQUENCE`, `RECURRENCE-ID`, summary, location,
  start and end, organizer, attendees and their `PARTSTAT`, status,
  `DTSTAMP`, and the repeat rule as one English phrase, or "Repeats" for a
  rule it does not describe). Anything it cannot read safely (no event,
  no `UID`, no readable start, more than 1 MiB) is an error, and the app
  shows the attachment as before. Times are resolved with `chrono-tz`
  (IANA names, the database compiled in; MIT OR Apache-2.0, like the
  `chrono` it builds on), Outlook's Windows zone names through a
  built-in table, and anything else through the file's own `VTIMEZONE`.
- Only the newest version of an event takes an answer. The version
  (`SEQUENCE`, `DTSTAMP`, cancelled or not) every verified sender mails is
  noted per event when the message is stored (`invite_version`, migration
  0055; mail from before it once, when the core opens). An invitation its
  sender or organizer has since cancelled reads as cancelled, and one they
  have changed can only be read (`Core::overtaken`). The note outlives the
  later message.
- No card (`None`) when there is no readable calendar part, when the
  method is `REPLY`, `COUNTER` or another one, when the message has a
  copy in Sent or Drafts, or when its `From` is one of the user's
  addresses (any account). Otherwise the state is, in order:
  - Cancelled: `METHOD:CANCEL` or `STATUS:CANCELLED`.
  - Read-only (details and "Add to Calendar"): `METHOD:PUBLISH` (also a
    calendar without `METHOD`); the user is not an attendee, matched
    without regard to case against the holding account's address and its
    aliases (`attendee_match`); the event has no organizer address; the
    message has a copy in Junk; or the sender is not vouched for by the
    check that guards remote images (`sender_verified`, a single `From`).
    A remembered answer does not lift this.
  - Otherwise by the answer remembered for the event: none gives
    Unanswered; one for the same `SEQUENCE`, or for a higher one (this is
    an older copy), gives Answered; one for a lower `SEQUENCE` gives
    Updated with the old answer.
- The card carries the title, start and end (a UTC instant with the
  organizer's IANA zone when known, a floating time, or whole days with an
  inclusive last day), the repeat phrase, the location, the organizer's
  name (else address), the other guests (not the organizer, not the
  user; name else address, in file order) and whether the user is a guest.
- Attachments: when a message has a card, `message_details` leaves out
  the calendar files it stands in for: every `text/calendar`,
  `application/ics` or `*.ics` attachment whose event has the card's
  `UID`, which includes the body's calendar alternative (`mail-parser`
  lists an alternative that is neither text nor HTML among the
  attachments). `Core::attachment` counts positions the same way, mapping
  the app's index past the hidden files, so downloads still get the part
  the list shows. Without a card nothing changes.
- Answering (`Core::answer_invite`): only from Unanswered, Answered or
  Updated (`CoreError::InviteNotAnswerable`, `Invalid` across the bridge,
  otherwise). `rimu_calendar::build_reply` makes an iTIP `REPLY` (RFC
  5546): `UID`, `RECURRENCE-ID`, the times, `SUMMARY` and `ORGANIZER`
  copied verbatim (with the `VTIMEZONE`s they name), the invitation's
  `SEQUENCE`, one `ATTENDEE` with the `PARTSTAT` and the user's address
  exactly as the account stores it (the main address or the matched
  alias, with that address's display name as `CN`), and `DTSTAMP` now. It
  is sent (RFC 6047) from that address of the holding account to the
  organizer only, with the subject and plain text "Accepted: <title>",
  "Tentative: …" or "Declined: …", the calendar as the last alternative
  of `multipart/alternative` (`text/calendar; method=REPLY;
  charset=UTF-8`, not an attachment, built by `rimu-mime` from
  `OutgoingMessage::calendar`), `In-Reply-To` and `References` to the
  invitation, through the outbox with the undo-send delay and filed in
  Sent like any reply. The clock is the caller's (`now`).
- The remembered answer: `invite_answer` (migration 33,
  `rimu-store/src/invite_answers.rs`), one row per account, `UID` and
  `RECURRENCE-ID` (empty for the whole event) with the answered
  `SEQUENCE`, the answer and the time; it goes with its account. It is
  written in the transaction that queues the answer, and the previous row
  is returned. `undo_invite_answer` cancels the queued answer and writes
  that previous row back (or deletes the row), also in one transaction; the
  app still does the two with `cancel_send` and `restore_invite_answer`.
- "Add to Calendar": `Core::invite_ics` returns the calendar bytes
  whenever there is a card; the app hands them to the system.
- Across the bridge (`rimu-ffi/src/invite.rs`): `invite_card`,
  `answer_invite(message_id, answer, undo_seconds)`,
  `undo_invite_answer(message_id, outbox_id, previous)`,
  `restore_invite_answer(message_id, previous)`, `invite_ics`, and the
  records and enums `InviteCard`, `InviteTime`, `InviteState`,
  `InviteAnswer`, `InviteReply`, `StoredInviteAnswer`.
- Not done: no EventKit (Rimu does not read or write the Mac's
  calendars, so it cannot show conflicts or put the event in a calendar
  itself), no card for an answer (`REPLY`) or a counter-proposal, no
  proposing another time, no expansion of repeating events into
  occurrences (the rule is only described), and no answer to one
  occurrence of a repeating event other than the one the invitation is
  for.

## Signed mail

"Signature" in this section is the cryptographic one (OpenPGP or S/MIME);
the text people put under their mail is "Signatures" above. This is the
first of four slices (check signatures, decrypt, sign, encrypt): Rimu holds
no private key yet.

- Taking a message apart (`rimu-mime/src/signed.rs`): `signed_message`
  hands out the signed bytes and the signature of a `multipart/signed`
  whose second part is `application/pgp-signature`,
  `application/pkcs7-signature` or `application/x-pkcs7-signature`, or the
  CMS object of S/MIME "opaque" signing (`application/pkcs7-mime;
  smime-type=signed-data`). Only the top part of a message counts: a signed
  part inside a message (a list that adds a footer, a forward) never
  vouches for the text around it. The signed bytes are the first part
  exactly as sent, with bare LF made CRLF. The signature half of a
  `multipart/signed` (`signature.asc`, `smime.p7s`) is not an attachment:
  it is left out of `ParsedMessage::attachments` and of
  `attachment_data`'s numbering.
- Opaque-signed S/MIME keeps its text inside the CMS object.
  `Core::readable_message` (used by every reading path: rendering,
  details, attachments, inline images, replies, forwards, quoting) returns
  such a message with the content unwrapped under the original header
  (`with_body_entity` drops the old `Content-` fields and takes only the
  `Content-` fields of the inner part's header: an inner `From`,
  `Reply-To`, `Subject` or `Authentication-Results` is not carried over,
  so the sender, the reply target and the provider's verdict are always
  the outer ones, the same ones the signature is tied to); ingest builds
  the list row from that form and the index reads it, so the preview and
  search see the text. The stored bytes and "Show source" stay as sent.
  Unwrapping does not check anything.
- Checking (`rimu-crypto`): pure functions over bytes; no store, no
  network, no private keys.
  - OpenPGP (`verify_pgp`): every signature in the part is tried against
    the keys its issuer key id names: the user's own and the stored
    ones. A signature that fits, from a
    key that was good at the signature's own time (not revoked, in its
    lifetime, allowed to sign; a subkey also needs a valid binding with a
    back signature that was itself made by then and had not run out), is
    valid. One that names a known key and does not fit
    is invalid. Anything else is not checked, with the reason
    (`PgpUnchecked`): no key that made it, a signature that cannot be
    read, a weak hash, a date ahead of the clock, the signature's own
    expiry, a key that was not good at the time, or a key without history
    from that time. When signatures give different reasons, the one that
    came closest to a result is reported.
  - What a key may do is read as of the signature's time
    (`pgp_key.rs`, `standing_at` and `in_force_at`): the self-signature
    or subkey binding that was the newest then, among those that had not
    run out (a signature can carry its own expiry, RFC 9580 section
    5.2.3.18), decides expiry and uses. A later one never counts: what a
    key was allowed afterwards says nothing about the moment. So a copy
    that holds only later self-signatures or bindings (keys are often
    published with the older ones stripped) cannot vouch for earlier
    mail: its standing is unknown, the message stays readable and gets no
    verified mark ("no key history"). The cost is that mail older than a
    key's last renewal is not checked until Rimu has a copy from that
    time; copies are merged, so a key learned early keeps its history.
    The addresses a key names are read the same way (`emails_at`): an
    address counts while a signature the primary key put on its user id
    covers the moment, so a user id added in 2025 did not sign mail dated
    2024, one whose certification ran out no longer counts, and a revoked
    user id never counts. A key left with no address signs for nobody.
    Only revocations the primary key itself made count (`revoked_at`);
    one that says "superseded" or "retired" leaves earlier signatures
    good, any other ends the key for all time.
  - Hashes (`pgp_policy.rs`): rPGP checks with whatever hash a signature
    names, so Rimu applies its own rule. MD5, SHA-1 and RIPEMD-160 never
    count, on a message signature or on a key's own signatures. The date
    a signature carries is its maker's claim and does not bring a hash
    back: Sequoia accepted SHA-1 self-signatures until February 2023 by
    the checking program's clock, and that day has passed. A key with
    only SHA-1 self-signatures names nobody until its owner signs it
    again. A revocation is honoured whatever its hash. A message
    signature with a weak hash, one past its own expiry, and one dated
    more than a day ahead are passed over, never called valid or changed.
  - S/MIME (`verify_smime`, macOS): `CMSDecoder` checks the signature of
    the first signer; the certificate chain is evaluated with the Mac's
    S/MIME policy, configured for signing (below), against the roots this
    Mac trusts. Order of results:
    signature does not fit, certificate expired (by today's date),
    not trusted (no chain to a trusted root, an extended key usage that
    leaves out mail, or a key usage that allows neither `digitalSignature`
    nor `nonRepudiation`, RFC 8550 section 4.4.2), valid. Rimu calls
    `CMSDecoderCopySignerStatus` itself instead of through the
    `security-framework` wrapper: the wrapper evaluates trust inside the
    call, before fetching can be switched off, and panics on the null
    trust object the framework returns for a signature whose content is
    missing. The trust object is taken unevaluated, fetching is switched
    off, and it is evaluated once (a test listens on the address a
    sample certificate gives for its missing issuer and sees nobody
    come). The policy is the system's S/MIME policy
    (`kSecPolicyAppleSMIME`, made with `SecPolicyCreateWithProperties`
    and no address, so it does not compare the sender: "signed by
    another address" stays the core's to say). At its defaults (macOS
    27) the policy is one for signing and encrypting at once: it refuses
    a certificate whose key usage is `nonRepudiation` alone
    (`errSecInvalidKeyUsageForPolicy`), which RFC 8550 section 4.4.2
    lets sign, and accepts one that may only encrypt. Asked for
    `kSecPolicyKU_DigitalSignature` and `kSecPolicyKU_NonRepudiation` it
    accepts either usage and refuses the encryption-only certificate,
    but also one with no Key Usage extension. So `verify_smime` reads
    the signer's certificate from the CMS object first
    (`CMSDecoderCopySignerCert`, nothing is judged by that) and asks for
    the two usages exactly when the extension is present
    (`signing_policy`). Rimu's own two usage checks
    (`allows_signing_mail`) stay beside the policy, so the result does
    not rest on what a system update makes of it.
    `tests/smime_policy.rs` keeps these observations and fails if the
    system's policy changes. Tests listen on the addresses
    sample certificates give for a missing issuer (47613), an OCSP
    responder (47614) and a revocation list (47615) and see nobody come;
    a port that cannot be listened on fails the test. The tests show
    that no connection is made; they could not show that switching
    fetching off is what prevents one, because the trust service did not
    connect to these local addresses with fetching allowed either. Other
    macOS versions are not verified.
    `fixtures/make-smime-policy.sh` makes the `smime-policy-*` samples
    under an authority of their own and touches nothing else.
    Nothing is fetched: a certificate can name
    addresses for its issuer, revocation lists and OCSP, and a sender who
    makes their own certificate could use them to learn when a message is
    opened. So revocation is not checked.
- Rows stored before the rule that only the inner `Content-` fields are
  taken (schema 40, between `379fe44` and `43a3327`) could carry the
  sender and subject found inside the signature. `Core::open` puts them
  right once per store (`rimu-core/src/stored_sender_repair.rs`,
  recorded in the setting `stored-sender-repair`): it reads the start of
  every stored message from disk, and for each opaque-signed one parses
  it as ingest does now and lets `Store::relist_sender` replace the
  row's sender and subject, correct the address book, and queue the
  message for the keyword index and the system's search again. Nothing
  is downloaded: the raw bytes of every stored message are local. A
  message that cannot be read just then is logged and remembered in the
  setting `stored-sender-repair-retry` (`id:failed retries` entries, at
  most 500). Each later `Core::open` checks only those messages: one
  that is repaired, needs nothing or is no longer stored is forgotten,
  and one that fails again is kept for up to 5 starts after the pass,
  then given up. A start with nothing remembered reads two settings and
  no message. The row's date,
  `Message-ID` and thread are not recalculated, and neither is its
  vector for search by meaning. The pass costs about 75 microseconds a
  message, once. Independently of the repair, `Core::signing_status`
  returns no status while the row's sender address differs from the
  message's one `From` address (`Core::listed_sender_is`), because the
  reader shows the mark beside the row's sender.
- The sender (`rimu-core/src/signed_mail.rs`, `Core::signing_status`): a
  signature proves that a key's holder wrote the bytes; the mark says the
  sender did. A message needs exactly one `From` field with one address
  (two `From` fields give no status: readers disagree about which
  counts; `sender_verified` refuses such a message too, so it is never
  `SenderTrust::Verified`, loads no remote content by a sender's rule and
  teaches no key), and a good signature whose key or certificate does not name
  that address is reported as signed by another address. For OpenPGP,
  naming is not enough: a user id is the key holder's own claim. The key
  must also have been announced by that address (`key_owners`), so a key
  with user ids for A and B that only A's mail announced signs for A
  alone until B's own verified mail announces it too. The user's own keys
  (the ones held for their accounts, Settings › Accounts) need no
  announcement: they sign for every address they name, for as long as the
  account is there (`signer_keys.rs`, `PgpKeyOrigin::OwnKey`), so mail the
  user signed is checked in Sent and wherever a copy arrives. When the
  same key was also learned from mail the two copies are merged for the
  check, so a revocation that arrived by mail counts; a learned copy too
  large to read back leaves the key out. Statuses: `SmimeValid`,
  `PgpValid`, `Invalid`, `OtherAddress`, `Untrusted`, `Expired`, `NoKey`
  (no key of the sender made the signature) and `NotChecked` with a
  `SigningUnchecked` reason for everything else that was passed over.
  The reader's popover is titled "Signed, not verified" for both, and says
  that there is no key for the sender for the first alone
  (`SigningNote.why` has a sentence for each reason).
- Keys (`pgp_key`, `pgp_key_id`, migration 0040; `pgp_key_address`,
  migration 0041, the addresses that announced each key): OpenPGP public
  keys come
  from `Autocrypt` headers (Level 1 rules: one header, `addr` equal to
  `From`, no unknown critical attribute). The header sits outside the
  signature, so for a forged `From` it would carry the forger's key; a key
  is therefore learned only from a message whose sender is
  `SenderTrust::Verified` (the account's provider reports DMARC passed, or
  it is the user's own mail; never Junk, never a message opened from a
  file). Keys are learned as mail is stored (`Core::ingest_as`, a failure
  never loses the message) and again when a signed message is opened,
  which covers mail stored before this existed. A later copy of a known
  fingerprint is merged into the stored one inside the same write
  (`Store::save_pgp_key` with `PgpKey::merged_with`): signatures the
  primary key itself made are added (revocations, new subkeys, new
  expiry), nothing is ever dropped, so older mail cannot undo a
  revocation, and the new subkeys' ids are indexed. A copy in which the
  owner revoked every address names nobody: it is never learned as a new
  key (`PgpKey::from_bytes`), and it is still merged into a key Rimu has
  (`PgpKey::from_bytes_unnamed`), which then signs for nobody. A key is
  at most a megabyte. A merge leaves nothing out for want of room: any
  self-signature may be the one in force at the time of some message,
  and one that allows less than the one before it takes a permission
  away for exactly the time until the next, so leaving it out would let
  the older, wider one speak for that time. A key is read back up to a
  megabyte and 64 KiB. A merged key over that is stored all the same and
  cannot be read back, so it signs for nobody from then on, and older
  copies arriving later do not replace it: a key whose history does not
  fit is not believed in part. There is no key server or WKD lookup yet, so
  mail from a sender whose provider result Rimu cannot read shows "Signed,
  not verified" until the user adds the sender's key from a file
  (`Core::add_sender_key`, "Add Key…" in the popover): the key is kept for
  that sender's address alone (`PgpKeySource::File`), and only when it names
  it. The user's choice of a file says nothing about whose key it is, so a
  signature it checks reads "Identity · Not verified", as with a key
  from mail.
- Certificates (`smime_certificate`): the certificate of a valid S/MIME
  signature by the sender of a stored message is kept, for encrypting to
  them in a later slice. Nothing is added to the Keychain.
- Bridge: `MessageDetailsInfo.signing` (`SigningStatus`), filled by
  `Rimu::message_details`; a failure while checking is reported as no
  signature so the message still opens.
- Not done: inline (clear-signed) PGP text, signed parts below the top
  part, S/MIME outside macOS, more than the first S/MIME signer, the
  signing time as the date for certificate validity, revocation.
- Tests: `crates/rimu-crypto/tests/fixtures/make.sh` makes the sample
  messages with throwaway keys and a throwaway certificate authority
  (`gpg`, `openssl`; no private key is kept). S/MIME tests pass that
  authority as an extra root (`Core::signing_status_trusting`), so nothing
  is added to any keychain. The S/MIME tests are slow under `cargo test`
  (seconds each) because the Security framework reads the folder of the
  test binary once; in the app the check takes milliseconds.

## Encrypted mail

Reading mail encrypted to the user with OpenPGP (PGP/MIME) or S/MIME.
Sending encrypted mail is a later slice; signing what is sent is under
"Signing outgoing mail".

- Recognising (`rimu-mime/src/encrypted.rs`): `is_encrypted` looks at the
  top part's content type only (`multipart/encrypted` with the PGP
  protocol, or `application/pkcs7-mime` that is not signed-data);
  `encrypted_message` hands out the encrypted bytes. Only the top part
  counts. The store marks such messages (`message.encrypted`, migration
  0042, with a backfill).
- OpenPGP (`rimu-crypto/src/pgp_decrypt.rs`): `decrypt_pgp` tries every
  secret key the core holds. Only integrity-protected data is opened
  (SEIPD v1 and v2, and GnuPG's older AEAD packet); the legacy packet
  without a check is refused, and a message that fails its check is
  "damaged" and shows nothing. Limits: 64 MB encrypted, 256 MB opened. A
  signature inside the encryption is judged by the same rules as a
  detached one. The core remembers the last few opened messages
  (`Opening`), and what such a signature said with them. That verdict
  depends on the sender's stored key and on the clock, so a remembered
  opening with a signature inside is used again only while it is fresh
  (`Opening::fresh`): no stored public key was added or changed since
  (`EncryptionState::keys_changed`, called when `save_pgp_key` reports a
  change) and the signature's own expiry has not passed. Otherwise the
  message is opened and checked again, so a revocation learned from
  later mail takes the mark off without a restart.
- S/MIME (`smime_decrypt.rs`, `ber.rs`): EnvelopedData and
  AuthEnvelopedData; key transport RSA PKCS#1 v1.5 and OAEP; content
  AES-CBC, 3DES-CBC and AES-GCM. The private-key step is behind the
  `SmimeIdentity` trait; the app's implementation (`smime_identity.rs`,
  macOS) asks the Keychain (`SecKey::decrypt_data`). Identities are read
  from the Keychain only when the app calls `load_keychain_identities`,
  never at `open`, so tests and the command line tool never read the
  user's Keychain.
- The user's OpenPGP key (`pgp_secret.rs`): one per account. `generate`
  makes an Ed25519 key with a Curve25519 encryption subkey (v4, no
  expiry); `import` reads an armored or binary secret key and unlocks it
  with its passphrase. The core keeps the unlocked key in memory only
  (`Core::set_pgp_secret_key`); keeping it between runs is the app's part
  (see the macOS README), as with passwords.
- The readable form (`rimu-core/src/encrypted_mail.rs`): `opening` gives
  the message as it reads after decryption (the outer header over the
  inner entity, `with_decrypted_entity`; a protected `Subject` from inside
  replaces the outer one, nothing else comes from inside) and caches the
  last eight. Everything that reads a message (rendering, details,
  attachments, the signature check) goes through it. A message that
  cannot be opened reads as its outer header over an empty body.
- Answers (`rimu-core/src/encrypted_original.rs`): what is sent is not
  encrypted, so `reply_draft` and `forward_draft` of encrypted mail come
  without `quoted`, without attachments and, when the outer subject
  differs from the one inside, with "Encrypted message" as the subject.
  `Core::encrypted_original` gives what was left out, for the user who
  asks to include it. `DraftInfo.answers_encrypted` tells the app that a
  draft is such an answer; for a saved draft it follows from the message
  it answers (`draft_answers_encrypted`) and is not stored. A draft of
  another mail program that quotes in its text is not called one.
- Status: `Core::encryption_status` and `MessageDetailsInfo.encryption`
  (`EncryptionStatus`): opened with a PGP key (its id) or a certificate
  (its issuer), no key (which kind, and the account's address), or damaged.
- What is stored: nothing decrypted, unless the user turns on "Search
  encrypted mail" (the `setting` table, `search-encrypted-mail`, off by
  default). Off: the list row keeps the outer subject, its preview is
  "Encrypted message", it lists no attachments, and the search index and
  the meaning vectors hold nothing from inside. On: the row, the index and
  the vectors are made from the readable form, and text in its scans is
  recognized (see "Text in scans"). Turning the setting off notes every
  encrypted message as stale in the setting's own transaction (see "Stale
  index entries"), and every message it is not known of yet whether it is
  encrypted: from then on no search uses what the index or the vectors
  hold of it, also when the program ends there, an index cannot be written or
  no embedder is loaded. What rows show follows at the same moment (see the
  next point). Changing the setting or the
  keys runs `relist_encrypted_mail`, which rewrites the rows, removes the
  index documents and vectors, has the system's search drop its entries
  (see "System search") and queues the messages again; a mutex
  (`index_gate`) keeps it apart from indexing. A message being stored
  meanwhile is not known to that pass: it is looked at once more after it
  is stored when the setting or a key changed since it was read
  (`relist_if_changed`). Whether a message is encrypted is stored in the
  transaction that stores the message (`message.encrypted`,
  `message.encryption_known`, migration 0072). For mail stored before that a
  missing mark can be a lost one: a background thread reads each such message
  once, the newest first (`look_through_stored_mail`), and marks and relists
  the encrypted ones.
  A file counts only when its content is that of its message
  (`Store::message_file`): one that is missing, damaged or holds something
  else leaves the message unknown until sync has downloaded it again or the
  next launch.
  Tantivy keeps deleted
  documents on disk until their segments merge, so turning the setting
  off stops finding the text at once but does not wipe it from the index
  files at once.
- What rows show (`rimu-store/src/withheld.rs`): each row records whether its
  subject, preview and attachments are known to hold nothing from inside an
  encrypted message (`message.outside_only`, migration 0079; written with the
  text, `TextSource`). While the setting is off, a row that is not is
  *withheld*, by one SQL condition (`withheld!`) that every query handing out
  such text uses: the lists, conversations, search results, notifications and
  the rules see an empty subject, no attachments and an empty preview
  ("Encrypted message" when it is known to be encrypted). Both searches pass
  the message over, and the system's search is not fed it. So the setting
  holds for all of them from its own transaction on, also for a message whose
  file cannot be read; the system's search drops what it has of one that
  nobody can check (`withdraw_withheld_from_system_search`). The pass over
  encrypted mail then takes the inside out of the rows themselves; a message
  whose file cannot be read loses its subject too, as nobody can tell which of
  the two it is (`withhold_unreadable`). What is left is a stand-in
  (`TextSource::StandIn`, stored as encrypted with `encryption_known` 0): it
  is read again when the message was downloaded anew and at the next launch.
  Earlier versions stored a stand-in as read; a row with that text (no
  subject, "Encrypted message") counts as one again (migration 0088).
  What a rule may go by is a question of its own, also with the setting on:
  of a row that is withheld or has a stand-in only the sender is known
  (`InboxMessage::is_unknown`). The rules look at such a message first, and
  when it cannot be read, a rule that asks for anything else gives no answer:
  the message waits, and is not counted or acted on. After the upgrade
  that brought the column, all mail of a user who had turned the setting off
  is withheld until it was looked at: the newest 500 messages before the core
  is open, the rest on the background thread, and the app reads its lists
  again when that is over (`Rimu::relist_encrypted_mail` waits for it). Who
  never touched the setting has nothing stored from inside, and nothing is
  withheld. The command line tool looks at everything before its command.
- Remote content (`remote_limit`): mail that was decrypted never loads
  remote content by a sender's "always" rule. OpenPGP mail and S/MIME
  mail with AES-GCM load it when the user asks for that message. S/MIME
  mail with a CBC cipher has no integrity check, so an attacker who
  changes it could make it leak its own text through a remote address
  (EFAIL): it never loads remote content.
- Not done: encrypted parts below the top part, inline PGP text, S/MIME
  key agreement (ECDH) and outside macOS, more than one OpenPGP key per
  account, keys on OpenPGP cards.
- Tests: `crates/rimu-crypto/tests/decryption.rs` (samples from
  `fixtures/make.sh`, tampered copies, a test identity made with the
  `rsa` crate) and `crates/rimu-core/tests/encrypted_mail.rs` (end to
  end, with injected identities; `encrypted_original.rs` beside it covers
  answers). The Keychain identity is tested against
  a temporary keychain file; the user's keychains are not touched.
- Known advisories in rPGP's dependencies that matter once secret keys
  are used: `rsa` (RUSTSEC-2023-0071, a timing side channel in RSA
  private-key operations) and `crypto-bigint` (RUSTSEC-2026-0387). Both
  need an attacker who can time many decryptions on this Mac; S/MIME
  private-key steps do not use them (they run in the Keychain).

## Signing outgoing mail

Mail the user sends can carry a detached signature, OpenPGP (PGP/MIME,
RFC 3156) or S/MIME (RFC 8551). Encrypting what is sent is a later slice.

- The choice is the account's: `account.sign_outgoing` (migration 0044;
  NULL for off, `smime` or `pgp`; `OutgoingSigning`,
  `Core::sign_outgoing`, `Core::set_sign_outgoing`). There is no choice
  per message.
- Which mail (`Core::signs_from`, `rimu-core/src/outgoing_signing.rs`): a
  message is signed when its account signs and its `From` address has a
  certificate (among the Keychain identities the core holds) or an
  OpenPGP key (among the keys the app handed it) of that kind, even one
  that cannot sign now. Mail from an address that has none goes unsigned.
  The same call tells the composer whether to show its mark.
  `queue_message` resolves the sending address once
  (`Store::sender_for`) and hands that one answer to the message
  builder (`outgoing_message_from`), the envelope sender and this
  decision, so a change of the default address meanwhile cannot make
  them differ; the decision is stored in `outbox.sign`, so a later
  change of the setting does not touch mail already queued.
- "None" needs a lookup that was complete (`CredentialLookup`: not done,
  complete, failed; one state for the S/MIME identities and one for the
  PGP keys). Each list lives with its state under one lock (`Held`) and
  the two are always written and read together, so a list emptied by a
  refresh that failed is never judged by the "complete" of the lookup
  before it. `Core::load_keychain_identities` records whether the
  Keychain search succeeded and read everything: `keychain_identities`
  returns `KeychainUnread` when the search fails, looks at every
  identity with no count limit, and reports the lookup incomplete
  (`KeychainSearch::complete`) when an identity that may be for mail
  could not be read (its certificate, its addresses or the private key
  of a certificate that names an address). Only an identity whose
  certificate was read in full and names no address is passed over as
  not for mail. The system's own list of a certificate's addresses does
  not settle that (it can be empty, without an error, for names it could
  not parse), so the certificate is always read here too
  (`named_addresses` in `certificate.rs`, which reports a subject
  alternative name extension or `emailAddress` attribute it could not
  decode); an identity with such a place keeps the addresses that were
  read and makes the lookup incomplete. Besides `rfc822Name`, an
  `SmtpUTF8Mailbox` other name (RFC 8398, an address with a non-ASCII
  local part) is read as an address. An identity says which addresses
  it is for (`SmimeIdentity::mail_addresses`: the Keychain identity's
  joined list, by default the certificate's own), and queueing, signing
  and Settings ask the identity, so an address only the system could
  read still selects it; validity and usages always come from the
  certificate. Mailboxes are compared in one form
  (`rimu_model::mailbox_key`, used for a certificate's addresses, for
  the sender at queueing and at signing, and in Settings): the domain
  lower-cased with internationalized labels as A-labels, so
  `bücher.example` and `xn--bcher-kva.example` are one domain; a local
  part with a character outside ASCII byte for byte, with no case
  folding and no normalization (RFC 9598 §5), so `Rémi@` and `rémi@`
  are two mailboxes; an ASCII local part lower-cased, as everywhere in
  Rimu. Sending addresses are kept the same way
  (`mailbox_as_kept`, the domain as typed), and so are the addresses
  read from a message's headers (`rimu-mime`'s parser), so a capital
  outside ASCII survives from the mail that was received to the reply.
  Wherever a sender is chosen the address is matched as a mailbox and
  what comes back is the address as the account has it stored:
  `Store::sender_for` (also `add_sender_address`,
  `remove_sender_address` and `set_default_sender`, so one mailbox is
  one alias in either spelling of its domain; a store from before that
  can hold one mailbox twice, which `reconcile_equivalent_aliases`
  makes one alias of when the store is opened, keeping the default and
  its name (a default alias that is the account's own address gives
  the account its name, also an empty one, so mail that went out
  without a name still does), and until then an edit reaches the row
  it names exactly),
  and `addressed_to` for
  Reply, Reply All, Forward and a draft taken over from the server
  (`edit_draft_message`). The app compares with the same rule
  (`same_mailbox` over the bridge, `SenderAddresses.same`): the From
  line, the one checked row of the From menu and the Add address
  dialog. Where the app compares two addresses as text it compares
  their bytes (`SenderAddresses.exact`), since Swift's `==` takes a
  composed and a decomposed accented letter for equal and the core
  does not. A draft's sender is part of the draft's equality by its
  bytes (`ExactText` in `ComposeDraft`), so a change between two such
  spellings is saved like any other change, and rows of addresses are
  identified by bytes (`SenderAddresses.identity`). A saved reply or
  forward opened again from Drafts starts from what was saved, which
  is the user's work: only a draft whose start is known to be what a
  new window or box begins with (`ComposeModel.startsFresh`) is
  deleted on close for being equal to it. All of a draft's text is
  compared by bytes, and a save that would write what the saved draft
  already holds is not made (`ComposeModel.savedContent`); what a
  save does besides writing still happens then: a save error from
  other text is cleared and a forward's link whose storing failed is
  stored, and the app's list of drafts is read again when that link
  changed. The store
  agrees: a save that changes nothing of a draft that came out of the
  Outbox keeps how the message was to be signed (`same_as_stored` in
  `write_draft`), so Undo of Cancel queues it as before. The first
  choice of the footer signature is no change when it gives the
  message the footer it would have had without a choice, which is
  what a window chooses when it opens; ticking the box to the other
  side on a forward whose footer the core adds after the original is
  an edit (`same_footer_as_unchosen`). A message that comes out of
  the Outbox brings the choice it was built with: a signature after
  its original says the box was ticked, none there for an account
  that signs at the very end says it was not
  (`footer_choice_of_sent`), so Undo of Cancel sends the footer the
  user chose and not the account's switch. The signature is cut off
  where it was added. A message queued by this version says what was
  added (`outbox.footer`, migration 0047: the block, or empty for
  none), and exactly that is cut off, with no rendering. A message of
  an earlier version is asked itself (`find_signature`): of every
  `-- ` line in the plain-text part, last one first, the one whose
  text after it renders to the HTML after the signature marker, or
  failing that shows the same text in other markup (an earlier
  version wrote tables without inline styles); candidates far longer
  than that HTML are not rendered, so the work does not grow with the
  quoted text. A signature that cannot be placed stays in both parts
  as part of the original, with the draft's box cleared
  (`SentSignature::LeftIn`). The block cut off is kept on the draft
  (`draft.cancelled_footer`, empty for none), and Undo of Cancel puts
  that text back, whatever the account's signature is by then
  (`Footer::AsBefore`). Undo of Cancel is given the draft's id only:
  the core reads the content, the signing decision and the kept
  signature as one version (`Store::draft_version`) and queues the
  message, deleting the draft, only while the draft is still at that
  revision and still has that forward link, a change of which also
  moves the revision (`enqueue_outgoing_replacing_version`); a draft
  saved or linked meanwhile is read again. The app first holds every
  editor of that draft (`ComposeCenter.editors(ofDraft:)`: compose
  windows, quick replies and editors still saving after they closed,
  all noted weakly when made): each writes what it holds and stops
  (`ComposeModel.holdForQueueing`). A save that fails stops Undo with
  nothing queued and the offer back. Once the message is queued the
  editors are done (`endHold(queued:)`), so none can send it again,
  and delivery is scheduled for the account of the new Outbox row.
  A saved draft has one editor: opening it where another editor holds
  it shows that editor (`AppModel.editor(ofDraft:)`, `showInWindow`),
  and an editor that closed with a save that failed stays with the
  compose center until its text is saved or discarded. It gets a window
  again at once when its text is saved nowhere, or when a file could not be
  added to it either. While Undo
  runs it owns the draft (`ComposeCenter.take`, `giveBack`), which is
  not opened. Cancel puts the forward link back on the draft from the
  conversation the message was queued in (`set_forward_target`).
  A read of the draft that began before the draft was written,
  deleted, sent or queued by Undo is not used: the draft is read again,
  and one that is gone opens nothing (`ComposeCenter.timesChanged`,
  moved by `ComposeModel.onDraftTouched`). Trash discards, and offers
  its undo, only once the saved draft is deleted; a deletion that
  fails leaves the editor as it was, and a quick reply then shows
  "Couldn't discard the draft", whose Retry discards, also after the
  box gave its editor to a window. That toast is about one saved
  draft and goes when the draft is written, deleted, sent, queued or
  taken by an operation (Undo of Cancel included), or when its editor
  leaves the screen, a box by being left and a window by closing
  (`retireDiscardRetry`, `ComposeCenter.closeWindow`); its Retry
  checks the same again and does nothing for an editor that is on no
  screen (one kept without a window included) or a draft that changed. One operation owns a saved draft
  from its start to its end and only it gives the draft back
  (`ComposeCenter.take`, `giveBack`): Undo of Cancel, a send from the
  draft's editor (the waits for a pending save and for attachments
  included; a draft that gets its id from a save during the send is
  taken where the id is set) or a discard. Nothing opens an owned
  draft, a send or discard of a draft another operation owns does
  nothing, and Undo pressed meanwhile keeps its offer until the draft
  is sent, discarded or deleted as an erased reply
  (`ComposeModel.onDraftGone`), which drops "Moved to Drafts" from the
  bar and the history (`forgetCancelOffer`). Opening a draft first waits for
  every first save still running (`ComposeCenter.firstSavesFinished`):
  the draft may be stored before its id reaches its editor, and that
  editor, or the send that owns the draft, is found only by the id. A
  send queues nothing from a draft it does not own once that id is
  known. A saved reply
  or forward is deleted as emptied, on close and on Undo, only when
  the user erased it (`isErasedAnswer`; `savedErasure` keeps that
  across autosaves) or it is not a message out of the Outbox
  (`isCancelledMessage`, which the core answers from the draft's
  stored `cancelled_sign`, `draft_is_cancelled_message`): a message
  queued with nothing typed and cancelled stays a draft. The mark is
  read together with the draft, and a draft whose mark cannot be read
  is not opened or restored: Reply on its conversation then says
  "Could not open the draft" and starts no second reply
  (`QuickReplyRead.failed`), unless the draft is gone from the list.
  A quick reply that was read or made after a wait is put into its
  reader only while the reader still shows that conversation and
  holds no reply being written (`canInstallQuickReply`). Send, Trash
  and the mode choices act on the box they were pressed in, taken
  before any wait, and only while a reader shows it under its own
  conversation (`reader(holding:)`): a tab that comes forward
  meanwhile changes nothing. Of the core's drafts read for a change
  of mode or message, only the one for the latest choice is applied
  (`QuickReplyModel.pendingRetarget`); choosing what the box shows
  counts as a choice, and Esc drops the change being read. While one
  is read Send does nothing, since the box does not show the
  recipients asked for, and no change is applied once Send, Trash or
  Undo of Cancel is at work on the box (`canRetarget`). A Send keeps
  the sender and the recipients shown when it was pressed
  (`SendPress`, taken at the button, the key or the choice of a time):
  when they change before it runs or while it waits (the attachment
  check, a first save, a smaller copy of an image) it stops without an
  error, autosave writes the edit, and the next press sends what the
  editor then shows. The core is given the address and the signed mark
  shown (`DraftInfo.expected_sender`) and compares them with what it is
  about to queue: after a change of the default address, a removed
  alias or signing turned off it queues nothing
  (`CoreError::SenderChanged`), and the app reads the accounts and the
  mark again. The address is compared before the signing is looked up,
  so an incomplete key lookup does not hide such a change. Without a
  mark nothing is asked of the signing. Text, a subject or files
  changed after the check of a Send are checked before they are queued
  (`AttachmentWarning.allowsChange`). A check answers only for the
  bytes it read and for the "Warn about missing attachments" setting it
  read: the draft is checked again when either changed meanwhile, "Send
  Anyway" confirms only what was refused, and what was let through is
  kept for the Send (`AttachmentWarning.allows`). A Send, and Undo of
  Cancel, waits up to a second for what is still on its way into the
  draft: files (from the moment they are dropped), images and templates
  being read, and text the editor has not inserted yet, which it does in
  the order asked for (`EditorInsertions`). When that takes longer, or a
  file cannot be added meanwhile, it stops with nothing queued and says
  why, and Undo is offered again with the reason
  (`ComposeModel.additionsEnded`). Switching
  that setting off ends no refusal for an unfilled field. The record and its files are of one moment: a draft
  changed while they are prepared, also when it was changed back, is
  taken again (`ComposeModel.sendingRecord`). From the moment the core has the
  message, or an open editor is held for Undo of Cancel, until it
  answers, the draft takes no edits (`ComposeModel.acceptsEdits`): an
  edit would be in neither the message nor a draft, and a file dropped
  then is refused. A quick reply's failures show in the app's notice,
  which knows the failure it is about (`AppModel.report(_:about:)`) and
  goes once that is solved or the draft is sent or discarded, wherever
  that is done; a discarded draft reports nothing more. An action of the
  box carries the opening it was used in (`QuickReplyPress`) and does
  nothing once Esc closed that, also when the box was opened again. Of several
  replies asked for in a reader, only the latest opens a box
  (`ReaderModel.quickReplyRequests`, moved by a change of conversation
  too). What Reply, Reply all and Forward answer is taken when the
  command is given (`ReplyOrigin`: `AppModel.start` for the idle row,
  the keys and the menus, `RowMenuPress` for a row's menu, which also
  keeps the item chosen and the opening of the menu it was in): the reader, its conversation, the message that
  would be answered and the reply being written or saved there
  (`QuickReplyPlace`), or the message selected in the list. While a
  conversation loads that is the message it was opened on, a child row's
  included, and also when the conversation cannot be read or no longer
  has it (`ReaderModel.missingID`). A load or a refresh that another
  choice overtook changes nothing, nor does a refresh once a later one
  is shown; they expand messages from one list, so an earlier one does
  not open what a later one shows as read (`ReaderModel.toExpand`). A
  refresh asked for while the conversation loads is made after it, the
  latest one only. One that was looking up its row when the conversation was
  opened again, from another mailbox for instance, looks up the row opened
  now, so commands keep acting on that. Every refresh, the one after a sync too, reads the
  conversations open in the mailbox, the tabs and the windows again
  (`AppModel.refreshOpenConversations`). It asks the core which
  conversation the message each is known by belongs to now
  (`ReaderModel.knownRow`, that of a waiting refresh first), and finds
  the list's row by that, as it stands for another message once one
  arrives. When that is another conversation, as the shown one became
  part of it, the reader and its quick reply go with it, and so does its
  tab or window: opening a row of that conversation shows it again
  (`MailTab.threadID`). A conversation
  that has no messages any more stays on screen with no newest message.
  The message a conversation was opened on leaves it, as any other does,
  once it is moved to Trash or Junk, also while that move waits for the
  server, unless it was opened from there (`Store::thread_messages`). A
  message that left while the draft of a reply to it was read is not
  answered: no box opens, and one being written stays as it is, also when
  only its mode was to change, which would replace its recipients. The core
  is asked for that also while the conversation loads
  (`AppModel.isStillAnswerable`); only when it cannot say, or when the
  message was known to be missing as the reply or the mode was asked for
  (`QuickReplyPlace.absentID`, `QuickReplyPress.goneTargetID`, taken with
  the command), is the message answered all the same. A
  reply then answers the newest message left
  (`ReaderModel.replyTargetID`). A message that arrives expands, and so is
  marked read, only in the conversation on screen while the app is in
  front, the one new mail is not notified for. That is asked when it is
  about to expand and once its body is read
  (`AppModel.refreshConversation`). The reader keeps the conversation's newest message with the
  box, or that it is not known (`ReaderModel.tellNewest`), and "Reply to
  the latest instead" answers the one known at the click
  (`QuickReplyPress.newestID`), if the conversation still has it, in the
  reader and in the store, once its draft is read and a load of the
  conversation that is under way has ended. The idle field shows and opens the same reply
  (`AppModel.currentReply`): a closed box that holds nothing does not
  hide a saved one, nor is it opened again (a new reply starts), and a reply that is saved after a click on an empty
  field is not opened by it. When one of them is gone by the time
  the task runs, a box moved into a compose window included, nothing
  opens. The Retry of "Couldn't start forwarding" keeps its reader and
  conversation too; without them a message is answered only when the
  conversation shown is known to have it, which while it loads is only
  its list row's. Leaving the editor (Esc included) gives up a Trash
  that failed (`ComposeModel.noteLeft`): a later failure is a failed
  save, and the old Retry does nothing. A saved reply restored for the
  idle row is installed only while it is still the conversation's
  newest one. Its files that match those of the core's draft (name,
  type, bytes) count as the original's and go with a change of mode;
  every other one is the user's and stays
  (`QuickReplyModel.originalAttachments`). A draft that is gone
  (`ComposeCenter.isGone`) is left out of a drafts list read before,
  a list that a later refresh has overtaken is not used, and Cancel
  offers "Moved to Drafts" only for a draft that is not gone and is
  still listed when the offer is made. An effective change of the
  forward link moves the draft's revision. A read waits for a quick reply
  that is still closing on the draft (`ComposeModel.beginClose`,
  `closingFinished(ofDraft:)`); closing a conversation tab or a
  message window closes its quick reply that way too. An emptied
  reply whose draft could not be deleted keeps the draft's id and the
  error, and Undo tries the deletion again instead of queueing. A
  kept editor has no window and is not the template target
  (`keepUnsaved`). Cancel also keeps the Message-ID the message was
  anchored to (`draft.cancelled_anchor`, migration 0048), which
  Undo of the unchanged draft uses when the message answered or
  forwarded is no longer stored.
  A recorded signature is compared with `\n` line endings. Any change
  clears that and the draft is sent as the account says then. The Bcc recipients of a queued message are the envelope
  recipients whose mailbox neither To nor Cc has (`hidden_recipients`),
  in the Outbox view and when the message becomes a draft again. The app hands every stored PGP key over in one call, with the
  accounts whose key store it read (`Rimu::set_pgp_secret_keys`,
  `Core::set_pgp_secret_keys_of`; `PgpKeyStore.key(for:)` throws when a
  key may be there and could not be read, and that account is left out;
  `SystemKeychain` tells `errSecItemNotFound` from every other status).
  The lookup is complete when the core took every stored key and every
  account the store has now is among those read (`Held::accounts`,
  checked at each decision): an account added since is not, so its mail
  is not judged until the app has read its store, and a batch read
  before it was added cannot say "complete" for it whenever it arrives.
  The app reads the keys again when an account is added
  (`accountAdded`), so a key kept from an earlier time signs from the
  first message; it lists the accounts inside the step that reads the
  keys (`handOverCredentials`), so a reread that had to wait never works
  from a list made before an account was added. Bytes the core cannot
  read as a key are a failed read, kept by account (`Held::rejected`):
  a key that can be read in their place, or taking the account's key
  away (`set_pgp_secret_key`), settles that account and ends the
  failure. A key signs only while its account is here: removing an
  account forgets its key in the core (`forget_pgp_account`; the app
  keeps the stored key for the day the account is added again), and a
  key whose account is gone from the store is not offered at queueing
  or signing. Keys belong to accounts by id (`AccountId`), in the
  core, over the bridge (`StoredPgpSecret.account_id`, the ids of the
  accounts read) and in the app: the key itself, "this account's store
  was read", a rejection and the forgetting at removal. Two accounts
  whose addresses differ only in case therefore never share any of
  them; the address is used only where the app keeps the stored key
  (`PgpKeyStore`) and for matching a key's user ids to the sender. A
  key signs for the mailbox a user id of it names
  (`PgpKey::names_mailbox`, `names_mailbox_at`, from
  `user_id::mailbox_of`): compared as a mailbox like a certificate's
  address, so a key for `rémi@` does not sign for `Rémi@`, from its
  own account or as another account's key. (Checking incoming
  signatures still uses the lower-cased address, `emails`.) The file
  store of a development run gives every address its own file
  (`KeyFiles`: `key-<SHA-256 of the address>.pgp`), since the volume
  takes names that differ in case, in the composition or order of
  accents, or in a letter with a second code point for one name. A
  file from an earlier version, `<email>.pgp`, can therefore hold the
  key of more than one address, and its name does not say whose. It
  is asked for an address whose name the volume could take for the
  file's (accents, marks and case folded), until that address has its
  own key or removed it, and it is that address's key when the key
  names the address in a user id (`pgp_key_names_mailbox`, the rule
  the core signs by). When the key names another address, the
  address's own key may have been written over: reading fails
  (`KeyFiles.OwnerUnknown`), which is not "no key". Such a file is
  never written to and never deleted (a removal leaves
  `key-<SHA-256>.removed`, so the older key does not come back for
  that address). The store decides from a
  listing of the folder: a folder that is not there holds no keys, and
  one that cannot be listed is an error, so the account is not taken
  for read and its mail is not queued unsigned. What Settings shows
  and Export Public Key writes is kept by account id
  (`EncryptionModel.keys`, `certificates`), like the keys in the core. In the app the reading
  of every account's key with its publication, an import and a removal
  each run whole, one after another (`PgpKeyStore.withKeysUnchanged`),
  so a batch read before an import or a removal never replaces it. A run that
  leaves the Keychain alone says so (`use_no_keychain_identities`). When
  no certificate or key names the address and the lookup is not complete,
  `signs_from` and queueing fail with `CoreError::SigningUnavailable` and
  nothing is queued. A message that is queued already and meets such a
  run (`rimu sync`, which reads no keys) is neither sent nor failed: it
  stays queued with "Could not sign: … not read"
  (`SigningFailure::is_final` is false) for a run that has the keys.
  `rimu send` refuses mail of an account that signs.
- Undo of Cancel (`Core::send_cancelled_again`): a message taken back out
  of the Outbox leaves what it was queued to be signed with on its draft
  (`draft.cancelled_sign`, migration 0045, from `outbox.sign` or, once
  signed, `outbox.signed_as`); Undo queues it with that, whatever the
  account and the keys say by then, and with the smaller copies of its
  pictures it had. Any change to the draft clears it,
  and Edit followed by Send decides anew. A message signed by the
  version before migration 0045 and still in the Outbox (the server
  refused it) has neither column filled in; for it Cancel reads the
  method from the stored message itself (`rimu_mime::signed_message`:
  a `multipart/signed` with an S/MIME or PGP signature part), so it is
  signed again after Undo. Only a message that is none of the three was
  queued unsigned.
- When (`Core::sign_for_sending`, called by `send_due` in `rimu-sync`):
  when the message is handed to the server, after `date_for_sending` made
  its `Date` final. The signed message replaces the stored one and
  `outbox.sign` is cleared in one transaction
  (`Store::replace_outgoing_signed`), so a retry never signs twice and the
  copy filed in Sent is the signed message.
- What is signed (`rimu-mime/src/sign.rs`): the body entity, which is the
  message's `Content-*` fields and its body with CRLF line ends
  (`signable_entity`). `signed_multipart` wraps it in `multipart/signed`
  with the signature as `smime.p7s` (`application/pkcs7-signature`,
  base64, micalg `sha-256`) or `signature.asc`
  (`application/pgp-signature`, micalg after the digest the signature
  was made with: `pgp-sha256`, `pgp-sha384` or `pgp-sha512`). The other header
  fields stay outside the signature, as in most mail programs.
- S/MIME (`SmimeIdentity::sign_detached`, `smime_identity.rs`, macOS):
  the system's `CMSEncoder` signs with the Keychain identity, so the
  private key never leaves the Keychain or a smart card: SHA-256,
  detached, with the signing time and S/MIME capabilities attributes and
  the certificate chain without its root. The certificate is chosen
  among those that name the sender, are inside their validity now (both
  bounds) and may sign mail by the rule incoming signatures are judged by
  (`allows_signing_mail` in `certificate.rs`, shared by the reader:
  Key Usage and Extended Key Usage); of those, the one valid longest
  (`CertificateInfo::can_sign_mail_at`). Certificates that name the
  sender and do not qualify stop the message ("S/MIME certificate cannot
  sign", or "expired" when all have run out).
- OpenPGP (`sign_pgp`, `pgp_sign.rs`): a binary signature by the first
  subkey whose secret half is at hand, which may sign now
  (`standing_at`, the subkey found in the certificate by fingerprint,
  since a key file can hold public-only subkeys) and which makes one,
  else the primary key; a candidate that cannot make a signature is
  passed over for the next. The digest follows the key (`Digest::for_key`,
  RFC 9580 §5.2.3.2 and §5.2.3.5, which rPGP enforces when signing):
  SHA-256 wherever it is allowed, SHA-384 for ECDSA over P-384, SHA-512
  for ECDSA over P-521 and for Ed448. `sign_pgp` returns the signature
  with the matching `micalg` (`PgpSignature`). A DSA key makes no
  signature (RFC 9580 §12.5) and is passed over like one that cannot
  sign; a message only a DSA key could sign stops with "PGP key cannot
  sign". The armor of a version 6 signature has no CRC24 line (§6.1). A
  version 4 key makes a version 4 signature with the issuer's fingerprint
  and key id; a version 6 key a salted version 6 signature with the
  fingerprint. A key that only signs is accepted at import
  (`PgpSecretKey::from_unlocked`: it must be able to decrypt or to sign).
  The key (`Core::pgp_signature`): among the keys that name the sender at
  the signing time (`PgpKey::names_at`), the sending account's own first,
  then the other accounts' in the order they were handed over; the first
  that can sign does.
- Failure: a message that was to be signed is never sent unsigned. It
  stays in the Outbox as failed with `Could not sign: <reason>`
  (`COULD_NOT_SIGN`, `SigningFailure`: the certificate or key is missing,
  expired or cannot sign, or the Keychain refused). Retry reads the keys
  and certificates again and signs again.
- Not done: the public key is not attached and no `Autocrypt` header is
  written, so a PGP recipient needs the key from elsewhere ("Export
  Public Key…"); trailing white space is not canonicalised for OpenPGP;
  S/MIME outside macOS.
- Tests: `rimu-crypto` (`pgp_sign.rs`; `smime_identity.rs` signs with an
  identity in a temporary keychain file and checks the result with
  `verify_smime`), `rimu-mime/src/sign.rs`,
  `rimu-store/tests/outgoing_signing.rs`,
  `rimu-core/tests/outgoing_signing.rs` (each signed message is checked
  with the verifier) and `rimu-sync/tests/smtp.rs`.

## Saving attachments

- The core hands out an attachment's bytes (`attachment`,
  `outgoing_attachment`); writing them is the app's part
  (`AttachmentSession`). A file the person saves is written and marked as
  downloaded in a hidden folder beside its destination and then moved into
  place.
- "Save All…" writes every attachment of one message into a folder the
  person picks and never replaces a file: the move into place is the
  exclusive rename (`AttachmentSession.install(_:at:)`), tried with the
  attachment's name and then with numbered names until one is free
  (`saveNumbered`). Because each name is claimed at the moment of the move,
  two attachments with one name, or a file that appears meanwhile, are
  handled by the same rule. The folder used last is an app preference, not
  core state.

## Message source and message files

- Save Message…, Show Headers and Show Raw Message read a message through
  two core calls: `Core::raw_message` (the bytes as stored) and
  `Core::message_headers`, which is `rimu_mime::header_list` over those
  bytes: every field of the header block in file order, duplicates kept,
  each value unfolded and its encoded words decoded, the name as written.
  The app saves the bytes unchanged and shows at most the first megabyte
  of them as text (`RawMessageText`); the rest stays in the core.
- A message opened from an .eml file is not stored. `Core::open_message_file`
  keeps the bytes in memory (`rimu-core/src/file_messages.rs`) under an id
  from `FILE_MESSAGE_BASE` (2^62) up, which no store id reaches, and every
  reading path loads its bytes through `Core::raw_message`, so details,
  rendering, attachments, inline images, reply and forward drafts and the
  two source calls take a file's id as they take a stored one. Bytes count
  as a message when they parse and the header block has at least one of
  From, To, Subject, Date, Message-ID or Received; anything else is
  `NotAMessage`. Its row has no mailbox, a negative thread id of its own,
  and counts as read.
- What needs a mailbox or an account treats a file message as mail nobody
  vouches for: remote content is blocked as for a sender that cannot be
  checked, there is no invitation card and no unsubscribe offer, and a
  reply or forward is written from the first account one of whose
  addresses the message was sent to, else from the first account. A saved
  draft cannot name a file message in the store, so that link is kept in
  memory while the app runs; without it the reply goes out with no
  threading headers.
- The app never closes a file message (`close_message_file` exists for a
  later use): the bytes stay until quit, so a reply written after the
  window closed still finds them.
- Across the bridge (`rimu-ffi/src/message_source.rs`): `raw_message`,
  `message_headers` (records `HeaderLine`), `open_message_file(bytes)`,
  `close_message_file`, `is_message_file`.
- In the app the three commands are `MailCommand` cases like Print…, so
  the File menu, the row menu, the palette and the shortcuts table take
  them from one place; `MessageSourceCenter` keeps one source window per
  message, and while one has the keyboard the commands are about its
  message. The source text is an `NSTextView`, for selection and the
  system find bar.

## Bridge

- One UniFFI object, `Rimu`, wraps the core (`crates/rimu-ffi`). Every
  method blocks, so the app calls them off the main thread; network work runs
  on a Tokio runtime owned by the object during `sync`. The one exception is
  `find_servers`, an async function that runs on the same runtime.
- Lists are read by window (offset, count), so the UI can virtualise a
  million-row list. Mailbox lists are conversation lists: one row per thread
  with its newest message and a count. Search results are per message.
- Quick filters (unread, starred, with attachments) narrow a conversation
  list in the store, not in the app (`Store::list_conversations_filtered`,
  `ConversationFilter`): the query that groups a scope's copies by thread
  keeps a thread when, for every filter that is on, one of its messages in
  the scope matches, so windows count listed rows and the rows are the ones
  the plain list gives. The caller may name threads to list whether they
  match or not; the app passes the conversations opened under the filters,
  so reading a message does not take its row away at the next refresh.
- A conversation (`Store::thread_messages`, and the count on its list row)
  leaves out messages that were thrown away or never sent: those whose every
  copy is in Trash or Junk, and drafts. A draft has a copy in a Drafts
  mailbox or a copy flagged `\Draft`, or is a `rimu-draft-` message with no
  copies left or only copies in All Mail (`leftover_own_draft`: on Gmail a
  draft is also in All Mail, that copy is not flagged `\Draft`, and it
  outlives the copy in Drafts until All Mail is synced; conversation lists
  leave that leftover out as well). Other mail programs save each
  version of a draft as its own message and move the old ones to Trash, which
  otherwise shows as a run of identical replies. Such a message is included
  when it has a copy in the Trash, Junk or Drafts mailbox the conversation
  is opened from, so those still open what was clicked. Opened from any
  other mailbox, a conversation shows nothing of Trash or Junk, also when
  its messages have a second copy there. The app keeps the mailbox a
  conversation was opened from (`ReaderModel.openedFrom`) until it is opened
  again: a search hit names the mailbox its message is in now, which is
  where actions go, so once the hit is thrown away its row says Trash and
  the conversation still shows what the Inbox has. A hit whose move still
  waits for the server names no mailbox: the first one a refresh finds is
  kept as the one opened from, in tabs and windows too. Opened again from Trash
  or Junk, or from a hit whose mailbox is not known, one that has a tab or
  window is loaded there as opened from there, when it can show other
  messages then (`AppModel.openAgain`), with its quick reply kept. A search
  hit or Spotlight result opened again there is always the message a new
  reply answers: when it is collapsed, or a newer one is expanded, the
  conversation is loaded again as in a new tab. It keeps the mailbox it was
  opened from then, unless the hit is not shown from there any more, as when
  its move to Trash waits for the server (`ReaderOpening`); the first read
  that succeeds decides that (`ConversationQuery`), one made for a reply
  included, and a read under way that was asked before that is made again.
  A refresh after a failed opening also leaves the other
  messages collapsed and unread, as the opening would have: they did not
  arrive. A hit that is the message
  answered already is loaded again only when the store has other messages for
  the conversation than are shown. An opening that waits for a read leaves
  alone what was opened or chosen after it (`ReaderModel.choices`), and a
  Spotlight result whose message is still looked up does not come in front of
  a later opening, tab or message (`UserChoices`). An opening counts when it
  is asked for, not when it ends, and what comes in front when a conversation
  goes does not count: its folder was deleted,
  or it was archived, moved or snoozed. The mailbox the app starts with does
  not count either, and a result that started the app stays in front of it.
  A command acts on what was open or selected when it was given, also when
  another tab comes forward before its task begins (`CommandTarget`, taken in
  `AppModel.start`), and so do those that print, save or show the source of
  what is open (`OpenTarget`). What the user chose in the main window is
  counted in one place (`UserChoices`): a row, a step of the cursor, a change
  of the selection, a mailbox, a filter, a search, a tab, a message of a
  conversation. It counts with the key or click, or when a key that waited in line
  begins, and never for what a command does by itself. Whatever moves the
  cursor, the reading pane or the tab in front after a wait compares: Undo puts the
  cursor back only while nothing was chosen in the list since, and a
  command that shows the mailbox tab or a new one does not come in front of
  a tab, a row or a mailbox chosen after it. Two counts are left beside it: a
  conversation's own (`ReaderModel.choices`), as what is chosen elsewhere takes nothing from
  one that was opened, and a tab's (`MailTab.choices`), as only choosing that
  tab again keeps a command from closing it. A key or a click that moves the cursor, the focus in a
  conversation or the selection therefore does so at once, and its task only
  loads what is shown (`CursorMove`): `j` and `e` in quick succession archive
  the row `j` went to. What a command changes only once the core or the list
  has answered (Archive, Delete, Spam, a bulk action, Select All, Undo, Go to
  Inbox, a mailbox opened from the sidebar, a new tab, `j` past the last row
  read so far) cannot be done at once, so a command
  given meanwhile that acts on the list, the cursor or what is open waits for
  it and takes its target only then, in the order given (`CommandOrder`, one
  for the main window and one for each message window). It takes it in the
  very step in which the one before is done, so a click finds it either
  waiting, and drops it, or with its target. It waits until the
  cursor is there, not until the next conversation has loaded. When the first
  one fails or does not get there, or opens a question or a picker, those
  that wait are dropped. The palette, the Move picker, the Snooze menu and the
  field for a saved search's name open within the key press, so the next key is
  theirs; the label picker, which reads the labels first, stays closed when
  something else was opened meanwhile. What counts or reads before it asks
  (Empty Trash, Delete for Good, the deletion of a folder, the label picker)
  has the window's keys from the click on (`QuestionsAhead`): a shortcut acts
  on nothing until the question is there, or it is known that none comes.
  A question is asked in the window its command was given in (`MailWindow`,
  taken with the click or key). A window that closes takes along what was asked
  for in it, whether the command has begun, counts or asks already: nothing
  comes up in another window, nor in the main window opened again.
  All ways to act on mail pass one gate (`AppModel+Gate`): keys, the menu bar
  with the Snooze submenu, the palette, buttons, row menus, accessibility
  actions and links. While a question is prepared for a window or is on its
  screen, the menu items about the mail behind it are off, and what is asked
  for all the same does nothing. Commands that need no mail, choosing another
  row, tab or mailbox, and a notification's actions, which name their own
  message, stay. `CommandGateTests` goes through every command and every call
  the windows make, so a new one has to be put on one side or the other.
  The gate is about the window a command is given in. The history of Undo is
  one for all windows: Undo given in a message window can put mail back into the
  list of the main window while a question is open there. The question keeps
  what it counted, and deletes only that, as far as it is still in the Trash.
  A command that does nothing where it is
  given holds nothing back. Compose, the search field, the palette and Sync wait
  for nothing; Go to Inbox only follows what already waits, and Undo what
  is being moved or marked, which it is to take back. The next command waits
  until the list and the cursor are where Undo puts them, also when Undo was
  given in a message window, and is dropped when Undo, of whatever kind, fails
  or comes too late, also for a part (`UndoOutcome`), or when what came back
  cannot be opened or shown again: it would act on something
  else, and take the reason off the screen. A text that Undo opens in a compose
  window or the reply box has the next key too, and what waits is dropped.
  Every command that opens a text (Compose, the replies and Forward, also from
  a row's menu, Undo of a send or a discarded draft, a saved draft in a list or
  in its conversation, Edit in the Outbox, Retry of a forward, a mailto link, the
  full editor, a template put into the reply box) has the keys from its own
  press or click on (`EditorsAhead`; `EditorOpenersTests` goes through them,
  and through every call in the sources that opens one): until the text has the keyboard they act on no
  mail, and what they type is kept and typed into it then
  (`HeldKeyDelivery`). What waits is one draft, known by its
  `ComposeModel.id` once it is open: another text that has the keyboard
  meanwhile, of another reply or compose window or the search field, gets none
  of the keys, nor Paste. In a window that shows mail an `EditorMarker` around
  the reply box says whose the text with the keyboard is, as the model can be
  about another conversation before the views are. The keys are the window's
  again when something is clicked or chosen, or Esc pressed, which also drops
  what was kept, and when nothing opens or the draft is closed: they are for
  one opening of it, and opened again it starts with none. A reply or forward
  that cannot be made leaves the box of another one as it is, closed or open.
  When the conversation's saved reply has its own window, that window comes
  forward. `r` resumes it as it is, with the keys; Reply to a message and
  Reply All may be for other people than that draft, and Forward for another
  message, so the keys until then are swallowed (`EditorsAhead.opensAnother`). No time limit
  gives them back: the next key would act on the mail then. While a call to the
  core hangs, a click or Esc is the way out; the editor still opens when the
  call returns, without what was typed for it. For the same reason every reply
  box gives a text the keyboard when it opens, and ends a selection in the list
  that would hide it. A
  reply box has the keys of its own window and of the one its command was given
  in, a compose window those of all. A reply that Undo brings back in another
  tab or window comes in front for them (`showRestoredBox`), without that
  counting as a choice; when something else was chosen since, it waits where it
  is, and what was typed is dropped. A draft that moves from its box into a
  window of its own (`EditorsAhead.moves`) has the keys there: the box's text,
  which has the keyboard until its view is gone, gets no more of them. Only Undo of a folder's renaming
  or deletion, and of the making of one that is not on screen, holds nothing
  back: the server takes its time for it.
  What can be taken back for a limited time only (a send, also a scheduled or
  an unsubscribe one, an answer to an invitation, a deletion for good) is
  asked of the core at the click or key, before any of that is waited for
  (`UndoRequest`); only what it changes on screen comes in its turn, also when
  that turn is dropped. A send belongs to its number in the Outbox, not to the
  editor it was written in: an editor sent again after an Undo is the newer
  send's. What clears up after a send (`ComposeCenter.forget(sentAs:)`) lets go
  of an editor only while that send is its newest, and never while its Undo is
  asked; that Undo opens the editor unless it was sent again or thrown away
  since, so the newest text is there once, in the Outbox or in an editor. The
  core makes the message a saved draft in the transaction that takes it out of
  the Outbox (`outgoing_to_draft`), so it is stored at every moment, also when
  the disk is full or the app ends right then; the editor takes that draft over
  and saves its own text into it (`ComposeModel.goOn(asDraft:)`). `cancel_send`,
  which keeps nothing, is only for mail the user did not write: an unsubscribe
  message.
  Which action `z` is about is told from the order in
  which the actions and the commands under way came.
  An action goes into the history by when its command was given, not by when
  the core was done with it, and `z` after a click is still about an action
  that was under way at the click.
  A star or a read mark holds back only Undo, the next star or read mark, and
  what comes out otherwise without it: Archive, Delete and Spam, the Unread
  and Starred filters, and what opens or steps through the conversation.
  A conversation opened marks what it expands read by itself; a mark given
  after that wins, however late the other is stored (`AppModel.noteMarks`).
  What is about the messages of the open conversation (`n`, `p`, Find, Print,
  Save, the source) waits while they are read, and a click on a row drops it.
  So does whatever else can be undone but leaves the cursor alone (a row menu's
  item on another row, a blocked sender, an answer to an invitation, an
  unsubscribe mail): `z` right after it is about it.
  All of this counts from the key or click, whatever its way: an item of a
  row's menu or of VoiceOver's actions, a folder or a time picked, the button of
  a question, ⌘Return on a search result, a Spotlight pick. A view therefore
  calls a `start…` function (`startChanging`, `startInOrder`) and never puts
  one of these into a task of its own, which begins later than the next key.
  A click on a row or a tab and a mailbox chosen in
  the sidebar are never held back: they drop what waits, and the commands
  after them are about what was clicked. A tab chosen, the mailbox tab too, leaves what is
  under way where it was given (`CommandOrder.chose`, `WindowPlace`): a Print that waits for its
  conversation or a step to a row still to be read goes on there, commands in the
  tab wait only when it changes mail the tab shows, and none of them is
  dropped when it fails. Back at its own place it is waited for again.
  One chosen in an open row menu acts on the menu's row in
  the mailbox tab, whichever tab is in front by then. An entry of the command
  palette takes it, and the text a template goes into, when it is chosen
  (`startPaletteEntry`). The list of templates does not come up when another
  conversation or text is in front, or the palette was opened again, by the
  time it is read. The Outbox has its own meaning for some commands
  (Move to Trash cancels a send), only for those given in it: not in a mail
  tab in front of it. It cancels the message that was selected then, or none
  when that one has left. A command that takes a
  conversation away closes the tab or window it was given in, however late it
  ends, and no other; not that one either when it was chosen or its
  conversation opened again meanwhile (`CommandPlace`). It takes its rows out
  of the list it was given in only: when another mailbox is shown by then,
  that list is read again, since the conversation may be there too. A message
  picked in Spotlight or in a notification closes an open command palette,
  which was about the message in front before. A message chosen in
  a tab counts as the later choice also once that tab is gone. A query counts
  as chosen when it is typed: a conversation opened before the search runs
  stays in front of the results, and a mailbox the app chooses by itself
  meanwhile does not erase the query.
  Drafts are also shown beside a
  draft opened from another mailbox: on Gmail All Mail lists them.
- Every row names the mailbox to act on, so actions work from unified
  mailboxes and from search. Whole-conversation actions return several action
  ids that are undone together, in one transaction (`undo_all`). Actions on a
  whole mailbox (`batches.rs`) return one batch id, for undo and for progress.
  Deleting for good
  (`deletions.rs`) first returns a plan with the number and size for the
  question, and deletes only what that plan names.
- Message bodies cross the bridge as complete, sanitized HTML documents;
  inline images and attachments are fetched by id on demand. An inline image
  is the part whose `Content-ID` is the referenced id (exactly, else
  ignoring letter case), else the part whose `Content-Location` is; a part
  not declared as an image whose bytes start with an image signature (PNG,
  JPEG, GIF, WebP, BMP, TIFF, HEIC, AVIF) is served as that image, since
  some senders declare inline images as `application/octet-stream`. A forward's
  original crosses as its own document (see "Forwarding").
- `RenderedBody` says how remote content was handled (`remote`:
  `RemoteLoading`) and whether "Always for this sender" can apply
  (`senderTrust`: `SenderTrust`, see "Rendering"), so the app offers the
  link only for `verified` and can say why it is missing otherwise.
- Errors are grouped by what the UI should do: not found, sign-in failed,
  network, invalid request, storage.
- Mail rules (`crates/rimu-ffi/src/rules.rs`) cross as plain records:
  `RuleInfo` and `RuleDraftInfo` with `RuleConditionInfo` (field, test,
  text) and `RuleActionInfo` (kind and an optional mailbox id). `Rimu` lists
  them (`rules`), saves (`create_rule`, `update_rule`), deletes, switches
  (`set_rule_enabled`), reorders, counts the Inbox conversations a draft
  matches (`count_matching_in_inbox`) and runs one rule on the Inbox
  (`apply_rule_to_inbox`). Saving and counting fail with `RuleError`, whose
  `Invalid` case carries the store's `RuleProblem` (with the position of
  the condition or action) so the app can branch on it. Every enum is
  converted both ways with exhaustive matches, so a new kind in the store
  does not compile until the bridge knows it.
- What the rules did crosses as `RuleRun` per rule (id, name, matched,
  acted, and why it was skipped): in `SyncSummary.rules` after a round, as
  `CoreEvent::RulesRan` after a live (IDLE) sync, and as the result of
  `apply_rule_to_inbox`. A skipped rule says what is missing
  (`RuleSkipReason`: a label or a folder, with its name when one is still
  known; "Archive", "Trash" or "Spam" when the account lacks that folder),
  worked out from the rule's actions and the account's mailboxes when the
  report crosses. A live sync is announced when mail was stored or changed
  or when a rule matched: `MailChanged` (also when only a rule changed a
  message, so lists are read again), then `RulesRan`; a sync that found
  nothing and ran no rule is not announced. The IDLE path only queues what
  the rules did, so on `RulesRan` with a rule that acted, and after
  `apply_rule_to_inbox`, the app calls `deliver` for the account (its
  delivery coordinator, the same one that sends the user's own actions).
- Folders (`crates/rimu-ffi/src/folders.rs`): `MailboxInfo.delimiter`
  (`"/"`, `"."`, or `None` while unknown), `create_mailbox_in(account_id,
  secret, parent_id, name)` returning the new `MailboxInfo`,
  `rename_mailbox(account_id, secret, mailbox_id, name)` returning
  `RenamedMailbox` (the folder and `saved_searches_rewritten`),
  `delete_mailbox(account_id, secret, mailbox_id)` returning the ids
  removed, and `mailbox_delete_summary(mailbox_id)` (`MailboxDeleteSummary`:
  conversations, subfolders, rules; no network). A refused change is its own
  `RimuError` case: `MailboxProtected`, `MailboxBusy`, `MailboxNameInvalid`
  (with `MailboxNameProblem`: `Empty`, `ContainsDelimiter`,
  `ControlCharacter`) and `MailboxExists`, each with a message that reads
  after "Rename failed: ".
- Text in scans (`crates/rimu-ffi/src/scans.rs`): the app implements
  `TextRecognizer` (`recognize_text(ScannedFile) -> RecognizedText`, called
  on the calling thread, one file at a time) and calls
  `recognize_scans_step(recognizer, max_files)` in a loop on a low-priority
  thread: again at once while `looked_at` is above zero, otherwise after new
  mail or a while. `waiting_scans` counts what waits. See "Text in scans".
- Backup and recovery (`crates/rimu-ffi/src/backup.rs`; see "Backup and
  recovery"): `Rimu.open_checked(data_dir, semantic)` is `Rimu.open` with an
  `OpenError` (`Damaged`, `NewerVersion`, `NoPermission`, `DiskFull`, `InUse`,
  `Other`); `open` still gives `RimuError.Storage` for all of them.
  `recover_data_directory(data_dir)`, `backup_summary(path)` and
  `automatic_backups(data_dir)` are functions; `export_backup(path)`,
  `import_backup(path)` and `database_damaged()` are methods. They fail with
  `BackupFailure`. The macOS app opens with `open_checked` and shows a window
  for `Damaged`, `NewerVersion` and `DiskFull` (`apps/macos/README.md`,
  "Backup and recovery").
- Events: `set_observer(CoreObserver)` reports changed mail, sync progress,
  the live connection's state and what rules did (`CoreEvent`). They say that
  something changed, not which rows: on one, and after its own actions and
  syncs, the app reads the visible window, the counts and the open
  conversation again (`AppModel+Live.swift`; `apps/macos/README.md`, "Live
  updates and quitting").

## Testing

- `cargo test --workspace` and `cargo clippy --workspace --all-targets -- -D warnings`.
- Sync and sending are tested against scripted in-process IMAP and SMTP
  servers (`crates/rimu-sync/tests/fake_imap`, `fake_smtp`). Tests against a
  real server such as Dovecot are planned; there are none yet. The tests
  marked `#[ignore]` are measurements, ones that need the search model, and
  the one that wrote the frozen backup file of the first format version.
- Sanitizer tests use a corpus of known XSS and tracking payloads.
- The macOS app has XCTest suites for its models, views, web view and the
  bridge: `./build-core.sh`, then `swift test`, both from `apps/macos`. There
  are no tests that drive the running app through its windows (XCUITest).

## Build order

1. `rimu-model`, `rimu-store`, `rimu-mime`: ingest a raw message and read it back.
2. `rimu-search`, `rimu-embed`, `rimu-extract`: ported and wired to the store.
3. `rimu-render`: sanitizer, content policy, Markdown.
4. `rimu-sync`: IMAP download, then actions and SMTP.
5. `rimu-core`, `rimu-cli`: sync and search a real account headless.
6. `rimu-ffi` and the SwiftUI app.
