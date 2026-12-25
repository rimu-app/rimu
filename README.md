# Rimu

A fast, quiet, keyboard-first mail client for large mailboxes. All mail is
kept in a local store, so search and navigation never wait on the network.
MIT licensed.

Rimu is a macOS app for people who live in their mail and prefer the
keyboard. It is early: there is no download yet, so you build it from this
repository, and things still change. A Linux app is planned and not started;
the Rust core and the `rimu` command line are the parts it will share.

- [Will it work with my account?](#status)
- [What leaves your Mac](#what-leaves-your-mac)
- Start here: [build the app](#building-the-app), [use the command
  line](#trying-it-on-real-mail) or [work on the core](#getting-started)
- Using it: [the app's guide](apps/macos/README.md),
  [search](apps/macos/README.md#search-field),
  [shortcuts](apps/macos/README.md#shortcuts),
  [backups](apps/macos/README.md#backup-and-recovery),
  [rules](#rules), [themes](#themes)
- Background: [architecture](docs/architecture.md), [the original
  brief](docs/brief.md), [the name](NAME.md)
- [Report a problem](#reporting-a-problem), [contribute](CONTRIBUTING.md)

## Status

Any account needs IMAP and SMTP with TLS or STARTTLS. There is no POP,
Exchange (EWS), Gmail API or JMAP.

| Account | How you sign in | Limits |
| --- | --- | --- |
| Gmail, Google Workspace | An app password, which needs 2-Step Verification. An account that already signs in on Google's page keeps doing so | A Workspace administrator can switch app passwords or IMAP off |
| Outlook.com, Microsoft 365 | On Microsoft's page in the browser | A build from this repository has no client id: you register [one of your own](apps/macos/README.md#adding-an-account) |
| iCloud, Fastmail, Yahoo, Yandex, Mail.ru | A password for apps, made on the provider's site | The servers are filled in |
| Any other IMAP account | Its password | The servers are looked up; you check them before signing in |

| What works | Known limits |
| --- | --- |
| Reading, search, triage and writing in one window, by keyboard | macOS 14 or newer. Calendar invitations can be answered; there is no calendar and no address book |
| Offline: all folders and whole messages are on disk, and changes and mail wait for the connection | The first sync downloads everything, newest first. The store is not encrypted beyond FileVault |
| Sending in Markdown, drafts on the server, undo, Send Later, templates | Snoozed and scheduled mail and rules need Rimu to be open |
| Search as you type, with typos, filters and attachment text | Word stems in English only. Search by meaning is optional, a 487 MB download |
| Remote images blocked, known trackers removed | The tracker list comes with the build and is not refreshed yet |
| Signed and encrypted mail (OpenPGP, S/MIME): checked, read, and outgoing mail signed | Rimu cannot send encrypted mail |
| Translation on this Mac | Each language is a download of 20 to 50 MB |

What you do in Rimu happens in your mailbox on the server too: archiving,
moving, deleting, rules. While Rimu is this young, try it with an account you
can afford to have mixed up, or keep a copy of your mail elsewhere.

## What leaves your Mac

There is no telemetry and no server of ours that sees your mail. Rimu
connects to:

| Where | When | Default |
| --- | --- | --- |
| Your mail servers | Syncing and sending | on |
| Microsoft's or Google's sign-in service | When you sign in on their page, and to renew that sign-in while Rimu is open | only for such accounts |
| A sender's web domain and DNS, for its logo | Once per company domain; only the domain is named ([more](#sender-avatars-and-privacy)) | on |
| DNS, the domain and, if needed, Mozilla's database, to find servers | While you add an account ([more](#finding-mail-servers-and-privacy)) | on |
| The servers of a message's images | After "Load once" or "Always for this sender" ([more](#trackers-and-links)) | off |
| A mailing list's server | When you press Unsubscribe | off |
| `rimu.email` and GitHub, for updates | Daily, in a packaged app; never under `swift run` ([more](apps/macos/README.md#updates)) | on |
| Hugging Face, for the search model | Once, when you turn on search by meaning ([more](#search-by-meaning-and-privacy)) | off |
| GitHub, for a translation model | Once per language, when you ask ([more](#translation-and-privacy)) | off |

## Building the app

Runs on macOS 14 or newer. Builds are made and tested on Apple silicon only;
a build is for the kind of Mac it was made on. You need:

- Rust 1.98 or newer, from [rustup](https://rustup.rs);
- `cmake`, for the translation engine (`brew install cmake`);
- Xcode 16 or newer to build and test, and the full Xcode 26 or newer, not
  only the command line tools, to package the app: `actool` compiles its icon.

1. Clone with Git. A downloaded source ZIP does not build: the engine's
   sources are Git submodules, and its build reads which commits they are at.

   ```bash
   git clone https://github.com/rimu-app/rimu.git && cd rimu
   git submodule update --init --filter=blob:none
   ```

2. Build the Rust core and the Swift bindings, once and after every change to
   the core. The first time takes several minutes and downloads the Rust
   crates, ONNX Runtime (the library that runs the search model) and PCRE2
   (which the engine uses).

   ```bash
   cd apps/macos
   ./build-core.sh
   ```

3. Test and run, from the same directory. The first `swift` command downloads
   Sparkle, the updater.

   ```bash
   swift test
   ```

   ```bash
   swift run Rimu
   ```

   This opens `~/Library/Application Support/Rimu`, the data directory of an
   installed Rimu too; set `RIMU_DATA` to use another. There are no
   notifications in such a run: they need the app bundle.

4. Or make the app itself, `apps/macos/build/Rimu.app`. `package.sh` runs step
   2 on its own.

   ```bash
   ./package.sh
   ```

   It has an ad-hoc signature, which runs on this Mac. For a build other
   people can open, set `RIMU_SIGN_IDENTITY` to a "Developer ID Application"
   certificate and `RIMU_NOTARY_PROFILE` to a stored `notarytool` profile; see
   the comments in [package.sh](apps/macos/package.sh).

No build step downloads the model for search by meaning (487 MB) or a
translation language: the app fetches those when you turn them on. A build
from this repository has no client id for sign-in with Microsoft, so Outlook
and Microsoft 365 accounts need
[one of your own](apps/macos/README.md#adding-an-account).

## Getting started

Requirements: Rust stable (1.98 or newer) via [rustup](https://rustup.rs).

```bash
cargo test --workspace
```

```bash
cargo clippy --workspace --all-targets -- -D warnings
```

The translation engine is not part of a plain `cargo build` or `cargo test`:
it is built only with the `engine` feature (`apps/macos/build-core.sh` turns
it on), which needs `cmake` and the engine's sources. Those are git
submodules under `crates/rimu-bergamot/vendor`; get them once with

```bash
git submodule update --init --filter=blob:none
```

The first build downloads ONNX Runtime for `rimu-embed`. The embedding model
itself (multilingual-e5-small, 487 MB) is not downloaded by the build or the
tests: the app fetches it once you turn search by meaning on, the CLI the
first time it runs with `--semantic`. Both use the same download, pinned to
one commit and checked against known hashes.

## Trying it on real mail

The headless CLI syncs an IMAP account into the local store and searches it.
Downloading opens mailboxes read-only. A sync also sends whatever is waiting
in the data directory: mail queued in the outbox (over SMTP, to its
recipients), queued changes (flags, moves, labels), copies of sent
mail for the Sent folder, drafts for the server's Drafts folder, and the
changes mail rules make. On a new data directory nothing is waiting, so the
first sync only downloads; on one the app has used, a sync can change the
server.

```bash
cargo build --release -p rimu-cli
```

```bash
./target/release/rimu account add you@gmail.com --host imap.gmail.com
```

IMAP uses TLS from the first byte, on port 993 unless `--port` says another;
`--port 143` uses STARTTLS, and `--starttls` asks for it on any other port. A
server that offers neither is refused: nothing is ever sent without
encryption.

If you do not know the servers, look them up; this adds nothing and signs in
nowhere:

```bash
./target/release/rimu account servers you@example.org
```

`account add` asks for the password (for Gmail, an app password) without
echoing it and saves it in the system keychain; Rimu never writes it to its
own files. An Outlook.com or Microsoft 365 account signs in on Microsoft's
page in the browser instead (`--microsoft`, with `--host
outlook.office365.com --smtp-host smtp-mail.outlook.com --smtp-port 587`);
that needs the client id of an app registration, as `{"client_id": "…"}` in
`microsoft-oauth-client.json` in the data directory. Then:

```bash
./target/release/rimu sync
```

```bash
./target/release/rimu search 'in:inbox is:unread invoce'
```

(The typo is on purpose: it still finds "invoice".) `rimu search` prints a
message id in the first column. Put it in place of `<id>` to act on that
message; the change shows locally at once and goes to the server on the next
sync:

```bash
./target/release/rimu mark read <id>
```

```bash
./target/release/rimu move <id> archive
```

Both take the message from the Inbox of its account. For a message in another
folder, say which with `--in`, by role or name: `--in archive`, `--in
Projects`. A search without `in:` finds mail in every folder but Trash and
Spam.

Write mail in Markdown; it is queued in the outbox and delivered by the next
sync, as HTML with the Markdown source as the plain-text part:

```bash
./target/release/rimu send --to someone@example.com --subject "Hello" --body "Hi **there**."
```

Add files with `--attach report.pdf`, and images shown inside the text with
`--inline chart.png` plus `![Chart](cid:chart.png)` in the body. A signature
set with `rimu account signature you@gmail.com "Best, You"` is appended
unless `--no-signature` is given or the account does not sign that kind of
mail (new mail, or replies with `--reply-to`; the switches are in the app's
Settings › Accounts). `rimu outbox` lists what is waiting or was refused.

The command line reads none of your certificates or keys. `rimu send`
therefore refuses mail of an account that signs its mail ("Sign outgoing
mail" in the app), and `rimu sync` leaves a message the app queued to be
signed waiting for the app instead of sending it unsigned.

`rimu watch` syncs, then stays connected and fetches new inbox mail as it
arrives (IMAP IDLE) until Ctrl-C.

Where the keychain cannot prompt (a remote shell), add `--password-file` to
`account add`: the password then goes into a file only you can read, under
`dev-secrets/` in the data directory. This is for development only.

Semantic search is off by default in the CLI. `--semantic` (or
`RIMU_SEMANTIC=1`) switches it on; the first use downloads the embedding
model, 487 MB, into the data directory, from addresses pinned to one commit,
checking every file's hash and printing progress; an interrupted download
continues on the next run. The model is then loaded from disk only. `rimu --semantic embed` then
embeds the mail already indexed, newest first, and searches run with
`--semantic` mix in matches by meaning. The macOS app asks once, after the
first account is added, whether to turn search by meaning on (Settings ›
General has the checkbox); if you agree it downloads the model in the
background and then indexes mail on its own (see its
[README](apps/macos/README.md#search-by-meaning)).

By relevance, every message that matches the words (typo-corrected words
and messages found both ways included) comes before every message found by
meaning alone; each search result says whether it is meaning-only, and the
app shows the two groups as "Best matches" and "Similar in meaning". Word
matches are ordered by how well they match and how close they are in
meaning, and of messages that are about equally good the newer comes first. A
typed word that matches nothing is searched as its closest indexed word
(fewest edits, then a word of the same length, then the most common, then alphabetical); the search reports
each such (typed, used) pair. A quoted word (`"invoce"`) is searched
literally, never corrected. A word with a digit in it, an e-mail address or a
domain is never corrected either.

A search also reports the words it actually looked for (each typed word
with its stems, completions and typo corrections), per place they are
shown: subject, sender, body, attachment names. The app highlights them in
the result rows and in the conversation opened from a result; a result
found by meaning alone is not highlighted.

Only one `rimu` process can use a data directory at a time.

Data lives in `~/Library/Application Support/Rimu` (macOS) or
`~/.local/share/rimu`; override with `--data` or `RIMU_DATA`. Set
`RIMU_LOG=debug` for logs.

The app was called Shide until 2026-12-03 and Kitte until 2026-12-04. A
data directory still under a former name (`Application Support/Kitte` or
`Shide`, `~/.local/share/kitte` or `shide`; the newer name is taken when
both exist) is renamed the first time `rimu` or the app runs without an
explicit directory, and `store/kitte.db` (or `shide.db`) becomes
`store/rimu.db`. If the old and the new directory both hold data neither is
touched and Rimu's is used. `KITTE_DATA` and `SHIDE_DATA` are still read
when `RIMU_DATA` is not set, and a password found only under an old
Keychain service (`app.kitte.mail`, `app.shide.mail`) is copied to
`app.rimu.mail` when it is first read. Details: `apps/macos/README.md`,
"Coming from Kitte or Shide".

What exists only on this Mac (accounts without their passwords, rules,
templates, drafts, snoozes and the like) is backed up to `backups/` in the
data directory about once a day when it changed. When the database is
damaged, the app opens a window that restores it, from the data still
readable and else from these backups; the damaged files are kept in
`damaged/`. Mail itself is not in a backup: message files still on disk are
taken up again at the next sync and the rest is downloaded. Passwords and
private keys are only in the Keychain. Settings › General shows the last
backup and can export and import one; an imported account has to be signed in
again. The `rimu` command has none of this. See the
[app's README](apps/macos/README.md#backup-and-recovery) and, for what a
backup holds, [docs/architecture.md](docs/architecture.md#backup-and-recovery).

## Sender avatars and privacy

With "Sender avatars" on (Settings › Appearance, on by default) the message
list shows each sender's initials on a colour picked from the address. With
"Company logos" on as well (also on by default), a company gets its logo. For a sender whose domain is not a personal mail provider
(Gmail, iCloud, Outlook, Yahoo, Proton and the like), the app looks the logo
up once and caches it: a DNS TXT query for `default._bimi.<domain>` (BIMI),
then an HTTPS request for the logo it names or for
`https://<domain>/favicon.ico`. Only the domain is used, never the address
or anything about you; your own addresses are never looked up. Turning
either switch off stops all lookups. Details in
[architecture](docs/architecture.md#sender-logos).

## Finding mail servers and privacy

`rimu account servers` and the core's `find_servers` look for an address's
servers in what its provider publishes. A provider Rimu knows needs no
lookup. For any other domain, DNS questions go to your nameservers, and HTTPS
requests to the domain itself and to `autoconfig.<domain>`. Only when these
give no usable servers within 3 seconds is Mozilla's provider database
(`autoconfig.thunderbird.net`) asked. The requests name the domain, or that
of its mail server, never the address or the part before the `@`.
Details in [architecture](docs/architecture.md#finding-the-servers).

## Search by meaning and privacy

Search by meaning is off until you turn it on: on the step shown after the
first account is added, or in Settings › General. Turning it on downloads
the embedding model once, 487 MB, from the Hugging Face Hub
(`huggingface.co/intfloat/multilingual-e5-small`, pinned to one commit;
every file is checked against a known hash). The requests carry a generic
user agent and nothing about you or your mail. The model then runs on your
Mac: no message text is sent anywhere. Turning it off stops indexing and
the download; the model and what was indexed stay on disk. Details in
[architecture](docs/architecture.md#search-model).

## Translation and privacy

Mail in a language you do not read gets a note above it that offers to
translate it, once or always for that language; Settings › Translation
holds the language to translate into, the languages you read, the ones
always translated and the downloaded languages. Translation runs on
your Mac with the Bergamot engine (the one in Firefox): no message text is
sent anywhere. Nothing is downloaded until you press "Download and
translate" for a language; that fetches its model, about 20 to 50 MB, from
Rimu's mirror of Mozilla's models (release files of
`github.com/rimu-app/translation-models`), each file checked against a
pinned SHA-256. The requests carry a generic user agent and
nothing about you or your mail. Translations are kept in memory only.
Details in [architecture](docs/architecture.md#translation).

## Themes

Settings › Appearance picks a colour theme (Arctic, the default; Rimu, the
greens of the app icon; Solarized; Catppuccin; Monokai; Mono, greys only)
and a Mode (System, Light, Dark) that chooses its light or dark set. Everything the app draws follows the theme, including plain-text
and Markdown mail; HTML mail and the window's traffic lights do not. Themes
can be imported from a file (the "Import…" card, or a .json dropped on the
pane; the file is copied into `<data dir>/themes/`) and the active theme
exported with "Export this theme".

A theme file is UTF-8 JSON, at most 64 KB:

```json
{
  "rimu_theme": 1,
  "name": "Rosé Pine",
  "author": "optional",
  "light": { "bg/window": "#FAF4ED", "text/primary": "#575279", "accent/default": "#286983" },
  "dark": { "bg/window": "#191724", "text/primary": "#E0DEF4", "bg/overlay": "#0000008C" }
}
```

- `rimu_theme` must be 1 (files written while the app was called Kitte or Shide say `kitte_theme` or `shide_theme`; they are still read); `name` is required, 1 to 40 characters. A name
  that matches an imported theme replaces it; a built-in name gets " 2".
- `light` and `dark` map token names to `#RRGGBB` or `#RRGGBBAA`. At least
  one must be present; if only one is, it is used for both modes.
- Tokens are the Figma "Rimu color" variables except `traffic/*`:
  `bg/window`, `bg/sidebar`, `bg/surface`, `bg/elevated`, `bg/hover`,
  `bg/selected`, `bg/selected-accent`, `bg/inset`, `bg/overlay`,
  `text/primary`, `text/secondary`, `text/tertiary`, `text/on-accent`,
  `text/accent`, `border/subtle`, `border/strong`, `border/control` (the
  outline of buttons, pop-up buttons and text fields, a switched-off
  toggle's track and an empty checkbox), `accent/default`, `accent/button` (the fill of a primary
  button, under `text/on-accent`), `accent/soft`, `highlight/match`, `status/success`, `status/warning`,
  `status/warning-soft`, `status/danger`, `status/danger-soft`,
  `account/personal`, `account/work`, `account/oss`, `aurora/green`,
  `aurora/blue`, `aurora/violet`, `icon/facet`, `avatar/<blue, teal,
  green, amber, coral, pink, violet, slate>-<bg, fg>`, `marker/<blue, green,
  amber, coral, pink, violet>` (the colours of account shapes) and `toggle/knob-on`
  (the knob of a switched-on toggle and the mark of a checked checkbox: white in the built-in light sets, the
  window background in the dark ones).
- A missing `border/control` takes the same section's `border/strong`, a
  missing `accent/button` its `accent/default` and a missing
  `marker/<colour>` its `avatar/<colour>-fg` (files from before those
  tokens); any other missing token, or one of those whose source is also
  missing, takes Arctic's value for the same mode. Unknown keys are
  ignored. An invalid colour fails the whole file.

Export writes every token of each set, so the file imports back to the same
theme.

## Rules

A rule files new mail for you: "when a message arriving in the Inbox
matches these conditions, do these actions". Rules are made in Settings ›
Rules, each for one account, and can be switched off without removing them.

- Rules run only while Rimu is open, on mail as it arrives in the Inbox
  (within seconds over the live connection, otherwise at the next sync).
  Mail that arrived while Rimu was closed is handled when Rimu next syncs,
  if it is still in the Inbox; mail already in the Inbox when a rule is made
  is left alone unless you switch on "Apply to mail already in the Inbox"
  when saving the rule.
- Conditions look at From, To or Cc, Subject, Body, Attachment name
  ("contains" or "doesn't contain" a text, ignoring case; From and To or Cc
  can also be exactly an address with "is") or at whether the message has an
  attachment. A rule needs all of its conditions to match, or any one.
- Actions: add a label (Gmail) or move to a folder (other accounts), skip
  the Inbox (archive), mark as read, star, move to Trash, mark as spam, and "don't
  notify" (the message arrives without a notification). They are carried
  out like your own actions, so they reach the server and other devices.
- When several rules match a message, all of them run in the order of the
  list; if more than one would move the message, the first one wins.
- Window › Show Activity lists what the rules did ("Ran rule GitHub · 3
  messages") and a rule that could not run because its label or folder is
  gone.

How rules are stored and run is in
[docs/architecture.md](docs/architecture.md#rules).

## Trackers and links

Rimu removes the trackers it knows: tracking pixels (remote images of 1 px or
hidden) and anything on Rimu's list of known email trackers (images, table
backgrounds and CSS images) are removed from every message, also after "Load
once" and for senders whose remote content always loads. One known gap: a
tracker address written with CSS escapes inside a style is not recognised,
so it can load once remote content is allowed. The list is bundled
with the app (`crates/rimu-render/trackers/trackers.txt`, derived from
[Trocker](https://github.com/trockerapp/trocker), Apache 2.0; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)). Links you open from a
message lose known tracking parameters (`utm_*`, `fbclid`, `gclid`,
`mc_eid` and the like) first; nothing else in the link changes and
redirects are not followed.

Remote images are blocked until you choose "Load once" or "Always for this
sender". The sender's address can be forged, so "Always for this sender"
applies to a message only when your own mail provider says the message
really comes from that sender's domain (DMARC passed, in the provider's
`Authentication-Results` header). Mail in Junk never loads by itself. In
both cases "Load once" still works. Senders whose domains publish no DMARC
policy, and accounts on servers Rimu does not know, never load
automatically. Yandex does not report DMARC, so on a Yandex account a valid
DKIM signature of the sender's own domain counts instead. Details in
[architecture](docs/architecture.md#rendering).

The app can keep the list current: once a day it fetches the list file from
a fixed HTTPS URL (one GET with a generic user agent, no cookies, nothing
about you or your mail). The URL is not set yet, so nothing is fetched. To
turn it on, set `TRACKER_LIST_URL` in
[`crates/rimu-trackers/src/config.rs`](crates/rimu-trackers/src/config.rs)
to the raw HTTPS URL of `crates/rimu-render/trackers/trackers.txt` in the
published repository; for testing, `RIMU_TRACKER_LIST_URL=https://...`
overrides it. Details in [architecture](docs/architecture.md#tracker-list).

## Reporting a problem

Open an [issue](https://github.com/rimu-app/rimu/issues/new/choose) and
describe it with made-up mail: never attach a real message, a backup, a data
directory or an unread log. Report a security problem privately, as
[SECURITY.md](SECURITY.md) says.

## Layout

```
crates/      Rust workspace, one crate per responsibility
apps/macos/  SwiftUI app (Swift package)
docs/        brief and architecture
scripts/     maintenance scripts (tracker list, theme colours from Figma, licence notices)
```

| Crate | What | State |
| --- | --- | --- |
| `rimu-model` | Shared plain types (`IndexDoc`, `ParsedMessage`, `DocSet`) | working |
| `rimu-mime` | Raw mail to `ParsedMessage` (`mail-parser`) | working |
| `rimu-store` | SQLite metadata, raw message files, threading, the folder hierarchy, mail rules, snoozes, answers to invitations | working |
| `rimu-extract` | Attachment text: PDF, OOXML, ODF, legacy Office, iWork, zip, RTF, HTML; which attachments may be scans | working |
| `rimu-embed` | Embedding model, its pinned download, and vector store | working |
| `rimu-search` | Tantivy index, query language, hybrid ranking | working |
| `rimu-render` | HTML sanitizer, content policy, Markdown to HTML | working |
| `rimu-translate` | Translation on the device: the pinned model catalog, model downloads, language detection | working |
| `rimu-bergamot` | The Bergamot translation engine behind a small C interface, built only with the `engine` feature | working |
| `rimu-calendar` | Meeting invitations: a hand-written iCalendar reader for the invitation card (time zones with `chrono-tz`) and the iTIP `REPLY` that answers one | working |
| `rimu-crypto` | Signed and encrypted mail: checks OpenPGP signatures (rPGP) and, on macOS, S/MIME signatures (Security framework); reads keys from `Autocrypt` headers; opens mail encrypted to the user's OpenPGP key or, on macOS, to a certificate in the Keychain; signs outgoing mail with either; makes and imports OpenPGP keys | started (reading and signing; no encrypting yet) |
| `rimu-sync` | IMAP sync, IDLE push for the inbox, replay of queued actions (flags, moves, Gmail labels, mark all as read, deleting for good from Trash and Spam), creating folders (also inside another), renaming and deleting them with their subfolders, SMTP sending from the outbox, sign-in with Google and with Microsoft (OAuth), finding an address's servers from what its provider publishes | started |
| `rimu-logo` | Sender avatars: company logos from BIMI DNS records and favicons, cached in the store | working |
| `rimu-net` | The HTTPS GET with destination checks used by `rimu-logo`, `rimu-trackers` and the search for mail servers in `rimu-sync`, the streamed one that downloads the search model, and the one-click unsubscribe POST | working |
| `rimu-trackers` | Daily refresh of the known-tracker list: download, validate, store, swap in | working (no URL yet) |
| `rimu-core` | Facade: ingest, index, keyword and semantic search, actions, snoozing, sending (also at a chosen time), mail rules, answering invitations, the queue of scans whose text the app recognizes | working |
| `rimu-cli` | Headless `rimu` binary: accounts, sync, search | working |
| `rimu-ffi` | Swift bindings (UniFFI) | working |
| `apps/macos` | SwiftUI app: three panes, search, reading, shortcuts, undo, sync, mail in Spotlight ([README](apps/macos/README.md)) | first version |

The website, rimu.email, is in its own repository,
[rimu-app/website](https://github.com/rimu-app/website).
