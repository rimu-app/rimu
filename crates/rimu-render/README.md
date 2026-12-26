# rimu-render

Turns mail into safe HTML documents for the reader, and Markdown into mail.
Pure functions, no I/O.

## Received mail

- `render_html(html, &ContentPolicy)` sanitizes HTML mail and wraps it in a
  document with a Content-Security-Policy. The policy says whether remote
  content may load and holds the list of known trackers, which are removed
  either way. The result also reports remote content and removed trackers.
- `Layout::Simplified` in the policy keeps what the sender wrote (text, links,
  lists, tables of figures, pictures) and drops how it was dressed: styles,
  fonts, layout tables, spacer images and hidden text. The mail then shows in
  the reader's own font and colours.
- `render_plain_text` does the same for a plain body.
- The `_marked` variants also highlight search matches and fold quoted earlier
  messages. The caller finds the matches, so this crate knows nothing about
  how words are searched.
- `render_html_translated` and `translate_plain_text` pass the text through a
  translator and leave the markup alone.
- `clean_link` removes known tracking parameters from a link the user opens.

## Outgoing mail

- `markdown_to_email` renders Markdown to HTML and a plain-text part, which is
  the Markdown source. Raw HTML is escaped, except `<br>` inside a table cell.
- `markdown_preview` is the document of the compose preview.
- `pasted_tables_markdown` turns pasted HTML that holds a data table into
  Markdown, and returns `None` when there is none.
- `html_to_markdown` turns the HTML of a draft another mail client wrote into
  Markdown to edit. Colours and fonts are lost, words never.
- `sanitize_for_sending` makes received HTML safe to forward.

## Security model

There are two layers. The sanitizer (an `ammonia` allow-list) removes active
markup. The CSP (`default-src 'none'`, images only, remote ones only when
allowed) stops what the sanitizer does not parse, notably `url()` and
`@import` in CSS. An address written with CSS escapes is therefore not
recognized as remote content or as a tracker: it stays blocked with the rest,
but a tracker written so loads once remote content is allowed.

`cid:` image sources become `rimu-cid:<percent-encoded id>`, which the app
serves. `data:` URLs survive only as images.

## Theming

Mail that sets no colours of its own gets `<body class="rimu-text">`. The app
colours it by inserting a `<style>` with custom properties before `</head>`:
`--rimu-text-primary`, `--rimu-text-accent`, `--rimu-highlight-match`,
`--rimu-font`, `--rimu-font-size` and a few for placeholders
([src/document.rs](src/document.rs)). Each has a fallback, so a document also
works without them.

## Tracker list

[`trackers/trackers.txt`](trackers/trackers.txt) is generated: see
[scripts/trackers](../../scripts/trackers/README.md). The format is documented
in [src/trackers/parse.rs](src/trackers/parse.rs).

## Tests

```bash
cargo test -p rimu-render
```
