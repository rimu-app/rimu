# rimu-render

Turns mail into safe HTML documents for the reader, and Markdown into mail.
Pure functions, no I/O.

## Received mail

`render_html` sanitizes HTML mail and wraps it in a document with a
Content-Security-Policy. Its `ContentPolicy` says whether remote content may
load. Known trackers are removed either way. `render_plain_text` does the same
for a plain body.

`Layout::Simplified` keeps what the sender wrote, such as text, links, lists and
pictures. It drops the design: styles, fonts, layout tables, spacer images and
hidden text.

The `_marked` variants highlight search matches and fold quoted earlier
messages. The caller finds the matches, so this crate knows nothing about how
words are searched. `render_html_translated` and `translate_plain_text` pass the
text through a translator and leave the markup alone.

## Outgoing mail

`markdown_to_email` renders Markdown to HTML and a plain-text part, which is the
Markdown source. Raw HTML is escaped, except `<br>` inside a table cell.
`sanitize_for_sending` makes received HTML safe to forward.

`html_to_markdown` turns a draft that another mail client wrote into Markdown to
edit. Colours and fonts are lost, words never. `pasted_tables_markdown` does
this for a pasted data table.

`open_list_items` tells which list items the next line of a draft can belong to.

## Security model

There are two layers. The sanitizer (an `ammonia` allow-list) removes active
markup. The CSP (`default-src 'none'`, images only, remote ones only when
allowed) stops what the sanitizer does not parse, notably `url()` and
`@import` in CSS.

An address written with CSS escapes is not recognized as remote content or as a
tracker. It stays blocked with the rest, but a tracker written so loads once
remote content is allowed.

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
