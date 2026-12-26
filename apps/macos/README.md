# Rimu for macOS

The native macOS app: a thin SwiftUI layer over the Rust core. It shows a
three-pane main window (sidebar, message list, reading pane) with a search
field on top, keyboard shortcuts (Gmail's by default, or Apple Mail's or Outlook's) and mail tabs, and opens a separate
window for each message being written and for each conversation that is
double-clicked. Everything it knows about mail comes
through the UniFFI bridge in `crates/rimu-ffi`; the app never touches SQLite,
mail files or sockets itself.

Runs on macOS 14 or newer. Building needs Xcode 16 or newer: the views use
SwiftUI's `onGeometryChange`, which came with the Xcode 16 SDK (the package
itself is written for the Swift 5.10 language). `package.sh` also needs the
full Xcode 26 or newer, whose `actool` reads Icon Composer files
(`Packaging/Rimu.icon`); the command line tools alone are not enough. Built
and tested with Xcode 27.2.

## Contents

- **Start**: [Build and run](#build-and-run),
  [Adding an account](#adding-an-account),
  [Coming from Kitte or Shide](#coming-from-kitte-or-shide),
  [Settings](#settings), [Shortcuts](#shortcuts)
- **Read and find**: [Reading](#reading), [Threaded list](#threaded-list),
  [Search field](#search-field), [Quick filters](#quick-filters),
  [Saved searches](#saved-searches), [Search by meaning](#search-by-meaning),
  [Find in message](#find-in-message), [Tabs](#tabs),
  [Message windows](#message-windows), [Printing](#printing)
- **File mail**: [Multiple selection](#multiple-selection),
  [Folders and labels](#folders-and-labels),
  [Deleting for good](#deleting-for-good), [Snooze](#snooze), [Rules](#rules),
  [Spam and blocked senders](#spam-and-blocked-senders),
  [Unsubscribe](#unsubscribe)
- **Write**: [Quick reply](#quick-reply),
  [Compose and sending](#compose-and-sending), [Templates](#templates),
  [Send later](#send-later), [Outbox](#outbox),
  [Calendar invites](#calendar-invites)
- **Privacy and safety**: [Signed mail](#signed-mail),
  [Encrypted mail](#encrypted-mail),
  [Signing outgoing mail](#signing-outgoing-mail),
  [Backup and recovery](#backup-and-recovery), [Translation](#translation)
- **Look and access**: [Themes](#themes),
  [Reading font and simplified emails](#reading-font-and-simplified-emails),
  [Accessibility](#accessibility),
  [Notifications and the dock](#notifications-and-the-dock),
  [Spotlight](#spotlight)
- **For contributors**: [Layout](#layout),
  [Message rendering](#message-rendering), [Design](#design),
  [Live updates and quitting](#live-updates-and-quitting),
  [Activity](#activity), [Updates](#updates),
  [Installing a build on this Mac](#installing-a-build-on-this-mac),
  [Releasing](#releasing), [Not built yet](#not-built-yet)

Each section also names the Figma frames it follows, the code behind it and the
`RIMU_SNAPSHOT_*` variables that photograph it; readers of the app can skip those.

## Build and run

The app links the core as a dynamic library from `../../target/release`.
Build it and generate the Swift bindings first (needs Rust via rustup, and
for the translation engine `cmake` and the engine's sources, which are git
submodules: run `git submodule update --init --filter=blob:none` in the
repository root once; the engine's first build takes several minutes):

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

`CommandPair…Tests` give every two commands at once and compare the result
with the same two given one after another. Of commands that work alike they
take one; `RIMU_ALL_PAIRS=1 swift test --filter CommandPair` takes them all.
Both also compare the mail that is gone with `IntendedMail`, which knows only
what was seen and chosen at each press; `CommandTripleTests` do that for a
command, a click or a step, and a command that removes mail
(`RIMU_ALL_PAIRS=1` takes all of these too).

A test never uses the system Keychain: `SecretStore` takes each of its
operations by name (`SecretStore+Tests.swift` fills in ones that do nothing),
and in a debug build `SystemKeychain` ends a test run that calls it.

```bash
swift run Rimu
```

The app opens the data directory `~/Library/Application Support/Rimu`, the
same one the `rimu` CLI uses. Set `RIMU_DATA` to use another directory. Only
one process can open a data directory at a time, so quit `rimu watch` first.
Search by meaning is the user's choice (see
[Search by meaning](#search-by-meaning)); its model is kept in
`<data dir>/models`.

Add accounts in the app (File › Add Account…, or the window that opens
when there is none) or with the CLI. The app syncs every account that has a
server on launch, on `Cmd+R` and every five minutes, and keeps each inbox
live over IMAP IDLE (the five-minute sync stays as the safety net). A dropped
live connection reconnects after a growing wait (5 seconds doubling up to 5
minutes; the status line reads "Offline, retrying in N s", and
"Connecting…" while an attempt to reconnect is under way). When the Mac
wakes from sleep the app receives mail at once, because connections open
before the sleep are usually dead after it. "Receive Mail"
(`Cmd+R`, Mailbox › Receive Mail, the palette, the toolbar button left of
New Message, or "Retry" on the offline row of the status line; Figma
"Receive mail · entry points") cuts that wait short: every live connection
checks now (one waiting to reconnect tries at once and its waits start over
at 5 seconds; one whose reconnect attempt is still under way, for example
stalled since the Mac slept, gives that attempt up and starts a new one; a
live one leaves IDLE and syncs its inbox again), waiting mail
goes out and a round starts for every idle account. It is available whenever
an account can sync, also while a round runs. Accounts
sync independently and at the same time: a start skips only the accounts
already mid-round (an account never runs two rounds at once), so a long first
download of one account never holds back another, and each account's
refreshes, notification mark, outbox and Activity rows follow as soon as its
own round ends. The status line reads "Syncing" while any account syncs; once
all are idle it shows the first failed account's problem, else the latest
sync time. With several large downloads the list's banner follows the account
whose mailbox is shown, else the first; Activity shows one card per account. It reads the account's secret (a password, or for accounts that sign in with
Google or Microsoft a refresh token) from the Keychain (service `app.rimu.mail`, account = the
e-mail address) or, for development, from `<data dir>/dev-secrets/<email>`.
It never logs or shows the secret.

### App icon

The icon is the crown of a rimu tree on a green tile. Its source is
`Packaging/Rimu.icon`, an Icon Composer document (open it with Icon Composer,
which comes with Xcode 26 and later): `icon.json` holds the tile's gradient
and the crown's fill for the default, dark and tinted looks, and
`Assets/Crown.svg` the drawing. `package.sh` compiles it with `actool` into
`Contents/Resources/Assets.car` (the layered icon macOS 26 and later draw,
including the clear and tinted appearances) and `Rimu.icns` (what older
systems show); `Info.plist` names them with `CFBundleIconName` and
`CFBundleIconFile`. A `swift run` build has no bundle and so no icon.

The mark inside the app (`RimuMark`, on the welcome screen and in the empty
reading pane; Figma component "Rimu mark") is the same crown without the
tile, filled with the accent colour so it follows the theme. Its outline is
the path of `Crown.svg`; a test keeps the two identical.

### Coming from Kitte or Shide

The app was called Shide (bundle identifier `app.shide.mail`) until
2026-12-03 and Kitte (`app.kitte.mail`) until 2026-12-04. The first launch
as Rimu takes over what the app kept under its former name; each step runs
once, can be repeated safely, and is logged (`log show --predicate
'subsystem == "app.rimu.mail" AND category == "migration"'`). The code is
`LegacyMigration` (its `formerNames` lists both names, newest first),
`LegacySpotlightCleanup` and, shared with the CLI, `rimu_core::legacy`.
Wherever both former names have something, Kitte's is taken: it is what the
app used last.

| What | How |
| --- | --- |
| Data directory | `Application Support/Kitte` (or `Shide`, when there is no `Kitte`) is renamed to `Application Support/Rimu` (one rename, nothing is copied) when Rimu's is absent or empty. If the old and the new one both hold data neither is touched and Rimu's is used. If the rename fails, the old directory is used where it is. While the former app that owns that directory is still running the launch stops with "Kitte is still open. Quit it, then open Rimu again." A directory given with `RIMU_DATA` (or the old `KITTE_DATA` or `SHIDE_DATA`) is used as it is. |
| Database | `store/kitte.db` (or `store/shide.db`) is renamed to `store/rimu.db` together with its `-wal` file when the store opens. |
| Sign-ins | Every Keychain item of service `app.kitte.mail`, then of `app.shide.mail`, is copied to `app.rimu.mail`; the old items stay. macOS may ask once per item whether Rimu may read it. A refused item is skipped; it is looked up in the old services again when that account next needs it. Removing an account deletes its item under all three services, each whatever became of the others. |
| Settings | The defaults of `app.kitte.mail`, then those of `app.shide.mail`, are copied into Rimu's before the first window opens (window positions included). Keys Rimu already has are kept; the old files stay. The `migration.*` notes of the earlier takeover are not copied. |
| Spotlight | Rimu's own index starts empty and is filled in the background. The entries made as Kitte or Shide can only be deleted by a process signed with that name's identifier, so `package.sh` puts one copy of a small tool per former name in the bundle (`Contents/Helpers/rimu-legacy-spotlight-kitte`, `…-shide`), each signed as that name, and the app runs each once. |
| Notifications | Permission belongs to the bundle identifier: macOS asks again. |

Not carried over, because the app never created them: saved window state of
AppKit, WebKit website data, caches and HTTP storage under the old bundle
identifiers.

Still read in their old spellings, written in the new one: draft
`Message-ID`s starting `kitte-draft-` or `shide-draft-`, the
`<!--kitte-quoted-->` / `<!--shide-quoted-->` and `<!--kitte-original-->` /
`<!--shide-original-->` markers in saved drafts and outbox messages, and
`"kitte_theme": 1` / `"shide_theme": 1` in theme files. Messages without a
`Message-ID` keep getting ids of the form `shide-<hash>@synthetic`, because
those ids are stored and thread the mail already there.

### Adding an account

The "Add Account" window follows the Figma "Onboarding" frames: a welcome
screen (Gmail with an app password, Sign in with Outlook, Other IMAP account…), then
one form with the account (name, address, password) beside the servers,
which are filled in from the address until you edit them (see "Finding the
servers" below), and the user name, which follows the address, or is the one
found with the servers, until you edit it (clearing it follows the address
again; Google sign-in always uses the address).
Name starts as the name of the first account that has one, else as the
Mac user's full name (`SuggestedName`), and each of these screens opens with
the cursor in the first empty field: Name, then the address, then the
password (`OnboardingModel.initialFocus`).
`checkLogin` and `addAccount` get the user name; the Keychain item stays
keyed by the address. Fields are one line: pasted line breaks and tabs are
removed as they are set, a pasted password loses whitespace at both ends,
ports keep digits only, and every value is trimmed when it is used.
"Sign in again" and "Edit servers…" start with the servers the account has
(`accountServers`), not with a guess.
"Gmail with an app password" is a form (Figma "Onboarding · Gmail app
password"): name, Gmail address and app password on the left, and on the
right, in place of the servers, a guide: three steps, "Open App passwords"
and "2-Step Verification" (they open Google's pages in the browser), and the
servers the form uses. It always connects to Gmail's servers
(`googleServers`) with the address as the user name. An app password loses
its spaces before it is sent to one of Google's IMAP hosts
(`FormText.appPassword`: "abcd efgh ijkl mnop" and "abcdefghijklmnop" are the
same one); passwords for other hosts keep their inner spaces. When Google
refuses, the message says whether what was typed looked like an app password
(16 letters) or like a normal Google password; the password itself is never
kept.

Finding the servers (`OnboardingModel+FindServers`): in the "Other IMAP
account…" form the guess for the domain (`guessServers`, no lookup) shows
while you type, and a complete address is looked up (`findServers`, up to
five seconds, off the main thread) once it has rested for 0.4 s or the cursor
leaves the field, never on each key. The answer fills in the servers, how
IMAP is encrypted and the user name. It is dropped when the address changed
meanwhile, and never replaces servers or a user name you typed. Another name
at the same domain is looked up again only when the answer had a user name of
its own. What is found may name anybody's servers, so you see them before a
password goes to them: until the answer is in the fields, Connect and
"Continue with Microsoft" are off (Connect with a spinner once nothing else
is missing), unless you typed the servers yourself, and Connect uses exactly
what the fields hold.

A server is one line, "host · port · security" (Figma "Onboarding · Manual
IMAP, STARTTLS" 662:97029; `ServerRow`). The IMAP security, with a small arrow
after it, opens a menu with TLS and STARTTLS (`ImapSecurityMenu`, "security
menu open" 673:96007); the port follows it between 993 and 143
unless it is a port of your own, and typing 993 or 143 chooses the security
that port stands for (`OnboardingModel+ImapSecurity`). SMTP has no choice: 465
is TLS, every other port STARTTLS. "Edit servers…" and "Sign in again" keep
the account's security. `RIMU_SNAPSHOT_ONBOARDING=starttls` photographs the
form and `starttls-menu` its menu; snapshots look nothing up.

When the mail turns out to be Google's (Google Workspace), unedited servers become
Gmail's, the password field is labelled "App password", and a notice with
"How to get one" shows in the checks box's place; the button switches to the
Gmail form, keeping what was typed.

Outlook.com and Microsoft 365 no longer take a password over IMAP: the user
signs in on Microsoft's page in the browser (Figma "27 · Sign in with
Microsoft"). "Sign in with Outlook" opens the Microsoft step ("Onboarding ·
Sign in with Microsoft"): the title "Sign in with Outlook", "You sign in on
Microsoft’s page in your browser. Rimu never sees your password.", Name and
Email, Back and "Continue with Microsoft". Continue opens Microsoft's page
("Finish signing in in your browser…", with Cancel), and the core returns a
refresh token, which the app treats like Google's: it is checked (`checkLogin`
with `.microsoft`), stored in the Keychain item of the address, the account is
added with `auth: .microsoft`, and sync and push pass it as the secret. The
step uses Outlook's servers (`microsoftServers`: `outlook.office365.com:993`,
`smtp-mail.outlook.com:587` with STARTTLS), whatever the address's domain, and
the address as the user name. A sign-in that was cancelled or refused says
"Microsoft sign-in did not complete: it was cancelled, or Microsoft refused
it. Try again.". In a build without a Microsoft client id the welcome screen's
button reads "Outlook, not in this build" and is disabled (`offersOutlook`,
asked as the window opens). The "Other IMAP account…" form then shows "Sign in
with Microsoft isn’t available in this build of Rimu." as its notice, with the
button disabled; "Sign in again" says the same when pressed and opens no page.

The "Other IMAP account…" form offers the same sign-in while its IMAP server
is Microsoft's (`outlook.office365.com`, `outlook.office.com`,
`imap-mail.outlook.com`, or any host under `office365.com` or `outlook.com`;
Figma "Onboarding · Microsoft address, sign-in offered"): the password field
is dimmed and takes no input, a notice takes the checks box's place, "Outlook
and Microsoft 365 sign in on Microsoft’s page, not with a password here.",
and "Continue with Microsoft" takes Connect's place. It needs no password and
runs the same flow with the servers and the user name as the form holds them
(the user name is also what Microsoft's page is pre-filled with); another
server brings the password field and Connect back. An outlook.com,
hotmail.com, live.com or msn.com address gets those servers from the guess, and
a custom domain on Microsoft 365 from the lookup, so the form offers the
sign-in. "Sign in again" for a password account has no such notice and no
such lookup.

"Sign in again" for an account that signs in with Microsoft is the Microsoft
step under the title "Sign in again", with the address fixed and no Back; it
keeps the account's own servers and user name.

Microsoft replaces the refresh token whenever an access token is fetched and
expects the older one to be discarded. The core keeps the newer one in memory
(`rotatedSecret`); the app stores it in the Keychain right after the sign-in
check and after every sync round of an account that signs in with Microsoft
(`SecretRotation`), so the Keychain's token does not age out.

Sign-in with Microsoft needs the client id of an app registration (Microsoft
Entra, "Mobile and desktop applications" platform with the redirect URI
`http://localhost`, accounts in any organisation and personal accounts; it is
a public client, so there is no secret). For development, put
`{"client_id": "…"}` in the data directory as `microsoft-oauth-client.json`;
`package.sh` compiles one in from `Packaging/microsoft-oauth-client.local.json`
(git-ignored) when that file exists. No client id is in this repository.

`RIMU_SNAPSHOT_ONBOARDING=microsoft` shows the form for an outlook.com
address in a snapshot run, `microsoft-sign-in` the Microsoft step,
`microsoft-waiting` and `microsoft-refused` its browser wait and its failure,
`microsoft-fix` "Sign in again" for a sample account that signs in with
Microsoft, and `welcome` the welcome screen.

Browser sign-in with Google is kept for accounts that already use it:
"Sign in again" for such an account asks for nothing but "Continue with
Google", which opens Google's page in the browser ("Finish signing in in
your browser…", with Cancel); the user types the Google password only there.
The core returns a refresh token, which the app treats exactly like a
password: it is checked (`checkLogin` with `.google`), stored in the same
Keychain item, the account is kept with `auth: .google`, and sync and push
pass it as the secret. It is never logged, shown or kept in the model after
the attempt. Cancelling abandons the wait; the blocked call times out in the
background and its result is ignored. "Sign in again" for a password account
on one of Google's IMAP hosts shows the Gmail form.

An account that signs in with Google can switch to an app password without
downloading its mail again: its "Sign in again" screen has "Use an app
password instead" at the bottom left, which opens the Gmail form titled
"Switch to an app password" ("Use Google sign-in instead" goes back). Switch
checks the app password against Gmail's servers, then replaces the refresh
token in the Keychain item, then calls `addAccount` for the same address
with `auth: .password`, which updates the existing account: its id, servers,
mailboxes, sync cursors, mail and search index stay. A refused password
changes nothing; if the account update fails after the Keychain write, the
refresh token is put back. Live updates and sync then restart as after any
fixed sign-in. Google's token is not revoked.

Google sign-in needs a Google OAuth client (desktop app type). For
development, put it in the data directory as `google-oauth-client.json`; the
core reads it from there. Packaging can compile one in. No client secret is
in this repository. Connect runs
`checkLogin` (a refused password and an unreachable server get different
messages), stores the password (or Google refresh token) in the Keychain (adding or updating the
item; if that fails the account is not added), calls `addAccount`, then
syncs while the list shows "Downloading …, newest first" and search already
works; afterwards the reading pane says "Your newest mail is ready" and live
updates start. The password is cleared from the form as soon as an attempt
ends and is never put in a message or log. Google sign-in accounts always use Gmail's servers
(`googleServers`), so Google Workspace addresses on their own domain work too.
When the server later refuses a
saved sign-in (sync or live updates), the status line shows one row of two
lines (a status naming an account is always two lines; the others stay one):
a red alert icon, the account's name (cut at the end when long), under it
"Sign-in expired", and "Fix" at the right, which reopens the Google
step (Google accounts), the Microsoft step (accounts that sign in with
Microsoft) or the password form for that account (its user name
prefilled and editable); success replaces the Keychain item and restarts sync and
live updates.

### Command palette

`⌘K` (or the keycap in the toolbar) opens the palette from the Figma
"Command palette": every command with its keycap, then "Go to" entries for
the smart mailboxes, each account's inbox and folders or labels, then Add Account. Typing filters
by fuzzy match (letters in order; prefixes, word starts and runs rank
higher). Up/Down move, Return runs, Esc or a click outside closes.
Opening a message from Spotlight or a notification closes it too.
Commands that cannot run now are dimmed with the reason. `MailCommand` is
the single source for titles, icons, shortcuts, menus and palette entries.
"Insert Template…" is an entry of the palette alone: it lists the templates
by name and puts the chosen one into the text being written (see Templates).
So is "Mark All as Read", for the shown mailbox (see Mailbox menu).

### Download progress

The core reports progress during a sync (`syncProgress`: account-wide counts
and the mailbox, every 50 messages; the inbox first, each mailbox newest
first, each batch already searchable). For an account's first sync, or a
catch-up with more than 200 messages left at its first report, a banner over
the list shows "Downloading Work, newest first" with "18,204 / 212,880", a
progress bar (sliding until the first report), the mailbox being downloaded
and that search already covers what has arrived; the other accounts waiting
are named ("Personal start next"). Routine syncs only change the status line,
which reads "Syncing · 18,204 / 212,880" while counts are known. The list,
counts and dock badge fill in as batches arrive (at most one refresh per
second, and always one when the sync ends), keeping the selection and scroll
position. Search works throughout and says "Still downloading: results may be
incomplete" until every account is complete. If the network drops part way,
the banner says "Paused · will continue" with the counts kept; the next sync
(every five minutes, `⌘R`, or at once when the live connection comes back)
continues where it stopped. Imported mail never notifies: after a first or
large sync the account's notification mark moves to the latest stored message.

### Search by meaning

Search by meaning is off until the user turns it on, and it needs a model
of 487 MB that is downloaded only then.

- The choice (`GeneralSettings.searchByMeaning`, unset at first): after an
  account is added, while it is unset and the model is not on disk, the Add
  Account window shows one more step, "Search by meaning", with "Turn on"
  (Enter) and "Not now" (Figma 392:45981; `SearchByMeaningStepView`). Closing
  the window without answering leaves it unset, so the step shows again
  after the next account. Settings › General has the checkbox
  (`SearchByMeaningRow`). An install that already has the model from before
  the choice existed is taken as "on" at its next launch.
- "On disk" means the pinned commit with every file matching its hash
  (`searchModelReady`). A model an earlier build downloaded is hashed once
  there, off the main thread (a second or two), and then used; a model of
  another commit counts as not on disk, so with the checkbox on it is
  downloaded again like any other download.
- The download (`AppModel+SearchByMeaning`): once the user agreed, the
  background loop below first fetches the model (`downloadSearchModel`, off
  the main thread, whatever the power conditions), from addresses pinned to
  one commit and checked against known hashes. It continues where it
  stopped after a quit or a dropped connection. Meanwhile Activity shows a
  "Downloading search model" card ("198 MB of 487 MB") and the checkbox's
  caption reads "Downloading model · 198 MB of 487 MB". When it is done the
  core is switched on (`setSearchByMeaning`) and Activity logs "Downloaded
  the search model" · "487 MB".
- A failed download shows "Couldn't download the model" with "Retry" under
  the switch and logs "Couldn't download the search model" with the reason;
  it is tried again after ten minutes, or at once with Retry.
- Switching it off stops a running download (what it fetched is kept),
  stops indexing, and searches match by words only. The model and the
  vectors already made stay on disk, so switching it on again costs nothing.
- `RIMU_SNAPSHOT_ONBOARDING=search-by-meaning` photographs the step;
  `RIMU_SNAPSHOT_SEARCH_MODEL=off` (or `downloading`, `failed`, `on`, with
  `RIMU_SNAPSHOT_SETTINGS=general`) the row in that state, in memory only;
  `RIMU_SNAPSHOT_ACTIVITY_SAMPLE=search-model` the Activity card and rows.

With search by meaning on, the app indexes mail for "Similar in meaning" by
itself, in the background: the embedding model (multilingual-e5-small,
local) reads each message's subject and about the first 700 characters,
newest mail first. Nothing has to be started and nothing leaves the Mac.

- The work is paced by `AppModel+MeaningIndex`: `embedStep` (16 messages,
  under a second) is called again and again on a utility-priority thread,
  and the model runs on that thread on one core. On an M1 Max that is about
  20 messages a second, so a mailbox of 235,000 messages takes a bit over
  three hours of one core.
- It waits while the Mac is on battery, in Low Power Mode, or hot
  (`SystemPowerConditions`), and checks again every 30 seconds.
- Each step is saved, so quitting loses nothing and the next launch
  continues. When the backlog is done the app looks for new mail to index
  once a minute.
- Searches go first: a step stops after the message it is on when a search
  starts, and results found so far are used right away, so "Similar in
  meaning" fills in as the index grows.
- The model is loaded only when it is needed: by the first step that has
  work, or by a search once the mailbox has vectors. A mailbox without
  vectors is searched by words only, without loading the model.
- Activity shows a "Preparing search by meaning" card under RUNNING ("12,480 indexed ·
  222,624 remaining", or "Paused on battery · 222,624 remaining"), logs
  "Search by meaning is ready" · "235,104 messages" when a pass of 100 messages or more
  is done, and "Couldn't prepare search by meaning" with the reason when a step fails
  (it is tried again after ten minutes).

### Text in scans

Pictures and PDFs without text of their own are found by the words on their
pages. The Mac's text recognition (Vision) reads them in the background;
nothing leaves the Mac. The core chooses the files and stores the text, see
"Text in scans" in [docs/architecture.md](../../docs/architecture.md).

- `AppModel+Scans` asks for one file at a time on a utility-priority thread,
  newest mail first, and looks for new ones once a minute. It waits on
  battery, in Low Power Mode and while the Mac is hot, like search by meaning.
- `SystemTextRecognizer` reads page after page in any language the system
  knows. `ScanPages` opens the file scaled down: at most 3,500 pixels on the
  longer side, PDF pages at up to 300 dots per inch.
- Quitting breaks the page under way off and waits up to two seconds for the
  file to be put back in the queue. The first recognition on a Mac can take a
  minute to load, so it is loaded before a file is taken.
- There is no switch and no progress for it; failures are in the system log
  (subsystem `app.rimu.mail`, category `scans`).

### Reading font and simplified emails

The font and text size of Settings › Reading reach a message as a
`<style id="rimu-reading">` that `MessageWebView` inserts before the
document's `</head>`, after the colours (`ReadingStyle.style`: `--rimu-font`
and `--rimu-font-size`, which the core's base stylesheet reads; nothing is
inserted for System at 15). `ReadingSettings` applies its values to
`ActiveReadingStyle.shared`, which every message web view reads, so a
change reloads the bodies on screen; pooled web views need nothing more,
the style being part of the document. The font applies to plain text,
Markdown, simplified mail and HTML mail that sets no font of its own; `pre`
and `code` stay monospaced. "New York" is the system serif (`ui-serif`).
The compose preview and the Outbox use the same style.

HTML mail can be shown simplified: the sender's text, links, lists,
pictures and tables of figures in the reader's font and the app's colours,
without the sender's layout (the core's `MessageLayout.simplified`, see
`docs/architecture.md`, "Simplified layout and the reader's font"). An
expanded HTML message has a "Simplify" button left of Reply
(`icon/reader`; Figma "Reading view · email as sent" 467:54819 and "email
simplified" 467:55315, dark 467:55809): pressed, the message is rendered
again simplified and the button is in its Active state with the title "Show
Original". The button switches that message only, whatever "Simplify
emails" says, in every view of the message, while the app runs
(`SimplifiedChoices`, modelled on `OriginalChoices`); the setting is the
default for every message without a choice of its own. Plain-text mail has
no button (`RenderedBody.isHtml`), and a simplified message has no "Show
Original" contrast button: it is in the app's colours and is never darkened
or put on the paper card. `ExpandedMessageView` asks `ReaderModel
.renderAgain` whenever the loaded document is not the one the choice asks
for, keeping the old body on screen until the new one is there. Search
marks, folded quotes, translation, the remote content note and tracker
counts are the same in both layouts.

Print follows the screen: a message shown simplified prints simplified, and
the page uses the reading font (not its size: sizes on paper are the
print's own).

`RIMU_SNAPSHOT_SIMPLIFY=1` photographs the open messages simplified and
`RIMU_SNAPSHOT_READING_STYLE=Georgia:18` draws mail in that font and size
(in memory only); `RIMU_SNAPSHOT_READING_MENU=font` (or `size`) opens a
Reading pane menu.

### Translation

An expanded message in a language the user does not read shows the
translation note (Figma "Translation note", `TranslationBar`) between its
From row and its body: the language, then "Translate" or, while the
language's model is not on this Mac, "Download and translate · 25 MB", then
"Always translate Russian" and "Never translate Russian", which adds the
language to the ones the user reads. During a download it says "Downloading Russian · 12 of 31 MB" with
"Cancel", then "Translating", then "Translated from Russian" with "Show
original"; a failed download says "Couldn't download Russian" with "Try
again". A translated message also shows its subject translated in the
thread header.

"Always translate Russian" (also beside "Show original" on a message
translated by hand) translates the message, downloading the model first
when it is missing, and from then on mail in that language opens translated
(`TranslationSettings.alwaysLanguages`, `ReaderModel.alwaysTranslated`); its
note then has only "Show original", which holds for that message. Mail whose
model is not on this Mac is never downloaded for by itself: its note offers
"Download and translate" as before. A language is either read or always
translated, never both.

A message that also has the remote content note shows both on one line
(not a message from an always-allowed sender, whose remote content is a
button in the sender row: its translation note keeps its own line)
(`RemoteContentBar` with a `TranslationSegment`): after the remote content
links come a divider, the globe, the state's summary where it has one, its
one link ("Translate", "Download and translate · 25 MB", "Show original",
"Cancel", "Try again") and a chevron whose menu (`TranslationMenu`,
`ReaderModel.translationMenu`) holds "Always translate Russian" and "Never
translate Russian". A line too narrow shows the trackers link as its count
alone ("3 trackers"), then drops the translation summary.
`RIMU_SNAPSHOT_TRANSLATION=menu` photographs the open menu. Loading remote content or opening quoted messages keeps the
translation. Nothing is stored: after a restart the message is shown as
written again.

Settings › Translation (`TranslationPane`) has "Translate to" (a field
label over its pop-up at the left edge, like the fields of Accounts; its
menu hangs under the button and scrolls after eight rows), "LANGUAGES I
READ" (with "Add language", whose menu scrolls), "ALWAYS TRANSLATE" (the
same kind of list) and "DOWNLOADED" with each
language's size and "Remove"; that section is not shown while nothing is
downloaded. The models live in `<data>/translation`.

The note needs the engine, which `build-core.sh` builds in (see Build and
run); a core built without it shows no note. `RIMU_SNAPSHOT_TRANSLATION` and
`RIMU_SNAPSHOT_GENERAL_MENU=add-language` (or `add-always-language`) photograph the states
(`DevSnapshot`).

### Activity

Window › Show Activity (`⌥⌘0`, from any window; it comes to the front when
already open), the palette's "Show Activity", or a click on the sync status
line at the bottom of the sidebar (its "Fix" link keeps its own action) opens
the Activity window: what mailbox work is running, what finished and what
failed. Filters: All, Running (only the RUNNING section) and Errors (only
errors, with their count on the segment), and one account or all. RUNNING
lists downloads in flight ("Downloading messages", "18,204 downloaded ·
194,676 remaining") and, while the window is open during a sync, indexing of
the account being synced (sampled from the store every three seconds). The
log, newest first under one header per day, records what the app observes:
each account's sync call that changed something ("Synced" · "2 new ·
0.4 s", "Sent 1 message", "Indexed 1,000 messages", "Couldn't send 2
messages", or "Couldn't send" with the server's error when the waiting mail
could not be handed to the outgoing server at all, in which case the rest of
the round still runs; a round that changed nothing logs nothing), a sent
message whose stored file cannot be read for its copy in Sent ("Couldn't save 1
sent message to Sent", once for each message and not every round,
`AppModel.sentCopiesUnreadable`; the copy is made when the file is back), a
folder in which a move left a second copy of a message ("Left a copy in
Archive", `SyncSummary.copiesLeft`),
an Undo that was accepted and had to be given up later ("Couldn't move 1
message back to Inbox", "Couldn't remove label Travel from 1 message",
"Couldn't add label Invoices back to 2 messages"; `lostUndos` of `SyncSummary`
and `DeliverySummary`, one row for the messages with the same source and target),
failures ("Couldn't
reach imap.example.com" for an unreachable server, named by the account's
configured host from `accountServers`, looked up once per account; else the
status line's words), new inbox mail from live updates, a dropped live
connection or refused sign-in, archive and move to Trash with the time the
call took, "Signed in" after onboarding's sign-in check, and tracker list
updates ("Updated the tracker list" · "1,204 trackers · 0.4 s", or "Couldn't
update the tracker list" with the reason as details; no account). The app
asks the core to check the list at launch and then daily while the
`privacy.updatesTrackerList` preference is on (the default; Settings ›
Remote content). The
core checks at most once a day and does nothing until a list URL is
configured, so an unchanged list or an unconfigured build logs nothing. An error row's
"Details" shows the account and host, then the raw server message, with "Fix" for a
refused sign-in and "Copy details". For a lost Undo they show the account and,
after a move, the folder the messages are still in, then the first five subjects
and "+N more". Such an Undo also shows the error toast in the main window, once
no undo bar is in its place (`AppModel.tellLostUndos`); its "Details" opens this
window under Errors with the row's details open. "Copy log" copies what is shown as plain
text and "Export log…" saves the same text as a file: both follow the account
and segment filters, and both hold every shown error's details, open or not. A
file that cannot be written is reported in the main window. The footer shows the
store's message count and size. The line is there as soon as the window
opens: the last measured figures are remembered in
`<data dir>/storage-stats.json` (`StorageStatsMemory`) and shown at launch,
and the window reads the current message count (`messageCounts`) first.
The size (`storageStats`) is measured in the background at launch, when the
window opens and after each sync round, never twice at once; during a round
the samples read only `messageCounts`, because measuring the size walks
every file of the store. With nothing remembered yet (the first launch) the
footer shows the count alone, "237,276 messages", until the size is measured. The log is kept as JSON Lines in
`<data dir>/activity.log` for seven days; the app writes no
message bodies, correspondents' addresses, passwords or tokens into
it, but a lost Undo keeps the subjects of its messages, and an error the server's
message word for word, which can name an
address or a host: read the text before sharing it. "Copy for a bug report…"
in the footer makes a text without them: it shows at most 100 lines of what
the window shows, running work first and then the newest entries, with accounts as "Account 1" and only phrases the app knows
(`ActivityReport`), and copies exactly that after a click on Copy. A new kind of
log entry must be added to its list of phrases, else it reads "Other event". `RIMU_SNAPSHOT_ACTIVITY=1` opens the window
in a snapshot run; `RIMU_SNAPSHOT_ACTIVITY_SAMPLE=all` (or `errors`,
`running`, `idle`, `empty`, `report`) first fills the log, in memory only, with the
Figma frame's example rows; `trackers` (or `tracker-details`, with the
failure's details open) shows the two tracker list rows of Figma 201:24178;
`undo-failed` shows three lost Undos and the toast in the main window.
Rows that belong to no account (the tracker list, indexing meaning, the
search model) have no dot slot: the text follows the status icon. RUNNING also shows
"Preparing search by meaning" while mail waits to be indexed for search by meaning
(see [Search by meaning](#search-by-meaning)); the sample `meaning` (or
`meaning-paused`) shows its card and log rows.

### Notifications and the dock

The dock shows the unread count of All inboxes (hidden at zero, "999+" above
999), updated whenever the sidebar counts are read: after list refreshes,
actions, syncs and live events. When the core reports new mail for an
account (a live update, or an ordinary sync round with new messages), the app
reads that inbox newest first and posts one notification per
new unread message (sender as title, subject as subtitle, the preview as
body, grouped by conversation), at most three per event plus a summary
("5 new messages in Work"). It never notifies mail sent from the account's
own address, mail already read, the conversation open while the app is in
front, a message already notified (the mark below, so mail reported by both
a live update and a sync round notifies once), or mail dated more than 24
hours ago (a long download stores old mail after the mark; the mark still
moves over it). Each account has a mark in
`UserDefaults`: the highest message id considered. Ids follow storage order,
so the app asks the core for that account's inbox messages stored after the
mark (`inboxMessagesAfter`), notifies them and moves the mark forward (to
`latestMessageId()` when none came); it never moves back. After a first or
large sync, and when notifications are turned on for an account without a
mark, the mark becomes `latestMessageId()`, so an import never notifies and a
restart repeats nothing. Clicking a notification brings the app
forward, shows All inboxes and opens the conversation; "Archive" and "Mark as
Read" act on the conversation in its inbox without opening a window.
Permission is asked at launch when an account notifies, and right after the
first account is added (only the system prompt); the answer is kept for the
run, a refusal is quiet (the badge still works) and the Notifications pane
says so. Live updates start at launch and when an account is added or its
sign-in fixed, without waiting for a sync round to succeed, since a large
first download can take hours; they are started again after each round if
they stopped.

### Settings

Settings (`⌘,`, a 900x620 window after the Figma "Settings" frames) has a
sidebar of panes: General, Accounts (selected first), Rules, Templates
(see Templates), Shortcuts, Appearance, Reading, Notifications, Remote
content and Translation.

Consecutive setting rows of a pane sit in a `SettingsRows` group, 4 apart
(8 in the Reading form, 14 for the 26 pt Notifications rows); the pane's
other parts (title, dividers, headers) stay 20 apart.

An on/off setting is a checkbox (`RimuCheckbox`, the Figma section "40 ·
Checkboxes instead of switches"): a 16 pt box, radius 4, filled with
`accent/default` and marked in `toggle/knob-on` when on, a 1.5 pt
`border/control` outline when off, its title after it. The box and the
title are one control: a click on either changes the value, Space does
while it has the keyboard, and assistive apps see a checkbox with its
value. Only a rule's row in the Rules list keeps a switch (`RimuToggle`).
Each pane has one control edge. General and Reading are forms (`FormRow`):
the label in a 150 pt column, right-aligned with a colon, 12 before the
control, so pop-ups, checkboxes and buttons all start on one line; a
checkbox gets a short group label ("Compose:", "Search:", "Updates:",
"Layout:") and a row that continues its group has none. In Appearance,
Notifications, Remote content and the rule editor the checkbox sits at the
pane's left edge, 10 before its title, with the caption under the title.
The label column and the box grow with the text size.

- General (Figma "Settings · General, form with one control edge"; form
  rows 36 high, 4 apart), in this order: "Default mail app:" (see mailto
  links), "New mail from:", "Undo send:", "Show quoted messages:",
  "Compose:" with "Warn about missing attachments" and under it "Reduce
  file size of new images", "Search:" with "Show
  mail in Spotlight" and under it "Search by meaning", "Backup:" (see
  Backup and recovery), "Updates:" with
  "Update automatically" and under it the version and "Check for Updates"
  (see Updates). "New mail from", a pop-up of the accounts in sidebar order
  (icon and name; the `general.newMailAccount` preference, the first account
  until one is chosen and again when the chosen one is removed; shown only
  with two or more accounts): the account `c` writes from in a view that
  spans accounts (All inboxes, the other smart mailboxes, search), while in
  one account's mailbox or mail tab that account still wins. "Undo send", a
  pop-up of Off, 5, 10, 20 and 30 seconds (`general.undoSendSeconds`, 5 by
  default): how long a sent message waits in the outbox and can be taken
  back; it applies to the next send, a message already waiting keeps its
  own delay. "Warn about missing attachments", a checkbox (on by default,
  `general.warnsAboutMissingAttachments`; see Missing attachment warning).
  "Reduce file size of new images", a checkbox (off by default,
  `general.reducesNewImages`; Figma "Settings · General, reduce new
  images"): every image newly added to a draft starts with "Reduce file
  size" on (see Compose); images already in drafts keep their choice.
  "Show quoted messages", a pop-up of None, 1 level, 2 levels and
  All (Figma 447:52134; `general.shownQuotes`, None by default): how many
  of the earlier messages quoted inside a mail are shown when it is opened
  (see Quoted messages); it applies to the next message opened. "Show mail
  in Spotlight" (on by default, the
  `general.showsMailInSpotlight` preference; see Spotlight). A pop-up
  button (30 high, radius 6, bg/surface, border/control, bg/selected while
  open) opens its menu 3 under the button, left edges aligned (Figma
  243:32560, 243:32604: 180 wide, rows 28 high, a check on the current
  value): arrows
  move, Return or a click chooses, Esc, a click outside or on the button
  closes (`PopUpMenuHost`, shared with Accounts).
  `RIMU_SNAPSHOT_GENERAL_MENU=account` (or `undo`, `quoted`) opens one in a
  snapshot run.
- Accounts: one row per account (name, "<email> · Gmail · Google sign-in" /
  "· Outlook · Microsoft sign-in" / "· Gmail · app password" /
  "· IMAP · app password", and its sync status:
  "Sign-in expired" or "Sync failed" in red, else "Syncing…", "Offline",
  "Synced just now", "Synced N min ago", "Synced N h ago", "Synced
  yesterday", "Synced Nov 27", or "Not synced yet" before its first sync in
  this run), then Add account (the onboarding window). Without accounts the
  pane shows "No accounts" and Add account. The selected account's Label
  and Name each save on Return or when the field loses focus, its Signature
  0.8 s after the last edit (`setAccountLabel`, `updateAccount`). The Label
  is what the app calls the account in the sidebar, lists, pickers,
  notifications and Activity; the Name goes only into the From header of
  sent mail. An empty Label field shows, as its grey placeholder, what the
  app uses instead: the Name, else the address (`AccountText.name`,
  Figma 444:50913 and 444:51047). A failed save shows "Couldn't save the
  label" (or "… the name", "… the signature") with Retry, keeping the typed
  text. Under the signature (Figma 356:43451,
  356:43685, 356:43808, and "Settings · Accounts, signature options with
  checkboxes"; `SignatureOptionRows`) are its options, labelled above like
  the pane's fields: "Add signature to" over the checkboxes "New mail",
  "Replies" and "Forwards" on one line (all on at first), then "In replies
  and forwards" over a pop-up of "After my text" (the default) and "At the
  very end"; that field is hidden while neither replies nor forwards are
  signed. Each change is stored at
  once (`setSignatureOptions`) and applies to drafts started afterwards; a
  failed change keeps the old choice and shows "Couldn't save the signature"
  with Retry. `RIMU_SNAPSHOT_GENERAL_MENU=signature` opens the pop-up and
  `RIMU_SNAPSHOT_SETTINGS_SCROLL=bottom` scrolls the pane to these rows in a
  snapshot run. The address is read-only, as plain text. "Sign in
  again" opens the sign-in fix. "Edit servers…" (Figma "Edit servers";
  accounts with a password that are not Gmail) opens the same form on the
  account's servers and user name (`OnboardingModel+EditServers`): an empty
  password field keeps the saved password, shown as dots, and Save checks
  the login on the new servers before anything changes. Nothing is looked up.
  `RIMU_SNAPSHOT_ONBOARDING=edit-servers` photographs it. "Remove account…" asks "Remove <Account>?" over the window
  (Esc or Cancel keep it; Return does nothing). With open drafts of the
  account (compose windows, quick replies) it names them, "1 open draft:
  “Q1 roadmap review”." (Figma 680:98360): Remove deletes them with the
  account, "Keep Draft in <Account>" (the default account for new mail, else
  the first other one; not there without another account) makes them drafts
  of that account, with its address and signature. A draft never changes
  accounts without that answer: one the dialog did not name makes it ask
  again (`confirmRemoval`); one it named counts until it is discarded or
  sent, whatever becomes of its window (`NamedDrafts`): it is kept in its
  last version, or in the account chosen in it meanwhile. Sending it is
  newer than the answer: with Remove and with Keep it comes back like any
  message sent meanwhile. One opened or
  written while the removal runs stays with "Choose an account" in From; if
  it was closed by then, its window opens again. So does the window of a
  draft that could not be saved in the account chosen for it, with that
  account and the error. Whatever saves, closes, sends, opens or takes back
  a draft or a waiting message is noted before its first wait
  (`ComposeModel.beginWork`, `WorkUnderWay`), and the removal waits for it
  once the core has deleted the account. A message that was waiting in the
  Outbox, or was sent or scheduled meanwhile, comes back the same way, as a
  draft with "Choose an account" (`takeIn`), and so does one that Cancel took
  out of the Outbox and no list shows yet (`takenBack`); an invite answer does as the
  plain mail that Cancel in the Outbox makes of it. One the server may have
  already does not come back: Activity shows "Couldn't send 1 message" with
  its subject. The core keeps every draft with "Choose an account" from the
  step that deletes the account (`ComposeModel.keptID`), and what is typed
  in it since, until it is saved in an account, sent, thrown away, or emptied
  (`ComposeDraft.holdsNothing`) and closed or left by quitting: when the app
  ends before that, by a crash too, the next start opens its window again
  (`openLeftDrafts`), so quitting does not ask about it. Its window goes by
  whether the core has the text ("Saved 09:51", or why not) and closes when it
  has; that a send needs an account is said when the user sends. A save that
  fails in an account chosen for it is an error as for any draft. Cancel
  counts until the core starts deleting. Remove first lets nothing
  new start for the account (a sync round, a delivery pass, a send, live
  updates) and drops what its running work still reports (no failure,
  Activity entry or notification), then deletes the account's local mail in
  the core (`removeAccount`, which stops the account's running sync,
  delivery and live connection and waits for them first, so removing may
  take a moment; the server is untouched), its Keychain item and
  preferences, and closes its mail tabs. Its saved drafts that are not open
  go with it. If that fails, "Couldn't remove
  <Account>" with Retry shows on top and the account works as before; Retry
  asks again when there are drafts, or were when it was asked first. Asked
  again meanwhile, Remove waits for the removal under way; quitting waits
  for it within the quit's time limit. A Keychain item that cannot be
  deleted is an error in the Activity log, with its service name and the
  Keychain's reason; the address is remembered (`LeftSecrets`, noted before
  the account is removed, in case the app ends in between) and the
  deletion tried again, silently, at every launch until it works or the
  address is added again, spelled the same (each capitalization is an item
  of its own in the Keychain). A sign-in with the same address waits until the
  removal is over, and a removal until such a sign-in is stored.
  When adding an account fails after its secret was stored, the Keychain
  gets back what it had for the address. An item that is there but cannot be
  read (`SecretStore.replace`) is never written over: the attempt fails with
  the Keychain's reason. A secret still to be deleted is
  deleted or stays noted.
  Removing the last account closes Settings and opens onboarding.
- Shortcuts: the Preset control (Gmail, Apple Mail, Outlook; Gmail is the
  default, the choice is kept as `shortcuts.preset` and applies at once),
  then the chosen preset's key table, built from the app's real bindings
  (`ShortcutTable`, checked by a test against `KeyboardMap`, `Keymap`, the
  list's arrow keys, Right/Left, Arrow Down from search, the tab keys, the
  menu shortcuts and the compose keys). See "Shortcut presets".
  `RIMU_SNAPSHOT_KEYMAP=appleMail` (or `outlook`, `gmail`) switches the
  preset for a snapshot run; every snapshot run also writes the menu bar's
  key equivalents to `5-menu-keys.txt`.
- Appearance: Mode (System, Light, Dark; applies at once and at launch,
  unless `RIMU_SNAPSHOT_APPEARANCE` forces one), then "Text size" (Small,
  Default, Large, Larger in the Mode control's look, Default at first; the
  `appearance.textSize` preference; caption "Lists, menus and headers.
  Email text has its own size in Reading."; VoiceOver reads it as
  "Text size" with the chosen size). It applies at once to every window
  (main, message windows, compose and Zen, Settings, onboarding, Activity):
  `TextScale` holds the size as `ActiveTheme` holds the colours, every
  `Typography` font is made at the designed size times the factor (Small
  0.92, Default 1, Large 1.15, Larger 1.30), rounded to half a point, and
  the fixed lengths that hold text (line heights, row, bar, field and menu
  heights, menu and popover widths, keycaps, the icons beside text) go
  through `Metrics.scaled`, so rows and controls grow with their text; in
  the message list the whole row scales (padding, gaps, radius, unread
  mark, avatar, icons), as in the Figma frame. The layout calculators
  (`RowMenu`, `TabsMenuLayout`, `TabBarLayout`, `LaterPicker.size`,
  `QuickReplyLayout`, `MessageRowView.minimumHeight`) take the factor as an
  argument. Default draws exactly as before. Not scaled: email bodies (the
  web view, plain text and Markdown mail alike, and the compose preview),
  hairlines and row outlines, window sizes, the Settings and onboarding
  column widths, and the theme cards. Small takes 13 pt text to 12 and
  keeps 11 pt captions at 10; Larger takes 13 pt to 17.
  `RIMU_SNAPSHOT_TEXT_SIZE=small` (or `default`, `large`, `larger`) sets it
  for a snapshot run, in memory. Then Theme (see Themes),
  "Show snippets in the list"
  (off: rows without the snippet line) and "Group by day" (off: no day
  headers), "Sender avatars" and "Company logos" (both on by default, the
  second disabled while the first is off; see Sender avatars) and
  "Darken light emails" (on by default; off, HTML mail made for a white page
  is shown on the light paper card in a dark colour set; see Reading).
- Reading (Figma "Settings · Reading, form with one control edge",
  `ReadingPane`, `ReadingSettings`), a form like General: "Email font:",
  "Email text size:" and "Layout:" with the checkbox "Simplify emails". "Email font" ("For emails that don't choose their own
  font": System, then New York and the Mac's installed font families in a
  scrolling menu of eight rows), "Email text size" (13 to 20, 15 by default) and
  "Simplify emails" (off by default; "Show every email in your font and
  colors, without the sender's layout"). All three apply at once to the
  messages on screen. See [Reading font and simplified
  emails](#reading-font-and-simplified-emails).
- Rules (Figma "21 · Rules"; see [Rules](#rules) below): the mail rules of
  every account in one list, and the rule editor.
- Notifications: "Message previews" (off: "New message from <sender>"
  only), "Unread count in the dock", and on/off per account (checkbox, icon,
  name): the only place for these settings. When macOS does not allow Rimu's notifications, a
  banner says so with "Open" (System Settings).
- Remote content: "Images are blocked by default. Known trackers stay
  blocked.", then the tracker list. While the core has no address to update it
  from (`TRACKER_LIST_URL` in `rimu-trackers`; the list's facts tell,
  `TrackerListInfo.hasAddress`) that is "Tracker list" with "Built in · <the list's
  date>" and no checkbox. With an address it is "Update the tracker list automatically" (on by default, the
  `privacy.updatesTrackerList` preference) with the caption "Updated
  <date>" (the list's `updatedAt`, read with `trackerListInfo` when the pane
  opens and after each check, in the Accounts pane's sync wording: "just
  now", "5 min ago", "3 h ago", "yesterday", "Nov 30"); after a failed check
  "Couldn't update · last updated <date>" in status/danger until the next
  success, and with the checkbox off always "Updated <date>". Then the senders whose remote content always loads (`remoteSenders`), A to Z by
  the whole address ignoring case, each with "Remove", or "No senders".
  With more than 8 senders a "Filter senders" field sits over the list (the
  main search field's look, `SearchFieldChrome`, without a keycap until
  focused): it filters as you type by a case-insensitive substring of the
  address, shows "No matches" when nothing matches, and stays while it has
  text even if removals drop the list to 8 or fewer. Esc clears the text, a
  second Esc leaves the field; the text is forgotten when the pane closes
  (rules in `SenderFilter`). Remove applies at once
  (`setRemoteSender(…, always: false)`), renders that sender's open messages
  again and offers undo in the Settings window ("Removed <address>", Undo,
  `z` or `⌘Z`), which sets the rule again. If a removal fails, "Couldn't
  remove <address>" (Nothing was changed., Retry) shows under the title.

All preferences are kept in `UserDefaults`. `RIMU_SNAPSHOT_SETTINGS=<pane>`
opens Settings on a pane during a snapshot run; with
`RIMU_SNAPSHOT_REMOVE_DIALOG=1` it also opens the Remove dialog for the
first account, with `draft` as with a draft of it open (nothing is removed). `RIMU_SNAPSHOT_ALWAYS_SENDER=<address>`
stores an always-load rule in the data directory first (use a copy).
`RIMU_SNAPSHOT_SENDERS=many` (or `filtering`, `no-matches`, `short`) shows
the Figma sample senders and filter text in Remote content, in memory only
(with `RIMU_SNAPSHOT_SETTINGS="remote content"`).
`RIMU_SNAPSHOT_TRACKER_LIST=failed` marks the tracker list's last check
failed, in memory, to photograph the danger caption.

### Rules

Settings › Rules (Figma 366:44072; without rules 366:44248) reads "Run on
new mail in the Inbox while Rimu is open." over one bordered list of every
account's rules, by account in sidebar order and then in the order they run
(`rules(accountId: nil)`, read when the pane opens). A row shows the
account's icon, the rule's name (text/secondary while the rule is off), a
one-line summary and a toggle; under the pointer it also shows "Edit" and
"Remove". The last row is "Add rule". There is no reordering.

- The summary (`RuleSummary`) is the conditions, " · ", the actions: "From
  github.com · Label GitHub, skip Inbox". A condition reads "<Field> <text>"
  for contains and is, "<Field> not <text>" for doesn't contain, "Has
  attachment" or "No attachment"; they join with ", " when all must match
  and " or " when any does, where neighbours on the same field with the
  same positive test share the field ("Subject receipt or invoice"). Actions
  join with ", ", the first capitalised: "Label <name>", "skip Inbox", "move
  to <name>", "mark as read", "star", "move to Trash", "mark as spam",
  "don't notify". Labels and folders are named as in the Move picker
  ("Clients / Acme").
- The toggle switches the rule at once (`setRuleEnabled`). "Remove" deletes
  it at once and offers undo in the Settings window ("Removed <name>", Undo,
  `z` or `⌘Z`); undo saves the rule again with the same content and puts it
  back at its place (`createRule`, then `reorderRules`).
- "Add rule", "Edit" and a double-click on a row open the rule editor
  (Figma 367:44177, "Edit rule" 370:45151), a 520 pt dialog over the window:
  Name, Account (the accounts as in General's "New mail from"), IF with
  "All match" / "Any matches" and one row per condition (field, test, text,
  remove), "Add condition", THEN with one row per action (action, its label
  or folder, remove), "Add action", "Apply to mail already in the Inbox",
  Cancel and Save. A new rule starts with no name, the "New mail from"
  account (else the first), "All match", the condition "From contains" and
  the action "Mark as read". Fields: From, To or Cc, Subject, Body,
  Attachment name, Has attachment; tests: contains, doesn't contain, and
  "is" for From and To or Cc; yes and no for Has attachment (no text field
  then). Actions for a Gmail account (`usesLabels`): Add label, Skip Inbox,
  Mark as read, Star, Move to Trash, Mark as spam, Don't notify; for other
  accounts Move to folder takes the place of Add label (Skip Inbox moves
  the mail to the account's Archive folder there). The label or
  folder pop-up lists the account's labels or folders in tree order with a
  tag or folder icon and scrolls after 12 rows. Changing the account clears
  the labels and folders chosen in the old one, and "Add label" becomes
  "Move to folder" (or back) when the kind of account changes. The only
  condition and the only action have no remove button. Menus hang 4 under
  their button (over it when there is no room below), follow the arrows and
  Return, and close on Esc or a click outside. When the dialog is taller
  than the window, its IF and THEN sections scroll.
- Save is disabled until the name is not blank, every text condition has
  text and every label or folder action has a value. Return saves when
  enabled; Esc and Cancel close without saving. An edited rule keeps its
  switch and its place; one moved to another account is saved as a new rule
  of that account (after its other rules) and the old one is deleted. If
  saving fails the editor stays open and the error toast "Couldn't save the
  rule" (Retry) shows in the Settings window.
- "Apply to mail already in the Inbox" is off whenever the editor opens.
  Under it "<N> conversations" ("1 conversation") is what the conditions
  match in the account's Inbox now (`countMatchingInInbox`, off the main
  thread, 300 ms after the account, the mode or a condition last changed;
  hidden while a condition is incomplete or the count is not known; the last
  count stays while a new one is on its way). With the switch on, Save
  stores the rule and then runs it on the Inbox in the background
  (`applyRuleToInbox`), refreshes the lists, logs the result and delivers
  what it queued.
- Activity (Figma 370:45428): each rule that changed mail logs "Ran rule
  <name>" · "3 messages" for its account, after a sync round
  (`SyncSummary.rules`), after a live update (`CoreEvent.rulesRan`) and
  after "apply to Inbox"; a rule skipped because its label or folder is
  missing logs the error "Couldn't run rule <name>" with "Label <name> not
  found" or "Folder <name> not found" on the right ("Label not found" when
  it was deleted and the name is gone). After a live update or "apply to
  Inbox" in which a rule acted, the app runs a delivery pass for the account
  at once, since those only queue the rules' actions; a sync round sends
  them itself.
- The command palette, the row menu and the shortcuts have nothing for
  rules.

For snapshot runs with `RIMU_SNAPSHOT_SETTINGS=rules` (all in memory; the
stored rules are only read): `RIMU_SNAPSHOT_RULE_HOVER=<n>` shows row n
with its links; `RIMU_SNAPSHOT_RULE_EDITOR=new` opens the editor on a new
rule, `sample` and `folder` fill it like the Figma frames 367:44177 and
370:44963, `edit` or `edit:<n>` opens a stored rule;
`RIMU_SNAPSHOT_RULE_COUNT=<n>` shows a count without counting;
`RIMU_SNAPSHOT_RULE_MENU=<menu>[:<row>[:<highlighted>]]` opens the
`account`, `mode`, `field`, `test`, `action` or `mailbox` menu;
`RIMU_SNAPSHOT_RULE_TOAST=removed` (or `failed`) shows the undo or the
error toast (see `RulesSnapshotSample`).

`UNUserNotificationCenter` traps in a process without a bundle identifier,
so under `swift run` notifications are off (a no-op poster); the dock badge
works either way. The packaged app (bundle id `app.rimu.mail`) gets the
system notifications.

### Spam and blocked senders

"Move to Spam" (Figma "30 · Spam and blocked senders"; `SpamAction`,
`AppModel+Spam`) moves the conversation to its account's Spam folder, as
Archive and Move to Trash move it, and offers undo with "Moved to Spam"
("Moved 3 conversations to Spam" for several). It only moves the mail:
nothing is reported to anyone. It is in the Message menu after Move to
Trash, in the reading pane's toolbar after the Trash button (the sidebar's
Spam icon), in the right-click menus and the command palette, on `!` with
the Gmail keys and `Shift+Cmd+J` with the Apple Mail and Outlook keys. In a
Spam folder the same command, key and button read "Not Spam", move the
conversation to the Inbox and say "Moved to Inbox". An account with no Spam
folder has the command disabled ("This account has no Spam folder"), and so
has a selection that mixes Spam with other mail or spans an account
without the folder. The Spam folder is the one the server marks as Junk,
else a folder named Spam, Junk, Junk Email, Junk E-mail or Bulk Mail (also
as the last part of a path, in any case).

"Block Sender" in a conversation's right-click menu (`AppModel+BlockedSenders`,
`BlockedSendersModel`) blocks the address of the row's sender for every
account: new Inbox mail from it goes to Spam when Rimu receives it, without
a notification, before the rules run. Mail already here stays where it is,
and an account with no Spam folder keeps the mail in the Inbox, still
without a notification. The undo bar reads "Blocked <address>"; the line
reads "Unblock Sender" for a blocked sender ("Unblocked <address>").
Settings › Rules lists the blocked addresses under "BLOCKED SENDERS", A to
Z, each with "Remove" (at once, with undo in that window; a failure shows
"Couldn't remove <address>" with Retry), a "Filter senders" field above 8
of them, and the caption "Mail from these addresses goes to Spam when Rimu
receives it."; with nothing blocked the section is not shown.

For snapshots, `RIMU_SNAPSHOT_SPAM_TOAST=spam` (or `inbox`, `blocked`,
`unblocked`) shows the undo bar without changing anything
(`SpamSnapshotSample`).

### Unsubscribe

A message from a mailing list has "Unsubscribe" at the end of its sender
line in the reader, after the address (Figma "31 · Unsubscribe";
`UnsubscribeLink`, `UnsubscribeModel`, `AppModel+Unsubscribe`). The core
decides which messages offer it (`unsubscribeOffer`): the message has a
List-Unsubscribe header Rimu can use, it has one sender, who is not one of
the user's own addresses, and the message is not in Spam, Sent or Drafts.
A sender the mail provider did not confirm (the check that guards remote
images) is offered too; the offer's `senderVerified` is false then and the
popover warns (below).

The link opens a small popover, "UNSUBSCRIBE", that says what will happen
and has one button; nothing is sent before the button is pressed, and Esc
or a click outside closes it. The list is left the first way it offers:

- One-click (the list declares it and gives an https address): "Rimu will
  ask <host> to stop sending this list to <your address>.", button
  "Unsubscribe". The core sends the request RFC 8058 describes to that
  address and nothing else. While it waits for the answer (up to 5
  seconds) the popover stays open and its button reads "Unsubscribing…",
  greyed out. Then the popover closes and the bar reads "Unsubscribe
  request sent", with no Undo. If the request fails, the popover stays
  and says "Couldn’t reach <host>. You are still subscribed." in red, with
  the button "Try Again"; the sentence is the same whatever went wrong.
- Email: "Rimu will send an unsubscribe email to <address> from <your
  address>.", button "Send Email". The email goes through the Outbox like
  any message, from the account that holds the message, and is kept in
  Sent. The bar reads "Unsubscribe email sent" with Undo while the
  undo-send delay runs; Undo cancels the email and brings the link back.
- Web page only: "This list can only be left on its web page at <host>. It
  opens in your browser.", button "Open Page". Nothing is marked.

For a sender the mail provider did not confirm (Figma "49 · Unsubscribe,
unconfirmed sender"; `UnsubscribeSenderWarning`,
`UnsubscribeText.senderWarning`) the popover has a warning between the
sentence and the button, with the alert icon, whatever the button reads at
the time: "Your mail provider couldn’t confirm this message is from
<sender>. Unsubscribing shows the sender that your address is in use.", or
for a list with a web page only "… Check the page’s address before you
type anything there." The link in the sender line is the same.

After a request the link is replaced by "Unsubscribe requested", for every
message from that sender's address, on every account; "requested" means
the request was sent, not that the list confirmed it. A request that fails
marks nothing: a one-click request says so in its popover, and the bar
shows "Unsubscribe failed: …" for the email, or for a one-click request
whose popover was closed before the answer came. Addresses that are not
https are ignored.

The popover's button (`PopoverButton`) darkens under the pointer (bg/hover)
and once more while held down (bg/selected). The sender row's click, which
collapses an expanded message, is attached with `onRowTap` and not with a
content shape on the row: the shape kept every click inside the row's
rectangle, so the popover hanging below the row got none and its button
did nothing (`RowTapTests`).

The row's tooltip, "Click to collapse" in a conversation, is on the row's
gaps and on its avatar, sender, address and date, not on the row as a
whole: a tooltip on the row stood in for the tooltip of every button in
it, so "Simplify", "Show Original" and "Reply to this message" never
showed, nor a recipient's address (`RowTooltipTests`).

For snapshots, `RIMU_SNAPSHOT_UNSUBSCRIBE=link` (or `one-click`, `email`,
`page`, `hover`, `pressed`, `sending`, `failed`, `requested`,
`request-sent`, `email-sent`) shows a state on the
open message without sending anything (`UnsubscribeSnapshotSample`); with
`RIMU_SNAPSHOT_UNSUBSCRIBE_UNVERIFIED=1` the sender is one the mail
provider did not confirm.

### Calendar invites

A message carrying a calendar invitation shows a card between its sender
line (and note) and its body (Figma "33 · Calendar invites";
`InviteCardView`, `InviteModel`, `AppModel+Invite`, `InviteText`). The core
reads the invitation and decides what the card shows (`inviteCard`); the
card is asked for when the message is opened and kept per message.

The card has, in order: "Updated. You accepted the earlier time." (or
"answered maybe to", "declined") for an event that changed after it was
answered, or "Cancelled by <organizer>" for a cancelled one; the title;
the date ("Wed 2 Dec 2026, 14:00 – 15:00", "Thu 10 Dec – Fri 11 Dec 2026,
all day"; moments in the Mac's time zone and clock format, floating times
as written); how it repeats; where; and the guests ("Anna Petrova
(organizer), Tomás Ruiz, Mira Chen and you", "… and 9 more" past three
named people). Then, by state:

| State | Actions |
| --- | --- |
| Not answered, or updated | Accept, Maybe, Decline, Add to Calendar |
| Answered | "You accepted" (or "answered maybe", "declined"), Change, Add to Calendar |
| Nothing to answer | Add to Calendar |
| Cancelled | none |

Answering (a button, or a row of the menu "Change" opens) has the core
queue the reply to the organizer through the Outbox with the undo-send
delay and store the answer; the bar reads "Accepted, reply to
<organizer> queued" ("Answered maybe, …", "Declined, …") with Undo while the
delay runs. Undo (the bar or `z`) cancels the reply and puts back the answer
stored before, both or neither, and the card's buttons. A reply that cannot be queued changes
nothing and shows "Reply failed: …".

"Add to Calendar" writes the invitation to `<title>.ics` in a new
temporary folder and opens it with the Mac's app for calendar files. The
folder is removed at the next launch.

For snapshots, `RIMU_SNAPSHOT_INVITE=request` (or `repeating`, `allday`,
`answered`, `change-menu`, `updated`, `cancelled`, `readonly`,
`toast-accepted`, `toast-maybe`, `toast-declined`) shows the card on the
open message with the Figma sample content, in memory only; nothing is sent
or opened (`InviteSnapshotSample`).

### Signed mail

A message signed with OpenPGP or S/MIME has a mark after the sender's
address in the reader, in the expanded message only (Figma "45 · Signed
mail"; `SigningMark`, `SigningNote`, `ReaderModel+Signing`). The status
comes with the message's details (`MessageDetailsInfo.signing`); the app
checks nothing itself. The mark is a green seal with a check when the
signature holds, is the sender's and the certificate is one this Mac trusts
(S/MIME) or the PGP key is the user's own, held in Settings › Accounts (one's
own signed mail; popover "Signed", "Key from · Your settings"); the same seal
in text/secondary when a PGP signature holds by a
key Rimu learned from the sender's own mail or read from a file, which nobody else vouches for
(popover "Valid signature", with the row "Identity · Not verified"; the
card draws this popover and the lock's above its border and the reply bar,
and inside its own width, `CardPopover.swift`); a grey seal when a PGP signature was
not relied on (no key to check it with, or a reason of its own: it cannot
be read, uses an outdated hash, is dated ahead, has expired, or the
sender's key was not valid then or has no record from that time; the
popover, "Signed, not verified", says which, and "This message is signed,
but there is no key for … to verify it." only for a missing key, with
"Add Key…", which asks for the sender's public key file and checks the
signature with it; `AppModel+MissingKeys`), and a red
warning sign when the signature does
not fit, was made by another address, or its certificate is not trusted or
has expired. Unsigned mail has no mark. A click opens a popover that says
which: "Signed" with the signer's address and the certificate's issuer and
last day, or the PGP key id and where the key came from; otherwise one
sentence. It closes on a second click, Esc or a click away, and never
shows with another popover of the reader.

For snapshots, `RIMU_SNAPSHOT_SIGNING=smime` (or `pgp`, `pgp-own`, `invalid`,
`other-address`, `untrusted`, `expired`, `no-key`, and for a signature
passed over for a reason of its own `unreadable`, `weak-hash`,
`future-date`, `expired-signature`, `no-key-history`, `key-not-good`; each
also with `-open` for its popover) shows the mark on the open message with the Figma sample
content, in memory only (`SigningSnapshotSample`).

### Encrypted mail

Mail encrypted to the user with OpenPGP or S/MIME (Figma "46 · Encrypted
mail"). The core opens it; the app shows what happened
(`MessageDetailsInfo.encryption`, `EncryptionNote`).

- Opened: a green lock after the sender's address, before the signature
  mark (`EncryptionMark`, `ReaderModel+Encryption`). A click opens a
  popover: "Opened with your key." and the PGP key id, or "Opened with
  your certificate." and its issuer. The title above the conversation is
  the subject from inside the encryption when the list row still has the
  outer one (`EncryptionNote.subjectInside`).
- Not opened: a note above the empty body (`EncryptionBar`): "Encrypted ·
  no key for <account>" with "Add Key…", which opens Settings › Accounts
  on that account; "Encrypted · no certificate for <account>" with "Open Keychain Access"
  (the Keychain is read again when the user comes back to Rimu); or
  "Encrypted · damaged".
- Answered: Rimu sends unencrypted mail only, so a reply to or a forward
  of an opened message starts without the original and its files, under
  "Re: Encrypted message" when its subject was hidden (Figma 650:86234
  light, 650:87045 dark; `ComposeModel+EncryptedOriginal`,
  `ComposeDraft.answersEncrypted`). The compose window says "Encrypted ·
  original left out" where the original's card goes
  (`ComposeEncryptedOriginalBar`), the quick reply in a row above the
  recipients (`QuickReplyEncryptedOriginalRow`). "Include unencrypted"
  puts in the original, its files and, unless another was written, its
  subject; the card's caption then ends with "not encrypted" and the
  quick reply says "Original included · not encrypted". "Remove" takes
  all of that out again, and so does another mode of the quick reply. A
  signature at the very end is in the text while there is no original.
- Settings › Accounts has an "ENCRYPTION" block per account
  (`EncryptionBlock`, `AppModel+Encryption`). "PGP key": "Import…" (a key
  file; a locked key asks for its passphrase in `ImportPgpKeyDialog`) and
  "Generate" without a key; "Export Public Key…" (saves `<address>.asc`)
  and "Remove…" (asks first, `RemovePgpKeyDialog`) with one. "S/MIME
  certificate" shows the issuer and last day of the certificate the
  Keychain has for the account's address, or "None in Keychain"; S/MIME
  certificates are added in Keychain Access, not in Rimu.
- Settings › General has "Search encrypted mail", off by default
  (`SearchEncryptedMailRow`). Off, an encrypted message is listed as
  "Encrypted message" under its outer subject and search knows nothing of
  what is inside. On, mail Rimu can open is listed and searched by what is
  inside; this keeps its subject, preview and words on disk unencrypted
  and shows its preview in Spotlight. Turning it off, or removing the
  key, takes that out of Spotlight again.
- Keys (`PgpKeyStore`): the packaged app on its own data keeps each
  account's secret key, unlocked, in the Keychain (generic password,
  service `app.rimu.mail.pgp`, the account's address) and hands it to the
  core at launch, before any mail is shown (`prepareEncryption`); it also
  lets the core read the Keychain's S/MIME certificates. A run on another
  data directory (`RIMU_DATA`) never touches the Keychain: keys are files
  in `<data>/dev-secrets`, each named `key-<SHA-256 of the address>.pgp`
  (so two addresses the volume would take for one file name never
  share a file), and no certificates are read. A file from an earlier
  version, `<address>.pgp`, is read for the address its key names,
  whatever case its name has, until that address has a key of its own
  or removed its key. It is never changed or deleted by the app; delete
  it by hand once no account needs it. An account whose address such a
  file's name fits while the key in it is another address's cannot
  queue mail that should be signed until it has a key of its own
  (Generate or Import) or signing is turned off for it. A `dev-secrets`
  folder that cannot be read stops mail that should be signed from
  being queued too, until it can be read again.

For snapshots, `RIMU_SNAPSHOT_ENCRYPTION=pgp` (or `smime`, each also with
`-open`; `pgp-signed`, `no-key`, `no-certificate`, `damaged`) shows a state
on the open message, and `keys`, `passphrase` or `remove` a state of
Settings › Accounts, in memory only (`EncryptionSnapshotSample`).
`RIMU_SNAPSHOT_ENCRYPTED_ORIGINAL=compose` (or `compose-included`, `quick`,
`quick-included`) shows an answer to encrypted mail
(`EncryptedOriginalSnapshotSample`).

### Signing outgoing mail

An account can sign what it sends (Figma "48 · Signing outgoing mail").

- Settings › Accounts, under the Encryption list: the pop-up "Sign
  outgoing mail" with "Off", "With PGP key" and "With S/MIME certificate"
  (`EncryptionBlock`, `GeneralMenu.signOutgoing`, menu 212 wide;
  `AppModel.setSignOutgoing`, `EncryptionModel.signing`).
- A draft that will be signed has a mark after its From address
  (`SignedMark`: `icon/seal-check` in text/tertiary; 14 pt in the compose
  window, 16 pt in the quick reply) and "Signed" in Zen's footer. The mark
  only tells: there is no choice per message. It shows when the account
  signs and the From address has a certificate or key of that kind
  (`ComposeModel.signing`, asked of the core by `refreshSigning` when the
  draft opens, when its account or From address changes and when the
  setting, the keys or the account's sending addresses change;
  `AppModel.openDrafts` is every compose window and the quick replies of
  the mailbox tab, each mail tab and each message window, and
  `refreshSendersOfOpenDrafts` also gives them the accounts anew, so the
  From line shows the address the store will send from).
- At launch the app tells the core whether every PGP key store could be
  read and reads the Keychain's certificates
  (`AppModel.handOverCredentials`); the certificates are read again when
  the Accounts settings open and, with the keys, before Retry of a
  message that could not be signed. When they could not be read, mail
  that might have to be signed is not sent: Send reports it.
- Undo of "Moved to Drafts" queues the message to be signed as it was
  before Cancel (`sendCancelledAgain`).
- A message that could not be signed is not sent: its Outbox row reads
  "Not sent · could not sign" and the strip gives the reason ("Not sent ·
  S/MIME certificate expired") with Retry, Edit and Cancel
  (`OutboxPhase.unsigned`).

For snapshots, `RIMU_SNAPSHOT_SIGN_OUTGOING=settings` (or `settings-menu`,
`compose`, `zen`, `quick`) and `RIMU_SNAPSHOT_OUTBOX=unsigned` show the
states in memory (`OutgoingSigningSnapshotSample`).

### Snooze

A conversation in an Inbox can be hidden until a chosen time (Figma "32 ·
Snooze and send later"; `AppModel+Snooze`, `SnoozeAction`, `LaterTimes`,
`LaterPicker`). Snoozing is kept on this Mac only: nothing moves on the
server, so the conversation stays in the Inbox on other devices.

The command (`MailCommand.snooze`) is the clock button after Spam in the
reading pane, a line after the Spam line in the right-click menus of one
conversation and of a selection, "Snooze" in the Message menu (a submenu
of the times) and in the command palette, and the key `b` with the Gmail
keys or `Ctrl+B` with the Apple Mail and Outlook keys. It opens a menu:

| Row | Time |
| --- | --- |
| Later Today | 18:00, or three hours from now once it is past 15:00; left out when that is tomorrow |
| Tomorrow | 08:00 |
| This Weekend | Saturday 08:00; left out on Saturday and Sunday |
| Next Week | Monday 08:00 (a week ahead on a Monday) |
| Pick Date and Time… | a popover with a date field, a time field and "Snooze"; it starts at tomorrow 08:00 and a time in the past disables the button |

Each row shows its time at the right in the Mac's formats ("18:00", "Wed
08:00"). The menu hangs under the button; chosen from a right-click menu
it opens where that menu was; opened by its key with no button on screen
(several conversations selected) it opens at the top of the window.

A snoozed conversation leaves the Inbox and All inboxes lists and their
unread counts and is listed under "Snoozed" in the sidebar (a clock, with
the number snoozed), which shows only while something is snoozed; its rows
read "Until Wed 08:00" where the time normally is. It stays in every other
mailbox and in search and Spotlight. The bar reads "Snoozed until Wed
08:00" ("Snoozed 3 conversations until …") with Undo.

The command is disabled for mail that is not in an Inbox (Spam, Trash,
Sent, Drafts, the Outbox) and for a selection that mixes snoozed and other
conversations. For snoozed conversations it reads "Unsnooze" and brings
them back at once, with the bar "Moved back to Inbox" and Undo.

At its time the conversation is back at the top of the Inbox with
"Returned 08:00" where the time normally is, until it is opened or another
message arrives in it, and a notification is posted in the style of new
mail. A new message in a snoozed conversation brings it back at once, and
archiving, deleting or moving it ends its snooze. Rimu has to be running:
a time that passed while it was closed or the Mac asleep is handled at the
next launch or wake (`AppModel+Due`, `DueTimer`: one timer for the next
time anything is due, armed at launch, on wake and after each change).

### Send later

The compose window has a small chevron button after Send, "Send Later"
(`SendLaterButton`; not in quick reply or Zen, which have no Send button
of this kind). Its menu, which opens above the button:

| Row | Time |
| --- | --- |
| Tomorrow Morning | 08:00 |
| Tomorrow Afternoon | 13:00 |
| Monday Morning | Monday 08:00; left out when tomorrow is that Monday |
| Pick Date and Time… | the same popover, with the button "Schedule" |

and the line "Sends only while Rimu is open": no mail server holds the
message, Rimu sends it itself. A chosen time queues the message in the
Outbox, marked as scheduled, with no undo-send delay; the bar reads
"Scheduled for Wed 08:00" with Undo, which takes the message back into a
compose window.

In the Outbox a scheduled message's row reads "Sends Wed 08:00"; opened,
its status line reads "Sends Wed 2 Dec, 08:00, only while Rimu is open"
with "Send Now", "Edit" and "Cancel". A scheduled reply shown in its
conversation reads "Sends Wed 08:00" instead of "Sending in N s". At its time
the message is sent by the same timer as a snooze's return; one whose
time passed while Rimu was closed is sent at the next launch without
asking, and a failure is retried and shown like any other message's.

### Missing attachment warning

A draft that says a file is attached when none is gets a warning (Figma
"36 · Missing attachment warning"). The core reads the subject and the
user's own text for the words people use for an attachment
(`attachmentMention`, `AttachmentWarning`); the signature is named to it
so it can be left out, and in a quick reply only what was typed in the
box is read, not the quote. Any attached file counts, forwarded files
included; an image pasted into the text, or one only the quoted original
shows, does not, and one whose reference was deleted from the text does
(`ComposeDraft.hasAttachedFile`).

- **While writing.** About a second after typing stops the check runs off
  the main thread (an answer for text that has changed since is dropped).
  If it finds a word and no file, the line You wrote “attached”, but no
  file is attached. (status/warning, caption) shows in the compose
  window's bottom bar in place of "Saved 09:51", and in the quick reply
  where the signature note sits. A send error, a save error and the
  attachment size note come before it. Attaching a file or removing the
  word hides it. Zen shows no line.
- **At Send.** Send, ⌘Return, ⇧⌘D, Zen's key and a Send Later time all
  check again at once, so a word typed just before is still caught. With
  a word and no file, nothing is sent: the button reads "Send Anyway" (or
  "Schedule Anyway" after a Send Later pick, which keeps its time), the
  compose window shakes once sideways (0.4 s, three swings of 9 pt,
  `WindowShake`) and the quick reply's outline turns status/warning (2 pt)
  and glows once (`QuickReplyOutline`, `QuickReplyGlow`). Pressing it, or
  ⌘Return again, sends. Editing the text or subject, or adding a file,
  puts the button back to "Send". A repeat of a held Send key is ignored,
  and a second press less than 0.4 s after the refusal does not send.
- **Reduce Motion.** No shake and no glow; the line gets a
  status/warning-soft background instead.
- **VoiceOver** reads the line when it appears and again when Send is
  refused; the button's label follows its title.
- **Setting.** Settings › General › "Warn about missing attachments" (on
  by default). Off hides the line at once and sends without the check;
  turned back on, open drafts are checked again.
- **Not checked:** the unsubscribe email, an invitation's answer, and
  Outbox Retry, Send Now and the Undo of Cancel, which send what was
  already sent or written by the app.

For snapshots, `RIMU_SNAPSHOT_ATTACHMENT_WARNING=compose-hint` (or
`compose-refused`, `compose-schedule-refused`, `quick-hint`,
`quick-refused`; `settings` is `RIMU_SNAPSHOT_SETTINGS=general`) shows the
state from a sample in memory, calling nothing on the server; the quick
states need `RIMU_SNAPSHOT_KEYS=j`. `RIMU_SNAPSHOT_REDUCE_MOTION=1` acts as
if Reduce Motion were on. The glow is held at its peak in a snapshot.

### Templates

Texts written often are kept as templates (Figma section "39 · Templates"):
a name, an optional subject, a Markdown text and files. They are stored on
this Mac in the mail store, the same for every account, and listed by name
everywhere.

- Settings › Templates lists them like Rules, without icon and switch: the
  name over the subject, the first line of the text and the number of files
  ("Notes from our meeting · Thanks for your time today. · 1 file"). A row
  under the pointer shows Edit and Remove; a double-click edits. Remove
  deletes at once and shows "Removed <name>" with Undo. The last row is
  "Add template".
- The editor is a dialog over the Settings window: Name, Subject, Text (the
  compose editor with its Markdown styling; 190 high, growing with the text
  and then scrolling), the links "Insert Field" and "Attach File", the
  files as chips (context menu "Remove", or Delete on a chip that has the
  keyboard), Cancel and Save. Save needs a name and a text. Two templates
  cannot have the same name, whatever its case and the spaces around it:
  "Another template already has this name." takes the hint's place.
- Fields are written in braces and drawn in the accent text colour, in the
  template editor and in every message editor: `{first name}`,
  `{full name}`, `{email address}` (the person written to),
  `{my first name}`, `{my full name}` (the address the message is sent
  from) and `{date}` (today, the Mac's long date). Case and inner spacing
  do not matter; other braces are plain text. Fields work in the subject
  too. "Insert Field" lists them with an example each and puts the chosen
  one at the cursor.
- Files: "Attach File" copies the chosen files into the store's
  `template-files` folder; a template holds up to 25 MB ("A template can
  hold up to 25 MB of files."). The copies of a removed template or file
  are deleted once Undo can no longer bring them back, at the latest at the
  next launch.
- In the compose window the formatting bar ends with a divider and the
  Templates button (the book). Its menu lists the templates, then "Save as
  Template…" and "Edit Templates…"; with none it says "No templates yet".
  Arrows, Return and Esc work in it.
- Choosing a template puts its text at the cursor, in place of the
  selection, as one edit that Undo takes back; quoted mail and the
  signature are not touched. Its subject goes into an empty Subject only.
  Its files are attached, except one already attached with the same name
  and size.
- Fields are filled when the template is inserted. The person is the first
  one in To (in a quick reply, the person the reply goes to). With nobody
  in To the fields about that person stay and are filled when the first
  person is added; a field rewritten meanwhile is left alone. The first
  name comes from the name written with the address ("Petrova, Anna" gives
  Anna), else, in a reply, from the name the person signed with, else from
  an address like `anna.petrova@…`; a company or a role address (`info@`,
  `support@`) gives none. A field without a value stays as written.
- While the user's own text, or the subject of a new message, still holds a
  field, the line at the bottom reads "The message still has {first name}
  in it." and Send or Send Later is held back once ("Send Anyway",
  "Schedule Anyway"), exactly like the missing attachment warning and ahead
  of it. It has no setting.
- "Save as Template…" opens Settings › Templates with the editor filled
  with the user's own text (without quoted mail and signature; a quick
  reply gives what was typed in its box) and, for a new message, its
  subject; the message's files are not taken. "Edit Templates…" opens the
  page.
- "Insert Template…" in the command palette lists the templates and inserts
  the chosen one into the open quick reply, else into the compose window
  (Zen included) used last; it is dimmed while nothing is being written.
  The list does not come up over another reply gone to meanwhile.

Snapshot runs: `RIMU_SNAPSHOT_SETTINGS=templates` with
`RIMU_SNAPSHOT_TEMPLATES` = `list`, `empty`, `hover:<n>`, `editor`, `new`,
`fields`, `menu` or `taken`; `RIMU_SNAPSHOT_COMPOSE_TEMPLATES=1` (or
`empty`) opens a compose window with the Templates menu open. All in memory.

### Backup and recovery

What exists only on this Mac is backed up by the core every day (see "Backup
and recovery" in `docs/architecture.md`). The app shows it in three places.

**Settings › General, "Backup:"** (`BackupRow`): "Last backup today at 09:12"
(the newest automatic backup; "No backup yet" without one), "Export…" and
"Import…". Export asks for a place ("Rimu backup 2026-12-25.rimubackup"; the
panel says "Not encrypted. Passwords and downloaded mail are not included.") and
writes the file. Import asks for a file, reads it and opens "Import this
backup?" (`ImportBackupDialog`) with its date and its rules, templates,
signatures, saved searches, drafts and unsent messages, without the kinds it
has none of, and what is missing from it ("Missing: 2 attachments."). Return
imports, Esc cancels. Afterwards everything an import can add is read again
(`AppModel+Backup`). An Info banner at the top of the pane names the files an
export left out ("Backup saved without 2 files", with the
reason before the names, as in "Larger than 100 MB: tour.mov", and files of one
name with their template or draft, "terms.pdf (Offer)"; a long list is cut
and shows whole as a tooltip) or says that an
import could not put an unsent message or an attachment back ("1 unsent message
could not be restored"). A
failure is a Danger banner at the top of the pane
("Couldn't read <file>", "Couldn't export the backup", "Couldn't import the
backup") with a short reason (`BackupFailure.reason`), until the next attempt
or until the pane is left; the Info banners go the same way.

**Accounts of an import** have no servers in the core, because a file must not
decide where a password goes. For each, one after another, the "Sign in
again" window opens with the servers the file names filled in
(`BackupModel.proposedServers`), for the user to check; a password saved for
that address is not used, one has to be typed. Gmail and Microsoft accounts
get their own screens, whose servers are fixed. Closing the window without
signing in ends the round; "Sign in again" in Settings › Accounts still fills
in the file's servers until Rimu quits.

**When the database cannot be opened.** `AppLauncher` opens the core with
`openChecked`. Three errors have a `StartProblem` and a window of their own in
place of the main one (`RecoveryWindow`, 560x220): a damaged database
(Restore), one from a newer Rimu (Check for Updates) and a full disk (Try
Again). The other errors are shown as text in the main window. The damaged
window names the time of the newest backup that can be read; without one it
says that the data is restored if it can be read. Restore runs
`recoverDataDirectory`, then opens the core. If it fails, the reason stands
beside the buttons and Restore can be pressed again; quitting halfway is safe.
`WindowHandover` closes one window only once the other is on screen, because
the app quits when its last window closes.

The app does not ask `databaseDamaged()`: damage met while Rimu runs is
noted by the core, and the next start checks the whole database and shows the
damaged window.

**Unsent messages** that a restore or an import puts into the Outbox are held
there. Until the Outbox is shown, a banner over the list says so ("3 unsent
messages are in the Outbox", "Show"). One that a restore could not put back is
named in a banner there too, until another mailbox is chosen.

`LaunchSteps` holds what launching asks of the core, so tests start
`AppLauncher` on a fake (`AppLauncherTests`) or on the real core in a
temporary directory (`RealCoreBackupTests`).

Snapshot runs, all in memory: `RIMU_SNAPSHOT_RECOVERY` = `damaged`,
`damaged-no-backup`, `restoring`, `failed`, `newer` or `disk`;
`RIMU_SNAPSHOT_SETTINGS=general` with `RIMU_SNAPSHOT_BACKUP` = `row`,
`import`, `import-missing`, `exported`, `lost` or `failed`;
`RIMU_SNAPSHOT_BACKUP=banner` or `recovered`.

### Spotlight

Stored mail is listed in Spotlight (Core Spotlight, index `mail`, one item
`message/<id>` per message, type e-mail message): subject, sender,
recipients, date, account and the message text. Mail only in Trash or Junk
and drafts are left out. Picking a result opens its conversation in a mail
tab with that message expanded (the tab that already shows it comes
forward); a result whose message is gone shows "That message is no longer
in Rimu.".

`SpotlightCoordinator` runs a pass at launch and after every refresh (a
sync, live mail, an action, an account removal): it drops what the core
notes for removal, then feeds waiting mail newest first, 100 messages a
batch, at utility priority. Existing mail is backfilled the same way after
the first launch with this feature, in the background; a quit just pauses
it. Entries follow the mail: moving a conversation to Trash or Junk,
deleting it on the server or removing its account removes them, and undoing
a move to Trash lists it again. Turning "Show mail in Spotlight" off
(Settings › General) removes every entry at once; turning it on feeds
everything again. The core side is "System search" in
`docs/architecture.md`.

Core Spotlight keys entries by bundle identifier, so they survive rebuilds
and re-signing of the app (checked with ad-hoc signatures). The index also
stores a token shared with the data directory: if the two differ (the
Spotlight index was reset, the data directory wiped or replaced), the app
empties its Spotlight entries and feeds everything again, so no entry
points at a message from another store.

Only the packaged app (it has a bundle identifier) on its own data
directory feeds Spotlight. `swift run` never does, and neither does a run
with `RIMU_DATA` set (snapshot runs on copies), unless `RIMU_SPOTLIGHT=1`
is set too; that run then replaces the entries of whatever bundle it runs
in.

### Themes

A theme is a named pair of colour sets, light and dark, over the Figma
"Rimu color" tokens; Mode picks the set. Built in: Arctic (default),
Rimu (the app icon's greens), Solarized, Catppuccin (Latte / Mocha),
Monokai and Mono (greys only; warnings, errors and the star keep their
colour, and every avatar is the same grey). Settings › Appearance
shows a card per theme drawn in its own colours for the current mode (a
click applies it at once), imported themes after the built-ins in import
order with an x that removes them ("Removed <name>" / Undo; removing the
selected one switches to Arctic, Undo restores theme and selection), the
dashed "Import…" card (an open panel for .json; dropping a .json on the pane
does the same; a success selects the new theme) and "Export this theme"
(a save panel for "<name>.json"). A refused file shows "Couldn't read
<file>" with "It isn't a Rimu theme file." (too large, not UTF-8 JSON, not
an object, no `"rimu_theme": 1`, no 1 to 40 character name, `light`/`dark`
not an object) or "It is missing colours." (neither `light` nor `dark`, or a
token with an invalid colour); it clears on the next successful import or
when the pane is left. Imported files are copied byte for byte into
`<data dir>/themes/` (`RIMU_DATA` applies); the selection is the
`appearance.colorTheme` preference and falls back to Arctic when its theme
is gone. The file format is in the [main README](../../README.md#themes).

Every `Palette` colour is a computed property reading `ActiveTheme`, an
`@Observable` table of one dynamic `NSColor` per token (light and dark
values of the active theme): a theme change swaps the table, so every
SwiftUI body that used a Palette colour, in every window, re-renders, with
no view identity or state reset; a Mode change is resolved by AppKit's
appearance as before. The compose editor's AppKit text recolours itself on
the change. `PaletteColor.token` is the one Palette-to-token table (a test
checks it covers every token once). A theme file with one set uses it for
both modes and forces that set's appearance. The traffic lights and HTML
mail never follow the theme. The built-in colours are generated:
`scripts/themes/figma-theme-tokens.js` (read-only, through the Figma plugin
API) dumps the variables to `scripts/themes/theme-tokens.json`, and
`python3 scripts/themes/gen_themes.py` (which also reads the hand-kept
`scripts/themes/theme-tokens-local.json`: Mono is not a Figma mode, the
collection is limited to 10) writes `Model/ThemeToken.swift` and
`Model/BuiltInThemeData.swift`. The built-in sets meet the contrast targets
listed under Accessibility; `python3 scripts/themes/contrast_fix.py audit`
checks them in the JSON and proposes the smallest OKLCH-lightness change for
a miss (`contrast_fix.py fix <colour> <backgrounds…> --ratio 4.5` for one
colour), and `ThemeContrastTests` asserts the same targets.
`python3 scripts/themes/avatar_fix.py audit` checks that every avatar fill
can be told from the fills under it (see Sender avatars) and `audit --write`
puts the fixes into the two JSON files; the Figma variables must then be
given the same values.

Plain text, Markdown mail, the compose preview and the blocked-image
placeholders follow the theme: the web view inserts a `<style>` before the
core document's `</head>` that defines the custom properties the core's
stylesheet reads (`ThemeStyle`; the theme's light set, its dark set under
`prefers-color-scheme: dark`). Light-only HTML mail is darkened onto the
active set's bg/surface whenever that set is a dark one (see Reading). With
darkening off it sits on the paper card, whose body gets Arctic's light
set (the Figma paper frame binds its content to Arctic Light); the card
itself is the same white in every theme.

`RIMU_SNAPSHOT_THEME=<name>` selects a theme for a snapshot run (in memory),
`RIMU_SNAPSHOT_THEME_IMPORT=<file.json>` imports a file first (it is copied
into the data directory: use a copy) and `RIMU_SNAPSHOT_THEME_FAILED=<file>`
shows the import-failed banner (`missing:<file>` for the missing-colours
detail).

### Live updates and quitting

The core's events reach the app through a `CoreObserver` relay on the main
actor. New or changed mail refreshes the list window, the sidebar counts and
the open conversation in place (selection, scroll position and expanded
messages stay). The list is read off the main thread, so a read can overlap
a change made in the app: one taken before a row was archived, starred or
marked would show the row as it was until the next refresh. Such a read is
dropped and made again until one completes with no change in between, and a
refresh that finishes after one started later is dropped
(`MessageListModel.reload`, `StaleListReloadTests`). A dropped connection shows "Offline, retrying in N s" in the
status line until the core reports the connection up again (with or without
new mail). Events of an account being removed (or removed) are dropped. On
quit the app saves every open draft that changed (compose windows and quick
replies) and lets an account
removal under way finish (waiting at most 3 s), sends the mail waiting in the
Outbox, saves again, stops live updates and detaches the observer, and saves
what was written meanwhile before it ends. A message still in its
undo-send delay goes at once; one scheduled with Send Later keeps its time.
The quit waits at most 10 s to reach the servers, but never breaks off a
message being handed over; what could not be sent goes at the next launch
(`AppModel+Quit`). An ordinary quit is refused while this runs and repeated
by the app when it is done. A file, an image or a template still being added
to a draft is waited for within the 3 s and saved with it, also when the
draft is empty otherwise or its window just closed, even when it arrives
while the closing window saves
(`ComposeCenter.awaitAdditions`); one that cannot be added at any time from the quit request on counts as a failed save.
Each file that could not be added stays on record (`ComposeModel.failureReasons`):
the question below names it, a line for each, also when another file arrives
after it, until the user adds or removes something. The title bar has room for
two lines; its tooltip names the others.
When the save of a closing window fails too, the window opens again with the
unsaved text and both errors, also when an older version of the draft is saved.
A draft the user emptied whose stored copy cannot be deleted counts as one that
could not be saved (`ComposeModel.isUnsettled`).
When a draft could not be saved, or not in time
(`QuitPreparation`), the main window comes to the front and asks, "“Q1
roadmap review” isn't saved" with the reason (`UnsavedReason`; Figma
680:98375), one draft after another. Try Again (Return) saves again and goes
on with the quit if that worked (a file that could not be read is not read
again, so the question comes back); Quit Anyway goes on without what the draft
holds then, and what is typed or added after that is saved or asked about (`QuitVersion`);
Cancel (Esc) keeps the app open: what was stopped by then starts again, the draft's
window (or the tab with its quick reply) comes to the front with the error it
shows for any failed save, and the next quit starts anew.
`RIMU_SNAPSHOT_QUIT_DIALOG=1` photographs the question. A quit for a logout, restart or shutdown (told by
the reason in the system's quit event) is held instead, so the Mac waits for
Rimu and goes on, whatever became of the saves, without a question, also when
one is open (`QuitCoordinator`, which says why the two differ); only
with a modal dialog open it is refused, too.

For layout checks without a person at the Mac, `RIMU_DATA="$(mktemp -d)"
RIMU_SNAPSHOT_DIR=/tmp/shots RIMU_SNAPSHOT_KEYS=jc swift run Rimu` photographs the window, types the keys
(`j` opens the first message, `c` opens compose; `↓`/`↑` type the arrow keys
and `⌘` holds Command for the next key, as in `⌘2`), photographs every window
again (each with its child windows, such as the recipient suggestions, drawn
in place), saves every web view on its own as `5-web-<n>.png` (web views are
missing from the window pictures) and quits. `RIMU_SNAPSHOT_SETTLE=1` shortens the wait after the keys
(seconds; 6 by default), for example to catch the undo bar.
`RIMU_SNAPSHOT_APPEARANCE=dark` (or `light`) forces the appearance. `RIMU_SNAPSHOT_SIGNATURE=<text>` sets every account's signature in the data
directory first (use a copy). `RIMU_SNAPSHOT_UNREAD=1` marks
the list's first conversation unread in the data directory before the keys
(use a copy), to photograph a long thread with every message expanded.

A snapshot run is kept apart from the app in daily use (`SnapshotMode`,
`LaunchSteps.snapshot`). It needs `RIMU_DATA`: an empty directory for the
empty states, or a copy of a data directory, since several sample states
change what they show. Without it, or when it names the app's own directory
(also under a former name, through a link or inside it), the run ends with
the reason on standard error. Its preferences start empty, are kept in memory
(`MemoryDefaults`) and are gone when it quits. It reads no password, sign-in
token or key from the Keychain or `dev-secrets`, and starts no sync,
delivery, live updates, tracker list refresh, search model download, logo
lookup, background indexing, notifications or Spotlight, whatever is queued
in the data (`AppEnvironment.startsServices`). Quitting leaves the Outbox as it
is, the account form guesses servers without a lookup, and a one-click
unsubscribe shows its result without a request. Whatever else is pressed, the
bridge refuses every call that needs a server, also Connect in the account form
(`RimuMailService.usesNetwork`). Two things can still use the network, both
only when asked for: `RIMU_SNAPSHOT_TRANSLATION=translate` downloads
a missing language model, and pictures load in mail from a sender the data
directory always loads them for, or after a click on "Load once" in the note.

More variables of a snapshot run:
`RIMU_SNAPSHOT_LOGOS=<directory>` seeds sender logos (see Sender avatars).
`RIMU_SNAPSHOT_DOUBLE_CLICK=1` double-clicks the first list row after the
keys, so its message window is photographed with the other windows.
`RIMU_SNAPSHOT_QUICK_REPLY=<state>` puts the open conversation's quick reply
into a Figma "Quick reply · states" state after the keys: `no-recipients`,
`save-failed`, `discard`, `mode-menu`, `markers`, `markers-compose`,
`adding` (types `RIMU_SNAPSHOT_TYPED`, default `sa`), `adding-compose`
(the same in a new compose window's To), `cc-wrap`, `cc-bcc`,
`from-menu`, `saved-forward`, `attachments`, or `signature-on` and
`signature-off` (a reply all with "Add signature" ticked or unticked; give
the account a signature with `RIMU_SNAPSHOT_SIGNATURE`) (use a data copy:
drafts are saved).
`RIMU_SNAPSHOT_OUTGOING=undo` (or `sending`, `waiting`, `failed`,
`delivered`) shows a reply to the open conversation as its "Outgoing message"
row in that state after the keys, in memory only and without the network:
`undo` also shows the undo bar ("Sending in N s" counts from 5 at the
picture, with `RIMU_SNAPSHOT_SETTLE` taken into account), `delivered` a
collapsed message from you in its place.

## Layout

| Path | What |
| --- | --- |
| `Sources/rimu_ffiFFI`, `Sources/RimuCore` | Generated UniFFI bindings (git-ignored; `./build-core.sh`) |
| `Sources/RimuLegacySpotlight` | The tool that removes the Spotlight entries made as Kitte and Shide (see [Coming from Kitte or Shide](#coming-from-kitte-or-shide)) |
| `Sources/Rimu/RimuApp.swift` | The `@main` app: the main window (hidden title bar), one compose window per draft (`WindowGroup(for: UUID.self)`), menu commands |
| `Sources/RimuUI/App` | Launch (open the core), root view, main window layout, message window (`MessageWindow`, `WindowKeyObserver`), key monitor, window reader, traffic-light placement, menu commands, app delegate, `DevSnapshot` |
| `Sources/RimuUI/Model` | Themes: `ThemeToken` and `BuiltInThemeData` (generated), `ThemeColor`, `Theme` (+ `ColorSet`, `ThemeResolution`), `BuiltInThemes`, `ThemeFile`, `ThemeLibrary`, `ThemeStyle`, `AppModel+Themes`; `MailService` (the bridge behind a protocol) and `RimuMailService`; `@MainActor @Observable` models: `AppModel` (+ `AppModel+Compose`, `AppModel+Attachments`), `SidebarModel` (+ `AccountExpansionStore`), `MessageListModel`, `ReaderModel` (+ `RemoteContentNote`), `TabsModel` and `MailTab` (+ `AppModel+Tabs`), `MessageWindowCenter` (+ `AppModel+MessageWindows`), `RowClick`, `UndoModel`, `SyncCoordinator`, `OutboxModel`, `ComposeCenter`, `ComposeModel` (+ `ComposeModel+Drafts`, `ComposeModel+Attachments`), `RecipientSuggester`, `OnboardingModel` (+ `OnboardingModel+Google`, `OnboardingModel+Microsoft`), `SecretRotation`, `PaletteModel`, `PushCoordinator`, `SyncProgress`, `NewMailNotifier`, `NotificationSettings`, `BadgeController` (+ `AppModel+Live`, `AppModel+Palette`, `AppModel+Notifications`); `AppEnvironment`, `MailNotifications`, `CoreEventRelay`, `Deadline`, `ComposeDraft`, `InlineImages`, `QuotedInlineImages`, `ForwardedCaption`, `OutgoingBody`, `SenderLogoStore`, `LogoDecoder`, `GeneralSettings`, `SearchModel` (+ `AppModel+SearchByMeaning`), `SpotlightCoordinator` and `SystemSearchIndex` (+ `AppModel+Spotlight`; the Core Spotlight side is `App/SpotlightIndex`), `AvatarInitials`, `AddressList`, `RecipientTokens`, `AttachmentSession`, `AttachmentDragItem`, `RiskyFileTypes`, `SecretStore`, `SystemKeychain`, `DataDirectory`, `SyncStatus`, `MailCommand`, `KeyboardMap`, `KeymapPreset` (+ `KeymapSettings`), `KeyChord`, `Keymap`, `MailboxOrdering` |
| `Sources/RimuUI/Views` | Sidebar (account rows, items, section headers, status line), toolbar and search field, tab bar, message list and rows, sender avatars (`SenderAvatar`), reading pane, also used by mail tabs (thread header, pinned header, From row, recipients, attachments, quick reply), undo bar, keycaps, icon buttons, empty states |
| `Sources/RimuUI/Settings` | The Settings window: shell (pane sidebar, panel), General, Accounts, Shortcuts, Appearance, Reading and Notifications panes, settings rows and the form row (`FormRow`) |
| `Sources/RimuUI/Onboarding` | The Add Account window: welcome screen, account and server form, checks box, the "Search by meaning" step |
| `Sources/RimuUI/Recovery` | The window shown when the database cannot be opened, and the change between it and the main window |
| `Sources/RimuUI/Compose` | The compose window: title bar, fields with recipient chips and suggestions, Markdown editor (`NSTextView`, image paste, reference tokens), preview pane, attachment row, bottom bar, Zen view, compose key monitor, window handle |
| `Sources/RimuUI/Scans` | Reading the text in pictures and scanned PDFs: the background loop (`AppModel+Scans`), the recognizer (`SystemTextRecognizer`) and its pages (`ScanPages`) |
| `Sources/RimuUI/Web` | The message web view's security: `rimu-cid` scheme handler, navigation policy and guard, locked-down configuration, the pool of reusable message web views (`MessageWebViewPool`), link cleaner, the isolated-world link hover script, the isolated-world script that darkens light-only mail (`DarkenScript`) and the native lifting of its dark logos (`ImageLifter`, `ImageLift`), the image context menu (`ImageMenuController`, `MessageImageActions`), the printer (`WebMessagePrinter`) |
| `Sources/RimuUI/Design` | Palette (every Figma colour variable, resolved from `ActiveTheme`), avatar colours, typography, the icon set (`Icons/`), the zigzag unread mark, account icons, formatting |
| `Packaging/` | `Info.plist` and the entitlements of the packaged app, and `Rimu.icon`, the app icon (see [App icon](#app-icon)) |
| `scripts/` | `icons.json` (the icon geometry read from Figma) and `gen_icons.py`, which writes `Design/Icons/Icon.swift` |
| `Tests/RimuUITests` | View model, compose, sidebar and icon tests over `FakeMailService`; web view security tests (one loads a hostile document into a real `WKWebView`); password, ordering, keyboard tests |
| `Tests/RimuCoreTests` | Bridge smoke test against a temporary data directory |

Every bridge call blocks, so models run them through `Background.run`, off the
main thread. Most tests use the fake service. The bridge tests and
`RealCoreBackupTests` and `RealCoreKeyTests` open the real core on temporary
directories, and the web view tests load messages into a real `WKWebView`. No
test opens the real data directory, reaches a mail server or sends mail.

### Message rendering

Message web views are reused (`MessageWebViewPool`): building a view and
starting its content process took about 100 ms per message, and 350 to 500 ms
for the first message after launch. A body takes a kit from the pool (the web
view with its configuration, its own non-persistent data store, the scheme
handler, the navigation guard, the image menu and the handlers of the two
user scripts) and gives it back when its view goes away. The app keeps up to
two spare kits, builds the first one at launch and builds missing ones a
moment after one was taken; with no spare (a thread with many open messages)
a kit is built on the spot, as before. Nothing of one mail reaches the next:
what belongs to a message (what is loaded, the measuring, the callbacks) is
kept in `MessageWebView.Coordinator`, which is new for every message and
lets go of the view before it is given back, so its late work (darkening,
lifting pictures, measuring) is dropped; the returned kit loses its
callbacks, image loader, message, page zoom and appearance at once, then
loads an empty document and, once that finished, has its data store emptied
(cookies, caches, every kind of website data). Only then can another message
get it. A kit whose cleaning fails or takes more than 5 seconds, or whose
content process ended, is dropped. So is a kit whose mail was allowed remote
content (its Content-Security-Policy names a network source, or it has no
policy): its data store talked to the mail's servers, and WebKit's public
interface cannot remove everything a store remembers about a server, so
such a view shows that one mail only. `MessageWebViewPool.reusesKits` set to
`false` does that for every mail: each view shows one mail, and the pool
only saves the wait for a new view (measured as fast as reuse while
messages are opened more than about half a second apart). A coordinator
counts only the finish of the load it started itself. `WebViewReuseTests`
checks all of this on real web views, `HostedBodyReuseTests` in a SwiftUI
hierarchy with the app's pool, `HostedBodySwitchTests` quick switching
between three mails there (pool reusing, only prewarming, and off),
`MessageWebViewPoolTests` the pool's bookkeeping. Unit tests that
show a message get a new view each time: the app's pool keeps nothing until
`RimuAppDelegate` starts it. Printing (`MessagePrinter`) builds its own view.

The core returns a sanitized HTML document with a Content-Security-Policy.
The web view adds its own layers: JavaScript off, a non-persistent data store,
a navigation delegate that allows only the app's own `loadHTMLString` and opens
clicked `http` and `https` links in the default browser (web links first
lose known tracking parameters such as `utm_*`, `fbclid` and `mc_eid`, through
the core's `cleanLink`; nothing else in the link changes) and a clicked
`mailto` link in Rimu's own compose window, whichever app is the Mac's mail
app (`ExternalLinks`; see "mailto links"), and a handler
for `rimu-cid:` URLs that serves inline images (`image/*` only) from the core.
Trackers are always stripped by the core: tracking pixels and known trackers
from the core's tracker list, also after "Load once" and for always-allowed
senders. Remote content stays blocked and a
note under the From row says what was blocked ("Remote content blocked · 14
images, 3 trackers") with "Load once" (this message, this session) and
"Always for this sender" (a rule in the core, `setRemoteSender`). Once loaded
the note offers "Always for this sender" and "Block again". A
message with only trackers shows the note without links.
A message from an always-allowed sender has no note (Figma "42 · Quieter
remote content note", `RemoteContentNote.place`): its sender row has a
shield button, "Remote content", before "Show Original", "Simplify" and
"Reply" (`RemoteContentButton`). The button opens a popover 4 below it,
built like the trackers popover and right-aligned with the button: "REMOTE
CONTENT", then "Always loaded for <address>." with a "Stop" button beside
it (it removes the rule, closes the popover and brings the blocked note
back), then "TRACKERS BLOCKED" and the trackers as the trackers popover
lists them, or one row with their count ("3 trackers blocked") when none
can be listed. Esc, a click outside it, another conversation or the button
again close it (`ReaderModel.remoteContentPopover`); it never shows with
another popover of the reader.
The core applies an "always" rule only to messages whose `senderTrust` is
`verified` (the account's provider confirmed the sender's domain, or the
message is in Sent or Drafts); a message that is `notVerified` or in Junk
(`junk`) from an always-allowed sender comes back blocked, and Settings
still lists the sender. For such a message (`notVerified` or `junk`) the
note never offers "Always for this sender": an (i) button ("Why", 28 × 28,
`icon/info`) stands in its place, after "Load once" while blocked and before
"Block again" once loaded (Figma "Remote content note", States "Blocked
unverified" and "Loaded once unverified"). It opens a popover under it, built
like the trackers popover and right-aligned with the button: "SENDER NOT
VERIFIED" and "Your mail provider couldn’t confirm this message is from
<address>, so its images don’t load automatically.", or "IN JUNK" and
"Images never load automatically for messages in Junk." Esc, a click outside
it, another conversation or the button again close it
(`ReaderModel.whyPopover`); it and the trackers popover never show together.
When the core names the trackers (`trackerNames`), the count moves into an
accent link after the summary (Figma 201:24071): "Remote content blocked ·
14 images ·" "3 trackers: Mailchimp, HubSpot +1" ("3 trackers blocked: …"
once loaded; "1 tracker: Mailchimp"); the count covers
every tracker, at most two vendor names show, then "+N" for the other
vendors; trackers with no known vendor give the count alone ("1 tracker"), still a link. The link opens the trackers
popover (300 wide, 4 below the link): "TRACKERS BLOCKED", then each
`blockedTrackers` pair, the vendor with its host, or the host alone for a
tracker that is not on the list. Esc, a click outside it, another
conversation or the link again close it (`ReaderModel.trackersPopover`).

Hovering a link in a message (or giving it keyboard focus) shows, after
0.3 s, its destination at the bottom-left of the reading pane or mail tab
(Figma 201:24158): the address without its scheme, cut in the middle so the
host and the end of the path stay (at most 480 wide), and, when `cleanLink`
will remove tracking parameters, the cleaned address with "tracking
removed". Only `http`/`https` links get a label; it hides when the pointer
leaves the link or the body. WebKit has no public hover callback, so
`LinkHoverScript` adds an app-owned user script in its own isolated content
world, main frame only: it listens for pointer and focus events and posts
only the link's absolute address (or an empty string) to one message
handler registered in that world alone. The mail's own JavaScript stays off
(`allowsContentJavaScript` does not cover user scripts), its
Content-Security-Policy is unchanged, the page cannot see the script or
its handler, and the app accepts only a bounded string from that world's
main frame (tested in a real web view by `LinkHoverWebTests`). Every message
web view has the script; in the compose preview it has nobody to report to,
so nothing is shown.

The context menu is WebKit's own, adapted by `ImageMenuController` before it
shows. On an image, "Open Image in New Window" opens the image in its
default app (Preview) and "Download Image" saves it to Downloads under a
name not yet taken (`original.png`, `original 2.png`; `image.png` for an
inline image), after which the Dock's Downloads stack bounces. The bytes
come from the message for an inline image, and over the network without
cookies or cache for a remote one (only loaded, and so only in the menu, when
remote content is allowed); the file's extension comes from the image type,
files are quarantined, and an SVG is saved but never opened. A remote image
is read as it arrives and refused once it passes 64 MB (or at once when the
server announces more), with 120 s for the whole download. A failure plays
the alert sound. WebKit does not say which image was clicked, so both items
send its own open-image action and take the address it then passes to the
UI delegate; no window is ever made. Items that cannot work in a message
are removed: "Open Link in New Window" ("Open Link" opens the browser),
"Download Linked File", Reload, Back and Forward. An image that did not load
(blocked remote content, an inline image the message lacks, a failed
download) is drawn as a placeholder and WebKit still offers both image items
for it; they are removed too, since there is nothing to open or save and
asking would fetch a remote image the reader has not allowed. WebKit offers
"Copy Image" only for an image it has, which tells the two apart; a
placeholder with nothing else under the pointer has no menu.
`RIMU_SNAPSHOT_TRACKERS=1` opens the open message's trackers popover,
`RIMU_SNAPSHOT_WHY=1` its (i) popover,
`RIMU_SNAPSHOT_REMOTE_POPOVER=1` the remote content popover of an
always-allowed sender's message (with `RIMU_SNAPSHOT_ALWAYS_SENDER=<address>`
on a copy of the data), and
`RIMU_SNAPSHOT_LINK_HOVER=<url>` shows the label for that address after
the keys; `RIMU_SNAPSHOT_WINDOW_SIZE=1440x900` sizes the main window first.
The compose preview uses the same locked-down web view; it has no message, so
its `rimu-cid:` requests are answered "not found".

### Design

The views follow the Figma file (page "Screens",
"Main window" frame; components on "Components"). Colours are the "Rimu
color" variables in `Palette`, resolved from the active theme (see Themes), text styles are in `Typography`, and the icons
are the `icon/<name>` components: each has an optional facet (filled with
icon/facet) and lines (stroked 1.25, mitred, butt caps). To refresh the icons,
read every `icon/*` component on the Components page with the Figma plugin API
(child vectors' `name`, `x`, `y` and `vectorPaths[].data`, skipping the
"v1"/"unused" sets) into `scripts/icons.json`, then run
`python3 scripts/gen_icons.py`, which replaces `Icon.swift` once the new file is
complete. Do not edit `Icon.swift` by hand: a test compares it with the
generator's output.

### Account icons

Every account has a line icon (Figma "Account icon": the icon at 14 pt in a
16 pt box, lines text/secondary) or, when the user picked one, a coloured
shape in the same place (Figma "Account shape": 12 pt in the same box), never
both. `AccountIconView` draws it wherever the account is named: the
sidebar's account rows, message rows in lists that span accounts, the
thread's location line, Activity rows, the From line of compose and quick
reply and its menu, the Move picker, the Outbox, "New mail from" and the
account rows in Settings. The sidebar status row has no account icon. The status row has line
icons of its own instead of coloured dots (14 pt, text/secondary): a check
when up to date, refresh while syncing and before the first sync, cloud-off
when offline, the alert for other failures; only the alert of an account
problem (two lines, with "Fix") is in status/danger. The sixteen icons, in the
picker's order, are mail, user, briefcase, home, building, cap, code, book,
heart, globe, cart, bank, flag, bolt, star and key (`AccountIcons.choices`).
An account without an icon gets the first one no other account uses (mail
when all are used); on the first run that gives the existing accounts their
icons in sidebar order.

The six shapes are circle, ring, square, diamond, triangle and cross
(`AccountShapeKind`), the six colours blue, green, amber, coral, pink and
violet (`AccountShapeColor`, the `marker/*` tokens). No account gets a shape
by itself. The first shape picked for an account takes the first colour no
other account's shape has (blue when all are used); picking another shape
keeps the colour, and picking an icon removes the shape. In Mono the six
colours are one grey, so only the shapes differ.

Settings > Accounts has the "Icon or shape" field between the Label field and
the Name and Email row (Figma "Icon or shape field"): a row of the icons in
28 pt cells and under it a row of the shapes, one choice across both. While a
shape is chosen the six colours follow it on its row, after a divider. A click
chooses and saves at once, and with the keyboard on the icons, the shapes or
the colours the left and right arrows move the choice along them (from the
first cell when none of them is chosen).

`AccountIconStore`, one shared instance that every `AccountIconView` reads,
keeps the choices in `UserDefaults`, so a choice repaints every window: the
icons in `accounts.icons` (account id to icon name), the shapes in
`accounts.shapes` (account id to "circle.blue"; unknown values are skipped).
An account keeps its icon in `accounts.icons` while it shows a shape, so a
version without shapes still finds it. Like other settings of the app,
neither is in a backup.
`RIMU_SNAPSHOT_ACCOUNT_SHAPES=circle.blue,-,triangle.coral` shows shapes in
sidebar order (`-` keeps the icon) in a snapshot run, in memory.

### Sidebar

Whether the sidebar shows, its width (200 to 320, 232 at first) and the
message list's (280 to 560, 380 at first) are kept in the app's preferences
(`MainColumns`) and are the same at the next launch.

In a window narrower than 1100 (Figma "Reading view, small window") the
sidebar has no column, so the list and the message keep their room; at the
larger text sizes that width grows with what the message needs (about 1246 at
Larger). A list dragged wide is drawn narrower while the message would not be
readable beside it. In a narrow message an invitation's actions wrap, the
Outbox strip's links go under its text, and the reply row drops its keycaps
before it cuts a title. The
toolbar's sidebar button opens it over the list; the button in the sidebar,
a click beside it, Esc and choosing a mailbox or saved search close it. The
choice made in a wider window comes back with the room. The window's
smallest size is 900×560. For snapshot runs `RIMU_SNAPSHOT_SIDEBAR=over-list`
with `RIMU_SNAPSHOT_WINDOW_SIZE=900x560` opens it.

The top group holds the unified smart mailboxes. Under "Accounts" each
account is a disclosure row (chevron, account icon, name, inbox unread count);
clicking it only expands or collapses it. Accounts start collapsed and the
expanded ones are remembered in `UserDefaults` (`sidebar.expandedAccounts`).
An expanded account lists its Inbox, Starred, Drafts, Sent, Archive ("All
Mail" for Gmail's), Spam and Trash (those it has), then a "Labels" (Gmail,
`usesLabels`) or "Folders" header over the server's folders. The header opens
and closes the list (closed, it shows the number of labels); lists start
closed. Labels are a tree split on the server's hierarchy delimiter ("/"
until the bridge reports it per mailbox, `MailboxInfo.hierarchyDelimiter`;
Gmail's "[Gmail]/" prefix is not a parent): "Clients/Acme" is a row
"Acme" indented 14 under "Clients", siblings sorted alphabetically. A parent
has a chevron at its right end that shows or hides its children (parents start
closed); clicking the rest of the row selects it. A parent that is not a label
of its own (only "Alarm.com/[Notion]" exists) still selects: it lists the mail
of every label under it at any depth (`mailboxesConversations`, paged like any
list, each row acting through its own mailbox), titled "Work · Alarm.com",
with no unread count. Hiding the selected label
keeps it selected. The open lists and parents are remembered per account in
`UserDefaults` (`sidebar.expandedFolderLists`, `sidebar.expandedLabels`).
Choosing a mailbox shows it; the toolbar reads "Work · Invoices".
`RIMU_SNAPSHOT_LABELS=collapsed` (or `open`, `parent-collapsed`, `virtual`)
shows the Figma sample labels in memory for a snapshot.

### Mailbox menu

A right-click on a sidebar row that lists mail (a unified mailbox, an
account's own mailbox, a label or folder, a parent row) has "Mark All as
Read" at the top of its menu (Figma "Message list, answered marks and mailbox
menu"; `AppModel+MailboxActions`, `MailboxScope`), above the folder lines
where the row has them. It marks every unread message the row lists at that
moment, as one batch of the core (`BatchService`): the toast says "Marked 24
as read" and Undo takes back the whole batch, also once the server knows. It
works offline. The command palette has the same command for the shown
mailbox. `RIMU_SNAPSHOT_MAILBOX_ACTION=mark-read` does it in a snapshot run
(on a copy of the data).

The menu of a Trash (the unified one or an account's own) also has "Empty
Trash…", disabled while it is empty; the palette has it while a Trash shows.

### Deleting for good

Mail in Trash is deleted for good, and only after a question (Figma "Trash"
and "Empty Trash confirmation"; `AppModel+Deletion`, `DeletionModel`,
`DeletionText`, `DeletionDialog`):

- **Empty Trash…** stands over the list of a Trash, right of what it holds
  ("1,284 messages · 412 MB", counted by the core off the main thread;
  `EmptyTrashRow`), in the sidebar menu and in the palette. It asks "Empty
  the Trash?".
- **Delete for Good…** is what the delete command (`#`, Delete) and the row
  menu's line are for a row listed in Trash; the menu has no spam line there.
  It asks "Delete this conversation for good?" (a search result: "this
  message"; a selection: "3 conversations", or "3 messages" in search
  results). In a selection with mail from
  elsewhere the command moves that mail to Trash and leaves the rest.

The dialog (`ConfirmationDialog`, shared with the folder delete
confirmation) shows in the window the command was given in, also a message
window. Each window has its own question with its own answer
(`WindowQuestion`): one never replaces or closes another, a window that closes
takes its question along, and a quit's question stands in front of the main
window's, which is there again after its answer. Cancel, Esc or a click on the
dim cancels; Return does nothing. What
is deleted is the plan the dialog counted, so mail that arrives in Trash
meanwhile stays. The rows go at once, the next conversation opens, and the
toast ("Deleted", "Deleted 46 messages") offers Undo for its five seconds:
the server is told after that, and then nothing brings the mail back. Mail
whose move to Trash the server has not confirmed yet is left out.
`RIMU_SNAPSHOT_MAILBOX_ACTION=trash` (or `empty-trash`, `delete`, `deleted`)
shows these states in a snapshot run (on a copy of the data).

### Folders and labels

Labels (Gmail) and folders (other accounts) are made, renamed and deleted
from the sidebar (Figma "35 · Folder management"; `AppModel+Folders`,
`RowMenu+Folders`, `FolderEditModel`, `FolderDeleteText`,
`FolderDeleteDialog`). A right-click opens the app's row menu, with a 2 pt
accent ring on the row. Under "Mark All as Read" (see Mailbox menu) it has:

- a label or folder: "New Label Inside…" ("New Folder Inside…"), "Rename",
  "Delete…";
- Inbox, Sent, Drafts, Archive, Spam, Trash and All Mail cannot be renamed or
  deleted: on Gmail they have no folder lines, elsewhere only "New Folder
  Inside…";
- the "Labels" or "Folders" header and the account row: "New Label…"
  ("New Folder…").

These changes are made on the server and only while the account is
connected: offline, while the account's live connection is down or its
sign-in has expired, every folder line is shown disabled. Nothing is queued.

**Naming.** "New … Inside…" and "New …" open a row in place (the parent and
the list open to show it) holding "New Label" or "New Folder", selected;
Return or a click elsewhere creates it, Esc or an empty name cancels.
"Rename" turns the row itself into the same field; sublabels move with it,
and the remembered open state (`sidebar.expandedLabels`) and the selection
follow the new path. Saved searches are read again after a rename.

**Deleting.** An empty label or folder (no conversations, sublabels or rules
that use it) is deleted at once. Otherwise a confirmation over the dimmed
window asks first: "Delete the label “Receipts”?" with "Its 128
conversations lose this label and stay in All Mail." (a folder: "Its 128
conversations are deleted from the server. This can’t be undone.", with its
subfolders named or counted: "Its subfolder “Acme” and 342 conversations
are deleted from the server."), and, after a blank line, the rules that use it
("2 rules move mail to this folder. They stop working until you pick
another folder."; a label: "… add this label …"). Cancel, Esc or a click on
the dim cancels; Return does nothing, so it never deletes. After a delete,
open tabs on it close and, if it or a mailbox under it was shown, the
account's Inbox is shown instead.

**Toasts.** 'Label “New Label” created', 'Renamed to “Receipts 2026”' and,
for an empty one, 'Label “Receipts” deleted' offer Undo (delete, rename
back, make again); a delete that took mail says 'Folder “Receipts” deleted'
without Undo. A refusal leaves the rows as they were and shows the error
toast without Retry: "Create failed: <reason>", "Rename failed: …",
"Delete failed: …". A name already used in the same place is refused before
anything is sent ("Create failed: a folder with this name already exists
here"): on Gmail, letter case does not make another name ("projects" beside
"Projects"), elsewhere it does; "Inbox" in any case is never a new top-level
name. Renaming a label to its own name in another case is left to the server.

**When a folder goes.** A folder deleted here, or deleted elsewhere and
dropped by a sync, is let go of everywhere after the sidebar's next load
(`VanishedMailboxes`, `AppModel+VanishedFolders`): if it, a parent row whose
labels all went, or the open conversation's folder was shown, the account's
Inbox is shown (behind a conversation tab that stays in front); tabs and
windows opened from it close; its row menu, name field, delete confirmation
and a Move or Label picker of its conversations close, and other pickers,
the command palette's "Go to" and the rule editor drop it (an action that
named it has none until another is chosen); the open state of parents that
went is forgotten; and Undo of "created", "renamed", of a delete inside it
and of a removed rule that files into it leaves the bar and `z` / `⌘Z`.
An id the sidebar lists under another account or name than before, without
a rename made here, counts as a folder that went, so held state never
reaches another folder through a reused id. Folder changes and actions
through a folder no longer listed are refused before anything is sent
("Rename failed: mailbox not found", "This message has no mailbox to act
on."); Undo of a move out of it says "Too late to undo".

VoiceOver gets each row's enabled menu lines as actions plus Show Menu; the
name field is labelled "Name of the new label" (or "Name of <name>"); the
confirmation is a labelled modal group that takes VoiceOver's focus and gives
it back. Not done: drag and drop, subscribing or hiding folders, reordering,
and queueing changes while offline.

`RIMU_SNAPSHOT_FOLDERS=<state>` (`menu`, `menu-role`, `menu-header`,
`menu-offline`, `naming`, `renaming`, `confirm`, `confirm-subfolders`,
`confirm-rules`, `toast-created`, `toast-renamed`, `toast-deleted`,
`toast-deleted-mail`, `failed`) shows a state over the sample labels in memory,
calling nothing on the server; `RIMU_SNAPSHOT_FOLDERS_KIND=label` or `folder`
picks the wording. Menus are opened by a real right-click:
add `RIMU_SNAPSHOT_RIGHT_CLICK_AT=<x>,<y>` at the row.

### Saved searches

Under the accounts the sidebar lists the saved searches (Figma "23 · Saved
searches"; `SavedSearchesModel`, `AppModel+SavedSearches`, the core's
`saved_search` table). The section shows only while there is at least one,
or one is being named. A saved search is a query plus the order of its
results, and that pair is what identifies it: the same query can be saved
once for each order, and two saved searches may share a name (rename one to
tell them apart). They are kept on this Mac only, in the order they were
saved; rows have no count and cannot be dragged.

- Save: while search results are shown for a search that is not saved in the
  order on screen, the filter bar shows "Save search" with its key, left of
  Sort (`Cmd+S`, also Mailbox › Save Search and the palette). It shows the
  sidebar if hidden and adds a row at the end of the section as a name field
  holding the query, all selected. Return keeps the name (an empty one
  becomes the query), and so does the field losing the keyboard; Esc saves
  nothing. Single-key shortcuts are off while the field is open.
- Open: a click puts the query in the search field and shows its results in
  its order. The row is selected whenever the query and order on screen are
  its own, however the search was reached; changing Sort leaves it and
  brings "Save search" back.
- Right-click (or Control-click): the app's menu with Rename and Remove, a
  2 pt accent ring on the row; the search is not opened. Rename turns the
  row into the name field (an empty name keeps the old one). Remove shows
  the toast "Removed <name>" with Undo, which puts the row back in its
  place unless the same search was saved again meanwhile.

`RIMU_SNAPSHOT_SAVED_SEARCH=save` (or `naming`, `opened`, `menu`,
`renaming`, `removed`) with `RIMU_SNAPSHOT_SAVED_QUERY=<query>` shows the
Figma states in memory for a snapshot; `RIMU_SNAPSHOT_SAVED_KEYS=<keys>`
then types into the open name field (Return there stores the search for
real), and `RIMU_SNAPSHOT_RIGHT_CLICK_AT=<x>,<y>` right-clicks a point of
the window, such as a saved search's row. A snapshot run cannot press menu
keys, so `Cmd+S` itself is covered by `SavedSearchesTests` and the menu
listing in `5-menu-keys.txt`.

### Search field

The field turns bg/surface with an accent outline and ring while it has the
keyboard (as AppKit reports it, so focus given with `/` counts), and its
keycap then reads "esc". With results shown, Arrow Down moves the keyboard to
the list and opens the first result; the query and results stay, and `j`/`k`
or the arrow keys move through them.

While the field has the keyboard, a hint panel opens under it (as wide as
the field, after the Figma "Search, operator hints with the new filters",
"completing a person" and "date values" frames). Empty, or after `/`, it
lists the operators ("FILTERS": `from:`, `to:` (To or Cc), `bcc:`,
`subject:`, `has:attachment`, `filename:`, `after:`/`before:`,
`older_than:`/`newer_than:` (by age), `larger:`/`smaller:` (by size), `in:`,
`account:`, `is:unread`/`is:starred`, `is:answered`/`is:forwarded`,
`is:snoozed`, `"exact phrase"`, `-word`, `a OR b`, `(a OR b) -c`); Enter or
a click inserts the operator part (`from:`, `has:attachment` and
`is:snoozed` whole, the quotes or the parentheses with the caret between
them, `-`, ` OR `) and keeps the keyboard in the field. Typing the start of
an operator narrows the list; anything else closes it. After an operator
the panel lists values: people from mail history for `from:`, `to:`, `cc:`
and `bcc:` ("PEOPLE", ranked as recipient autocomplete, 80 ms after typing; the
address is inserted), `today`, `yesterday`, `7d`, `30d` and the current
month, day and year for `after:`/`before:`, a few ages and sizes for
`older_than:`/`newer_than:` and `larger:`/`smaller:`, the folders and labels
of all accounts (those of an `account:` already typed and not excluded) for
`label:`, and the same plus `all` for `in:`, the account addresses for
`account:` (the core matches an address fragment), the states for `is:` and
`attachment` for `has:`; an alias (`since:`, `folder:`, `size:`) has the
values of its operator. Enter, Tab or a click completes the highlighted value
(quoted when it has a space or a parenthesis) and adds a space.
In a group the panel works as outside it: it opens after `(` with every
operator, the parentheses at the edges of a word stay when it is completed,
and the caret stays inside. Behind a text operator (`from:(anna OR …`) every
word is a value of that operator (`SearchHintWord`). In a window too low for
the whole list its rows scroll (`SearchHintRowsView`).
Up/Down move in the panel; Esc closes it (typing opens it again) and a
second Esc clears the search as before; with the panel closed Arrow Down
goes to the results. With no panel open, Enter runs the search at once with the text as typed
(otherwise it runs 120 ms after typing). Relative dates resolve in the
Mac's time zone (`searchSorted` gets its UTC offset). The model is
`SearchHints`/`SearchHintPanel` (pure, tested); the caret comes from the
field editor through `SearchCaretBridge`.

While results are browsed, the words the search matched are highlighted
(Figma "02 · Search results", light 10:352, dark 22:3010). The core says
which words (`SearchResults.highlight`: the typed words with their stems,
completions and typo corrections, per place; `from:anna` lights up the
sender only), so a mistyped `invoce` lights up "Invoices" whole. Text the
app draws shows a match in text/accent Semibold, no background
(`MatchedText`, `MatchText`): the row's sender, subject and snippet, and in
the conversation opened from a result its subject, sender names, collapsed
messages' previews and attachment names. In a message body a match keeps
its colour and weight and gets the highlight/match background (the core
wraps it in `<mark class="rimu-match">`; `ThemeStyle` passes the token as
`--rimu-highlight-match`, the light value on the paper card). A result
found by meaning alone is not highlighted, in its row or when opened. The
highlight lasts while the search does, in the reading pane and in a tab
opened from a result (`ReaderModel.highlight`); clearing or changing the
search renders such a tab again without it.

Search results show a filter bar under the toolbar with the "Sort:" chip on
the right (Figma "Search results, sort menu"); its menu offers Relevance,
Newest first and Oldest first (Up/Down, Return or a click, Esc or a click
outside to close). The order is kept while you refine the query and goes
back to Relevance when the field is cleared. `RIMU_SNAPSHOT_SORT_MENU=1`
opens the menu in a snapshot run.

The filter bar's chips (Figma "Filter chip", states board "Search · chips,
groups and footer states") are always derived from the field's text
(`FilterChips`, pure): on the left one accent chip per operator in order of
appearance (`from`, `to`, `cc`, `bcc`, `subject`, `body`, `attachment`,
`filename`, `has:attachment`, `in`, `label`, `account`, `after`, `before`,
`newer_than`, `older_than`, `larger`, `smaller`, `is`;
aliases such as `f:`, `folder:`, `since:`, `newer:` or `size:` show the
canonical name). A chip stands for a filter that holds on its own, so taking
it out changes nothing else: words, phrases, exclusions with `-` or `NOT`,
everything in parentheses, values the core does not accept (they are searched
as text) and anything joined by `OR` get none and stay as typed.
`SearchQueryReader` reads the text for this as the core's lexer does
(`crates/rimu-search/src/lexer.rs`; change both together), also with
parentheses and quotes that do not match. After the operators comes one
"typed → used" chip per word the core corrected. The x
removes the operator from the text (a correction's x puts the word back
quoted, so it is searched as typed); the search runs again as when typing.
Clicking a chip selects its value in the field and opens its value list
(people, dates, ages, sizes, folders, accounts, flags), or for `has:attachment` and the
free-text operators selects the token; a correction's body puts the
corrected word in. After a 1×16 divider come grey chips "has: attachment",
"in: any folder", "account: all" (two or more accounts) and "after: any
time" (no operator for dates or ages typed), each hidden once its operator is typed: `has` adds `has:attachment`,
the others add the bare operator and open its list. The bar stays one
line: grey chips drop from the end first, then the query chips scroll,
clipped 10 before Sort (`FilterBarLayout`). Chips are mouse-only.

By relevance, results come in two groups headed "Best matches" (word
matches, corrected words included) and "Similar in meaning" (found by
meaning alone); with no meaning-only hit there is no heading, with only
those just "Similar in meaning" (`RelevanceGroups`). Newest and Oldest
first keep the date headings with both kinds mixed. Under the results, in
every order, the key hints stay fixed: "↑↓ select", "Enter open", "⌘ Enter
open in tab", "esc clear" (hidden with no results). `⌘ Enter` on a selected
result opens it in a tab, like `Shift+O`.
`RIMU_SNAPSHOT_SEARCH_SAMPLE=<typed>:<used>[,…]` marks the last third of
the results meaning-only and shows those corrections in a snapshot run (an
empty value keeps the core's corrections); `RIMU_SNAPSHOT_SEARCH_SORT=newest`
shows them newest first.

### Tabs

Tab 1 is always the mailbox (list and reading pane). `Shift+O` opens the
selected conversation in a new tab, and so does an Option-click on a row
(Cmd-click selects, see Multiple selection); opening any row of a
conversation that already has a tab shows that tab. A mail tab is the same
reading pane over its own reader, without the list and with 200 pt at the
sides: thread header, earlier messages collapsed, the first unread (or the
newest) expanded, the same expand, collapse, `n`/`p` and mark-read
behaviour, the remote content note and the quick reply. A search hit opens
its conversation with the hit expanded. Archive and trash in a mail tab act on
its conversation and close the tab (with undo); `j`/`k` do nothing there. The
toolbar shows the subject. The tab bar appears under the toolbar once a mail
tab is open; `Cmd+1` is the mailbox, `Cmd+2`…`Cmd+8` the next tabs, `Cmd+9`
the last tab, `Cmd+W` closes the shown mail tab (on the mailbox tab it closes
the window as before). With many tabs they share the width from 220 pt down
to 124 pt and an "All tabs" button (chevron) follows them; it opens a menu
under the tab bar listing every tab with its icon, title and Cmd-number (the
shown tab highlighted; Up/Down, Return or a click to switch, Esc or a click
outside to close; up to twelve rows, then it scrolls); below 160 pt
the "⌘n" keys hide and only the shown tab (or the one under the pointer)
shows its close icon; past 124 pt the bar scrolls and keeps the shown tab in
view.

### Quick filters

After a mailbox's title the toolbar shows three icon buttons (Figma "43 ·
Quick filters"; `QuickFilter`, `QuickFilterButtons`, `AppModel+QuickFilters`,
the core's `list_conversations_filtered`): **Unread** (envelope),
**Starred** (star) and **Attachments** (paperclip), each named by its
tooltip. A click switches a filter on (the button's Active state), another
click switches it off. Filters that are on together must all hold. A
conversation is listed when one of its messages in that mailbox matches, and
its row, the day headers and the order are the same as without filters. The
buttons take no room from the list; in a narrow title area the title
shortens and the buttons keep their size.

- The buttons show for every mailbox and unified mailbox except Drafts, and
  not with search results or the Outbox (search has `is:unread`,
  `is:starred` and `has:attachment` in its own filter bar), nor while the
  toolbar's title is a mail tab's subject.
- Switching a filter closes the open conversation and starts the list from
  the top. Opening another mailbox switches every filter off.
- A conversation opened under a filter stays listed when it stops matching
  (a message read under "Unread"), through refreshes, until a filter is
  switched or another mailbox is opened; archiving or deleting it still
  takes it away (`MessageListModel.keptThreads`).
- With nothing to list, the list shows one line: "No unread mail", "No
  starred mail", "No mail with attachments", or "No matching mail" for
  several filters.
- No keys. Mailbox › Show Unread Only, Show Starred Only and Show Mail with
  Attachments Only switch the same filters, and so does the command palette.

`RIMU_SNAPSHOT_QUICK_FILTER=unread` (or `starred`, `attachments`, or several
with commas) switches filters on for a snapshot, before the keys.

### Find in message

`Cmd+F` opens a bar over the reading pane that finds words in the messages
being read (Figma "53 · Missing features"; `FindBar`, `FindInMessageModel`,
`AppModel+Find`): a search field with the keyboard in it, "1 of 2" or "No
matches", and the Previous and Next buttons. It pushes the conversation
down. Every match has `highlight/match` behind it and the current one an
`accent/default` outline; the pane scrolls to it, with the match in the
middle, when it is not in view.

- Return and `Shift+Return` in the field, `Cmd+G` and `Shift+Cmd+G`
  anywhere, and the two buttons go to the next and previous match, around
  the ends. Esc closes the bar and takes the marks away; `Cmd+F` in an open
  bar puts the keyboard back into its field. The three commands are in the
  Edit menu, with the same keys in every shortcut preset.
- The expanded messages are searched, in their order on screen; collapsed
  rows, headers and attachments are not. A message expanded or collapsed
  meanwhile is counted or left out at once. Words in a folded quote count, and
  going to one opens the quote.
- Case and accents do not matter, any white space is one space, and a match
  may run through several elements of a paragraph but not into the next one.
  Text the mail hides is not found. A body is marked up to 5,000 times.
- The marks of the search the message was opened from are not drawn while the bar has words.
- The bar belongs to its conversation: another one closes it. Mail tabs and
  message windows have a bar of their own; the source windows keep the
  system's find bar.

The words are found by `FindScript`, which runs in an isolated content world
like `LinkHoverScript`; page JavaScript stays off. The words reach it as an
argument, never as script text. It wraps the matches in elements with inline
styles that move nothing, and puts the document back as it was.

`RIMU_SNAPSHOT_FIND=<words>` (or `<words>:<n>` for the nth match) opens the
bar for a snapshot, after the keys.

### Threaded list

A conversation row of several messages shows a chevron after its count;
clicking it (or Right on the selected row) expands the conversation in place
without selecting it: one child row per message, oldest first, joined by a
guide line ("You" for your own messages, "Draft" for a message in a Drafts
mailbox, unread ones in Semibold with the
small unread mark). The messages are loaded with `threadMessages` off the main
thread and reloaded with the list, which keeps expanded conversations
expanded (not saved across launches). Clicking a child opens its conversation
with that message expanded; the conversation row is then not drawn selected.
Commands on a selected child (archive, trash, star, read, `Shift+O`) act on
its conversation as for the conversation row; `r` and `a` reply to the
expanded message. Left collapses the conversation (from a child it selects the
conversation row). Search results and local drafts stay single rows.

### Message windows

A double-click on a list row (a conversation, one of its message rows or a
search hit) opens the conversation in a window of its own, after the Figma
"Message window": 904 by 860 at first, a 52 pt title bar with the subject
centred and the traffic lights placed as in a compose window, then the same
reading pane a mail tab shows, over its own reader, with 48 pt at the sides.
The first click of the double-click has already shown the row in the reading
pane, so nothing waits for the second. Only an unmodified click counts:
Cmd-, Shift- and Option-clicks keep their meaning however fast they come
(`RowClick`). Double-clicking a conversation that already has a window
brings that window forward; a conversation can have a tab and a window at
once.

`MessageWindowCenter` keeps the windows' conversations (each a `MailTab`
outside the tab bar) and queues the windows for the main window to open, as
`ComposeCenter` does for drafts. While a message window has the keyboard
(`WindowKeyObserver`), commands act on its conversation: `e`, `#`, `s`,
`Shift+U`/`Shift+I`, `n`/`p`, `r`/`a`/`f`, the quick reply, `z` and the menu's
commands. Archive and trash close the window, with undo. The commands that
drive the main window (`j`/`k`, `/`, `Cmd+K`, `v`, `l`, selection, `Shift+O`)
do nothing there (`AppModel.runsInMessageWindow`), and `Cmd+W` closes the
window. Live updates, remote content rules, outgoing rows and removing an
account reach message windows as they reach mail tabs. A message window
restored at launch closes itself, since its conversation is no longer open.

### Multiple selection

In a mailbox, a smart mailbox or search results (not the Outbox or Drafts),
Cmd-click toggles a conversation (a child row's Cmd-click selects its
conversation), Shift-click selects the range from the cursor, `x` toggles the
cursor row, `Shift+J`/`Shift+K` and Shift+Down/Up extend or shrink from the
anchor, and `Cmd+A` selects every conversation (loading the rest of the list
first; when that fails or another list is chosen meanwhile, the selection
stays as it is). Esc clears and puts the cursor back on the conversation the reading
pane shows (`Shift+J` and the like move the cursor without opening anything),
or opens the cursor's row when that conversation left the list; a plain
click, `j`/`k`, changing mailbox, searching or reloading also clear it. A selected row has the
bg/selected fill and a 32 pt accent circle with a check in place of its
avatar (rows without avatars show neither); the cursor keeps its outline
(see Accessibility) and its fill only while selected. With two or more selected the reading pane shows
"N conversations selected", the bulk buttons (Archive `e`, Delete `#`,
Move `v`, Mark read `Shift+I` or Mark unread `Shift+U` when all are read,
Star `s` or Unstar when all are starred) and an "esc clear" hint; the mail
keys act on the whole selection. Each bulk action is one undo (`undoAll` over
every action id) and one Activity row ("Archived 3 conversations", "Moved 3
conversations to Trash", "Moved 3 conversations to Invoices", "Marked 3 as
read", "Starred 3", singular forms for one); delivery is scheduled once per
account. In search results each selected row is its one message: Archive,
Delete, Spam and the read marks leave the rest of its conversation alone, and
the wording counts messages ("Archived 3 messages"). What a row stands for is
settled where the command is given (`CommandPlace.scope`, `RowScope`). Only
Move and Label, whose picker says "conversation", and Snooze take the whole
conversation there too: the bridge has no call for one message. A partial failure keeps what succeeded (undoable) and shows the
"<Command> failed: …" notice. After archive, delete or move the selection
clears and the cursor goes to the row above the removed ones while unread
mail remains above them, else to the row after the last removed one.

`v` opens the Move picker (also for the single cursor conversation, "Move 1
conversation to…"): a 560 pt card in the palette's place with the account
name, then Inbox, the archive, the labels ("Parent / Child"), Spam and Trash,
without the rows' current mailbox, fuzzy-filtered as you type; Up/Down,
Return to move, Esc to close. Across two accounts Move is shown at 40% and
`v` does nothing. The bridge call is `moveThreadTo`. Both the picker's
field and the command palette's take the keyboard through AppKit
(`TextFieldFocuser`), because an open message's web view keeps it otherwise.
Both pickers also open from the Message menu ("Move" and "Label", after
Snooze) and from the palette. The menu items are disabled where the keys do
nothing: across two accounts, and Label outside Gmail.

`l` opens the Label picker on Gmail accounts (Figma "17 · Labels"): the same
card with a tag icon, "Label N conversations…", the account's labels only,
and a check on the labels every conversation already has. Return adds the
highlighted label and the conversations stay where they are; on a checked
label it takes the label off instead (the footer says "add" or "remove").
The undo bar reads "Added Invoices" / "Removed Invoices" ("Added Invoices to
3 conversations"). Taking a label off in that label's own list removes the
rows from the list. Other accounts have no Label picker (the palette says
"Gmail only"): a message lives in one folder there, so Move is the tool.
Bridge calls: `threadLabels`, `addThreadLabel`, `removeThreadLabel`.

In either picker, text that matches nothing offers one row, "Create “name”":
Return creates the folder or label on the server (`createMailbox`, a short
connection of its own; "Clients/Acme" nests it) and then moves or labels as
usual. A refusal shows "Create failed: …".

`v` and `l` also work in a mail tab, on the tab's conversation; a move closes
the tab as archive does.

On Gmail the thread header shows a chip per label after the meta line
(`LabelChip`; not the mailbox the conversation is seen in, which the meta
line names). `AppModel.loadLabels(for:)` reads them when a conversation
opens and after every change.

### Answered and forwarded marks

A row whose message was answered or forwarded shows a 12 pt arrow for each
between the chevron and the paperclip (Figma "Message row", Answered and
Forwarded; `RowMark`, `RowMarkView`), in every list that has message rows,
search results included. A conversation row has the marks of its newest
received message; the core decides that (see "Answered and forwarded marks"
in the architecture notes). The child rows of an expanded conversation have
none.

### Right-click menu

A right-click (or Control-click) on a list row opens the app's own menu at
the pointer (Figma "19 · Message list menu"; `RowMenu`, `AppModel+RowMenu`,
`RowMenuView`). It is drawn by the app, not by AppKit, so it shows the
single-key shortcuts as keycaps and follows the theme.

- One conversation, a search result or a child row of an expanded
  conversation: Reply, Reply All, Forward | Open in New Tab, Open in New
  Window | Mark as Read or Mark as Unread, Star or Unstar | Archive, Move to
  Trash, Move to Spam (Not Spam in a Spam folder), Move…, and Label… on
  Gmail accounts | Print…, Save Message…, Show Headers, Show Raw Message |
  Block Sender, or Unblock Sender for a sender
  already blocked (no such line when the row's sender is unknown or one of
  the user's own addresses).
- Several selected, when the click is inside the selection: Mark as Read or
  Unread, Star or Unstar | Archive, Move to Trash, Move to Spam (or Not
  Spam), Move…, Label…, by the Bulk actions' rules (Move… and Label… are
  disabled across accounts). There is no sender line.
- In Trash both have "Delete for Good…" in place of Move to Trash and Move
  to Spam (see Deleting for good).
- An Outbox row that is not going out yet: Cancel send, which moves the
  message to Drafts as the pane's Cancel does. A row that reads "Sending…"
  has no menu. Drafts have none either.

The click does not open the row, mark it read or change the selection: a row
outside the selection gets a 2 pt accent ring and the items act on it alone.
On the open row the items run the keys' own commands; on any other row
Archive, Move to Trash and the read and star items run as a bulk action over
that one row (the open conversation stays; a search result is its one
message, opened or not), and Reply, Reply All and Forward
open a compose window. On a child row those three answer that message and
the rest acts on its conversation. Up/Down move, Return or a click chooses,
Esc or a click outside closes; single-key shortcuts are off while it is open.

SwiftUI has no right-click gesture besides the system context menu, so the
list watches the window's mouse-downs (`RowRightClicks`): each row lays an
invisible marker view behind it and a context click inside the list is
matched against the markers' frames. `RIMU_SNAPSHOT_RIGHT_CLICK=<n>`
right-clicks row n in a snapshot run.

### Printing

Figma "20 · Print" (346:43436). **Print…** (`Cmd+P`) prints one message: the
one a reply would answer (the focused message once `n`/`p` were used, else
the newest expanded one). **Print Conversation…** (`Option+Cmd+P`) prints
every message of the open conversation, oldest first, on continuous pages.
Both are in the File menu and the command palette and work in the main
window, a mail tab and a message window; the right-click menu's Print…
prints the clicked row's message without opening it. Several selected
conversations are not printed, and in a compose window `Cmd+P` stays the
preview toggle.

The page is always white with black text, whatever the theme: the subject
(17 pt Semibold), the rows From, To, Cc, Date and Attachments (names and
sizes; 10 pt, each only when it has something to show), a thin rule, then
the mail as its sender designed it, backgrounds included. A conversation
shows the subject and "N messages" once, then each message under a rule
with its own rows. No avatars, no app name, no page header, footer or page
numbers; the paper's margins are 54 pt. Plain-text and Markdown mail print
at 11 pt. Search highlights are not printed (the bodies are rendered again
for the print).

Remote images print only where they are loaded on screen (loaded once, or
the sender is always allowed); blocked images print as their placeholders
and trackers stay blocked. A conversation's page has one content policy, so
its remote images load only when every other printed message has them loaded
too or surely loads nothing (`RenderedBody.isSelfContained`).

The system's print dialog opens as a sheet on the window in use, with paper
size, orientation and scaling; **Save as PDF** is its PDF menu, and the
subject is the suggested file name. Photos go into a PDF at their full
resolution, so a mail with very large pictures makes a large file (this is
how the system writes PDFs).

How it is built: `PrintDocument` (pure) takes the core's rendered documents
apart and builds one HTML page. The app's own parts (subject, rows, rules)
sit in declarative shadow roots, which need no JavaScript, so a mail's
styles cannot restyle them. A single message stays the page's real body
(its `body` selectors keep working); in a conversation every body sits in a
shadow root of its own, so one mail's styles cannot leak into the next (a
selector on `body` then matches nothing). Preformatted lines wrap, since one
long line would make WebKit shrink the whole page to fit. `WebMessagePrinter`
loads the page into an off-screen web view with the message view's
locked-down configuration, pinned to the light appearance, and runs
WebKit's print operation; inline images are looked for in the printed
messages in order. `AppModel+Print` picks the messages and reports failures
as "Could not print: …". The printer is part of `AppEnvironment`, so tests
record jobs instead of printing. `RIMU_SNAPSHOT_PRINT=message` (or
`conversation`) prints the open message into a PDF in the snapshot folder
with no dialog; `dialog` opens the dialog and saves its picture.

Settings › Shortcuts lists both keys as "Print / print conversation" in the
Act group, before Undo.

### Saving a message and showing its source

Figma "37 · Save message and show original". Three commands take the
message Print… takes (the one a reply would answer; from the right-click
menu the clicked row's message, on a child row that message): **Save
Message…** (`Shift+Cmd+S`), **Show Headers** (`Shift+Cmd+H`) and **Show Raw
Message** (`Option+Cmd+U`), the same keys in every preset. They are in the
File menu under Print Conversation…, in the right-click menu after Print…,
in the command palette, and in Settings › Shortcuts as "Save message" and
"Show headers / raw message". With nothing open or several conversations
selected they are unavailable, for Print's reasons. Drafts and Outbox
entries are not covered.

- **Save Message…** asks where (`MessageSavePanel`, an `NSSavePanel` in the
  app and part of `AppEnvironment`, so tests answer for it) and writes the
  message exactly as it was delivered. The offered name is the subject with
  the characters a file name cannot hold replaced, plus ".eml";
  "Untitled.eml" without a subject (`MessageSourceText.fileName`). The file
  is written and marked as downloaded beside the destination and then moved
  over it, as a saved attachment is. A failure shows "Could not save the
  message: …".
- **Show Headers** and **Show Raw Message** open the message's source
  window (`MessageSourceWindow`, `MessageSourceModel`, `MessageSourceCenter`;
  one window per message, which the other command switches and brings
  forward). Its bar has the switch "Headers | Raw Message", a caption ("12
  headers, in the order they arrived", or "The message as it was delivered ·
  186 KB"), **Copy** (the showing view as text; Headers as "Name: value"
  lines) and **Save…** (Save Message…). Headers shows one row per header,
  in the order of the message, unfolded and with encoded words decoded; Raw
  Message shows the bytes as text, invalid UTF-8 replaced, with header names
  and MIME boundary lines in text/secondary. A raw message over 1 MB shows
  its first megabyte under "Showing the first 1 MB of 14 MB. Save the
  message to see all of it."
- Both views are one `NSTextView` (`SourceTextView`): the text can be
  selected and `Cmd+F` opens the system find bar over it (`Cmd+G` and
  `Shift+Cmd+G` go on). The lines between header rows are drawn by the text
  view under each paragraph.
- While a source window has the keyboard the three commands are about its
  message: the two views switch in place and Save Message… saves it.

`RIMU_SNAPSHOT_SOURCE=headers` (or `raw`) opens the source window of the
open message in a snapshot run.

### Message files

The packaged app declares .eml files as a document it can view
(`CFBundleDocumentTypes` in `Packaging/Info.plist`, rank Alternate, so it
is offered under "Open With" and does not take the files from the Mac's
mail app). A file opens in a message window read from the file alone
(`AppModel+MessageFiles`): nothing is added to the mail store or to an
account, and the file's bytes are kept in memory until the app quits.
Under the subject the window reads 'Opened from the file “<name>” · Not in
a mailbox' in place of the account and mailbox, and has no actions bar.
Remote content is blocked as for a sender that cannot be checked.
Attachments, Reply, Reply All, Forward, Print…, Save Message…, Show
Headers and Show Raw Message work; Archive, Trash, Spam, Snooze, Star, the
read state, Move… and Label… are unavailable there. A file that is not a
message (or is over 200 MB) opens nothing and shows "Could not open the
file: it is not an email message." The same file again brings its window
forward. Files handed over before the core is open are kept until it is
(`RimuAppDelegate`, which takes the "open documents" Apple event).
`RIMU_SNAPSHOT_MESSAGE_FILE=<path>` opens a file in a snapshot run.

### Reading

Mailbox and smart-mailbox lists show conversations: one row per thread (its
newest message), with the number of messages before the attachment marker
when there are several. Unread slot (Figma "Message row" 6:78): every
mailbox row starts, 6 from its left edge (8 behind the cursor row's 2 pt
bar), with a 10x32 slot holding the zigzag (5x15, stroke 2.25) when unread
and nothing when read, so avatars and text line up; then 6, the avatar when
on, 6, and the text with its own inset of 4. Thread child rows keep their
small zigzag; search results keep their row. The sender leads a row: Headline Bold when unread,
Headline when read; the subject is Body in text/primary (unread) or
text/secondary (read); the preview is Callout text/tertiary. Search results
keep their own look (sender Headline, subject text/primary, snippet
text/secondary). Search results stay per message. Opening a
conversation lists it oldest first in one card. It expands the message it
was opened on (a search hit, a message row), else every unread message, else
the newest; the others are one-line rows ("You" for your own). When more than
three read messages come before the first expanded (or first unread) one, all
but the last of them fold into an "Older messages" row ("N earlier
messages", the senders' avatars and the date range); a click or Return
shows them in place, keeping the expanded message where it was, until the
conversation opens again. Clicking a row expands it (its body renders then);
clicking an expanded message's header collapses it. Each open conversation
has one focused message, at first the one the opening rules expanded. `n` and
`p` move the focus to the next or previous message (nothing at the ends): a
collapsed message expands on arrival, and its header (the top of its row)
scrolls to the top of the pane, 12 pt below the pinned header, unless it is already fully
visible; while bodies load and change height (until the layout has been
still for 2 s) it is brought back the same way (`FocusScroll`). It
collapses again when `n`/`p` leave it, so `p` then `n` restores the view; a
message that was already expanded (or that a click expanded) stays expanded.
`p` onto the "Older messages" row opens it and focuses its last message.
`Shift+N` and `Shift+P` jump the focus to the last and the first message the
same way (expanding, scrolling, collapsing on leaving; `Shift+P` opens the
"Older messages" row).
After the first `n`/`p` the focused message shows a 2 pt accent bar on its
left edge. Only messages that get expanded are marked read; the list row
reads as read once all of them are. Each expanded message has its own reply
button; `r`, `a`, `f` and the quick reply under the conversation act on the
newest expanded message, or on the focused one once `n`/`p` were used.

When the conversation scrolls, a pinned header takes the thread header's
place at the top of the pane (Figma "50 · Pinned header", option A;
`PinnedMessageHeader`, `PinnedHeader`): one 52 pt row on bg/surface with the
24 pt avatar and sender of the message being read, the subject on one line,
that message's Reply button, a divider and the thread actions (Archive, Move
to Trash, Spam, Snooze, Star, Mark Unread). It appears when the thread
header's buttons reach the row's own, so they seem to stop there, and goes
when the conversation is scrolled back up. The message being read is the last
expanded one whose top has come as near to the row as `n`/`p` put it (12 pt
below) or gone under it. The wheel over the row scrolls the conversation
(`ScrollPassThrough`). The scroll bar starts below
the row, and the snooze menu hangs from the row's clock. A message opened
from a file has only Reply there.

Replies and forwards of the conversation still waiting to go out
(`threadOutgoing`: queued or failed) are its last rows, Figma "Outgoing
message" 211:299: bg/window, a 1 pt top line, 45 high; your 24 pt avatar
(coloured as the other collapsed rows), "You", the first line of the text,
then a 14 pt icon, the status and its links (`OutgoingRowStatus`, from the
Outbox's own phase so both agree): "Sending in N s" (clock, text/accent,
counting down every second, "Undo") while queued inside the undo window;
"Sending…" (clock, text/accent) once past it while online, also while the
account's pass runs; "Waiting for connection" (cloud-off, status/warning)
while queued offline; "Not sent" (alert, status/danger, "Retry" and "Open in
Outbox") when refused or after a failed attempt until retried. Undo is the
undo bar's undo (the bar goes too), Retry the Outbox's, and Open in Outbox
selects the message there. The header's "N messages" counts these rows.
Once delivered, the core files the message in Sent and it replaces the row
in the same place as a collapsed message (nothing expands, nothing scrolls).
Mail tabs show the same rows. The rows are read again with the conversation
after each send, undo, cancel, edit, retry and delivery pass, on every core
change and on the regular tick.

### Nothing to show

One state is told once (`AppModel+EmptyStates`). Without an account (Figma "No
account yet") the list says "No account yet" over an "Add Account" button,
which opens the Add Account window; All inboxes is drawn selected, and the
reading pane, the status line at the bottom of the sidebar and the counts are
empty. A search that finds nothing says so in the list only: the toolbar's
title stays "Search" and the reading pane is empty. A failed search, one while
mail is still downloading, and an offline or failed sync keep their own words.

### Sender avatars

With Settings › Appearance › "Sender avatars" on (Figma "Main window, with
avatars", "Avatars · colours"), each conversation row in a mailbox list
has a 32 pt avatar after the unread slot, 6 before the text and
top-aligned (see "Unread slot" under Reading). Search results and the
Outbox keep their rows. People get initials (Medium 11, the first letters of
the first and last words of the name, else the address's first letter;
`AvatarInitials`) on one of eight soft colours picked from the address
(`AvatarColor`: FNV-1a of the lower-cased address, modulo 8). In every
built-in set each of the eight fills stands at least 0.03 in OKLab from the
fills it is drawn on (bg/window, bg/surface, bg/elevated, bg/hover and
bg/selected), so the circle shows on a selected row too
(`AvatarVisibilityTests`; Mono's avatar grey is #D4D4D4 in light and #404040
in dark). With "Company logos" on as well (Figma "Settings · Appearance,
company logos") a company gets
its logo: 18 pt, radius 4, in a bg/surface circle with a 1 pt border/subtle
edge. The reading pane follows the same switches: the From row's 32 pt avatar
(logo too), the collapsed messages' 24 pt and the folded senders' 22 pt
avatars (initials only) take the colours. With "Company logos" off every
avatar shows initials. With avatars off, the list has no avatars and
looks exactly as before, and the reading pane keeps its plain bg/inset
initials. Either way no logo is looked up. Someone who had turned avatars
off when that was one switch for both keeps logos off
(`appearance.companyLogos`).

Logos come from the core (`senderLogoDomain`, `senderLogo`,
`fetchSenderLogo`; see "Sender logos" in `docs/architecture.md`): personal
providers, your own addresses and senders the account's provider does not
vouch for (`isSenderVerified`, asked once per message and mailbox) get
initials and are never looked up. The
app shows initials first, reads the core's cache off the main thread, and
when it has nothing or an old answer runs the network lookup (at most four
at a time, once per domain per run) and swaps the logo in
(`SenderLogoStore`, an in-memory cache for the run). Logos are decoded with
`NSImage` only (no web view, so an SVG's scripts never run; `LogoDecoder`
keeps the largest size of an icon file). A BIMI SVG that `NSImage` cannot
draw is replaced by the favicon (`fetchSenderLogo(skipBimi: true)`), else
initials. Small favicons are drawn at 18 pt like any logo.

`RIMU_SNAPSHOT_LOGOS=<directory>` seeds the core's logo cache from files
named after their domain (`github.com.png`, `linear.app.svg`, `.ico`,
`.gif`, `.jpg`, `.webp`) before the first picture, so a snapshot run without
network shows logos, for every sender (use a data copy: they are written into the store).
Launching with `-appearance.senderAvatars '<false/>'` (or
`-appearance.companyLogos '<false/>'`) turns the switch off for one run without changing the saved preference.

### Quick reply

Under each conversation (mail tabs too) sits the Figma "Quick reply": idle,
a "Write a reply…" field (`r`) with "Reply all" (`a`) and "Forward" (`f`).
Clicking the field, those keys, the buttons or a message's own reply button
open it in place as a card and scroll it into view: a context row "Replying to
<sender> · <date>" with "Reply to the latest instead" when the message is not
the newest; the mode button, whose menu (200 wide, under the button) lists
Reply, Reply all and Forward with their keycaps, the current one selected
(Up/Down, Return or a click, Esc or a click away closes; changing the mode
takes the core's recipients and subject for that mode, unless the message
answered leaves the conversation meanwhile, for example to Trash: the box then
stays as it is); then To and Cc chips
(x removes), Bcc chips after a "Bcc" label when the draft has Bcc recipients, and the From control at the right end of the first line; chips
wrap onto further lines. "+" turns into an address input with the people
suggestions under it (up to six, the first selected); Return, Tab or a comma
make the selected suggestion or a valid typed address a chip (an invalid
address stays typed), and pasting several addresses makes a chip of each; Tab then closes the input and moves the keyboard to the
text, where Return is a new line. Backspace in the empty input removes the last chip,
A click away closes the input (keeping a valid typed address); Esc closes the
suggestions when they show, otherwise the whole quick reply. Without
Cc a "Cc" link follows the "+" and opens a Cc input. From opens the compose
From menu (aliases included) under it, at the box's right edge. Then the
Markdown body (14 on a 22 pt line, 84 pt up to half the pane); the
attachments (wrapping, with remove); attach, image and discard (trash)
buttons, the "Add signature" checkbox when the sending account has a
signature (Figma 570:71897 ticked, 570:72029 unticked; `SignatureCheckbox`;
it starts with the account's choice for this kind of mail, a reply or a
forward, see Settings › Accounts, and "Per-message signature" under
Compose), "Full editor ⌘ O" and "Send ⌘ Enter". The box is a
`ComposeModel` (`QuickReplyModel`): the draft is the user's text followed by
the tail compose would start a reply with (empty lines, signature, quote),
so it saves, sends (undo bar "Sending…", delivery, Outbox) and undoes exactly
as compose; undo brings the box back, and its tab or window in front unless
something else was clicked or chosen since. Only the user's part is shown
(`QuickReplyText`: a saved draft that still ends with the regenerated tail
splits back; otherwise the box edits all of it). Send without any recipient
sends nothing: "To" and "Add a recipient" turn red and the caret goes to the
address input until a recipient is added. A failed save shows "Couldn't save
the draft" with Retry at the bottom of the window; the box keeps its text
(Esc whose save fails opens it again). The trash discards the draft (the
saved one is deleted) and closes the box; the undo bar "Draft discarded"
(`z`) brings it back with everything. Esc closes the box and saves the
draft; a saved reply draft of the conversation (`DraftEntry.replyThreadId`)
or a forward started in the quick reply (linked to its message with
`setDraftForwardOf` after its first save, found by
`DraftEntry.forwardThreadId`) shows in the idle field as its mode's icon,
its first line, "Draft" and `r`, with Reply all and Forward hidden; a click
or `r` reopens it in that mode with recipients, From, text and attachments.
The mode is not stored: a reply draft is a reply all when everyone the core's
reply all adds is among its recipients (`QuickReplyText.savedReplyMode`).
`⌘O` moves the very draft into a compose window: To, Cc and Bcc are as the
box left them (removed, added, emptied or still being typed), and the core
is not asked for the recipients again (`QuickReplyFullEditorRecipientsTests`).
In a forward the cursor
starts in To. A forward's original is not in the box (the forwarded message
is on screen above it): switching to Forward takes the core's quoted original
and its inline images (no chips), switching back to Reply or Reply all drops
them, and a saved quick forward comes back with the pair it was saved with;
its generated tail is the signature only. Without an open conversation `r`, `a` and `f` still open a
compose window (a forward started there is not linked, except one of
encrypted mail).

In the quick reply, the compose window and Zen, Markdown marker characters
(heading `#`, emphasis `*`/`_`, backticks, quote `>`, list markers, link and
image brackets, parentheses and URLs) are drawn in text/tertiary; the text
keeps its colour (`MarkdownMarkers`, temporary layout attributes, so undo and
typing are untouched).

`e`, `#`, `Shift+I` and `Shift+U` act on the whole conversation in the
mailbox you are in (`archiveThread`, `trashThread`, `setThreadRead`), with
one undo for all its messages (`undoAll`); `s` stars the newest message. On a
search result they act on that one message.

Every undoable action (archive, trash, star and read changes, a removed
sender rule, a send) goes on an undo history of the last 20 actions of this
run, kept in memory only. `z`, `Cmd+Z` (Edit › Undo, "Undo <action>") and the
palette's Undo take back its newest action with no time limit, one per press,
restoring the list and selection as the undo bar does. The core also undoes
changes that already reached the server: read marks and stars, and a label
taken off, as long as the copy they were made on is there. A move (archive,
trash) or an added label can be undone then only if the server named the new
copy in its answer (`COPYUID`, from servers with UIDPLUS); before it is sent,
always. Otherwise the undo is refused. One pressed while the change is on its
way is accepted and may still be given up, when the answer names no copy or
that copy is gone or replaced: the change stands then, which so far only the
count `actions_rejected` says. The undo bar still shows only the
latest action for five seconds (a send: for its undo-send delay), and its
Undo removes that action from the history. A send can only be cancelled
within its undo-send delay (Settings › General, five seconds by default;
with "Off" a send is never offered for undo): it is cancelled with the click
or key, also while an earlier command still runs, and its draft opens after
that; after the delay it
leaves the history and the next press undoes the action before it. So does
mail deleted for good, after its five seconds. An undo
the core refuses shows the failure notice and leaves the history. Removing an
account drops its actions. There is no redo.

The web view draws no background of its own: the core's stylesheet makes the
page transparent and sets `color-scheme: light dark`, so mail without its own
colours sits on the card in both appearances with readable text, and mail
that paints its own background keeps it.

When the active colour set is a dark one, HTML mail that the core marks light-only
(`RenderedBody.needsLightPaper`: no dark support declared) is darkened: it
sits straight on the pane like other mail, the web view follows the window's
appearance, and after each load (also the reload of "Load remote content")
`DarkenScript` remaps the mail's colours before the body is measured and
shown, so the light version is never seen. The script is the app's own, run
in an isolated content world like `LinkHoverScript`; page JavaScript stays
off and the CSP is untouched. It maps white to the active set's bg/surface
(`BodyPaper.paneColor`) and leaves the root transparent, turns light greys
and pale tints into dark ones, keeps saturated and dark fills, flips or
lifts text for contrast and leaves text on kept fills and over background
pictures alone; `docs/architecture.md` ("Rendering") has the rules. Pictures
stay as they are, except transparent artwork with dark ink (a black logo),
which is lifted to light: the script names the candidates, `ImageLifter`
gets their bytes (inline images from the core; remote ones by one more
request each, only when the mail's remote content is already loaded) and
lifts them off the main thread (`ImageLift`), and the script swaps in the
result after the body is shown. Results are cached for the life of the app.
The decision
is made in one place, `BodyPaper.treatment` (`.asIs`, `.darkened` or
`.paper`), which the reading pane, mail tabs, message windows, the compose
window's forwarded original and the Outbox all ask; its `darkening`
argument is `BodyPaper.darkening(setting:showsOriginal:)`. The setting is
Settings › Appearance › "Darken light emails" (`AppearanceSettings
.darkensLightEmails`, on by default; off means the paper card everywhere).
The per-message choice is the first button of an expanded message's actions,
left of Reply (Figma "Reading view, HTML mail darkened — Dark" 424:50101 and
"…, original shown — Dark" 424:50510; `icon/contrast`): it is there only
where the body would be darkened (`BodyPaper.offersOriginal`: light-only
HTML, a dark colour set, the setting on). Pressing it ("Show Original")
shows that message as it was written on the paper card and gives the button
its Active state (bg/selected); pressing again ("Show Darkened") darkens it
again. The choice is per message, shared by the reading pane, mail tabs and
message windows (`OriginalChoices` on the window model), and lasts while the
app runs; it has no shortcut, menu item or palette entry. The compose
window's forwarded original and the Outbox follow the setting and have no
button. `RIMU_SNAPSHOT_ORIGINAL=1` presses the button for the open
conversation in a snapshot run. Printing uses the original document.

With darkening off, such mail is shown on a
paper card (Figma "Reading view, HTML mail on paper — Dark"): white, radius
8, the body inset 20 above and below and 24 at the sides, no border or
shadow, the web view pinned to the light appearance (so
`prefers-color-scheme` and the blocked-image placeholders are light, in
Arctic's light colours), and the
whole card dimmed to 90% brightness by a 10% black overlay (white reads as
#E6E6E6). The From row, remote content note and attachments stay outside on
the dark surface. Plain text, Markdown-authored mail and HTML with dark
support are drawn straight on the pane as before; the light appearance never
darkens and never uses the card (`BodyPaper`). Body heights are cached per
treatment.

Each expanded body hugs its content: after a document loads, the web view is
measured through WebKit's PDF export of the page (no JavaScript), first
collapsed to 1 pt because the export never reports less than the view's
height. The pane then scrolls as one document; the fitted web view hands
scroll-wheel events to it. Width changes re-measure after 200 ms. A body is
measured only once its view is in the window and has a width: a view from
the pool can finish loading before SwiftUI has laid it out, and at no width
a mail measures many times too tall. A body with no height 3 seconds after
its load began (a remote picture that does not come) is shown as far as it
got and measured again when the load does end
(`MessageWebView.Coordinator.patience`).

Mail laid out wider than the pane (a table with a fixed width) is zoomed out
to fit: the same export gives the content's width at page zoom 1, and
`BodyFit` turns it and the view's width into a page zoom between 0.6 and 1,
set before the height is measured, so the height shown and cached is the
zoomed one. Mail too wide even at 0.6 stays at 0.6 and scrolls sideways; a
sideways scroll gesture then goes to the page, every other one to the pane
(`SidewaysScrollLatch`). The fit is worked out again with every measurement
(a load, a width change). The core's base style wraps long words with
`overflow-wrap:break-word`, so table columns keep whole words.

Quoted messages (Figma "24 · Quoted messages", 447:51323 and 447:51724): the
earlier messages a reply carries below its own text are folded. The core
wraps each one in `<details class="rimu-quote" data-rimu-level="N">` behind a
three-dot button (a 30 by 16 pill, radius 4, bg/inset, dots in
text/secondary; tooltip "Show Quoted Text" / "Hide Quoted Text"): level 1 is
the message being answered, level 2 the one quoted inside it, and so on. In
an Outlook chain every "From / Sent or Date / To / Subject" block starts a
level; Gmail, Apple Mail and Thunderbird quotes nest. A forwarded message,
and a quote with an answer written between or below its lines, stay as they
are; a quote holding a search match starts open. `QuoteFolding` opens the
levels "Show quoted messages" (Settings › General) asks for before the
document is shown, and all of them for print. A click on the button (or
Return on it) opens or closes the quote with page scripts off, `<details>`
does that by itself; the app's `QuoteToggleScript` (an isolated-world user
script like the link hover one) reports how much taller the document became
and the fitted view takes that height at once, measuring again only when the
change is not known. The Outbox and the compose window's forwarded original
are not folded.

Attachments: clicking a chip shows it in Quick Look; the context menu offers
Open and Save As…. Files are written to a private per-session directory under
the temporary folder (sanitised names, one random subfolder each, owner-only,
no execute bit, quarantined) that is removed on quit, or at the next launch
after a crash (`TemporaryFolders`: a folder names the process that made it,
so another running copy keeps its files). Types that can run code
(apps, scripts, `.command`, `.terminal`, installers, disk images, shortcuts and
workflows, Windows executables, web pages) are only offered Save As; see
`RiskyFileTypes`. The type is judged from the name without control and
invisible characters, and again from the file as written, so a name cannot
pass the check and reach the disk as something else. A file that cannot be
marked as quarantined, or whose mark does not read back, is removed and not
opened or saved. Save As, a dropped attachment and "Download Image" write and
mark the file in a hidden folder beside the destination and only then move it
into place (replacing a file only with the new one's mark and the old one's
read and write bits, never its execute bits or ACL; a new file is 0644), so a
failed save leaves an existing file as it was. A volume that provably cannot
hold extended attributes (setting a test attribute is refused as unsupported,
or it is accepted and then not found) gets the file without the mark, as
browsers do; any other error counts as a volume that can, and the save fails.
FAT and exFAT keep the mark (in `._` files). They have no exclusive rename,
so a new name there is claimed with an empty file that the marked file is
then renamed over; a failure removes the claim, but a crash between the two
steps can leave the empty file.

Dragging a chip out of the window copies the attachment to Finder or another
app, in the reading pane, mail tabs and the Outbox. The drag is a file promise
(`AttachmentPromiseProvider`): the file is written where it is dropped, under
the attachment's own name (sanitised; "Untitled" without one), quarantined,
and only when dropped. For apps that read file URLs instead of promises, a
copy is written to the session directory in the background when the drag
starts. Any type can be dragged, as with Save As; nothing is opened. A clear
AppKit layer over each chip (`AttachmentDragSource`) tells a click from a
drag (4 pt) and shows the file type's icon under the pointer.

**Save All…** (Figma "38 · Save all attachments") saves every attachment of
one message into a folder. A message with two or more attachments has the
link "Save All…" after its chips and the same line last in each chip's
right-click menu; the File menu has "Save All Attachments…" under Save
Message…, for the message a reply would answer, and the command palette has
it too. It has no shortcut, and it is unavailable with nothing open,
several conversations selected, or fewer than two attachments. It works
the same in the Outbox and for a message opened from an .eml file.

- The Mac's folder picker opens with a "Save" button
  (`AttachmentFolderPanel`, part of `AppEnvironment`), the first time in
  Downloads and afterwards in the folder used last, which is kept across
  launches (`attachments.saveAllFolder`).
- Each attachment is written under its own name made safe ("Untitled"
  without one). A name that is taken, by a file already in the folder or by
  an earlier attachment of the same message, gets a number before the
  extension as Finder does it ("invoice-2026-114 2.pdf", then 3;
  `AttachmentSaveNames`). Nothing is replaced: each name is claimed with a
  move that refuses a taken name (`AttachmentSession.saveNumbered`).
- Every type is saved, the save-only types too, and each file is written
  and marked as downloaded exactly as Save As… does it. Pictures shown in
  the text are not attachments and are not saved.
- Afterwards the toast reads "Saved 2 files to Downloads" with "Show in
  Finder", which shows the files selected in Finder; it has no Undo and no
  key cap. When some files could not be written a notice says "Saved 1 of
  2 files. Could not save timesheet-november.csv: …" (with "and 2 more"
  after the name when several failed), and when none could, "Could not
  save the attachments: …". VoiceOver reads the link as "Save all
  attachments" and hears the toast.
- The chips and the link sit in one row while they fit. In a narrower pane
  only the chips scroll and the link stays at the row's end.

`RIMU_SNAPSHOT_SAVE_ALL=<folder>` saves the open message's attachments into
a folder in a snapshot run, for a picture of the toast.

### Compose and sending

The compose window follows the Figma "Compose" frame: a 52 pt title bar with
the subject, From/To/Subject rows (Cc and
Bcc appear from the To row's toggles, and are shown whenever the draft has
Cc or Bcc recipients, also ones it gained in the quick reply), recipient chips, the Markdown source
(JetBrains Mono 12.5 on a 20 pt line), and a bottom bar with the attach,
image, Markdown and Discard draft (trash) icons, then "Preview ⌘ P",
"Zen ⌘ ." and "Send ⌘ Enter". Preview is a toggle, off in a new window: on,
the source and the preview take equal halves; off, the source fills the
width. Typing in an address field suggests people (80 ms after
typing, from `suggestRecipients`) in the same "Recipient suggestions" popover
as the quick reply's: up to six rows directly under the text being typed,
left-aligned, 4 below; arrows move, Return, Tab or a click accept (a plain
address followed by ", "), Esc hides the list. An address typed by hand
becomes a chip on Return (the field keeps the keyboard for the next one), on
Tab (the keyboard then moves on), on a comma or semicolon, and when the
field loses the keyboard; a highlighted suggestion comes first on Return and
Tab, unless the list still answers earlier text and no longer fits what is
typed (`RecipientSuggester.selected(for:)`), and text that is not an address
stays as typed
(`ComposeModel.handle(_:typingIn:)`, `leaveAddressField`). The popover is a child window
of its own (`RecipientSuggestionsPanelController`, placed by
`PopoverPlacement`), so neither a small compose window nor the reading pane
cuts it off: it opens below the input, above it only when the screen has no
room below, stays on the screen, and scrolls when even that room is short. It
never takes the keyboard and follows its input when the window moves or
resizes or the pane scrolls. `⌘.` toggles Zen mode (only
the subject and text in a 640 pt column, SF Pro 18 on a 30 pt line, and a
faint footer); `⌘P` toggles the preview.

`c` opens a new message from the account of the mailbox you are in (or, in
a view that spans accounts, the "New mail from" account of Settings ›
General), starting with the account's signature after a blank line and a
`-- ` line. Each account chooses in Settings › Accounts whether new mail,
replies and forwards get its signature, and where it goes in a reply or
forward: right after your text (the default) or at the very end
(`AccountInfo.draftSignature(for:)`, `ComposeDraft.placing`). Replies and
forwards start in the quick reply (above). Who a reply goes to is decided
in one place, the core's `reply_recipients`, for Reply, Reply All, the quick
reply and the compose window alike: `Reply-To`, else the sender; reply all
adds the original To and keeps its Cc, without any of your own addresses
(every account's address and aliases, in any case) and with nobody twice. A
reply to a message you sent goes to the people it was sent to, not back to
you (its `Reply-To` when that names someone else); a note you sent only to
yourself is still answered to you. In a
compose window (`⌘O` from it) a reply is the core's reply draft (recipients,
`Re:` subject, two empty typing lines as its Markdown, the original kept
whole apart from the text, see the forward below) with the cursor in the
text and the signature after the text, or after the original when placed at
the end. A forward is the core's forward draft
(`forwardDraft`: no recipients, `Fwd:` subject, two empty typing lines as
its Markdown, the original's attachments in the attachment row) with the
cursor in To. The forwarded original is not part of the Markdown: the draft
carries it apart as `ComposeDraft.quoted` (`QuotedOriginal`: the HTML sent
after the user's text, with a "Forwarded message" header, and its plain-text
counterpart), so an HTML message is forwarded as HTML. It is saved, restored
and sent with the draft, and the signature follows the user's text; placed
at the very end, it is not in the text at all: the core adds it after the
original when the message is sent (removing the original from the draft
writes it into the text instead). The compose window then shows the
signature itself 12 under the "Forwarded original" card, read-only, in the
editor's text style and at the editor text's left edge, at most eight lines
(Figma "Signature" 571:72136; `ComposeSignatureText`,
`ComposeModel.signatureAfterOriginal`), while "Add signature" is ticked;
`RIMU_SNAPSHOT_COMPOSE_FORWARD=signed` shows it in a snapshot run and
`unsigned` the same window with the box unticked (both set the sending
account's signature and its choices, so use a copy of the data).

Per-message signature: a message from an account that has a signature has
an "Add signature" checkbox (`SignatureCheckbox`, the Settings checkbox)
after the trash button, 8 from it: in the compose window's bottom bar and in
the quick reply's actions row (Figma 570:72160 and 570:72221, 570:71897 and
570:72029). It starts with the account's choice for that kind of mail and
shows even when the account does not sign that kind, so one message can be
signed. The choice is part of the draft (`ComposeDraft.addsSignature`, made
when the draft opens, `ComposeModel.choosingSignature`): it is saved and
sent with it (`DraftInfo.addsSignature`), "Full editor" carries it, and it
starts over when the sending account changes and when a quick reply turns
from a reply into a forward or back. Unticking takes the signature block out
of the text where it stands as written, ticking writes it in its place
(`ComposeDraft.removingSignature`, `addingSignature`: at the end of new mail
and of a forward's text; in a reply above the quote and the line that
introduces it, or under the quote when placed at the very end); a signature
edited by hand is left alone. In the quick reply the tail is written again
with or without it. For a forward signed at the very end the text does not
change: the choice goes to the core, which adds the signature after the
original or leaves it out. While the missing attachment line shows it takes
the checkbox's place in both. The
original's inline images are attachments that the quoted HTML references
(`"cid:<percent-encoded id>"`, matched as whole attribute values by
`QuotedInlineImages`): they keep their content ids when saved and sent and
have no chip in the attachment row. The compose window shows the original
in a "Forwarded original" card (Figma "Compose, forward with HTML original",
light and dark) at the bottom of the Markdown source pane, 12 under the
editor and 16 above the pane's edge, also with Preview on; Zen does not show
it. The card (radius 8, padding 20/24, rows 10 apart; `ForwardedOriginalCard`)
has the caption "Forwarded message · <sender> · <date>" (`ForwardedCaption`;
an unknown part is left out) with "Remove" at the right, then the original as
the core renders it (`MailService.renderQuoted`, kept in
`ComposeModel.quotedRendering` and rendered again when the quoted HTML
changes) in a message web view whose `rimu-cid:` images come from the
draft. In a dark colour set a light-only original is darkened inside the
usual card (with darkening off it is on the paper card, `BodyPaperCard`,
caption and link in the light colours); the usual card
is bg/surface with a 1 pt border/subtle stroke. The editor keeps at least
half of the space; a taller original scrolls inside the card. "Remove"
(`ComposeModel.removeQuotedOriginal()`) drops the original together with the
images only it showed. A reply keeps its original the same way (the core's
`replyDraft` gives two empty typing lines and the original in
`ComposeDraft.quoted`, sent as a quote under the user's text, so a table in
the answered message stays a table): the same card, captioned "Original
message · <sender> · <date>" (Figma "Compose, reply with original";
`ForwardedCaption.text(kind:sender:date:)` by the core's `QuotedKind`), with
"Remove" to answer without it, and the signature placed as in a forward
(`DraftKind.layout(originalApart:)`, `ComposeDraft.textKind`). The quick
reply box carries the original without showing it. A reply saved by an
earlier version quotes in its Markdown and opens as it was. If it cannot start, a toast says "Couldn't start
forwarding" with Retry; likewise "Couldn't save the rule" when "Always for
this sender" or "Stop" fails (the note keeps its state). These toasts stay
until Retry works or another toast replaces them. Address fields take comma-separated addresses (`anna@x.org` or
`Anna <anna@x.org>`); malformed entries are flagged under the field. The
editor is plain Markdown in JetBrains Mono when installed (else the system
monospaced font); the preview (`⌘P`) renders beside it, 150 ms after typing.

Drafts are saved on this Mac one second after the last edit and when the
window closes, and the next sync mirrors them to the server's Drafts folder;
an untouched new message is never saved. The title bar shows "Saved 09:51" at its right end (Caption,
text/tertiary, 18 from the edge; Figma "Title bar" 570:72161), also in Zen; a note about attachments takes its
place there (`ComposeStatus`). A send or save error shows in the bottom bar, right aligned 8 before
Preview, Zen and Send (Caption, status/danger, one line; Figma 583:76340; `ComposeBottomBar.errorText`), so it
and "Saved 09:51" can both show. With both errors the send error is there and the save error in the title bar, before
the note about attachments, each on one line; Zen has no bottom bar, so there both errors share that line. The tooltip has the whole text. Closing never asks; a new message
that cannot be saved opens its window again with the error. The trash
icon in the bottom bar discards the draft and closes the window, and the main
window offers "Draft discarded" with Undo (`z`), which reopens it. Saved
drafts are listed first under Drafts in the sidebar, marked "Local"; clicking
one reopens it. A draft message sitting in a Drafts mailbox reopens in compose
too (`draftForMessage`): clicking or `o` on a row of an account's Drafts
mailbox or on a "Draft" child row, or clicking a collapsed draft in a
conversation. A draft written in another mail client becomes a saved draft
first (its text becomes the Markdown body, with bold, italics, links, lists,
tables and inline pictures; colours and fonts are lost); the lists and the conversation
then refresh. `j`/`k` onto a draft still show it read-only, as any row. If
the core says the message is not a draft, it opens as a message.

Attachments: the paperclip (or dropping files on the window) attaches files;
the image button, pasting an image into the text, or dropping image files (or
image data from a browser) on the text adds an inline image and inserts
`![name](cid:<id>)` at the cursor (for a drop, where it was dropped). Other
files dropped on the text, and any file dropped elsewhere in the window, are
attached; a dropped file never becomes its path in the text. While files
are dragged over the editor it shows "Drop to add". In Zen the same
highlight covers the whole window, inset 24. The reference is drawn as a token
(tinted background) but stays plain Markdown. The preview shows inline
images (its `rimu-cid:` handler serves only this draft's images; the app
rewrites the preview's `cid:` sources, which the core leaves as they are).
Removing an inline image removes its references; deleting the reference
leaves the file as a plain attachment. Inserting an image is one undo step
of its own: Undo takes the reference and the image out of the draft, Redo
puts both back. Removing an image with its x rewrites the text, so the
editor forgets its earlier undo steps. Above 20 MB in total the bar warns;
files that would take the total above 25 MB are refused (an image set to
"Reduce file size" counts with its smaller copy once that is made).

An image shown in the text is a chip there (Figma "Inline image token"): a
small picture of the image, its reference with the file's name in place of
the content id, a line about the file ("PNG · 186 KB · sent inline", or
"Pasted image · 186 KB · sent inline" for an image that was pasted, which
is known by its file name, "Pasted image.png") and the image size pop-up
button. The draft keeps the plain Markdown;
`ImageTokenLayout`, the layout manager's delegate, gives the reference's
characters no glyphs except the last, which becomes a blank as wide as the
chip on a line high enough for it, and the chip is a subview over that
blank. The cursor does not stop inside a chip, a selection that ends in one
takes all of it, and Delete next to one removes the whole reference. A
reference to an image the draft does not hold, or whose bytes cannot be
read as an image, stays tinted text as before.

An inline image has a size: Small (240 px wide), Medium (400), Large (640),
Best fit (as wide as the reader's window allows, never wider than the image
itself) or Original, the image's own width. A new image starts at Best
fit. The size is a pop-up button on
the image's attachment chip and on its chip in the text; both open the same
menu (`ImageSizeMenu` on `TextMenuPanel`, a child window like the recipient
suggestions, since neither button has a SwiftUI menu layer above it). The
choice is written into the Markdown as `{width=240}` right after the
reference (`{width=fit}` for Best fit, nothing for Original), as one
undoable edit, on every reference to that image; a width typed by hand
(1 to 4096) works too and shows as "300 px". The core (`rimu-render`,
`size_images`) turns it into `width="240"` with
`style="max-width:100%;height:auto"` (the style alone for Best fit) on the
`<img>` of the preview and of the mail that is sent; the file itself is not
changed, and the plain-text part keeps the source.
`RIMU_SNAPSHOT_COMPOSE_IMAGE=1` (or `small`, `fit`, `menu`, `text-menu`) opens a
compose window with a sample image in a snapshot run (use a copy of the data).

Photos go into a draft without the place they were taken: `PhotoLocation`
takes the GPS position out of a file's EXIF and XMP when it is added or
pasted, in place, so the picture and the other details (date, camera,
orientation) stay as they are, and the file on disk is not touched. It
covers JPEG, HEIC, AVIF, PNG, WebP, TIFF and raw files built on TIFF. Places
written as text (IPTC city names) and the position in videos stay.

An image can be sent as a smaller copy (Figma section 47, "Reduce image
file size"). For an image shown in the text, the image size menu (224 wide)
ends with a hairline and the line "Reduce file size", with the smaller
copy's size at the right and a check while it is on. An attached image the
text does not show has a pop-up button on its chip instead, "Original" or
"Reduced" (VoiceOver: "File size"), with a menu of those two lines and
their sizes (`ImageFileSizeMenu`). The choice is per image, off for a new
image unless Settings › General › "Reduce file size of new images" is on
(`ComposeModel.newAttachment` is the one place that decides it), and is
saved with the draft (`DraftFile.reduceFileSize`, the
`draft_attachment.reduce_file_size` column). The draft always keeps the
original file, also the draft that a message becomes when it is taken back
(`DraftFile.original` gives it to the core with the copy); the copy is what
is sent and what the 20 MB and 25 MB size guard counts. An image sent
reduced says so on its chip ("PNG · 420 KB, was 1.8 MB · shown in the
text"), and its chip in the text gives the sent size.

The copy (`ImageReducer`, ImageIO) is scaled down, never up: to twice the
shown width for Small, Medium, Large or a width typed by hand, and to 2000
pixels on the longer side for Best fit, Original and attached images. A
photo (JPEG, HEIC, TIFF and other files without transparency) becomes a
JPEG at quality 0.8; a PNG, a still GIF and any image with transparency
become a PNG. When the type changes, the sent file's extension and MIME
type follow ("IMG_1.heic" is sent as "IMG_1.jpg"). The copy is turned the
way the image is shown, keeps the colour profile and the camera's details
(EXIF, TIFF, IPTC), and leaves out where the photo was taken (GPS). An
image left at Original is sent byte for byte, but without the place (see
below). Animated GIFs, files with
several pictures, SVG and anything the Mac cannot read are not offered the
option. Copies are made off the main thread, once per image and limit
(`ComposeModel.imageReductions`), and the sizes shown are those of the
bytes made; until a copy is made no size is shown. A copy that is not
smaller than the file is not used: the original is sent, and the line
cannot be chosen and shows the file's own size. Changing the shown size
makes the copy again for the new width. Choosing the line is not an undo
step. `RIMU_SNAPSHOT_COMPOSE_REDUCE=menu` (or `ticked`, `attached`,
`attached-reduced`) opens a compose window with sample pictures in a
snapshot run (use a copy of the data).

Sending from aliases: each account can send from its own address and from
addresses added in Settings › Accounts › Addresses ("Add address": email and
name; "Make default"; "Remove" with undo; the account's own address cannot
be removed). Each address has its own display name; signatures stay one per
account. The compose From line shows the sending address; clicking it (with
more than one address in all) opens the From menu, the draft's account first:
Up/Down move, Return chooses, Esc closes. Choosing an address of another
account switches the account and its signature: an untouched signature is
replaced by the new account's, in the place and for the kinds of mail the
new account chose (`ComposeDraft.swappingSignature`). New mail starts from the
default address of the account in view (the first account in unified views);
a reply or forward from the address the original was sent to, when it is one
of yours. The choice is saved with the draft. Mail from any of your addresses
reads "You" and never notifies.

`Cmd+Return` queues the message and closes the window (the core deletes a
saved draft in the same step as it queues the message, so a failed Send
leaves neither a queued copy nor a lost draft); the undo bar shows "Sending…" for the
undo-send delay (Settings › General: five seconds by default) and `Cmd+Z`
takes it back, saves the draft again and reopens it. Half a second after
that delay has passed (at once with "Off", which shows no undo bar) the app
delivers that account's queued mail (`deliver`: short connections, no
sync, safe while a long download runs). Archive, trash, star and read
changes are applied on the server the same way about six seconds after the
last one (one pass for many quick actions). Each sync tick also delivers for
accounts still mid-round, and launch delivers once per account, so nothing
waits for a first download. One account never runs two passes at once; an
account without a saved secret is skipped; a failed pass is retried at the
next trigger. After a pass the outbox line updates and Activity logs "Sent 1
message" (or the failure) when something happened.
Waiting mail lives in the Outbox (below). A reply or forward (from compose,
Zen or the quick reply) shows in its conversation as an "Outgoing message"
row as soon as Send returns, before any network work (see Reading): the
message answered stays expanded, the quick reply closes to Idle, and the
list re-reads, so the conversation moves up by the send time with the sent
text as its preview. A reply is anchored to its conversation by
`inReplyTo`, a forward by `forwardOf` (the forwarded message; every forward
the app sends passes it).
Esc or `Cmd+W` closes a compose window, keeping the draft.

What is typed right after a key that opens a reply box or a compose window
goes into its text, however long that takes to appear, and never acts on the
mail behind (`EditorsAhead`), nor goes into another text that still has the
keyboard. A click, choosing something else or Esc ends the wait and drops what
was typed; from then on the keys act on the mail again, also while the editor
is still being opened. A reply or forward that cannot be started leaves the
reply that is there as it is, and what was typed for it is dropped. A chord with Command or Control is not kept: New
Message, Quit and the like work, Paste goes nowhere until the text is there.
The same goes for "Full editor" (`Cmd+O`), from the key on.

While a compose window has the keyboard (`ComposeCenter.hasKeyboard`; a file
panel in front of it counts as the window) the menus' commands about mail,
the list, search and tabs are disabled with their key equivalents, so nothing
happens to the conversation in the main window behind it. New Message,
Receive Mail, Add Account…, Command Palette and Show Activity stay
(`AppModel.runsInComposeWindow`, `menuEnables`), and so do Undo and Redo of
the text; undoing a mail action waits for the main window. The palette opens
over the main window and keeps all its commands there. A message window acts
on its own conversation as before. The same items are off while a question is
prepared or on screen in the window with the keyboard, and while a menu,
picker or popover is open over the main window (`AppModel.menuAccepts`).

Formatting (the Figma "Compose, formatting toolbar" frames, light and dark):
between the fields and the text the compose window has a toolbar of icon
buttons (`ComposeFormattingBar`: 8 above, 18 at the sides, buttons 2 apart,
groups parted by a 1x16 border/subtle line): Bold (`⌘B`), Italic (`⌘I`),
Strikethrough | Heading, Quote, Code | Link (`⌘K`), Insert Image, Insert
Table | Bulleted List, Numbered List. Insert Image moved here from the bottom
bar. Zen has no toolbar; the three shortcuts work there too, while the text
has the keyboard. The draft stays plain Markdown: an action only writes the
markers. Bold, Italic, Strikethrough and Code wrap the selection (`**`, `*`,
`~~`, a backtick) or unwrap it when it is already wrapped, and with nothing
selected insert the pair with the cursor between; Heading (`## `), Quote
(`> `) and the lists (`- `, `1. `, `2. `…) toggle the prefix of every selected
line, one list kind replacing the other; Link writes `[selection](url)` with
`url` selected (`[text](url)` with `text` selected when nothing is); Insert
Table puts a three-column table with two empty rows on its own paragraph
with the first header cell selected. The changes are pure functions of the
text and the selection (`MarkdownFormatting`), given to the text view as one
replacement (`TextReplacement`), so each is one step to undo.

The compose and Zen editors also draw the Markdown formatted while it is
written (`MarkdownEditor(stylesMarkdown: true)`; the quick reply and the
signature editor do not): bold is semibold, italic is italic, `~~struck~~`
is struck, inline and fenced code and pipe-table lines are in the monospaced
font one point smaller (JetBrains Mono when installed), and a heading line
is semibold at 17 pt (22 in Zen) on the same fixed line height. The markers
stay visible in text/tertiary, now including `~~`, a table's `|` and the
dashes of its separator row. `MarkdownStyles` finds the styled runs in the
same scan as `MarkdownMarkers`; the fonts are attributes of the text storage
(never of the stored string), applied to the edited paragraphs only, or to
the whole text when a fenced block is opened or closed. Pasting stays plain
and typing always starts in the body font.

A pasted table stays a table. When the pasteboard offers HTML with a data
table in it (copied from a mail, a web page or a spreadsheet), Paste in the
compose window, Zen and the quick reply inserts Markdown instead of the
plain text: the table as a pipe table with its columns padded to line up,
the text copied with it as plain text
(`MarkdownTextView.pasteTables(from:)`; the core's
`pastedTablesMarkdown(html:)` does the reading, see `rimu-render`). It goes
on a paragraph of its own (`PastedBlock`) and is one step to undo. Pipe
tables have one header row and no merged cells, so a header of several rows
is joined into one ("Nov-26 Personnel", "Nov-26 %") and a merged body cell
is written once; colours and other formatting are not kept. A line break
inside a cell is written `<br>`, which the preview and the sent mail show as
a line break inside tables only. HTML without a data table (a layout table
has one column, a table inside a cell, or very long cells), HTML above two
million characters, and the editors of signatures and templates paste plain
text as before.
`RIMU_SNAPSHOT_COMPOSE_FORMATTING=1` opens a compose window with the
frame's sample text in a snapshot run (use a copy of the data); `preview`
instead of `1` also turns the preview on.

A table in the preview and in the mail that is sent has grid lines: the core
(`rimu-render`, `style_tables`) writes them as inline styles, because mail
clients drop style blocks: collapsed borders, a 1px #c8ccd1 line and 6/10
padding on every cell, header cells semibold and left-aligned unless the
separator row gives the column an alignment (`:--`, `:-:`, `--:`), which
body cells follow too. The lines survive when the sent message is read
again, and do not make it count as mail with colours of its own.

### Outbox

An "Outbox" row under Sent in the sidebar counts the messages waiting to be
sent (queued or refused, all accounts); it shows while any wait or while it
is selected. The list has one row per message, newest first: "To: <first
recipient>" (+N), the subject, the account icon, the time it was queued, a
paperclip with attachments, and its state: "Sending…" while its account's
delivery pass runs or while the core is handing it to the server
(`OutboxStatus.sending`; Edit and Cancel then fail with "Could not take the
message back: the message is already being sent" and change nothing),
"Waiting to send", "Waiting for connection" (then "· tried
N times") while offline (with the "You are offline" banner), or "Not sent ·
<reason> · tried N times" (a refusal such as "550 mailbox unavailable",
"sign-in expired", "couldn't reach <host>", or "May have been delivered;
check Sent before retrying" when the connection broke after the message
went out; a message whose last attempt failed reads as failed until it is
retried). The reading pane shows the
subject, a status strip with Retry (try now and deliver at once), Edit (back
into compose; it leaves the queue) and Cancel (back to Drafts, with the undo
bar "Moved to Drafts", whose Undo sends it again), the recipients, account
and attempts, and the message as it will be sent with its attachments. A
forward with an HTML original (`OutgoingMessage.quotedDocument`; Figma
"Outbox, forward with HTML original — Dark") shows the user's own text
straight on the pane and the original 14 below it, in a second web view
under the caption "Forwarded message · <sender> · <date>" (`quotedSender`,
`quotedDate`); when the active colour set is a dark one and the original is
light-only (`quotedNeedsLightPaper`) the original is darkened on the pane
(with darkening off, caption and original sit on the paper
card; the own text never does) (`OutgoingBody`, `BodyPaper`,
`ForwardedOriginalCard`). An own text with nothing to draw
takes no space. Both web views get their inline images from the outbox
entry. `j`
and `k` move, `#` cancels, archive and the other mail keys do nothing there.
The list follows every delivery pass, send, undo, retry, edit, cancel and the
regular tick. The sidebar's status line shows sync status only; offline it
reads "Offline · N waiting to send". `RIMU_SNAPSHOT_OUTBOX=normal` (or
`offline`, `empty`, `forward`: the selected message is a forward with a
light-only HTML original) shows the Figma sample messages in memory;
`RIMU_SNAPSHOT_COMPOSE_FORWARD=1` opens a compose window with the sample
forward and its "Forwarded original" card (`ForwardSnapshotSample`). A waiting
reply or forward also shows in its conversation (see Reading); Cancel and
Edit take its row away there, Retry updates it.

## Accessibility

What VoiceOver and the keyboard get, none of it drawn:

- **Lists.** The message list is the group "Messages" (the Outbox:
  "Outbox"). A row is one element with one label: "Unread", the sender, the
  subject, "3 messages", the preview, the date as the row shows it ("Until …"
  or "Returned …" for a snoozed conversation), "Starred", "Answered",
  "Forwarded", "Has attachments"
  and the account where its icon is shown (`RowAccessibility`). Its default
  action opens it; its actions are the enabled lines of its right-click menu
  (Archive, Move to Trash or Delete for Good…, Move to Spam or Not Spam, Star, Snooze, Mark as
  Read or Unread), "Expand" or "Collapse" for a conversation, and Show Menu.
  An action acts on its own row, whatever is selected
  (`AppModel+RowAccessibility`, `RowAccessibilityActions`). VoiceOver's
  cursor follows the list cursor.
- **Menus and popovers.** Each of the app's own menus and popovers is a
  labelled, modal group; VoiceOver moves into it when it opens and back to
  the control that opened it; the highlighted line is marked selected and
  spoken with its time or key, and the current value reads "checked"
  (`MenuAccessibility`, `Announcer`). A Settings pop-up button reads the
  setting's name and its value.
- **Sidebar rows.** A mailbox, label or folder row, the "Labels"/"Folders"
  header and the account row have the enabled lines of their right-click menu as
  actions, and Show Menu; the delete confirmation is a labelled modal group
  (see Folders and labels).
- **Actions shown on hover** are also accessibility actions: "Remove" on a
  recipient, "Close Tab" on a tab, the row actions in Settings › Addresses,
  "Remove" on a custom theme.
- **Keys.** While any menu or popover of the main window is open the
  window's own shortcuts are off (`WindowOverlay`). Left and Right expand
  and collapse a conversation only when a row is selected and no control
  has keyboard focus.
- **Mail.** The message body is labelled "Message body"; a mail's `role`
  and a few `aria-*` attributes are kept (see "Rendering" in the
  architecture notes), so layout tables are not read as data tables.
- **Reduce Motion** stops the app's own slides and fades (`Motion`).
- **Targets.** The small controls (a tab's close button, the toggle, a
  checkbox, the
  notice's dismiss button) take clicks in a larger area than they draw.
- **Text size** (Settings › Appearance): Small, Default, Large, Larger
  scale the app's own text and what holds it; email bodies keep their own
  size (Settings › Reading). See Settings.
- **Selection.** In a multiple selection each selected row shows a check in
  an accent circle where its avatar was, so a selection is not told by its
  fill alone (`RowLook.leading`, `SelectionCheck`); a single open row keeps
  its avatar.
- **Keyboard focus.** The current row of the list (and of the Outbox, and an
  open child row) has a 2 pt accent ring while the list has keyboard focus,
  and keeps its fill with a 1 pt `border/control` outline while focus is
  elsewhere (search, the quick reply, an open menu or popover, another
  window). The list has keyboard focus whenever the window's single keys
  reach it, as AppKit sees it: the window is key and no text field is
  edited (`ListKeyboardObserver`, `RowLook.listTakesKeys`,
  `AppModel.listHasKeyboard`). SwiftUI's own focus is not asked, since the
  keys are read from the event stream (`KeyCommandMonitor`): the ring is
  there right after launch and after a click on the message. The outline
  replaces the old accent bar and is drawn inside the row without moving
  its content, so the row keeps its height (`RowLook.outline`, `rowOutline`). Theme cards in Settings ›
  Appearance are reached with Tab, chosen with Space, and the focused card
  has a 2 pt accent ring 3 pt outside its preview.
- **Increase Contrast** (System Settings › Accessibility › Display), read at
  launch and followed live (`DisplayContrast`): faint text
  (`text/tertiary`) is drawn in `text/secondary` and `text/secondary` in
  `text/primary`, in one place (`Palette`); every list row has a 1 pt
  `border/control` outline and the current row a `text/primary` one (2 pt
  with the list focused, 1 pt otherwise); buttons, switches and checkboxes have a 1 pt
  `text/primary` outline (1.5 pt around an empty checkbox). `RIMU_SNAPSHOT_INCREASE_CONTRAST=1` draws a
  snapshot run this way; `RIMU_SNAPSHOT_LIST_FOCUS=1` (or `0`) and
  `RIMU_SNAPSHOT_THEME_FOCUS=1` show the focus looks, since a snapshot app
  has no key window.

- **Contrast.** In every built-in set: `text/tertiary` reads at 4.5:1 on
  bg/window, bg/surface, bg/elevated and bg/inset; `text/secondary` on those
  and on bg/selected and bg/selected-accent; status success, warning and
  danger and `text/accent` on the first three; a primary button's label
  (`text/on-accent` on `accent/button`) at 4.5:1; control outlines and a
  switched-off toggle (`border/control`) at 3:1 on the first three
  (`ThemeContrastTests`). A row's faint text (dates, counts, previews) takes
  `text/secondary` while the row is selected (`Palette.faintText`). Under
  Increase Contrast the remapped colours meet the same targets in every
  built-in set (`SelectionFocusContrastTests`).

## Shortcuts

| Key | Action |
| --- | --- |
| `j` / `k` | Next / previous row, through the messages of expanded conversations (also Up / Down in the list) |
| Right / Left | Expand / collapse the selected conversation (from a message row: collapse and select the conversation) |
| `n` / `p` | Next / previous message in the conversation |
| `Shift+N` / `Shift+P` | Last / first message in the conversation |
| `o` | Open the selected conversation (the first row when none is selected) |
| `g` then `i` | Go to All inboxes (the second key within a second) |
| `Shift+O` / Option-click | Open the conversation in a new tab |
| Double-click | Open the conversation in a window of its own |
| `Cmd+Return` | On a selected search result: open it in a new tab |
| `x` / `Cmd`-click | Select or deselect a conversation |
| `Shift+J` / `Shift+K` (Shift+Down / Up) | Extend or shrink the selection (also Shift-click for a range) |
| `Cmd+A` | Select all conversations in the list |
| `v` | Move to a mailbox of the same account |
| `l` | Gmail: add a label, or take off one every selected conversation has |
| `Cmd+1` … `Cmd+8` / `Cmd+9` | Show the mailbox tab or a mail tab / the last tab |
| `Cmd+W` | Close the mail tab (on the mailbox tab: close the window) |
| `e` | Archive |
| `#` | Move to Trash (in Trash: Delete for Good…, which asks; in the Outbox: Cancel, back to Drafts) |
| `!` | Move to Spam (in a Spam folder: Not Spam, back to the Inbox) |
| `b` | Snooze: opens the menu of times (in Snoozed: Unsnooze, back to the Inbox at once) |
| `s` | Star or unstar |
| `Shift+U` / `Shift+I` | Mark unread / read |
| `/` | Search |
| Up / Down, Enter, Tab, Esc | In the search hint panel: move, insert an operator (Enter) or complete a value (Enter or Tab), close |
| Enter | In the search field: search now |
| Arrow Down | From the search field to the results (when the hint panel is closed) |
| `Esc` | Close the find bar; clear the selection or the search; close a compose window |
| `c` | New message (also `Cmd+N`) |
| `r` / `a` | Reply / reply all (quick reply) |
| `f` | Forward (quick reply) |
| `⌘O` / `Cmd+Return` / Esc | In the quick reply: full editor / send / close and keep the draft |
| Return, `,` / Tab / Backspace / Esc | In the quick reply's address input: add the chip / add the chip and move to the text / remove the last chip (empty input) / close the suggestions, else the quick reply (the draft is kept) |
| `Cmd+Return` | Send (in compose) |
| `Cmd+.` / `Cmd+P` | Zen mode / preview (in compose) |
| `z` / `Cmd+Z` | Undo the last action; press again to step further back (the last 20 actions of this run) |
| `Cmd+P` / `Option+Cmd+P` | Print the message a reply would answer / the whole conversation (not in compose, where `Cmd+P` is the preview) |
| `Shift+Cmd+S` | Save the message a reply would answer as an .eml file |
| `Shift+Cmd+H` / `Option+Cmd+U` | Show that message's headers / its raw text in its source window |
| `Cmd+F` | Find in the open messages |
| `Cmd+G` / `Shift+Cmd+G` | Next / previous match (also Return / `Shift+Return` in the find field) |
| `Cmd+S` | Save the search on screen: name it in the sidebar's Saved searches |
| `Cmd+R` | Receive mail: reconnect at once and sync every account |
| `Cmd+K` | Command palette |
| `Option+Cmd+0` | Activity window |

These are the Gmail keys, the default preset.

Holding a key repeats only what moves about: next and previous conversation,
message or match, the arrows and extending the selection (`MailCommand.repeatsWhileHeld`;
scrolling is the system's). Every other command acts once per press, however
long the key is held, also with the preset chords, the menu's key equivalents
(`Cmd+Z` in a text still repeats) and Return or Esc in a menu or picker.

With a keyboard layout that has no Latin letters (Russian, Greek, Hebrew, …)
every shortcut works by the key's position: "о" is on the J key, so it is
`j`, and Shift+3 is `#` where the layout has "№" there. The position is read
in the Latin layout used last, as macOS does for the menus, else in the U.S.
one (`ShortcutCharacters`, `KeyLayout`, `USKeyPositions`). Latin layouts such
as AZERTY and Dvorak keep their own letters. This covers the single keys, the
`Cmd` and `Ctrl` chords the windows take themselves (`Cmd+W`, `Cmd+A`, the
presets, `Cmd+P` and `Cmd+.` in compose, `Cmd+O` in the quick reply, `Cmd+F`
in a source window) and `z` in Settings; typing text is not affected.

### Shortcut presets

Settings › Shortcuts offers three presets (`KeymapPreset`, kept by
`KeymapSettings`). Gmail has the single keys above (`KeyboardMap`,
`KeySequence`). Apple Mail and Outlook have no single keys: their chords
are in `Keymap` (Apple Mail's from the menus of Mail on macOS 27, Outlook's
from Microsoft's "Keyboard shortcuts in Outlook for Mac").

| Action | Apple Mail | Outlook |
| --- | --- | --- |
| Next / previous conversation | Down / Up | Down / Up, `Ctrl+]` / `Ctrl+[` |
| Reply / reply all / forward | `Cmd+R` / `Shift+Cmd+R` / `Shift+Cmd+F` | `Cmd+R` / `Shift+Cmd+R` / `Cmd+J` |
| New message | `Cmd+N` | `Cmd+N` |
| Archive | `Ctrl+Cmd+A` | `Ctrl+E` |
| Move to Trash | Delete, `Cmd+Delete` | Delete, `Cmd+Delete` |
| Move to Spam / Not Spam | `Shift+Cmd+J` | `Shift+Cmd+J` |
| Snooze / Unsnooze | `Ctrl+B` | `Ctrl+B` (neither app has a key for it; this follows the Gmail keys' `b`) |
| Star or unstar | `Shift+Cmd+L` | `Ctrl+5` (Outlook's "flag with no due date") |
| Mark read / unread | `Shift+Cmd+U` (toggles) | `Cmd+T` / `Shift+Cmd+T` |
| Move | `Ctrl+Cmd+M` (Mail's "Move to Predicted Mailbox") | `Shift+Cmd+M` |
| Search | `Option+Cmd+F` | `Option+Cmd+F` |
| Receive mail | `Shift+Cmd+N` | `Ctrl+Cmd+K` |
| Open in a window of its own | `Cmd+O` | `Cmd+O` |
| Send (compose, quick reply) | `Shift+Cmd+D` | `Cmd+Return` |

Unchanged in every preset: the arrows, Right / Left, `Cmd+1…9`, `Cmd+W`,
`Cmd+A`, Shift+Down / Up, `Cmd+Return` on a search result, `Cmd+K`,
`Cmd+Z`, `Cmd+F`, `Cmd+G`, `Shift+Cmd+G`, `Cmd+P`, `Option+Cmd+P`, `Option+Cmd+0`, Esc, the compose keys
`Cmd+.` and `Cmd+P`, and every mouse gesture. Without a key in these two
presets (still in the menus and the palette): next / previous / last /
first message, open conversation, open in a new tab from the list, go to
Inbox, select, label.

A chord with Command and a letter or digit is also the menu item's key
equivalent (`MailCommand.menuShortcut(in:)`); Delete, `Cmd+Delete` and the
Control keys act only while no text is edited, so they keep editing text
in a field. The mail windows take every preset-specific chord themselves
(`Keymap.windowCommand`), so a new preset's keys act at once. The menu bar
carries the stored preset's keys from launch (`RimuApp` reads it with
`@AppStorage`). Key caps in the row menu, the bulk buttons, the quick
reply, the undo toast, the search field, tooltips and the palette show the
preset's keys. Two commands exist for these presets: `toggleRead` (keys
only) and `openInNewWindow` (also in the Mailbox menu and the palette).

Opening a conversation marks the messages it expands as read. Single-key shortcuts only act in the main
window and are off while a text field or the compose editor has focus. Actions
go through the mailbox each row names (also in All inboxes and search
results); archive and trash remove the row from the list, star and read
changes keep it. Mail is read from the bottom of the list up: after archive or
trash the row above opens while any row above is unread, otherwise the row
below (the row above when it was the last). A row whose mailbox the core does not know cannot be changed.

### mailto links

Rimu opens `mailto:` links: the packaged app declares the scheme
(`CFBundleURLTypes` in `Packaging/Info.plist`), so it can be chosen as the
Mac's mail app (today in Mail › Settings › General › "Default email
reader") or with "Open With". A link opens a compose window for a new
message with To, Cc, Bcc, the subject and the body as the link gives them,
the account's signature under the body, written from the account `c` would
write from; the cursor starts in the body when the link names a recipient,
else in To. This works when the link launches the app; with no account yet
the link is kept and its window opens once the first account is added. A
`mailto:` link clicked in a message goes the same way without leaving Rimu.

`MailtoLink` reads the link (RFC 6068): the addresses of the path and of
`to`, `cc` and `bcc` fields (lists split at commas before percent-decoding,
so `%2C` stays inside an address), the first `subject` and the first `body`,
UTF-8, `+` as a plus sign, `%0D%0A` as a line break. Every other field
(`from`, `attach`, `in-reply-to`, …) is ignored, so a link cannot attach a
file or set a header. Line breaks in an address or the subject become
spaces, control characters and the characters that hide or reorder text are
removed, a value that is not valid UTF-8 is dropped, at most 100 addresses
are kept per field and a link over 64 KB is refused. The body is put into
the Markdown source as it is.

`RimuAppDelegate` takes the system's "open this URL" events itself
(`applicationWillFinishLaunching`, `openURLEvent`), before SwiftUI sees
them: left to SwiftUI, a link also showed the main window anew, a flash
behind the compose window. It keeps the links until the core is open
(`openMailtoLink`); `AppModel.compose(mailto:)` opens
the window. `DefaultMailApp` (with `MailHandlerRegistry` over `NSWorkspace`)
knows whether Rimu is the Mac's mail app and can ask the system to make it
so. Settings › General starts with the row "Default mail app"
(`DefaultMailAppRow`; Figma 477:56104, 477:56197): the button "Make Rimu
the Default" while another app opens the links (the change takes effect at
once; macOS does not ask), the plain text "Rimu is the default" once Rimu does; the state is
read again whenever the app comes forward. A development run (`swift run`)
has no bundle, so the system never sends it links and it cannot be the
default: the button is shown disabled there. Links clicked inside its own
messages still open its compose window. A snapshot run uses a registry in
memory and shows "Rimu is the default" with `RIMU_SNAPSHOT_DEFAULT_MAIL=1`.

### Updates

The packaged app updates itself with Sparkle 2. Its feed is
`https://rimu.email/appcast.xml` (`SUFeedURL` in `Packaging/Info.plist`); an
update is accepted only if it is signed with the EdDSA key whose public half
is in the build (`SUPublicEDKey`) and, like the app, with the same Developer
ID. By default the app looks once a day and downloads and installs what it
finds without asking (`SUEnableAutomaticChecks`, `SUAutomaticallyUpdate`,
`SUScheduledCheckInterval` 86400); the new version runs from the next start.

- Rimu › Check for Updates… (under About) looks now. What it finds, and any
  prompt, is Sparkle's own standard window.
- Settings › General ends with two rows (Figma 474:56000, `UpdateRows`):
  "Update automatically", a checkbox that turns both the scheduled check and
  the unattended install on or off, and the version with the last check,
  "Rimu 1.0 (160) · Last checked today at 14:05" (the date as the Mac
  formats it, a relative day in lower case; nothing after the build number
  before the first check), with a "Check for Updates" button after it (under
  it at the text sizes where the two do not fit on one line).

The app talks to Sparkle through `UpdateService` (`SparkleUpdateService`),
and `UpdatesModel` holds what the menu item and the rows show. An updater is
started only in a packaged app whose Info.plist has a feed and a public key
(`UpdateFeed.isConfigured`): a development run (`swift run`, the tests) and a
build packaged without the key never check, and both controls are disabled
there. A snapshot run shows a fixed sample (version 1.0, build 160, checked
today at 14:05) and starts no updater.

`package.sh` copies `Sparkle.framework` into `Contents/Frameworks` without
its two XPC services (they are for sandboxed apps), signs its `Autoupdate`
and `Updater.app` and then the framework before the app (never with
`--deep`), and writes the public key into Info.plist from
`RIMU_SPARKLE_PUBLIC_KEY`, else from the first line of
`Packaging/sparkle-public-key.txt` (a public key, so the file may be
committed). Without a key the build says so and does not look for updates.

### Installing a build on this Mac

```bash
./install.sh
```

builds the app, signs it with the first "Developer ID Application"
certificate in the Keychain, has Apple notarize it (notarytool profile
`rimu`), quits the Rimu running from `~/Applications` or from `build/`
(waiting for it to save open drafts), replaces `~/Applications/Rimu.app`
with the new build and opens it. The new copy is put beside the old one and
swapped in, and the old one goes to the Trash: macOS does not let another
program change files inside an installed app. `RIMU_SIGN_IDENTITY`, `RIMU_NOTARY_PROFILE`,
`RIMU_INSTALL_DIR`, `RIMU_INSTALL_OPEN=0` and `RIMU_PACKAGE_DIR` change the
certificate, the profile, the folder, whether it opens, and where it builds.

### Releasing

The version is `version` in the root `Cargo.toml`
(`CFBundleShortVersionString`); the build number is the number of commits
(`git rev-list --count HEAD`, `CFBundleVersion`). Sparkle compares build
numbers, so a release must be built from a commit later than the last
release's: `release.sh` stops before building when the feed already has that
number or a larger one. `scripts/build_number.sh` counts the commits, and
refuses a shallow checkout for a signed build (`git fetch --unshallow` gets
the rest); an ad-hoc build only gets a warning.

Once, before the first release:

1. Make the update signing key with Sparkle's tool (after a `swift build`):
   `.build/artifacts/sparkle/Sparkle/bin/generate_keys`. It puts the private
   key in the login Keychain and prints the public key; save that line as
   `Packaging/sparkle-public-key.txt`. Keep a copy of the private key
   somewhere safe (`generate_keys -x file` exports it): without it no
   installed copy of Rimu accepts another update.
2. Have a "Developer ID Application" certificate in the Keychain and a
   notary profile (`xcrun notarytool store-credentials <profile>`).
3. The archives are assets of releases of this repository,
   `rimu-app/rimu`, so it must be public before the first release:
   downloads from a private repository's releases need a sign-in.
4. Check that the name is free: trademarks, domains, and package names
   (Homebrew, crates.io, npm, Flathub, app stores). Not done yet for Rimu.

For each release, from this directory:

```bash
RIMU_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" RIMU_NOTARY_PROFILE=profile ./release.sh
```

It runs `package.sh` (signed, notarized, stapled), zips the app as
`build/updates/Rimu-<version>-<build>.zip`, signs the archive and adds it to
`public/appcast.xml` in the website's repository,
[rimu-app/website](https://github.com/rimu-app/website) (older entries are
kept). Before it writes the feed it reads the new entry back and compares its
version, address, length and signature with the archive, using the public key
in the app (`scripts/release_feed.py`); if anything differs, an older entry
changed in any way, or another release replaced the feed meanwhile, the old
feed stays. If a release was prepared but never published, restore the feed in the
website's checkout before running the script again for the same commit. It
expects the website's repository checked out next to this one, as
`../website` from the root of this repository; `RIMU_RELEASE_SITE` names its
`public` folder when it is somewhere else. The entry has the download
address
`https://github.com/rimu-app/rimu/releases/download/v<version>-<build>/Rimu-<version>-<build>.zip`.
`RIMU_RELEASE_NOTES=notes.md` puts release notes into the update window. It
uploads nothing. Then:

1. Push the commit, then create the release `v<version>-<build>` (a tag on
   that commit) in `rimu-app/rimu` with the
   zip as its asset (the tag and the file name must be exactly these).
2. Commit and push `public/appcast.xml` in the website's repository, which
   publishes the site, so that the new `appcast.xml` is at
   `https://rimu.email/appcast.xml`. Do this after the asset is up: apps
   start downloading as soon as the feed names it.

Archives of earlier releases stay in `build/updates`; delete them by hand.

To try the script, set `RIMU_RELEASE_UNSIGNED=1` and a throwaway key
(`RIMU_SPARKLE_PUBLIC_KEY` and `RIMU_SPARKLE_KEY_FILE`; without them it
stops). A trial is ad-hoc signed, reads the website's feed if there is one,
and writes the app, the archive and the new feed to a new temporary folder
that it names at the end; `RIMU_PACKAGE_DIR` moves only the app. It never
writes to `build/updates` or the website. Such a build must not be
published. The build is for Apple silicon only, as `package.sh` builds for
the Mac it runs on.

The tests of these scripts run them in a temporary checkout with stand-ins
for the compilers, the signing tools and Sparkle's generator (from this
directory):

```bash
python3 -m unittest discover -s scripts/tests
```

## Not built yet

- Zen: a header with the recipients on hover, a full-screen presentation, and
  the original of a reply or forward. Its card is only in the compose
  window, under the Markdown; the preview pane does not show it either.
- Expanding an "Outgoing message" row in its conversation (no Figma frame
  draws it yet). The Outbox shows the whole message.
- Sending encrypted mail. Reading it and signing outgoing mail work.

New commands go into `MailCommand`; the menus and the palette follow it.
