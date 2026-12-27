# Rimu for macOS

A native SwiftUI app over Rimu's Rust core. It reads, searches and writes mail
in one window, by keyboard or mouse, and works offline.

- [What it does](#what-it-does)
- [Shortcuts](#shortcuts)
- [Backup and recovery](#backup-and-recovery)
- [Build and run](#build-and-run)
- [How the code is organized](#how-the-code-is-organized)

## What it does

### Accounts

- **Gmail** signs in with an app password.
- **Outlook.com and Microsoft 365** sign in on Microsoft's page in the browser.
  A build from this repository needs
  [a client id of your own](../../docs/macos-development.md#sign-in-clients).
- **Other IMAP accounts** need a password. Rimu looks the servers up and shows
  them to you before it connects.

Passwords are kept in the macOS Keychain.

### Mailboxes

- All accounts together, or each one with its own folders or labels.
- Conversations open in the main window, in a tab or in a window of their own.
- Labels and folders can be created, renamed and deleted. Deleting a folder also
  deletes the mail in it, so Rimu asks first.
- New mail arrives over a live connection to each inbox.

### Triage

- **Undo** takes back up to 20 recent actions, one at a time.
- **Snooze** brings a conversation back later. It works on this Mac only: other
  devices still show the mail in the Inbox.
- **Rules** file new mail as it arrives ([more](../../README.md#rules)).
- **Unsubscribe** works from the message, and says first what it will send.
- **Calendar invitations** are answered from the message, by email.
- **Trash** is the only place where you can delete mail for good, and Rimu asks
  first.

### Reading

- **Remote images** are blocked until you allow them, and known trackers always
  are.
- **Dark mode** darkens mail made for a white page. You can switch back to the
  original.
- **Simplify** shows a message in your own font, without the sender's layout.
- **Translation** runs on this Mac, with a language model you download once.
- **Attachments** open in Quick Look. Files that can run code can be saved but
  not opened from Rimu.

### Search

Results appear as you type, and small typos are corrected. Words are also found
in attachments, pictures and scanned PDFs.

| To find | Type |
| --- | --- |
| Mail from Anna with a file | `from:anna has:attachment` |
| Unread mail of the last week | `is:unread newer_than:7d` |
| An exact phrase, without a word | `"travel plan" -draft` |
| Large mail in a folder | `in:archive larger:5m` |

- The search panel suggests operators, people, dates and folders. The full list
  is in the [search syntax](../../crates/rimu-search/README.md#query-syntax).
- A search can be saved in the sidebar.
- **Search by meaning** also finds mail that says the same in other words. It is
  off until you turn it on, which downloads a model of 487 MB.
- Mail can be found in the Mac's Spotlight too, unless you turn that off.

### Writing

- You write in **Markdown**, and Rimu sends formatted mail.
- Replies start under the conversation and can move to a window of their own.
  Settings › General can open them in that window at once, also in Zen.
- The message you answer or forward is sent with its layout intact, or left out.
- **Drafts** are saved as you write and copied to the server.
- **Undo send** holds a message for 5 seconds, or as long as you choose.
- **Send Later** needs Rimu to be open at that time. Otherwise the message goes
  out at the next launch.
- **Templates** hold text, a subject and files, with fields such as
  `{first name}`.
- Rimu warns when you mention an attachment and there is none.
- Photos you add lose the location they were taken at.

### Signed and encrypted mail

Rimu supports OpenPGP and S/MIME.

- A **seal** marks signed mail. Green means that the signature holds and the
  signer is trusted, grey that nobody vouches for the key, and red that the
  signature does not fit.
- A **lock** marks encrypted mail that Rimu opened.
- An account can **sign** everything it sends. Rimu cannot encrypt outgoing
  mail.
- Encrypted mail can be made searchable. Its words are then stored unencrypted
  on this Mac.

### Appearance and accessibility

- Six built-in themes, light and dark. You can also
  [make your own](../../README.md#themes).
- Titles under the toolbar icons can be turned off.
- The text size of the app and of mail can be set separately.
- VoiceOver, Increase Contrast and Reduce Motion are supported.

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

Mail itself is on the server. Rimu backs up what exists only on this Mac, such
as rules, templates and drafts, about once a day.

- If the database is damaged, Rimu offers to restore it at launch.
- You can export a backup and import it on another Mac, in Settings › General.
- An exported file holds no passwords and no downloaded mail, but it is **not
  encrypted**.
- Unsent messages from a backup wait until you send them yourself.

[What is in a backup](../../docs/architecture.md#backup-and-recovery)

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
