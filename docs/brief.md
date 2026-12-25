# Rimu: product brief

Nov 28, 2026 · Gleb Vodovozov

> The original scope, kept as a record. It says what v1 was meant to be, not
> what works today: for that see [Status](../README.md#status). Decisions
> changed since are marked "Since" below; how things are built now is in
> [architecture.md](architecture.md).

## Vision

Rimu is a fast, quiet, keyboard-first mail client for people with large mailboxes, shipping on macOS first and Linux second. It keeps all mail in a local database, so search and navigation never wait on the network.

Principles:

- **Search first.** Finding a message is the main way to move around, not a side panel.
- **Instant feel.** Every action responds in under 100 ms; network work happens in the background.
- **Calm by default.** Show the message, hide the chrome. Nothing loads from the internet unless allowed.
- **Keyboard everywhere.** Every action has a shortcut; the mouse is optional.
- **Native, not web.** A shared Rust core, with a native UI per platform.

## Core concepts

- **Account.** One mailbox with its own IMAP, SMTP and identity settings. The UI shows all accounts in one place, and can narrow to a single account.
- **Local store.** The full copy of mail lives on disk (all folders, full bodies, attachments): raw message files, with SQLite for metadata only. The UI reads only from the store; sync updates it in the background. Offline works by default.
- **Search index.** A keyword index (typo-tolerant, stemmed) plus a local semantic index, kept in sync with the store. The same engine powers the search bar, filters and saved searches.
- **Conversation.** Messages are grouped into threads, and a message that sits in several folders or labels is shown once.
- **Content policy.** Each message has a policy for remote assets (images, fonts, CSS, tracking pixels): block, allow for this message, or allow for this sender. Blocking is the default. The UI to manage it comes later.
- **Draft.** Written in Markdown, rendered to HTML with a plain-text part at send time. A draft lives in the local store and syncs to the server's Drafts folder.
- **Command.** Every action (archive, reply, move, search) is a named command with a shortcut, reachable through a command palette.

## Features

v1 covers the eight asks; the Later column lists what is planned but not needed to ship.

| # | Area | v1 | Later |
| --- | --- | --- | --- |
| 1 | Protocols | IMAP (IDLE for push, CONDSTORE/QRESYNC for fast resync), SMTP send, OAuth2 login for Gmail and Outlook over IMAP, app passwords | Gmail API (labels, faster sync, push); JMAP; Exchange/Graph |
| 2 | Accounts | Many accounts, unified inbox, per-account view, one identity per account, signatures | Several identities per account, send-as aliases |
| 3 | Store and search | Local DB of all mail; instant search as you type; typo tolerance and prefix match; operators (`from:`, `to:`, `subject:`, `has:attachment`, `after:`, `before:`, `in:`, `account:`, phrases, `-exclude`, `OR`); attachment names and text; results ranked, de-duplicated across folders; local semantic search (meaning, not just words), indexed as mail downloads | Saved searches as smart folders |
| 4 | HTML rendering | Sandboxed HTML view (no scripts); all remote assets blocked by default; one-click "load for this message"; plain-text fallback | Asset policy UI (per sender, per domain, tracker list); tracker report per message |
| 5 | Speed | Cold start under 1 s; open a message under 50 ms; search results under 100 ms on 1M messages; all network work off the UI thread | Performance dashboard for debugging |
| 6 | Calm UI and Zen mode | Three panes at most; no ads, badges or promos; Zen compose that hides everything except the draft | Themes, density settings |
| 7 | Markdown | Write in Markdown with live preview; send as HTML plus plain text; paste images inline | Templates, snippets |
| 8 | Shortcuts | Gmail shortcut set by default (`j`/`k`, `e`, `r`, `a`, `c`, `/`, `g i`, `#`); command palette (Cmd+K) | Custom keymaps; Vim and Apple Mail presets |

Search: a Tantivy index for keywords, merged with a local embedding model by reciprocal-rank fusion, with incremental updates. Rimu owns the store, so the index updates as mail syncs and needs no file scanning.

## Everyday essentials

Beyond the eight asks, v1 needs these to work as a daily client.

| Area | v1 |
| --- | --- |
| Mail actions | Archive, delete, move, star, mark read or unread, labels and folders, spam; undo for every action, including undo send (short delay before sending) |
| Offline sending | Outbox that queues mail offline and sends when the connection returns, with a visible state and retry |
| Security and privacy | Passwords and OAuth tokens in Keychain (macOS) or Secret Service (Linux); TLS required; no telemetry, no servers of our own; local data relies on full-disk encryption (FileVault, LUKS) |
| Recipient autocomplete | Suggestions built from mail history, ranked by how often and how recently you wrote to someone |
| Notifications | New-mail alerts, dock badge with unread count, on or off per account |
| Attachments | Inline preview (Quick Look on macOS), save, drag and drop in and out, searchable by name and content |
| Replying to HTML mail | The reply is written in Markdown; the original is quoted below as it was sent, untouched |
| Search languages | Stemming for English only; other languages match by exact word, prefix and typo tolerance |
| Distribution | Signed and notarized app for macOS; Flatpak for Linux; open source under the MIT license |

## Architecture direction

All mail logic lives in one Rust core; each platform gets a thin native UI on top. The UI never touches the network or the database directly.

```
+-------------------------------+   +-------------------------------+
| macOS app (v1)                |   | Linux app (next)              |
| SwiftUI, WKWebView for HTML   |   | Rust-native toolkit, to try    |
+---------------^---------------+   +---------------^---------------+
                |                                   |
+---------------v-----------------------------------v---------------+
| Bridge (UniFFI): commands go down, change events come up          |
+--------------------------------^----------------------------------+
                                 |
+--------------------------------v----------------------------------+
| Rust core                                                         |
|  Sync             Store          Search         Render    Compose |
|  IMAP, SMTP       Raw files +    Tantivy index  HTML      Markdown|
|  Gmail API later  SQLite         local vectors  sanitizer to HTML |
|                                                 asset     + plain |
|                                                 blocking  text    |
+----^--------------------------------------------------------------+
     |
+----v----------------------+
| Mail servers (IMAP/SMTP)  |
+---------------------------+
```

The UI sends commands (archive, search, send) and redraws on change events from the core, so lists update without polling. Likely building blocks: raw message files with SQLite for metadata, Tantivy for search, a sanitizer such as ammonia for HTML, and UniFFI for Swift bindings. Linux follows once the core and the macOS app are stable.

## Screens and flows for Figma

The design should cover these screens on macOS, in light and dark mode.

| Screen | What it needs to show |
| --- | --- |
| Main window | Sidebar (accounts, folders, saved searches, collapsible), message list, reading pane; search bar always on top |
| Search results | Results as you type, matched words highlighted, filter chips for operators, account and folder of each hit, keyboard selection |
| Reading view | Thread with collapsed older messages; a quiet "remote content blocked" note with "load" action; attachments row |
| Compose | Markdown editor with toggle or side preview; To/Cc/Bcc, from-account picker, attachments |
| Zen compose | Full screen, only the draft text and a faint subject line; recipients and send on hover or shortcut |
| Command palette | Cmd+K list of actions with their shortcuts, fuzzy filter |
| Onboarding | Add account (Gmail and Outlook OAuth, manual IMAP/SMTP), first-sync progress, search ready while sync runs. Since Dec 5, 2026 Gmail is added with an app password; sign-in with Microsoft needs a client id, from the build or from a file on the Mac |
| Settings | Accounts, shortcuts list, appearance; a placeholder for content policy |
| Notifications and undo | New-mail notification; undo bar after archive, delete and send; outbox state when offline |
| Error and empty states | Offline, expired login, sync failure, send failure, no search results, empty inbox |

Key flows to prototype:

1. First run: add an account, watch the newest mail appear, search before sync ends.
2. Triage: go through the inbox by keyboard only (`j`, `k`, `e`, `#`, `r`).
3. Find: press `/`, type `from:anna invoce`, open the hit, jump to its thread.
4. Write: reply, switch to Zen mode, write in Markdown, preview, send.
5. Blocked content: open a newsletter with blocked images, load them for this one message.

## Out of scope for v1

Calendar and contacts, mobile apps, Windows, Exchange, rules and filters, and any cloud service of our own. Encrypting the local database and index is a later option.

Since: mail rules were built (Dec 5, 2026; see [Rules](../README.md#rules)), and invitations in mail can be read and answered. There is still no calendar.

## Decisions

| Topic | Decision |
| --- | --- |
| Mail storage | Raw message files on disk, SQLite for metadata only, so the database stays small |
| Semantic search | In v1. The store starts empty, so messages are embedded as they download. Since Dec 6, 2026 it is the user's choice and off until turned on, because its model is a 487 MB download |
| Sync scope | All folders and full bodies, so search covers everything |
| Local encryption | Rely on full-disk encryption in v1; app-level encryption is a later option |
| PGP and S/MIME | In scope since Dec 17, 2026, built in four slices: check signatures (done), decrypt (built Dec 18, 2026), sign (built since), encrypt (not built). PGP uses the `pgp` crate (rPGP) with Rimu's own key store, private keys in the Keychain; S/MIME uses the macOS Security framework with certificates and keys in the login Keychain. Keys are learned from Autocrypt headers; a WKD lookup happens only when the user asks. Encrypted mail is left out of search text unless the user turns on "Search encrypted mail" |
| License | Open source, MIT for now |
| Linux UI toolkit | Explore a Rust-native toolkit (Iced, Slint, GPUI); reconsider when Linux work starts |
| HTML rendering | WKWebView on macOS v1. Blitz was evaluated on Nov 28, 2026 and ruled out for now: no SwiftUI embedding, gaps with legacy email HTML, still in beta. Revisit Blitz for Linux around mid-2027, with WebKitGTK as the fallback |
