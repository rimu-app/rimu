# Rimu for macOS

A native SwiftUI app over Rimu's Rust core. It reads, searches and writes mail
in one window, by keyboard or mouse, and works offline.

Building it yourself? Go to [Build and run](#build-and-run).

## What it does

### Accounts

Rimu works with Gmail, Outlook.com, Microsoft 365 and any other IMAP account.
Gmail needs an app password, and Microsoft accounts sign in in the browser. For
other accounts Rimu looks up the servers and shows them to you before it
connects. Passwords are kept in the macOS Keychain.

A build from this repository needs
[a client id of your own](../../docs/macos-development.md#sign-in-clients) for
Microsoft accounts.

### Mailboxes

You can read all accounts together, or each one with its own folders or labels.
Conversations open in the main window, in a tab or in a window of their own.

Folders and labels can be created, renamed, moved, put in your own order and
deleted. Deleting a folder also deletes the mail in it, so Rimu asks first.

### Triage

Every common action has a key, and Undo takes back up to 20 recent ones. With
some servers a move or an added label cannot be undone
[once it was sent](../../docs/architecture.md#offline-actions).
[Rules](../../README.md#rules) file new mail as it arrives. You can unsubscribe
from a mailing list or answer a calendar invitation right from the message.

Snooze brings a conversation back later. It works on your Mac only, so other
devices still show the mail in the Inbox.

### Reading

Remote images are blocked until you allow them, and known trackers always are.
In dark mode, mail made for a white page is darkened too. Simplify shows a
message in your own font, without the sender's layout.

Rest the pointer on a name to see the last message and how much mail you
exchanged. This comes from the mail on your Mac; nothing is looked up.

Rimu can translate a message on your Mac, with a language model you download
once. Attachments open in Quick Look, except files that can run code: those can
only be saved. A message or a whole conversation can be copied as Markdown.

### Search

Results appear as you type, and small typos are corrected. Rimu also finds words
in attachments, pictures and scanned PDFs.

| To find | Type |
| --- | --- |
| Mail from Anna with a file | `from:anna has:attachment` |
| Unread mail of the last week | `is:unread newer_than:7d` |
| An exact phrase, without a word | `"travel plan" -draft` |
| Large mail in a folder | `in:archive larger:5m` |

There is more in the
[search syntax](../../crates/rimu-search/README.md#query-syntax), and the search
panel suggests it as you type. You can save a search in the sidebar.

Each result names its folder and labels under the time; the tooltip has them
all. A result you move stays listed while the search still finds it.

Search by meaning finds mail that says the same in other words. It is off until
you turn it on, which downloads a model of 487 MB. Sorted by relevance, such mail
comes last, under "Similar in meaning". Sorted by date, it is listed only when no
mail has the words.

### Writing

You write in Markdown, and Rimu sends formatted mail. The message you answer or
forward keeps its layout. Drafts are saved as you write and copied to the
server. Templates hold text, a subject and files.

Recipients can be dragged between To, Cc and Bcc, or moved with
[keys](../../docs/shortcuts.md#while-writing) and the right-click menu.

Replies start under the conversation. Settings › General can open them in a
window of their own instead, or in Zen, which shows the text with little around
it. Settings › Shortcuts has a
[Vim mode](../../docs/shortcuts.md#vim-mode) for the text of a message.

Undo send holds a message for 5 seconds, or as long as you choose. Send Later
needs Rimu to be open at that time. Otherwise the message goes out at the next
launch.

### Signed and encrypted mail

Rimu supports OpenPGP and S/MIME. It checks signatures, opens encrypted mail,
and signs and encrypts what you send.

A seal beside the sender marks signed mail. Green means that the signature holds
and the signer is trusted, grey that nobody vouches for the key, and red that
the signature does not fit.

When the address you send from has a key or certificate, a lock stands beside it.
Close the lock to encrypt the message. Everyone in To and Cc needs a PGP key, or
everyone an S/MIME certificate. Rimu learns both from the mail people send you: a
certificate comes with signed mail and counts if your Mac trusts it. A PGP key
can also be added from a file. Rest the pointer on the closed lock to see whose
keys are used. If somebody has none, the message is not sent until you remove
them, get their key or open the lock. Encrypted mail cannot have Bcc.

Close the lock before you write something secret. Drafts are copied to the server
as you write, readable while the lock is open. An earlier readable copy stays in
Drafts until the encrypted one has reached the server, which needs your key and a
sync that succeeds. The server may keep other copies after that.

The subject is hidden too: others see `[...]`, and so does your own list of sent
mail unless encrypted mail is searchable.

Mail from an account with a PGP key carries its public key if the key fits the
Autocrypt format, so that others can write to you encrypted. Settings › Accounts
makes, imports and exports the key. Export the private key as well and keep the
file: without the key, mail encrypted to it cannot be opened again.

You can make encrypted mail searchable. Its words are then stored unencrypted on
your Mac.

### Appearance and accessibility

There are six themes, light and dark, and you can
[make your own](../../docs/themes.md). The app and the mail in it have separate
text sizes. VoiceOver, Increase Contrast and Reduce Motion are supported.

## Shortcuts

These are the main keys of the default preset, Gmail:

| Key | Action |
| --- | --- |
| `j` / `k` | Next / previous conversation |
| `e` | Archive |
| `#` | Move to Trash |
| `b` | Snooze |
| `r` / `a` / `f` | Reply / reply all / forward |
| `c` | New message |
| `/` | Search |
| `z` | Undo |
| `Cmd+Return` | Send |
| `Cmd+K` | Command palette, which finds any command by name |

There are presets for Apple Mail and Outlook too. See
[all shortcuts](../../docs/shortcuts.md).

## Backup and recovery

Mail itself is on the server. Rimu backs up what exists only on your Mac, such
as rules, templates and drafts, about once a day. If the database is damaged,
Rimu offers to restore it at launch. Look for unsent mail in Drafts too
afterwards: a message whose account or addresses were lost is there, and needs a
sender before you send it.

You can export a backup in Settings › General and import it on another Mac. The
file holds no passwords and no downloaded mail, but it is **not encrypted**. Your
drafts and unsent mail are readable in it, also those with a closed lock and what
they quote or attach from encrypted mail. See
[what is in a backup](../../docs/architecture.md#backup-and-recovery).

## Build and run

You need macOS 14, Xcode 16, [Rust](https://rustup.rs) and `cmake`, or newer.
From this folder:

```bash
git submodule update --init --filter=blob:none   # once
./build-core.sh                                  # again after every change to the core
swift run Rimu
```

This opens the same mail as an installed Rimu. Set `RIMU_DATA` to an empty
folder to try things out safely.

| Command | What it does |
| --- | --- |
| `swift test` | Runs the app's tests. They need no account |
| `./package.sh` | Makes `build/Rimu.app`. Needs Xcode 26 |
| `./install.sh` | Replaces the app in `~/Applications`. Needs a signing certificate |

Signing, the App Store build, updates and releases are in
[Developing the macOS app](../../docs/macos-development.md).

## How the code is organized

The app draws the windows. Everything about mail happens in the core: the app
never opens the database, a mail file or a connection to a mail server.

| Path | What |
| --- | --- |
| `Sources/Rimu` | The entry point |
| `Sources/RimuUI/App` | Launching, windows, menus and the keyboard |
| `Sources/RimuUI/Model` | The state and rules behind the views |
| `Sources/RimuUI/Views` | The main window |
| `Sources/RimuUI/Compose` | The compose window and its Markdown editor |
| `Sources/RimuUI/Web` | The web view that shows messages |
| `Sources/RimuUI/Design` | Colours, type and icons |
| `Sources/RimuCore` | The generated bindings to the core, not in Git |
| `Packaging`, `scripts` | What the packaged app and its releases need |

[Architecture](../../docs/architecture.md) explains the core and how the two
fit together.
