# Rimu for macOS

The macOS app is a SwiftUI layer over the Rust core. It never touches SQLite,
mail files or sockets itself: everything it knows about mail comes through the
Swift bindings generated from `crates/rimu-ffi`. How the core works is in
[docs/architecture.md](../../docs/architecture.md); this file is about the app.

To use it, see [Adding an account](#adding-an-account), [Search
field](#search-field) and [Shortcuts](#shortcuts). To work on it, start with
[Build and run](#build-and-run) and [Layout](#layout).

## Build and run

The app runs on macOS 14 or newer. Building needs Xcode 16 or newer, Rust from
[rustup](https://rustup.rs), and `cmake` for the translation engine, whose
sources are Git submodules: run
`git submodule update --init --filter=blob:none` once.

Run everything below from this folder. Build the core and the Swift bindings
first, and again after every change to the core, which `swift` does not notice.

```bash
./build-core.sh
swift run Rimu
```

The app opens `~/Library/Application Support/Rimu`, which the `rimu` command
line and an installed Rimu use too. Set `RIMU_DATA` to use another directory.
Only one process can open a data directory at a time.

macOS ties several things to an app bundle, which `swift run` does not have. So
such a run has no icon, no notifications and no updates, is not in Spotlight,
and cannot be the default mail app.

Passwords and refresh tokens are in the login Keychain (service
`app.rimu.mail`, one item for each address), whichever data directory is used.
When the Keychain has none, the app reads `<data dir>/dev-secrets/<address>`,
which is meant for development only.

### Tests

```bash
swift test
```

Most tests run against `FakeMailService`; a few open the real core on a
temporary directory or load mail into a real `WKWebView`. None reaches a mail
server or uses the system Keychain. The `CommandPair` tests check that two
commands given at once do the same as one after the other. They take one of
each kind; `RIMU_ALL_PAIRS=1 swift test --filter CommandPair` takes them all.

The packaging and release scripts have tests too:

```bash
python3 -m unittest discover -s scripts/tests
```

### Packaging

```bash
./package.sh
```

This builds the core and the app and writes `build/Rimu.app`, for the kind of
processor it was built on. It needs the full Xcode 26 or newer, whose `actool`
compiles the icon. The ad-hoc signature runs on this Mac only, unless you set:

| Variable | Effect |
| --- | --- |
| `RIMU_SIGN_IDENTITY` | Sign with this "Developer ID Application" certificate |
| `RIMU_NOTARY_PROFILE` | Also notarize, with a profile stored by `xcrun notarytool store-credentials` |
| `RIMU_PACKAGE_DIR` | Put `Rimu.app` in this folder instead of `build` |
| `RIMU_SPARKLE_PUBLIC_KEY` | Check updates with this key instead of the one in `Packaging/sparkle-public-key.txt` |

### The build for the App Store

```bash
RIMU_APP_STORE=1 ./package.sh
```

This writes `build/app-store/Rimu.app`, which runs in the App Sandbox and has
no Sparkle. The ad-hoc build is for trying the sandbox: it is called "Rimu
Trial", has an identity of its own (`app.rimu.mail.trial`), and starts with no
mail. For a package to upload to App Store Connect, set all three:

| Variable | Effect |
| --- | --- |
| `RIMU_SIGN_IDENTITY` | Sign with this "Apple Distribution" certificate |
| `RIMU_INSTALLER_IDENTITY` | Sign the package with this "3rd Party Mac Developer Installer" certificate |
| `RIMU_PROVISIONING_PROFILE` | The App Store provisioning profile for `app.rimu.mail` |

**A signed build takes over the mail of the downloaded Rimu.** Both have the
same identity, and on the first launch macOS moves
`~/Library/Application Support/Rimu` and the settings into the sandbox
(`Packaging/container-migration.plist`). The downloaded Rimu then starts empty.

macOS does not let a sandboxed app make itself the default mail app, so Settings
› General links to Mail's settings instead. Apple does not document that link;
if it fails, Rimu opens Mail.

What the builds do differently is in `Distribution`; code that only one of them
can compile goes in `#if APP_STORE`. To test the build for the App Store:

```bash
RIMU_APP_STORE=1 swift test --scratch-path .build/app-store
```

In the sandbox only the file chosen in a save panel can be written, nothing
beside it. Write such a file with `ChosenFile` or `AttachmentSession`.

### Installing a build on this Mac

```bash
./install.sh
```

This packages the app with the first "Developer ID Application" certificate in
the Keychain and the notary profile `rimu`, and replaces
`~/Applications/Rimu.app`. The old copy goes to the Trash. The variables above
work here too; `RIMU_INSTALL_DIR` changes the folder, and `RIMU_INSTALL_OPEN=0`
leaves the app closed.

### Updates

The packaged app updates itself with [Sparkle](https://sparkle-project.org);
the App Store updates its own build.
Once a day it reads `https://rimu.email/appcast.xml` and installs a newer build
without asking; it runs from the next start. An update must be signed with the
EdDSA key whose public half is in the installed build. "Update automatically"
in Settings › General turns this off, and Rimu › Check for Updates… looks at
once. A build packaged without a public key never looks for updates. To
distribute a build of your own, use your own key and change `SUFeedURL` in
`Packaging/Info.plist`.

### Releasing

The version is `version` in the root `Cargo.toml`, and the build number is the
number of commits. Sparkle compares build numbers, so a release must come from
a later commit than the last one, and a signed build refuses a shallow checkout
(`git fetch --unshallow` gets the rest).

Needed once:

1. The update signing key. `Packaging/sparkle-public-key.txt` holds the public
   half; the private half must be in the login Keychain. To make a new pair,
   run `.build/artifacts/sparkle/Sparkle/bin/generate_keys` after a
   `swift build` and save the public key it prints in that file. Keep a copy of
   the private key (`generate_keys -x <file>`): without it no installed copy
   accepts another update.
2. A "Developer ID Application" certificate in the Keychain and a notary
   profile (`xcrun notarytool store-credentials <profile>`).
3. The website's repository,
   [rimu-app/website](https://github.com/rimu-app/website), checked out beside
   this one as `website`. If it is elsewhere, `RIMU_RELEASE_SITE` names its
   `public` folder.
4. A public `rimu-app/rimu` repository, since the updates are downloaded from
   its releases without signing in.

For each release:

```bash
RIMU_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" RIMU_NOTARY_PROFILE=profile ./release.sh
```

It packages and notarizes the app, writes
`build/updates/Rimu-<version>-<build>.zip`, and adds the release to
`public/appcast.xml` in the website's checkout, after checking the new entry
against the archive. `RIMU_RELEASE_NOTES=notes.md` adds release notes. It
uploads nothing. Then:

1. Push the commit and create the release `v<version>-<build>` in
   `rimu-app/rimu`, a tag on that commit, with the zip as its asset. The feed
   names this address, so the tag and the file name must be exactly these.
2. When the asset is up, commit and push `public/appcast.xml` in the website's
   repository. Installed apps start downloading once the feed is published.

If you prepare a release and do not publish it, restore the feed in the
website's checkout before you run the script again for the same commit.

To try the script, set `RIMU_RELEASE_UNSIGNED=1` and a throwaway key in
`RIMU_SPARKLE_PUBLIC_KEY` and `RIMU_SPARKLE_KEY_FILE`. A trial writes to a new
temporary folder and must not be published.

### Photographing the app

The app can take pictures of its own windows, to check a layout without
clicking and without the screen recording permission:

```bash
RIMU_DATA="$(mktemp -d)" RIMU_SNAPSHOT_DIR=/tmp/shots RIMU_SNAPSHOT_KEYS=c swift run Rimu
```

It photographs the main window, types the keys, photographs every window and
web view, and quits. An empty data directory shows the empty states. To show
mail, use a copy of a data directory, since some sample states write to it.
Such a run refuses the app's own data, keeps its preferences in memory, reads
no passwords or keys, and starts no sync or other background work. It can still
use the network in two cases: images load in mail from a sender the copied data
always allows, or after "Load once", and `RIMU_SNAPSHOT_TRANSLATION=translate`
downloads a missing language model.

| Variable | Effect |
| --- | --- |
| `RIMU_SNAPSHOT_DIR` | The folder for the pictures; this turns the mode on |
| `RIMU_SNAPSHOT_KEYS` | Keys to type: `j` opens the first message, `↓` `↑` `→` `←` are the arrows, `⌘` holds Command for the next key |
| `RIMU_SNAPSHOT_SETTLE` | Seconds to wait after the keys; a short wait catches the undo bar |
| `RIMU_SNAPSHOT_APPEARANCE`, `RIMU_SNAPSHOT_THEME`, `RIMU_SNAPSHOT_TEXT_SIZE` | `light` or `dark`; a theme by name; `small`, `default`, `large` or `larger` |
| `RIMU_SNAPSHOT_WINDOW_SIZE`, `RIMU_SNAPSHOT_SETTINGS` | The main window's size, such as `1440x900`; a pane of Settings to open, such as `accounts` |

Many more show one feature in a sample state, such as a failed send. The
comment at the top of [DevSnapshot.swift](Sources/RimuUI/App/DevSnapshot.swift)
lists them.

## Layout

| Path | What |
| --- | --- |
| `Sources/Rimu` | The entry point |
| `Sources/RimuUI/App` | Launching, quitting, windows, menus, the keyboard monitor, snapshot mode |
| `Sources/RimuUI/Model` | The state and rules behind the views, and `MailService`, the core behind a protocol |
| `Sources/RimuUI/Views` | The main window: sidebar, lists, reading pane, quick reply |
| `Sources/RimuUI/Compose` | The compose window and its Markdown editor |
| `Sources/RimuUI/Web` | The web view for message bodies: its restrictions, scripts and printing |
| Other folders in `Sources/RimuUI` | `Design` (colours, type, icons), `Scans` (text recognition), and one window or pane each |
| `Sources/RimuCore`, `Sources/rimu_ffiFFI` | Generated bindings, not in Git |
| `Packaging` | `Info.plist`, entitlements, the app icon, the public update key |
| `scripts` | The icon generator and helpers of the release scripts |

Every call into the core blocks, so models make them off the main thread
(`Background.run`).

Each command is a case of `MailCommand`, which holds its title, icon, shortcuts
and menu. The menus, the keyboard and the command palette read it, so a new
command goes there first.

### Design

`Icon.swift` is generated from the vector shapes in `scripts/icons.json`, an
export of the design file. A test compares the two. After changing the JSON:

```bash
python3 scripts/gen_icons.py
```

The app icon, the crown of a rimu tree, is `Packaging/Rimu.icon`; open it with
Icon Composer, which comes with Xcode.

The colours of the built-in themes are in `scripts/themes`. `theme-tokens.json`
is exported from the design file, and `theme-tokens-local.json`, with the Mono
theme, is kept by hand. From the root of the repository:

```bash
python3 scripts/themes/gen_themes.py
python3 scripts/themes/contrast_fix.py audit
python3 scripts/themes/avatar_fix.py audit
```

The first writes `ThemeToken.swift` and `BuiltInThemeData.swift`. The others
check that text is readable and that avatars stand out from the rows, and
propose the smallest change in lightness for a colour that misses.

## Adding an account

File › Add Account… offers three ways:

- **Gmail** takes an app password, which needs 2-Step Verification; the form
  links to Google's pages for both.
- **Outlook.com and Microsoft 365** sign in on Microsoft's page in the browser,
  since Microsoft does not accept passwords over IMAP.
- **Other IMAP accounts** need a password and the servers. Rimu [looks the
  servers up](../../docs/architecture.md#finding-the-servers) and shows them
  before you connect: a lookup could name anybody's server, and your password
  goes there. It never replaces what you typed.

The password is checked with the server before anything is stored. If a server
refuses it later, the status line under the sidebar shows "Fix". Removing an
account deletes its mail and Keychain item on this Mac and leaves the server
alone.

**Your own Microsoft client id.** A build from this repository has none, and
its Outlook button is disabled. Register an application in Microsoft Entra:

1. Allow accounts in any organisation and personal Microsoft accounts.
2. Add the platform "Mobile and desktop applications" with the redirect URI
   `http://localhost`. This is a public client, so it has no secret.
3. Save the client id as `{"client_id": "…"}` in `microsoft-oauth-client.json`
   in the data directory, or in `Packaging/microsoft-oauth-client.local.json`,
   which `package.sh` compiles into the app.

Rimu asks for `IMAP.AccessAsUser.All`, `SMTP.Send` and `offline_access`.

**Your own Google client.** This is optional, as new Gmail accounts use an app
password. The app offers Google's sign-in page only to accounts that already
use it; `rimu account add` adds one with `--google`. Create an OAuth client of
the type "Desktop app" in Google's console, for the scope
`https://mail.google.com/`, and save the JSON file it gives you as
`google-oauth-client.json` in the data directory or as
`Packaging/google-oauth-client.local.json`. Git ignores all of these files.

## Mailboxes and lists

The sidebar joins all accounts at the top (All inboxes and the like) and then
lists each account with its labels (Gmail) or folders. All levels are open
until you close one, which Rimu remembers. The + beside "Labels" or "Folders"
makes a new one, and the right-click menu renames, moves and deletes. To move
one, you can also drag it onto another, or onto the header for the top level.
All this needs a connection to the server; without it the menu says why and
offers a way out. Deleting a label keeps its mail; deleting a folder deletes the
mail in it, so Rimu asks first ([Folder
management](../../docs/architecture.md#folder-management)).

Dropped between two rows, a label or folder takes that place. At the end of an
open parent, move the pointer left or right to pick the level. The order is kept
on this Mac only, so changing it works offline, and the Move and Label pickers
use it. New ones come last in a level you ordered; the others stay A to Z.
"Sort A to Z" in the header's menu drops your order.

A list row is a conversation, and Right opens it into its messages. Buttons
beside the mailbox's title show only unread, starred or attachment mail. A
conversation you read under "Unread" stays listed until you change the filter.
A conversation can also be open in a tab or, after a double-click, in a window.
An `.eml` file opened with Rimu is only shown, never added to an account.

Each inbox has a live connection, and every account is synced every five
minutes as a safety net. A dropped connection is tried again after a wait that
grows from 5 seconds to 5 minutes; `Cmd+R` and waking the Mac end that wait.
The first download brings the newest mail first, and search works meanwhile.
The status line opens Activity, which lists what ran and what failed. Its log
can hold addresses from server messages and, for a failed Undo, subjects;
"Copy for a bug report…" leaves them out. Notifications come at most three at a
time with a summary, and never for mail older than a day, so a first download is
quiet.

## Acting on mail

Archive, Trash, Spam, Star and the read marks act on the conversation. In
search results a row is one message, and they act on that message only; Move,
Label and Snooze still take the conversation. Lists are read from the bottom
up: after archiving, the conversation above opens while there is unread mail
above.

- **Undo** takes back the last 20 actions of this run, one at a time, also after
  the server knows about them. A move or an added label can be taken back then
  only if the server said which copy it made (`UIDPLUS`). There is no redo. When
  an accepted Undo of a move or a label fails on the server, a toast says so, and
  its "Details" opens the row in Activity. A star or read mark that stays is not
  reported.
- **Trash.** Mail is deleted for good only from Trash, after a question. The
  server is told five seconds later; Undo works until then.
- **[Snooze](../../docs/architecture.md#snooze)** exists on this Mac only: on
  other devices the conversation stays in the Inbox. A time that passes while
  Rimu is closed is handled at the next launch.
- **Spam.** "Move to Spam" only moves the mail and reports nothing. New mail
  from a blocked sender goes to Spam when Rimu receives it.
- **[Rules](../../README.md#rules)** are in Settings › Rules.
- **Unsubscribe** follows the sender's address when the message has a usable
  `List-Unsubscribe` header. It says first whether it sends a web request,
  sends an email or opens a page, and warns when your provider could not
  confirm the sender, because unsubscribing shows that your address is in use.
- **[Calendar invites](../../docs/architecture.md#calendar-invites)** are
  answered in the message, by email. "Add to Calendar" hands the event to the
  Mac's calendar app.

The icons over the list and the message have titles under them, which Settings ›
Appearance turns off. A window shows icons only when the message is too narrow
for all of them. That depends on the text size and, in the main window, on the
columns beside it: with the default ones, titles need about 1,280 points.
Tooltips come after 0.2 seconds instead of the Mac's usual 1.5.

## Reading

A conversation opens with its unread messages expanded, or the newest when all
are read. Only expanded messages are marked read. A reply answers the newest
expanded message, or the one you reached with `n` and `p`. Quoted earlier
messages are folded behind a button with three dots, and `Cmd+F` finds words in
them too.

A message in a language you do not read offers a
[translation](../../docs/architecture.md#translation), made on this Mac with a
model that is downloaded only when you ask. Settings › Translation has the
languages. Print is black on white whatever the theme.

With "Company logos" on (Settings › Appearance), companies get their
[logo](../../docs/architecture.md#sender-logos) as avatar. A sender your
provider does not vouch for gets initials.

### Message bodies

The core returns [sanitized HTML](../../docs/architecture.md#rendering), and
the web view adds its own limits: scripts in mail are off, its data store is
only in memory, and links open in the browser without their tracking
parameters. The app's own scripts run in an isolated world that a message
cannot see.

- **Remote content** is blocked, with "Load once" and "Always for this sender"
  above the message. The second is missing when your provider could not confirm
  the sender, because an address can be forged. Known
  [trackers](../../docs/architecture.md#tracker-list) stay blocked in any case.
- **Dark mode.** Mail made for a white page is recoloured before it is shown.
  "Show Original" on the message, or turning off "Darken light emails" in
  Settings › Appearance, shows it on a light card instead.
- **Simplify** shows a message in your font and the app's colours without the
  sender's layout. Settings › Reading makes it the default and sets the font.
- **Reused web views.** Building one is slow enough to notice, so the app keeps
  two ready and empties them between messages. One that was allowed remote
  content is never reused, since WebKit cannot remove everything it remembers
  about a server.

Attachments open in Quick Look and are saved marked as downloaded, so Gatekeeper
checks them. Only a disk that cannot hold such a mark gets the file without it.
Types that can run code, such as apps, scripts, installers and web pages, can be
saved but not opened from Rimu.

## Search field

`/` puts the keyboard in the field, and results appear as you type. A panel
under it lists operators and completes people, dates, folders and accounts:

| Operator | Finds |
| --- | --- |
| `from:` `to:` `cc:` `bcc:` | People; `to:` covers To and Cc |
| `subject:` `filename:` `has:attachment` | The subject, attachment names, mail with files |
| `after:` `before:` `newer_than:` `older_than:` | Dates (`2026-11`, `yesterday`) and ages (`7d`, `3m`) |
| `larger:` `smaller:` | Sizes (`5m`, `200k`) |
| `in:` `label:` `account:` | A folder, a label, an account |
| `is:` | `unread`, `read`, `starred`, `answered`, `forwarded`, `snoozed` |
| `"exact phrase"` `-word` `a OR b` `(a OR b) -c` | Phrases, exclusion, alternatives, groups |

The full syntax is in [crates/rimu-search](../../crates/rimu-search/README.md).
Filters are also shown as chips under the toolbar, to change or remove. A
mistyped word is corrected, and a chip shows the word used instead; its x
searches for what you typed. `Cmd+S` saves a search in the sidebar, on this Mac
only.

macOS recognizes text in pictures and scanned PDFs in the background, so search
[finds that too](../../docs/architecture.md#text-in-scans). Mail is also in the
Mac's own [Spotlight](../../docs/architecture.md#system-search), except drafts,
Trash and spam; Settings › General turns that off. Only the packaged app on its
own data feeds Spotlight, so a test run cannot replace your entries, unless
`RIMU_SPOTLIGHT=1` is set.

### Search by meaning

Results headed "Similar in meaning" say the same in other words. This is off
until you turn it on, after adding an account or in Settings › General, because
it needs a 487 MB [model](../../docs/architecture.md#search-model). The app
then indexes mail in the background, on this Mac and newest first. Like text
recognition, it waits while the Mac is on battery, in Low Power Mode or hot.
Turning it off keeps the model and the index on disk.

## Writing and sending

`r`, `a` and `f` open a quick reply under the conversation, and `Cmd+O` moves
it into a compose window. Text is Markdown, sent as HTML with the source as the
plain-text part.

- **Originals stay whole.** The message you answer or forward is not turned
  into Markdown. It is a card under the text and is sent as HTML, so its tables
  and images survive. "Remove" leaves it out.
- **Drafts** are saved as you write and copied to the server at the next sync.
  Closing a window never asks.
- **Sending** waits in the Outbox for the "Undo send" delay (Settings ›
  General, 5 seconds by default), and `Cmd+Z` brings the draft back. Send Later
  waits there too: no server holds the message, so it goes out only while Rimu
  is open, or at the next launch.
- **Send is refused once** when the text mentions an attachment and there is
  none, or a template field is still empty. The second press sends.
- **Templates** (Settings › Templates) hold text, a subject and files. Fields
  such as `{first name}` are filled from the recipient.
- **Images** you add lose the GPS position they were taken at. "Reduce file
  size" sends a smaller copy. Pasted tables become Markdown tables.
- **`mailto:` links** open a compose window. Only recipients, subject and body
  are taken, so a link cannot attach a file.

Keys typed right after opening a reply go into its text even before it is on
screen, so fast typing never archives the mail behind it. Quitting saves drafts
and sends mail still in its undo delay. If a draft cannot be saved, or one
you emptied cannot be deleted, the app asks, except when the Mac is shutting
down.

### Signed and encrypted mail

A seal after the sender's address marks [signed
mail](../../docs/architecture.md#signed-mail) (OpenPGP or S/MIME). It is green
only when the signature holds and the certificate is trusted or the key is your
own. A key that came with the sender's mail gives a grey seal, since nobody
else vouches for it, and a signature that does not fit gives a red warning. A
lock marks [encrypted mail](../../docs/architecture.md#encrypted-mail) that
Rimu opened. PGP keys are imported or generated in Settings › Accounts and kept
in the Keychain (service `app.rimu.mail.pgp`). S/MIME certificates are added in
Keychain Access. With `RIMU_DATA` set, PGP keys are files in `dev-secrets` and
no certificates are read.

An account can [sign what it
sends](../../docs/architecture.md#signing-outgoing-mail); a message that cannot
be signed is not sent. Rimu cannot send encrypted mail, so a reply to an
encrypted message leaves the original out until you press "Include
unencrypted". "Search encrypted mail" in Settings › General makes its content
searchable, and then its words are on disk unencrypted.

## Backup and recovery

The core backs up what exists only on this Mac, such as rules, templates and
drafts, every day ([what is in a
backup](../../docs/architecture.md#backup-and-recovery)). Settings › General
shows the last one and has "Export…" and "Import…". An exported file is not
encrypted, and holds no passwords and no downloaded mail. An account that an
import adds has to be signed in; one that is there already stays as it is. The
file's servers are only proposed for you to check, because a file must not
decide where your password goes. Unsent messages from an import or a restore
stay in the Outbox until you send them. When the database is damaged, a window
offers to restore it at launch. A banner over the list then says what could not
be restored, and whether an account has to be added again. After such a restore,
look in Drafts too: an unsent message is there instead of in the Outbox when its
account, sender or recipients could not be read. Choose the sender before you
send it.

## Themes

Settings › Appearance has the built-in themes (Mono, the default, then Arctic,
Rimu, Solarized, Catppuccin and Monokai) and the light or dark mode. "Import…"
copies a theme file into `themes` in the data directory, and "Export this
theme" writes one to start from; the [main README](../../README.md#themes) has
the format. A theme with one set of colours uses it in both modes. HTML mail
keeps the sender's colours, darkened in dark mode.

## Accessibility

- **VoiceOver** reads a list row as one element whose actions are the lines of
  its right-click menu. The app draws its own menus and popovers; they take
  VoiceOver's focus and give it back.
- **Text size** (Settings › Appearance) scales the app's text and the rows
  around it. Mail has its own size in Settings › Reading.
- **Increase Contrast** and **Reduce Motion** in System Settings are followed.
- **Contrast**: in every built-in theme text meets 4.5:1 and control outlines
  3:1 on their usual backgrounds; tests check it.

## Shortcuts

Settings › Shortcuts has three presets. Gmail, the default, uses single keys,
which are off while you type:

| Key | Action |
| --- | --- |
| `j` / `k`, Down / Up | Next / previous row |
| Right / Left | Expand / collapse the conversation |
| `n` / `p`, `Shift+N` / `Shift+P` | Next / previous, last / first message in the conversation |
| `o` | Open the selected conversation |
| `Shift+O`, Option-click | Open it in a new tab |
| Double-click | Open it in a window of its own |
| `g` then `i` | Go to All inboxes |
| `x`, `Cmd`-click | Select or deselect |
| `Shift+J` / `Shift+K`, Shift+Down / Up | Extend the selection (also Shift-click) |
| `Cmd+A` | Select all conversations |
| `e` | Archive |
| `#` | Move to Trash; in Trash, delete for good; in the Outbox, cancel |
| `!` | Move to Spam; in Spam, back to the Inbox |
| `b` | Snooze; in Snoozed, back to the Inbox |
| `s` | Star or unstar |
| `Shift+U` / `Shift+I` | Mark unread / read |
| `v` / `l` | Move / add or remove a label (Gmail accounts) |
| `r` / `a` / `f` | Reply / reply all / forward |
| `c`, `Cmd+N` | New message |
| `z`, `Cmd+Z` | Undo; press again to go further back |
| `/` | Search |
| Down | From the search field to the results |
| `Cmd+Return` | On a search result, open it in a new tab |
| `Cmd+S` | Save the search |
| `Cmd+F`, `Cmd+G` / `Shift+Cmd+G` | Find in the open messages, next / previous match |
| `Cmd+1` … `Cmd+8`, `Cmd+9` | The mailbox tab and the mail tabs, the last tab |
| `Cmd+W` | Close the mail tab, or the window |
| `Cmd+P` / `Option+Cmd+P` | Print the message / the conversation |
| `Shift+Cmd+S`, `Shift+Cmd+H`, `Option+Cmd+U` | Save the message as a file, show its headers, its raw text |
| `Cmd+R` | Receive mail |
| `Cmd+K` | Command palette |
| `Option+Cmd+0` | Activity window |
| Esc | Close the find bar, clear the selection or the search |

While writing, `Cmd+Return` sends, Esc closes and keeps the draft, and `Cmd+O`
turns a quick reply into a compose window. There, `Cmd+P` is the preview,
`Cmd+.` is Zen (only the subject and the text), and `Cmd+B`, `Cmd+I` and
`Cmd+K` are bold, italic and link.

### Shortcut presets

Apple Mail and Outlook follow those apps' keys and have no single keys:

| Action | Apple Mail | Outlook |
| --- | --- | --- |
| Next / previous conversation | Down / Up | Down / Up, `Ctrl+]` / `Ctrl+[` |
| Reply / reply all / forward | `Cmd+R` / `Shift+Cmd+R` / `Shift+Cmd+F` | `Cmd+R` / `Shift+Cmd+R` / `Cmd+J` |
| Archive | `Ctrl+Cmd+A` | `Ctrl+E` |
| Move to Trash | Delete, `Cmd+Delete` | Delete, `Cmd+Delete` |
| Move to Spam / Not Spam | `Shift+Cmd+J` | `Shift+Cmd+J` |
| Snooze / Unsnooze | `Ctrl+B` | `Ctrl+B` |
| Star or unstar | `Shift+Cmd+L` | `Ctrl+5` |
| Mark read / unread | `Shift+Cmd+U` (toggles) | `Cmd+T` / `Shift+Cmd+T` |
| Move | `Ctrl+Cmd+M` | `Shift+Cmd+M` |
| Search | `Option+Cmd+F` | `Option+Cmd+F` |
| Receive mail | `Shift+Cmd+N` | `Ctrl+Cmd+K` |
| Open in a window of its own | `Cmd+O` | `Cmd+O` |
| Send | `Shift+Cmd+D` | `Cmd+Return` |

The other keys with Command are the same in every preset. Most commands that
have only a single key are in the menus or the command palette. With a keyboard
layout without Latin letters, such as Russian or Greek, shortcuts go by the
key's position. Holding a key repeats only what moves about; archiving and the
like act once for each press.

## Not built yet

Rimu cannot send encrypted mail, Zen does not show the original of a reply or
forward, and folders cannot be dragged, hidden or reordered.
