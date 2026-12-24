# rimu-render

Pure, I/O-free rendering for the Rimu core.

## API

- `render_html(html, &ContentPolicy) -> RenderedHtml` sanitizes incoming HTML
  mail (ammonia allow-list) and wraps it in a full document with a
  Content-Security-Policy `<meta>`. `RenderedHtml::has_remote_content` says
  whether the original referenced remote images or CSS, whatever the policy.
  The policy carries the `TrackerList`; known trackers and tracking pixels are
  removed under either policy and reported (`trackers`, `tracker_names`,
  `blocked_trackers`).
- `ContentPolicy::layout` is `Layout::AsSent` or `Layout::Simplified`. A
  simplified rendering keeps what the sender wrote (text, links, lists,
  headings, quotes, preformatted text, pictures and tables of figures) and
  drops how it was laid out and dressed: `<style>` blocks, `style` and the
  presentation attributes, `<font>` and `<center>`, layout tables (their cells
  become blocks), spacer images and everything the sender hid (a preheader,
  the copy for other screen sizes). The body is `<body class="rimu-text
  rimu-simple">`, drawn by the base stylesheet in the reader's font and the
  app's colours; `color_support` is then `Unstyled`, so nothing is darkened.
  Remote content and tracker counts are the same in both layouts. Plain text
  has no layout to drop.
- `TrackerList::parse(text)` / `TrackerList::bundled()` read Rimu's tracker
  list format (`src/trackers/parse.rs` documents it; the bundled list is
  `trackers/trackers.txt`, derived from Trocker, see `THIRD_PARTY_NOTICES.md`).
  `SharedTrackerList` holds the list in use.
- `clean_link(url) -> CleanedLink` removes known tracking query parameters
  from a link the user opens.
- `render_plain_text(text) -> String` escapes a plain body into a safe document.
- `render_html_marked(html, &policy, Some(&finder))` and
  `render_plain_text_marked(text, Some(&finder))` do the same and wrap search
  matches in `<mark class="rimu-match">`. The `MatchFinder` is the caller's:
  given a piece of plain text it returns the byte ranges that matched, so the
  renderer knows nothing about how words are searched. Only text is marked,
  never tags, attributes, `<style>` or character references.
- `markdown_to_email(md) -> EmailBody { html, text }` renders outgoing Markdown
  (tables, strikethrough, task lists, footnotes). Raw HTML is escaped; links and
  images with unsafe schemes get an empty target. `text` is the source with
  `\n` line endings.
- `markdown_preview(md) -> String` full document for the compose preview.
  In both, `<br>` inside a table cell is a line break (a cell is one line of
  the source); anywhere else it is raw HTML and shown as text.
- `pasted_tables_markdown(html) -> Option<String>` reads HTML from the
  pasteboard, which is not trusted, through an allow-list of its own (table
  parts, blocks, line breaks, `colspan`, `rowspan`) and returns Markdown when
  it holds a data table: two or more columns, no table inside a cell, no
  cell above 500 characters. A data table becomes a pipe table padded to
  line up (padding stops at 40 characters); header rows (`thead`, rows of
  `th`, or a first row with a cell over several columns) are joined into
  one, a body cell that spans is written once, `|` is escaped and a line
  break in a cell is `<br>`. Text outside tables stays plain text. `None`
  without a data table.
- `html_to_markdown(html) -> DraftMarkdown` turns the HTML of a draft
  another mail client wrote into Markdown to edit: lines, emphasis, links,
  headings, lists, quotes, tables, preformatted text and images (inline ones
  are listed with the content id the Markdown names them by). Colours and
  fonts are lost, words never: each paragraph is read back as Markdown, and
  written with everything escaped, then without emphasis, when it says
  something else.

## Theming

Plain text, Markdown previews and HTML that sets no colours get
`<body class="rimu-text">`; HTML with its own colours keeps a bare `<body>`.
The app may insert a `<style>` defining custom properties right before
`</head>`: `--rimu-text-primary` (body text, fallback `CanvasText`) and, for
blocked-image placeholders, `--rimu-border-strong`, `--rimu-bg-inset`,
`--rimu-text-tertiary`, `--rimu-icon-facet`, `--rimu-text-secondary`; and
`--rimu-highlight-match`, the background of a search match
(`mark.rimu-match`: padding 0 2px, radius 3, the text's own colour). `--rimu-text-accent`
colours the links of a simplified mail. Two more set the reader's type:
`--rimu-font` (a `font-family` list) and `--rimu-font-size` (a length) give
the body's font and size (`pre` and `code` stay monospaced, 2 px smaller),
so they reach plain text, Markdown, simplified mail and HTML mail that sets
no font of its own. Every use has today's value as fallback, so without the
`<style>` nothing changes. The CSP is untouched.

## Modules

`sanitize` (ammonia config and attribute filter), `document` (wrapper, CSP,
plain text), `remote` (remote-content scan), `images` (trackers, image
placeholders), `trackers` (list format, matching, CSS URLs, the shared list),
`simplify` (the simplified layout: a small tree of the sanitized body, what is
hidden, which tables hold figures), `links` (link cleaning), `matches` (search match marks), `markdown`, `url` (scheme helpers).

## Security model

Layers: the sanitizer removes active markup; the CSP (`default-src 'none'`,
images only, remote only under `RemoteContent::Allow`) stops everything the
sanitizer does not parse, notably CSS `url()` and `@import`. `cid:` image
sources become `rimu-cid:<percent-encoded id>`. `data:` URLs survive only as
`image/*` image or background sources. `srcset` is dropped. Remote detection is
conservative and does not decode CSS escapes; the CSP still blocks them.

## Tests

```sh
cargo test -p rimu-render
cargo clippy -p rimu-render --all-targets -- -D warnings
```
