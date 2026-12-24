# rimu-extract

Attachment text extraction for Rimu. Pure functions, panic-safe.

```rust
use rimu_extract::{extract_text, is_supported, Limits};
if is_supported(mime, Some(filename)) {
    let text = extract_text(&bytes, mime, Some(filename), &Limits::default());
}
```

`extract_text` returns `None` for unsupported, oversized (default 30 MiB),
encrypted, corrupt or empty input. Output is whitespace-normalized and
truncated to `max_output_chars` (default 200,000). `extract_attachment` takes the same
arguments and returns an `Extraction`: `Text`, `NoText`, or for a PDF `Locked` (it needs a password:
final), `TimedOut` (this file's parse overran: final) or `Busy` (the parser is still busy with an earlier file that overran: try
again once `pdf_parser_busy()` is false).

## Supported formats

| Format | Extractor |
|--------|-----------|
| PDF | `pdf-extract` on a 64 MiB-stack thread, `catch_unwind`, 30 s timeout, one parser thread at a time |
| DOCX, XLSX, PPTX | `zip` + `quick-xml` (paragraphs, shared/inline strings, slides + notes) |
| ODT, ODS, ODP | `content.xml` text |
| HTML | hand-written converter (drops script/style/head, decodes entities) |
| DOC, XLS, PPT (Office 97-2003) | hand-written compound-file reader (`cfb.rs`); DOC through the piece table, XLS shared and cell strings and sheet names (BIFF5/8), PPT text records of slides and notes |
| Pages, Numbers, Keynote | text storages and table strings of `Index/*.iwa` (Snappy-packed protocol buffers, `snappy.rs` and `iwa.rs`); `index.xml`/`index.apxl` of iWork '09 |
| ZIP | the names of the files inside, then the text of those in a format above except PDF, one level deep (`archive.rs`) |
| RTF | control-word stripper (`\'hh` in code page 1251, 932, 936, 949, 950 or 1252, `\uN`) |
| iCalendar (.ics) | SUMMARY, DESCRIPTION, LOCATION, COMMENT, attendee names |
| txt, csv, tsv, md, json | decoded text |

Text charset: UTF-8/UTF-16 (BOM), else windows-1251 if mostly Cyrillic, else windows-1252.
HTML that is not UTF-8 is read in the charset its `<meta>` tag names, if any
(`decode_by_meta_charset`). `rimu-mime` converts text parts that declare a charset before
they get here.
MIME decides first; unknown or generic MIME types (`application/octet-stream`) fall back to the file
extension. For `application/zip` the extension decides first (a `.docx` sent that way is a document), and
anything else is read as an archive. Images, audio, video and other archives (`.gz`, `.tar`, `.7z`, `.rar`)
are unsupported.

A file called `.doc`, `.xls` or `.ppt` that is not a compound file is read as RTF if it is one, else by its
name's extension (a `.csv` sent as `application/vnd.ms-excel`).

Legacy Office misses: encrypted files (no text), Word 95 and older, numbers and dates in cells, cell comments,
charts, embedded objects. PowerPoint files saved incrementally also give text of earlier versions.

Zip entries are capped at `max_input_bytes * 4` decompressed bytes (zip-bomb guard). A spreadsheet or
presentation also has that much for all of its parts together and at most 1000 parts; when either runs out,
the text gathered so far is returned.

PDF parsing cannot be interrupted: a parse that overruns its 30 s is abandoned by the caller but keeps
running. At most one parser thread exists at a time, so callers take turns, and while an abandoned parse is
still running every further PDF gets `Busy` (`None` from `extract_text`) at once instead of a new thread. The
worst case is one busy core until that parse ends or the process quits. `pdf-extract` has no page or output
limits; the input cap (`max_input_bytes`) applies before parsing and the output is truncated afterwards. A PDF
that timed out is indexed without its text for good. A message with a PDF refused as `Busy` (and none of its
own that timed out) is added to the index without that text but stays waiting: `Core::index_pending` skips it
while the parser is busy and indexes it again, with the text, once the parser is free (or after a restart).
`rimu-mime` also limits what one message hands to the extractor: at most 20 attachments that have a format,
30 MiB of them together, and none once its 200,000 characters of attachment text are used up.

iWork misses: encrypted documents, numbers and dates in tables, sheet and table names, chart labels, comments,
documents still in the old directory form zipped by hand (`x.pages/…` inside a zip) and gzipped `index.xml.gz`.
`QuickLook/Preview.pdf` is not read: it adds little and would take the one PDF parser. Object types are Apple's
undocumented ones, so a future format change can lose text without an error.

Zip archives: at most 1000 entries are looked at, names take at most a tenth of the output (255 characters
each), at most 100 files are read and 20 of those may be documents (decompression of each capped at 32 MiB);
files read share four times the input limit, and one over the input limit is only named. Folders, `__MACOSX/`
and `.DS_Store` are left out. Encrypted files and archives inside are named only. Names that are not UTF-8 are
read as code page 866 if that gives Cyrillic, else code page 437. PDFs inside an archive are named but never
parsed: one archive can hold hundreds, each could hold the one PDF parser for 30 s, and the single
[`Extraction`] of the attachment cannot say both "here is text" and "a PDF overran" or "try again".

## Scans

Text that is only in a picture is not recognized here (the Mac app does that), but which files are worth it
is decided here (`scan.rs`, `picture.rs`):

- `scan_kind(mime, filename)`: `Picture` (JPEG, PNG, GIF, WebP, TIFF, HEIC, BMP), `Pdf` or `None`.
- `scan_size_fits(kind, bytes)`: pictures from 10 KiB, everything up to 30 MiB.
- `scan_type(kind, data)`: the MIME type by content, `None` for damaged files and for pictures that are too
  small for text or too large to open (by the pixel size in the header).
- `has_little_text(text)`: whether a PDF's text is only a stamp or a page number.
- `tidy_text(text, max_chars)`: recognized text, normalized like extracted text.

## Tests

`cargo test -p rimu-extract` (fixtures are generated in-memory) and
`cargo clippy -p rimu-extract --all-targets -- -D warnings`.
