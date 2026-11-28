# Shide

A fast, quiet, keyboard-first mail client for large mailboxes. macOS first,
Linux next. All mail is kept in a local store, so search and navigation never
wait on the network. MIT licensed.

- [Product brief](docs/brief.md)
- [Architecture and library choices](docs/architecture.md)
- [About the name](NAME.md)

## Status

Early. The Rust core is being built bottom-up; there is no app yet.

| Crate | What | State |
| --- | --- | --- |
| `shide-model` | Shared plain types (`IndexDoc`, `ParsedMessage`, `DocSet`) | working |
| `shide-mime` | Raw mail to `ParsedMessage` (`mail-parser`) | working |
| `shide-store` | SQLite metadata, raw message files, threading | working |
| `shide-extract` | Attachment text: PDF, OOXML, ODF, RTF, HTML | working |
| `shide-embed` | Embedding model and vector store | working |
| `shide-search` | Tantivy index, query language, hybrid ranking | working |
| `shide-render` | HTML sanitizer, content policy, Markdown to HTML | working |
| `shide-sync` | IMAP sync, SMTP send, OAuth | not started |
| `shide-core` | Facade: ingest, index, search with folder and flag filters | started (keyword search end to end) |
| `shide-ffi`, `shide-cli` | Swift bindings, headless CLI | not started |
| `apps/macos` | SwiftUI app | not started |

## Getting started

Requirements: Rust stable (1.85 or newer) via [rustup](https://rustup.rs).

```bash
cargo test --workspace
```

```bash
cargo clippy --workspace --all-targets -- -D warnings
```

The first build downloads ONNX Runtime for `shide-embed`. The embedding model
itself (multilingual-e5-small, about 120 MB) is downloaded on first use, not
by the tests.

## Layout

```
crates/   Rust workspace, one crate per responsibility
docs/     brief and architecture
```
