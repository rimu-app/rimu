# rimu-mime

Turns raw mail into `rimu_model::ParsedMessage`: decoded headers, normalized
message ids, a plain-text body, a list preview and the attachments. It also
builds outgoing mail. Parsing is done by `mail-parser`; this crate does no I/O.

```rust
let parsed = rimu_mime::parse_message(raw, &rimu_mime::no_extract);
```

- **Attachment text** comes from a callback, normally `rimu-extract`, within
  one budget per message: 200,000 characters, and at most 20 files of 30 MiB
  together. An attachment past the budget keeps its name, size and type, so it
  is still found by name. An attached message gives its subject and text, not
  its own attachments.
- **Charsets.** Text is converted from the charset it was sent in, Chinese,
  Japanese and Korean ones included. An HTML part that declares none is read
  in the one its `<meta>` tag names (`src/charset.rs`).
- **`winmail.dat`.** Outlook can wrap attachments and the formatted body in
  this file (TNEF). Its contents take its place before the parts are read
  (`src/tnef/`, `src/unwrapped.rs`), so every function sees the same list and a
  position means the same file in all of them. Checking signatures and opening
  encrypted mail use the raw bytes, never the rewritten form.

## Tests

```bash
cargo test -p rimu-mime
```
