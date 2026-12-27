# Rimu

A fast, quiet, keyboard-first mail client for large mailboxes, for macOS.
MIT licensed.

All mail is kept in a local store, so search and navigation never wait on the
network. Search is the main way to get around, and nothing in a message loads
from the internet unless you allow it. The interface is native (SwiftUI) over a
Rust core, which also has a command line, `rimu`.

Rimu is early. There is no download yet: you build it from this repository.

More: [the app's guide](apps/macos/README.md),
[shortcuts](apps/macos/README.md#shortcuts),
[search syntax](crates/rimu-search/README.md#query-syntax),
[architecture](docs/architecture.md), [contributing](CONTRIBUTING.md),
[the name](NAME.md).

## Status

Rimu needs macOS 14 or newer. Any account needs IMAP and SMTP with TLS or
STARTTLS. There is no POP, Exchange (EWS), Gmail API or JMAP.

| Account | How you sign in |
| --- | --- |
| Gmail, Google Workspace | An app password, which needs 2-Step Verification. A Workspace administrator can switch app passwords or IMAP off |
| Outlook.com, Microsoft 365 | On Microsoft's page in the browser. A build from this repository needs [a client id of your own](apps/macos/README.md#adding-an-account) |
| iCloud, Fastmail, Yahoo, Yandex, Mail.ru | A password for apps, made on the provider's site |
| Any other IMAP account | Its password. The servers are looked up; you check them before signing in |

What you do in Rimu happens in your mailbox on the server too: archiving,
moving, deleting, rules. While Rimu is this young, try it with an account you
can afford to have mixed up, or keep a copy of your mail elsewhere.

## Features

- Reading, search, triage and writing in one window, by keyboard.
- Offline use: all folders and whole messages are on disk; changes and outgoing
  mail wait for the connection.
- Writing in Markdown, with templates, undo, Send Later and drafts on the
  server.
- Snoozing, and [rules](#rules) that file new mail.
- Search as you type, with typos, filters and attachment text, and optionally
  by meaning.
- Remote images blocked, known trackers removed.
- OpenPGP and S/MIME: signatures checked, encrypted mail read, outgoing mail
  signed.
- Calendar invitations answered from the message.
- Translation on this Mac.

## Future plans

- Sending encrypted mail.
- An HTML mode for writing, next to Markdown.
- Editing the original text in replies and forwards. Today it is sent whole or
  left out.
- Snoozed mail, scheduled mail and rules that work while Rimu is closed. Today
  they wait until it is open.
- Encryption of the local store by Rimu itself. Today it relies on FileVault.
- A tracker list that is refreshed between releases.
- Search that knows word forms in more languages than English.
- A calendar and an address book.
- A Linux app.

## What leaves your Mac

There is no telemetry and no server of ours that sees your mail. Rimu
connects to:

| Where | When | Default |
| --- | --- | --- |
| Your mail servers | Syncing and sending | on |
| Microsoft's or Google's sign-in service | When you sign in on their page, and to renew that sign-in | only for such accounts |
| DNS, the address's domain and, if these give nothing, Mozilla's provider database | Finding the servers while you add an account. Only the domain is named, never the address ([more](docs/architecture.md#finding-the-servers)) | on |
| A sender's domain and DNS, for its logo | Per company domain; the answer is kept for a month, "no logo" for a week. Personal providers such as Gmail are never looked up ([more](docs/architecture.md#sender-logos)). Settings › Appearance turns it off | on |
| The servers of a message's images | After "Load once" or "Always for this sender" ([more](#trackers-and-remote-images)) | off |
| A mailing list's server | When you press Unsubscribe | off |
| `rimu.email` and GitHub, for updates | Daily, in a packaged app only; they install themselves ([more](apps/macos/README.md#updates)) | on |
| Hugging Face, for the search model | Once, when you turn on search by meaning ([more](docs/architecture.md#search-model)) | off |
| GitHub, for a translation model | Once per language, when you ask ([more](docs/architecture.md#translation)) | off |

Search by meaning and translation run on your Mac: no message text is sent
anywhere. Their models are checked against known hashes.

## Building the app

Builds are made and tested on Apple silicon only. You need:

- Rust 1.98 or newer, from [rustup](https://rustup.rs);
- `cmake`, for the translation engine (`brew install cmake`);
- Xcode 16 or newer to build and test; the full Xcode 26 or newer, not only
  the command line tools, to package the app.

1. Clone with Git. A downloaded source ZIP does not build: the translation
   engine's sources are Git submodules, and its build reads their commits.

   ```bash
   git clone https://github.com/rimu-app/rimu.git && cd rimu
   git submodule update --init --filter=blob:none
   ```

2. Build the Rust core and the Swift bindings, now and after every change to
   the core. The first time takes several minutes and downloads the libraries,
   among them ONNX Runtime (for search by meaning) and PCRE2 (for translation).
   The models of both are downloaded later, only if you turn these on.

   ```bash
   cd apps/macos
   ./build-core.sh
   ```

3. Test and run, from `apps/macos`.

   ```bash
   swift test
   swift run Rimu
   ```

   This opens the data directory of an installed Rimu too; set
   [`RIMU_DATA`](#where-data-lives) to use another. Notifications need the
   packaged app.

4. Or make the app itself: `./package.sh` runs step 2 and leaves
   `apps/macos/build/Rimu.app`, signed for this Mac only. For a build other
   people can open, see [Releasing](apps/macos/README.md#releasing).

## Command line

`rimu` syncs accounts into the same local store and searches it, without the
app. It is a development tool. Only one process, the app or `rimu`, can use a
data directory at a time.

**`rimu sync` and `rimu watch` can change the server.** They download mail, and
they also send whatever waits in the data directory: queued mail, flags, moves,
drafts and what rules do. In a new data directory nothing waits.

```bash
cargo build --release -p rimu-cli
./target/release/rimu account servers you@example.org   # look the servers up; adds nothing
./target/release/rimu account add you@example.org --host imap.example.org
./target/release/rimu sync
./target/release/rimu search 'in:inbox is:unread invoce'
```

The typo is on purpose: it still finds "invoice". `account add` asks for the
password and saves it in the system keychain. The SMTP server is guessed from
the IMAP host unless `--smtp-host` and `--smtp-port` name it. A server without
encryption is refused.

`search` prints a message id in the first column. Commands on a message show
locally at once and reach the server with the next sync:

```bash
./target/release/rimu mark read <id>
./target/release/rimu move <id> archive
./target/release/rimu move <id> inbox --in Projects   # a message outside the Inbox: say where it is
./target/release/rimu send --to someone@example.com --subject "Hello" --body "Hi **there**."
```

`send` takes Markdown, files with `--attach`, and images for the text with
`--inline chart.png` and `![Chart](cid:chart.png)` in the body. It refuses an
account that signs its mail, because `rimu` reads none of your certificates or
keys.

| Also | |
| --- | --- |
| `rimu watch` | Sync one account, then fetch new Inbox mail as it arrives until Ctrl-C |
| `rimu outbox`, `rimu draft` | List mail that waits or was refused; save or discard a draft |
| `rimu --semantic embed` | Download the search model if needed and index mail by meaning; then search with `--semantic` (or `RIMU_SEMANTIC=1`) |
| `account add --microsoft`, `--google` | Sign in in the browser, with an OAuth client of your own in the data directory (`microsoft-oauth-client.json`, `google-oauth-client.json`) |

`rimu help <command>` lists every option. `RIMU_LOG=debug` prints logs.

## Where data lives

Everything is in `~/Library/Application Support/Rimu` (for `rimu` on Linux,
`~/.local/share/rimu`). `RIMU_DATA` names another directory for the app and
the command line, `--data` for one command.

In it, `store/` has the messages as compressed files and a SQLite database
about them; `index/` and `vectors/` serve search and can be rebuilt from it.
Passwords and private keys are in the login Keychain, with two exceptions for
development, which keep secrets in private files in the data directory's
`dev-secrets`: `rimu account add --password-file` for the password, and the app
with `RIMU_DATA` set for OpenPGP private keys. A copy of such a directory holds
them too.

What exists only on this Mac (accounts without passwords, rules, templates,
drafts, snoozes and the like) is backed up to `backups/` about once a day while
the app is used. Mail is not in a backup: it is on the server. If the database
is damaged, the app offers to restore it and keeps the damaged files in
`damaged/`. See
[Backup and recovery](apps/macos/README.md#backup-and-recovery).

## Rules

A rule files new mail: when a message arriving in the Inbox matches its
conditions, it does its actions. Rules are made in Settings › Rules, each for
one account ([how they run](docs/architecture.md#rules)).

- Conditions look at From, To or Cc, Subject, Body, Attachment name, or
  whether there is an attachment. All of them must match, or any one.
- Actions: add a label (Gmail) or move to a folder (other accounts), skip the
  Inbox, mark as read, star, move to Trash, mark as spam, don't notify. They
  reach the server like your own actions.
- Rules run only while Rimu is open. Mail that arrived meanwhile is handled at
  the next sync if it is still in the Inbox. Mail already there when a rule is
  made is left alone unless you ask for it when saving.
- Every matching rule runs, in the order of the list; if several would move
  the message, the first one wins. Drag a rule to change the order within its
  account, or right-click it for Move Up and Move Down.
- Window › Show Activity lists what rules did, and rules that could not run
  because their label or folder is gone.

## Trackers and remote images

Tracking pixels and images from [known email
trackers](crates/rimu-render/trackers/trackers.txt) are removed from every
message, even when its other images load. A tracker Rimu does not recognize is
blocked like any remote image, and loads with the others if you allow them.
Links lose known tracking parameters (`utm_*`, `fbclid` and the like) when you
open them.

Other remote images are blocked until you choose "Load once" or "Always for
this sender". A sender's address can be forged, so "Always" applies only when
your own mail provider confirms that the message comes from the sender's
domain (by DMARC, or by DKIM on Yandex, which does not report DMARC), and never
in Spam. On servers Rimu does not know it never applies. See
[Rendering](docs/architecture.md#rendering).

The list is derived from [Trocker](https://github.com/trockerapp/trocker)
(Apache 2.0). The app can refresh it daily, but no address is set yet
([Tracker list](docs/architecture.md#tracker-list)).

## Themes

Settings › Appearance picks a colour theme and light or dark mode, and imports
and exports themes. To make one, export a theme, which writes every colour,
and edit the file: UTF-8 JSON, at most 64 KB.

```json
{
  "rimu_theme": 1,
  "name": "Rosé Pine",
  "author": "optional",
  "light": { "bg/window": "#FAF4ED", "text/primary": "#575279", "accent/default": "#286983" },
  "dark": { "bg/window": "#191724", "text/primary": "#E0DEF4", "bg/overlay": "#0000008C" }
}
```

- `rimu_theme` must be 1. `name` has 1 to 40 characters; an imported theme
  with the same name is replaced.
- `light` and `dark` map names to `#RRGGBB` or `#RRGGBBAA`. One of them is
  enough: it is then used for both modes.
- An invalid colour fails the whole file; unknown names are ignored.

| Group | Names |
| --- | --- |
| `bg/` | `window`, `sidebar`, `surface`, `elevated`, `hover`, `selected`, `selected-accent`, `inset`, `overlay` |
| `text/` | `primary`, `secondary`, `tertiary`, `on-accent`, `accent` |
| `border/` | `subtle`, `strong`, `control` (buttons, fields, switches; else `border/strong`) |
| `accent/` | `default`, `button` (primary buttons; else `accent/default`), `soft` |
| `status/` | `success`, `warning`, `warning-soft`, `danger`, `danger-soft` |
| `avatar/` | `blue`, `teal`, `green`, `amber`, `coral`, `pink`, `violet`, `slate`, each with `-bg` and `-fg` |
| `marker/` | `blue`, `green`, `amber`, `coral`, `pink`, `violet`: account shapes (else `avatar/<colour>-fg`); if all six are equal, Settings offers no shape colours |
| `account/`, `aurora/` | `personal`, `work`, `oss`; `green`, `blue`, `violet` |
| others | `highlight/match`, `icon/facet`, `toggle/knob-on` |

"Else" names the colour a missing one takes from the same mode. Any other
missing colour comes from the Arctic theme.

## Code layout

The SwiftUI app is in `apps/macos`, generators of checked-in files are in
`scripts`, and the Rust workspace is in `crates`:

| Crate | What |
| --- | --- |
| `rimu-core` | The facade the app and the command line talk to: ingest, search, actions, rules, snoozing, sending |
| `rimu-model` | Shared plain types |
| [`rimu-store`](crates/rimu-store/README.md) | SQLite metadata, raw message files, threading, queues, backups |
| `rimu-sync` | IMAP and SMTP, push, replay of queued actions, browser sign-in, finding servers |
| [`rimu-mime`](crates/rimu-mime/README.md) | Raw mail to text, headers and attachments |
| [`rimu-extract`](crates/rimu-extract/README.md) | Text of attachments: PDF, Office, iWork, archives and more |
| [`rimu-search`](crates/rimu-search/README.md) | Tantivy index, query language, ranking |
| [`rimu-embed`](crates/rimu-embed/README.md) | The embedding model and vector store of search by meaning |
| [`rimu-render`](crates/rimu-render/README.md) | HTML sanitizer, content policy, trackers, Markdown |
| `rimu-crypto` | OpenPGP (rPGP) and S/MIME (macOS Security framework) |
| `rimu-calendar` | Reading meeting invitations and building replies |
| `rimu-translate`, `rimu-bergamot` | Translation models and language detection; the Bergamot engine (the one in Firefox) |
| `rimu-logo`, `rimu-trackers` | Sender logos; refresh of the tracker list |
| `rimu-net` | HTTPS requests for logos, lists, model downloads, server lookup and unsubscribing: public hosts only, no cookies, a generic user agent |
| `rimu-ffi` | Swift bindings (UniFFI) |
| `rimu-cli` | The `rimu` command |

A plain `cargo build` or `cargo test` leaves the translation engine out and
needs neither `cmake` nor the submodules; the `engine` feature turns it on. To
check a change, see [CONTRIBUTING.md](CONTRIBUTING.md#check-your-change).

## Reporting a problem

Open an [issue](https://github.com/rimu-app/rimu/issues/new/choose) and
describe it with made-up mail: never attach a real message, a backup, a data
directory or an unread log. Report a security problem privately, as
[SECURITY.md](SECURITY.md) says.
