# rimu-mime

Turns raw RFC 5322 bytes into `rimu_model::ParsedMessage`: decoded headers,
normalized `Message-ID` / `References` / `In-Reply-To`, a capped plain-text
body, a list preview and the attachment list (with text supplied by an
extractor callback, normally `rimu_extract`). Parsing is done by
`mail-parser`; this crate does no I/O.

```rust
let parsed = rimu_mime::parse_message(raw, &rimu_mime::no_extract);
```

```
cargo test -p rimu-mime
```
