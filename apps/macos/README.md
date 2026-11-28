# Shide for macOS

The native macOS app: a thin SwiftUI layer over the Rust core. It shows a
three-pane main window (sidebar, message list, reading pane) with a search
field on top and Gmail keyboard shortcuts. Everything it knows about mail comes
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

## Layout

| Path | What |
| --- | --- |
| `Sources/shide_ffiFFI`, `Sources/ShideCore` | Generated UniFFI bindings (git-ignored; `./build-core.sh`) |
| `Sources/Shide/ShideApp.swift` | The `@main` app: one window, menu commands |
| `Sources/ShideUI/App` | Launch (open the core), root view, main window, menu commands, app delegate |
| `Sources/ShideUI/Model` | `MailService` (the bridge behind a protocol) and `ShideMailService`; `@MainActor @Observable` models: `AppModel`, `SidebarModel`, `MessageListModel`, `ReaderModel`, `UndoModel`, `SyncCoordinator`; `PasswordStore`, `SystemKeychain`, `DataDirectory`, `SyncStatus`, `MailCommand`, `KeyboardMap`, `MailboxOrdering` |
| `Sources/ShideUI/Views` | Sidebar, status line, message list and rows, reading pane, search field, undo bar, empty states |
| `Sources/ShideUI/Web` | The message web view's security: `shide-cid` scheme handler, navigation policy and guard, locked-down configuration |
| `Sources/ShideUI/Design` | Palette (light and dark), typography, the zigzag unread mark, the aurora line, formatting |
| `Tests/ShideUITests` | View model tests over `FakeMailService`, web view security tests (one loads a hostile document into a real `WKWebView`), password, ordering, keyboard tests |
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

## Shortcuts

| Key | Action |
| --- | --- |
| `j` / `k` | Next / previous message |
| `e` | Archive |
| `#` | Move to Trash |
| `s` | Star or unstar |
| `Shift+U` / `Shift+I` | Mark unread / read |
| `/` | Search |
| `Esc` | Clear the search |
| `Cmd+Z` | Undo the last action (for five seconds) |
| `Cmd+R` | Sync now |

Opening a message marks it read. Single-key shortcuts are off while the search
field has focus. In search results, archive, trash and flag changes are not
available yet: the core needs the mailbox a message is viewed in.

## Not built yet

Compose, reply and forward; the command palette; onboarding (adding accounts);
settings; thread grouping and the conversation view; Zen mode; saved searches;
attachments in the reading pane; notifications; the outbox view. The code
leaves seams for them: `MailCommand` lists commands for a palette,
`ShideCommands` takes new menu items, `MessageActionsBar` takes reply buttons,
and `ReadingPaneView` is where a thread view goes.
