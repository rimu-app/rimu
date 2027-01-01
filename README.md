<img src="docs/images/rimu-icon.png" width="96" height="96" alt="The Rimu app icon">

# Rimu

A fast, quiet, keyboard-first mail client for large mailboxes, for macOS.
MIT licensed.

All mail is kept in a local store, so search and navigation never wait on the
network. Search is the main way to get around, and nothing in a message loads
from the internet unless you allow it. The interface is native (SwiftUI) over a
Rust core, which also has a command line, `rimu`.

**[Download Rimu](https://github.com/rimu-app/rimu/releases/latest)** for a Mac
with Apple silicon and macOS 14 or newer. Unzip it and move Rimu to
Applications. It updates itself.

More: [the app's guide](apps/macos/README.md), [shortcuts](docs/shortcuts.md),
[search syntax](crates/rimu-search/README.md#query-syntax),
[architecture](docs/architecture.md), [developing the macOS
app](docs/macos-development.md), [contributing](CONTRIBUTING.md), [the
name](NAME.md).

## Status

Rimu needs macOS 14 or newer. Any account needs IMAP and SMTP with TLS or
STARTTLS. There is no POP, Exchange (EWS), Gmail API or JMAP.

| Account | How you sign in |
| --- | --- |
| Gmail, Google Workspace | An app password, which needs 2-Step Verification |
| Outlook.com, Microsoft 365 | On Microsoft's page in the browser |
| iCloud, Fastmail, Yahoo, Yandex, Mail.ru | A password for apps, made on the provider's site |
| Any other IMAP account | Its password |

A Google Workspace administrator can switch app passwords or IMAP off. For
Microsoft accounts, a build from this repository needs
[a client id of your own](docs/macos-development.md#sign-in-clients).

What you do in Rimu happens in your mailbox on the server too: archiving,
moving, deleting, rules. While Rimu is this young, try it with an account you
can afford to have mixed up, or keep a copy of your mail elsewhere.

## Features

- Reading, search, triage and writing in one window, by keyboard.
- Offline use: all folders and whole messages are on disk; changes and outgoing
  mail wait for the connection.
- Writing in Markdown, with templates, undo, Send Later, drafts on the server
  and an optional Vim mode.
- Snoozing, and [rules](#rules) that file new mail.
- Search as you type, with typos, filters and attachment text, and optionally
  by meaning.
- Remote images blocked, known trackers removed.
- OpenPGP and S/MIME: signatures checked, encrypted mail read and written,
  outgoing mail signed.
- Calendar invitations answered from the message.
- Translation on your Mac: no text is sent to a translation service.

## Future plans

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

There is no telemetry and no server of ours that sees your mail. Search by
meaning and translation run on your Mac, so no message text is sent anywhere.

Without asking, Rimu connects to:

| Where | When |
| --- | --- |
| Your mail servers | Syncing and sending |
| Microsoft's or Google's sign-in service | For accounts that sign in on their page |
| DNS, the address's domain and Mozilla's provider database | Finding the servers of a new account. [Only the domain is named](docs/architecture.md#finding-the-servers) |
| A company's domain, for its logo | When it writes to you, about [once a month](docs/architecture.md#sender-logos). You can turn this off in Settings › Appearance |
| `rimu.email` and GitHub, for updates | Daily, [in a packaged app only](docs/macos-development.md#updates). You can turn this off in Settings › General |

Only when you ask, it connects to:

| Where | When |
| --- | --- |
| The servers of a message's images | After "Load once" or "Always for this sender" |
| A mailing list's server | When you press Unsubscribe |
| Hugging Face | Once, when you turn on [search by meaning](docs/architecture.md#search-model) |
| GitHub, for a translation model | Once per [language](docs/architecture.md#translation) |

## Building the app

Builds are made and tested on Apple silicon only. You need Xcode 16 or newer,
Rust 1.98 or newer from [rustup](https://rustup.rs), and `cmake`
(`brew install cmake`), which builds the translation engine.

Clone with Git. A downloaded source ZIP does not build, because the translation
engine's sources are Git submodules.

```bash
git clone https://github.com/rimu-app/rimu.git && cd rimu
git submodule update --init --filter=blob:none
```

Build the Rust core, now and after every change to it. The first time takes
several minutes and downloads two libraries, ONNX Runtime and PCRE2. The models
for search and translation come later, when you turn those on in the app.

```bash
cd apps/macos
./build-core.sh
```

Then test and run:

```bash
swift test
swift run Rimu
```

This opens the mail of an installed Rimu too. Set
[`RIMU_DATA`](#where-data-lives) to use another folder.

To make the app itself, run `./package.sh`, which needs the full Xcode 26 or
newer. It leaves `Rimu.app` in `apps/macos/build`, signed for your Mac only. For
a build that other people can open, see
[Releasing](docs/macos-development.md#releasing).

## Command line

`rimu` syncs accounts into the same local store and searches it, without the
app. It is a development tool. See [the command line](docs/command-line.md)
before you use it, because a sync can also send mail and change the server.

## Where data lives

Everything is in `~/Library/Application Support/Rimu`. Set `RIMU_DATA` to use
another folder.

`store/` has the messages as compressed files and a database about them.
`index/` and `vectors/` serve search and can be rebuilt. `backups/` holds a
daily copy of what exists only on your Mac, such as rules and drafts
([more](apps/macos/README.md#backup-and-recovery)). Downloaded mail is not in a
backup, since it is on the server. A backup is not encrypted: drafts and unsent
mail in it are readable, with what they have from encrypted mail.

Passwords and private keys are in the login Keychain. There are two exceptions
for development, which keep them in `dev-secrets` in the data folder: OpenPGP
private keys when `RIMU_DATA` is set, and the password with
`rimu account add --password-file`. A copy of such a folder holds them too.

## Rules

A rule files new mail: when a message arriving in the Inbox matches its
conditions, it does its actions. You make rules in Settings › Rules, each for
one account.

Conditions look at the people, the subject, the body and the attachments.
Actions label, move, star or mark the message, or skip the notification. Every
matching rule runs, in the order of the list. If several would move the message,
the first one wins.

Rules run only while Rimu is open. Mail that arrived meanwhile is handled at the
next sync, if it is still in the Inbox. Mail that is already there when you make
a rule is left alone, unless you ask for it.

Window › Show Activity lists what rules did. [How rules
run](docs/architecture.md#rules) has more.

## Trackers and remote images

Images from [known email trackers](crates/rimu-render/trackers/trackers.txt) are
removed from every message, even when its other images load. Links lose known
tracking parameters, such as `utm_source`, when you open them. The list of
trackers is derived from [Trocker](https://github.com/trockerapp/trocker).

Other remote images are blocked until you choose "Load once" or "Always for this
sender". A tracker that Rimu does not recognize loads with them.

A sender's address can be forged. So "Always" applies only when your mail
provider confirms the sender, and never in Spam or encrypted mail. On servers
that Rimu does not know, it never applies ([more](docs/architecture.md#rendering)).

## Themes

Settings › Appearance picks a colour theme and light or dark mode. To make your
own, export a theme, edit the file and import it. See
[the format of a theme](docs/themes.md).

## Code layout

The SwiftUI app is in `apps/macos`, generators of checked-in files are in
`scripts`, and the Rust workspace is in `crates`:

| Crate | What |
| --- | --- |
| `rimu-core` | What the app and the command line talk to |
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
| `rimu-translate`, `rimu-bergamot` | Translation models, and the engine that runs them |
| `rimu-logo`, `rimu-trackers` | Sender logos; refresh of the tracker list |
| `rimu-net` | HTTPS requests to anything but a mail server |
| `rimu-ffi` | Swift bindings (UniFFI) |
| `rimu-cli` | The `rimu` command |

A plain `cargo build` or `cargo test` leaves the translation engine out and
needs neither `cmake` nor the submodules. The `engine` feature turns it on. To
check a change, see [CONTRIBUTING.md](CONTRIBUTING.md#check-your-change).

## Reporting a problem

Open an [issue](https://github.com/rimu-app/rimu/issues/new/choose) and
describe it with made-up mail: never attach a real message, a backup, a data
directory or an unread log. Report a security problem privately, as
[SECURITY.md](SECURITY.md) says.
