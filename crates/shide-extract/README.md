# ts-extract

Attachment text extraction for Shide. Pure functions, panic-safe.

```rust
use shide_extract::{extract_text, is_supported, Limits};
if is_supported(mime, Some(filename)) {
    let text = extract_text(&bytes, mime, Some(filename), &Limits::default());
}
```

`extract_text` returns `None` for unsupported, oversized (default 30 MiB),
encrypted, corrupt or empty input. Output is whitespace-normalized and
truncated to `max_output_chars` (default 200,000).

## Supported formats

| Format | Extractor |
|--------|-----------|
| PDF | `pdf-extract` on a 64 MiB-stack thread, `catch_unwind`, 30 s timeout |
| DOCX, XLSX, PPTX | `zip` + `quick-xml` (paragraphs, shared/inline strings, slides + notes) |
| ODT, ODS, ODP | `content.xml` text |
| HTML | hand-written converter (drops script/style/head, decodes entities) |
| RTF | control-word stripper (`\'hh` cp1251/cp1252, `\uN`) |
| iCalendar (.ics) | SUMMARY, DESCRIPTION, LOCATION, COMMENT, attendee names |
| txt, csv, tsv, md, json | decoded text |

Text charset: UTF-8/UTF-16 (BOM), else windows-1251 if mostly Cyrillic, else windows-1252.
MIME decides first; unknown or generic MIME types (`application/octet-stream`,
`application/zip`) fall back to the file extension. Images, audio, video,
archives and legacy `.doc/.xls/.ppt` are unsupported.

Zip entries are capped at `max_input_bytes * 4` decompressed bytes (zip-bomb guard).

## Tests

`cargo test -p ts-extract` (fixtures are generated in-memory) and
`cargo clippy -p ts-extract --all-targets -- -D warnings`.
