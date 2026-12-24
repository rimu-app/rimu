# rimu-mime

Turns raw RFC 5322 bytes into `rimu_model::ParsedMessage`: decoded headers,
normalized `Message-ID` / `References` / `In-Reply-To`, a capped plain-text
body, a list preview and the attachment list (with text supplied by an
extractor callback, normally `rimu_extract`). Parsing is done by
`mail-parser`; this crate does no I/O.

Text is converted from the charset it was sent in, the Chinese, Japanese and
Korean ones included; an HTML part that declares none is read in the one its
`<meta>` tag names (`src/charset.rs`; see "Charsets" in
`docs/architecture.md`).

Attachment text shares one budget per message, spent in attachment order:
200,000 characters of text (`MAX_ATTACHMENT_TEXT_CHARS`), and of the
attachments `rimu_extract` has a format for at most 20, of at most 30 MiB
together, are handed to the extractor. Past the budget an attachment keeps
its name, size and type (the index still finds it by name) but gets no text,
and the extractor is not called for it. Only attachments handed to the
extractor are transfer-decoded (sizes are measured without decoding); those
`rimu_extract` has no format for (images, archives) are never handed to it.
An attached message (`message/rfc822`) contributes its subject and text
bodies, not its own attachments, charged to the same character budget as
they are read; once the budget is spent nothing more is read. `mail-parser`
itself stops at 64 levels of nesting and 10,000 parts; parts past that are
not listed. There is no cap on the raw message size here or at download.

The files inside a `winmail.dat` (TNEF, which Outlook and Exchange can wrap
attachments and the formatted body in) are parts of the message like any
other: `src/tnef/` reads the format, `src/unwrapped.rs` puts what it finds in
the place of the `winmail.dat` before a message's parts are read, and
`src/entity_writer.rs` writes them. Every function that reads parts
(`parse_message`, `attachment_data`, `display_body`, `inline_part` and the
calendar ones) sees the same list, so a position means the same file in all
of them. Signature and encryption functions read the raw bytes and never the
rewritten form. See "winmail.dat" in `docs/architecture.md`.

```rust
let parsed = rimu_mime::parse_message(raw, &rimu_mime::no_extract);
```

```
cargo test -p rimu-mime
```
