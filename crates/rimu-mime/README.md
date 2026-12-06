# rimu-mime

Turns raw RFC 5322 bytes into `rimu_model::ParsedMessage`: decoded headers,
normalized `Message-ID` / `References` / `In-Reply-To`, a capped plain-text
body, a list preview and the attachment list (with text supplied by an
extractor callback, normally `rimu_extract`). Parsing is done by
`mail-parser`; this crate does no I/O.

Attachment text shares one budget per message, spent in attachment order:
200,000 characters of text (`MAX_ATTACHMENT_TEXT_CHARS`), and of the
attachments `rimu_extract` has a format for at most 20, of at most 30 MiB
together, are handed to the extractor. Past the budget an attachment keeps
its name, size and type (the index still finds it by name) but gets no text,
and the extractor is not called for it.

```rust
let parsed = rimu_mime::parse_message(raw, &rimu_mime::no_extract);
```

```
cargo test -p rimu-mime
```
