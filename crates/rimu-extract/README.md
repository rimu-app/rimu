# rimu-extract

Text of attachments, for the search index. Pure functions that survive hostile
files: a panic in a parser is caught, and size, time and unpacking are limited.

```rust
use rimu_extract::{extract_text, is_supported, Limits};
if is_supported(mime, Some(filename)) {
    let text = extract_text(&bytes, mime, Some(filename), &Limits::default());
}
```

`extract_text` returns `None` for unsupported, oversized (over 30 MiB),
encrypted, corrupt or empty input, and cuts text at 200,000 characters.
`extract_attachment` also says why a PDF gave no text: `Locked` (needs a
password), `TimedOut`, or `Busy` (try again later).

## Supported formats

| Format | What is read |
|--------|-----------|
| PDF | Text, with `pdf-extract` |
| DOCX, XLSX, PPTX | Paragraphs, cell strings, slides and notes |
| ODT, ODS, ODP | Text |
| DOC, XLS, PPT (Office 97-2003) | Text, cell strings and sheet names, slides and notes. Not: numbers and dates in cells, comments, charts, Word 95 and older |
| Pages, Numbers, Keynote | Text and table strings. Not: numbers and dates in tables, sheet names, chart labels, comments |
| ZIP | The names of the files inside, and the text of those in a format above except PDF, one level deep |
| RTF, HTML | Text |
| iCalendar (.ics) | Summary, description, location, comment, attendee names |
| txt, csv, tsv, md, json | Text |

The legacy Office and iWork readers are written here. Apple does not document
the iWork format, so a change to it can lose text without an error.

The MIME type decides the format; a generic one (`application/octet-stream`)
or `application/zip` falls back to the file extension. A `.doc` or `.xls` that
is really RTF or CSV is read as such.

Text without a declared charset is UTF-8 or UTF-16 (by its BOM), else
windows-1251 if mostly Cyrillic, else windows-1252.

## PDFs

A PDF parse cannot be interrupted. One that runs over 30 seconds is abandoned
but keeps its thread, so there is at most one parser thread: while an
abandoned parse is still running, every further PDF gets `Busy` at once. The
core indexes such a message without the PDF's text and tries again later. This
is also why PDFs inside an archive are only named: one archive could hold the
parser for hours.

## Scans

Text in pictures is recognized by the Mac app, not here; `scan.rs` and
`picture.rs` decide which files are worth it. A PDF counts as a scan when its
own text is no more than a stamp or a page number.

## Tests

```bash
cargo test -p rimu-extract
```
