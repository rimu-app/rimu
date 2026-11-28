# Shide for macOS

The native macOS app: a thin SwiftUI layer over the Rust core. It shows a
three-pane main window (sidebar, message list, reading pane) with a search
field on top and Gmail keyboard shortcuts, and opens a separate window for
each message being written. Everything it knows about mail comes
through the UniFFI bridge in `crates/shide-ffi`; the app never touches SQLite,
mail files or sockets itself.

Requires macOS 14 and the Swift 5.10+ toolchain (Xcode 15.3 or newer).

## Build and run

The app links the core as a dynamic library from `../../target/release`.
Build it and generate the Swift bindings first (needs Rust via rustup):

```bash
export PATH="$HOME/.cargo/bin:$PATH"
./build-core.sh
```

Then, from this directory:

```bash
swift build
```

```bash
swift test
```

```bash
swift run Shide
```

The app opens the data directory `~/Library/Application Support/Shide`, the
same one the `shide` CLI uses. Set `SHIDE_DATA` to use another directory. Only
one process can open a data directory at a time, so quit `shide watch` first.
If `<data dir>/models` exists, semantic search is turned on.

Add accounts with the CLI for now (see the root `README.md`). The app syncs
every account that has a server on launch, on `Cmd+R` and every five minutes.
It reads the password from the Keychain (service `app.shide.mail`, account =
the e-mail address) or, for development, from `<data dir>/dev-secrets/<email>`.
It never logs or shows the password.

For layout checks without a person at the Mac, `SHIDE_SNAPSHOT_DIR=/tmp/shots
SHIDE_SNAPSHOT_KEYS=jc swift run Shide` photographs the window, types the keys
(`j` opens the first message, `c` opens compose), photographs every window
again and quits.

## Layout

| Path | What |
| --- | --- |
| `Sources/shide_ffiFFI`, `Sources/ShideCore` | Generated UniFFI bindings (git-ignored; `./build-core.sh`) |
| `Sources/Shide/ShideApp.swift` | The `@main` app: the main window (hidden title bar), one compose window per draft (`WindowGroup(for: UUID.self)`), menu commands |
| `Sources/ShideUI/App` | Launch (open the core), root view, main window layout, key monitor, window reader, menu commands, app delegate, `DevSnapshot` |
| `Sources/ShideUI/Model` | `MailService` (the bridge behind a protocol) and `ShideMailService`; `@MainActor @Observable` models: `AppModel` (+ `AppModel+Compose`), `SidebarModel`, `MessageListModel`, `ReaderModel`, `UndoModel`, `SyncCoordinator`, `OutboxModel`, `ComposeCenter`, `ComposeModel`; `ComposeDraft`, `AddressList`, `PasswordStore`, `SystemKeychain`, `DataDirectory`, `SyncStatus`, `MailCommand`, `KeyboardMap`, `MailboxOrdering` |
| `Sources/ShideUI/Views` | Sidebar (items, section headers, status line), toolbar and search field, message list and rows, reading pane (thread header, From row, recipients, attachments, reply buttons), undo bar, keycaps, icon buttons, empty states |
| `Sources/ShideUI/Compose` | The compose window: fields, Markdown editor (`NSTextView`), close guard, Esc monitor |
| `Sources/ShideUI/Web` | The message web view's security: `shide-cid` scheme handler, navigation policy and guard, locked-down configuration |
| `Sources/ShideUI/Design` | Palette (every Figma colour variable, light and dark), typography, the icon set (`Icons/`), the zigzag unread mark, the aurora line, account dots, formatting |
| `scripts/` | `icons.json` (the icon geometry read from Figma) and `gen_icons.py`, which writes `Design/Icons/Icon.swift` |
| `Tests/ShideUITests` | View model, compose, sidebar and icon tests over `FakeMailService`; web view security tests (one loads a hostile document into a real `WKWebView`); password, ordering, keyboard tests |
| `Tests/ShideCoreTests` | Bridge smoke test against a temporary data directory |

Every bridge call blocks, so models run them through `Background.run`, off the
main thread. Tests use the fake service only: they never open the real data
directory, never sync and never send mail.

### Message rendering

The core returns a sanitized HTML document with a Content-Security-Policy.
The web view adds its own layers: JavaScript off, a non-persistent data store,
a navigation delegate that allows only the app's own `loadHTMLString` and opens
clicked `http`, `https` and `mailto` links in the default app, and a handler
for `shide-cid:` URLs that serves inline images (`image/*` only) from the core.
Remote images stay blocked until the user presses "Load" for that message.
The compose preview uses the same locked-down web view; it has no message, so
its `shide-cid:` requests are answered "not found".

### Design

The views follow the Figma file (page "Screens",
"Main window" frame; components on "Components"). Colours are the "Shide
color" variables in `Palette`, text styles are in `Typography`, and the icons
are the `icon/<name>` components: each has an optional facet (filled with
icon/facet) and lines (stroked 1.25, mitred, butt caps). To refresh the icons,
read every `icon/*` component on the Components page with the Figma plugin API
(child vectors' `name`, `x`, `y` and `vectorPaths[].data`, skipping the
"v1"/"unused" sets) into `scripts/icons.json`, then run
`python3 scripts/gen_icons.py scripts/icons.json > Sources/ShideUI/Design/Icons/Icon.swift`.

### Compose and sending

`c` opens a new message from the account of the mailbox you are in (or the
first account), starting with the account's signature after a blank line and a
`-- ` line. `r` and `a` open the core's reply draft (recipients, `Re:`
subject, the quoted original) with the cursor above the quote; replies get no
signature. Address fields take comma-separated addresses (`anna@x.org` or
`Anna <anna@x.org>`); malformed entries are flagged under the field. The
editor is plain Markdown in JetBrains Mono when installed (else the system
monospaced font); the preview (⇧⌘P) renders beside it, 150 ms after typing.

`Cmd+Return` queues the message and closes the window; the undo bar shows
"Sending…" for five seconds and `Cmd+Z` takes it back and reopens the draft.
About six seconds after sending, the app syncs, which is when the core sends.
The sidebar's status area shows "1 sending" or "1 failed" (the error on hover).
Esc or `Cmd+W` closes a compose window; with changes it asks first (drafts are
not saved yet).

## Shortcuts

| Key | Action |
| --- | --- |
| `j` / `k` | Next / previous message |
| `e` | Archive |
| `#` | Move to Trash |
| `s` | Star or unstar |
| `Shift+U` / `Shift+I` | Mark unread / read |
| `/` | Search |
| `Esc` | Clear the search; close a compose window |
| `c` | New message (also `Cmd+N`) |
| `r` / `a` | Reply / reply all |
| `f` | Forward (not built yet) |
| `Cmd+Return` | Send (in compose) |
| `Cmd+Z` | Undo the last action (for five seconds) |
| `Cmd+R` | Sync now |

Opening a message marks it read. Single-key shortcuts only act in the main
window and are off while a text field or the compose editor has focus. Actions
go through the mailbox each row names (also in All inboxes and search
results); archive and trash remove the row from the list, star and read
changes keep it. A row whose mailbox the core does not know cannot be changed.

## Not built yet

Forward; Zen compose; attachments and inline image paste in compose; address
autocomplete; saving drafts; opening or saving received attachments (shown,
not clickable); the command palette (⌘K); onboarding (adding accounts);
settings; thread grouping and the conversation view; saved searches;
notifications; a full outbox view. Seams: `MailCommand` lists commands for a
palette, `ShideCommands` takes menu items, `ComposeWindow` is where Zen mode
and an attachments row go, `ComposeFields` is where autocomplete goes, the
close guard's discard path is where saving drafts goes, `SidebarView` takes a
Saved searches section, and `ReadingPaneView` is where a thread view goes.
