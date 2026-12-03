# kitte-render

Pure, I/O-free rendering for the Kitte core.

## API

- `render_html(html, &ContentPolicy) -> RenderedHtml` sanitizes incoming HTML
  mail (ammonia allow-list) and wraps it in a full document with a
  Content-Security-Policy `<meta>`. `RenderedHtml::has_remote_content` says
  whether the original referenced remote images or CSS, whatever the policy.
  The policy carries the `TrackerList`; known trackers and tracking pixels are
  removed under either policy and reported (`trackers`, `tracker_names`,
  `blocked_trackers`).
- `TrackerList::parse(text)` / `TrackerList::bundled()` read Kitte's tracker
  list format (`src/trackers/parse.rs` documents it; the bundled list is
  `trackers/trackers.txt`, derived from Trocker, see `THIRD_PARTY_NOTICES.md`).
  `SharedTrackerList` holds the list in use.
- `clean_link(url) -> CleanedLink` removes known tracking query parameters
  from a link the user opens.
- `render_plain_text(text) -> String` escapes a plain body into a safe document.
- `render_html_marked(html, &policy, Some(&finder))` and
  `render_plain_text_marked(text, Some(&finder))` do the same and wrap search
  matches in `<mark class="kitte-match">`. The `MatchFinder` is the caller's:
  given a piece of plain text it returns the byte ranges that matched, so the
  renderer knows nothing about how words are searched. Only text is marked,
  never tags, attributes, `<style>` or character references.
- `markdown_to_email(md) -> EmailBody { html, text }` renders outgoing Markdown
  (tables, strikethrough, task lists, footnotes). Raw HTML is escaped; links and
  images with unsafe schemes get an empty target. `text` is the source with
  `\n` line endings.
- `markdown_preview(md) -> String` full document for the compose preview.

## Theming

Plain text, Markdown previews and HTML that sets no colours get
`<body class="kitte-text">`; HTML with its own colours keeps a bare `<body>`.
The app may insert a `<style>` defining custom properties right before
`</head>`: `--kitte-text-primary` (body text, fallback `CanvasText`) and, for
blocked-image placeholders, `--kitte-border-strong`, `--kitte-bg-inset`,
`--kitte-text-tertiary`, `--kitte-icon-facet`, `--kitte-text-secondary`; and
`--kitte-highlight-match`, the background of a search match
(`mark.kitte-match`: padding 0 2px, radius 3, the text's own colour). Every
use has today's colour as fallback, so without the `<style>` nothing changes.
The CSP is untouched.

## Modules

`sanitize` (ammonia config and attribute filter), `document` (wrapper, CSP,
plain text), `remote` (remote-content scan), `images` (trackers, image
placeholders), `trackers` (list format, matching, CSS URLs, the shared list),
`links` (link cleaning), `matches` (search match marks), `markdown`, `url` (scheme helpers).

## Security model

Layers: the sanitizer removes active markup; the CSP (`default-src 'none'`,
images only, remote only under `RemoteContent::Allow`) stops everything the
sanitizer does not parse, notably CSS `url()` and `@import`. `cid:` image
sources become `kitte-cid:<percent-encoded id>`. `data:` URLs survive only as
`image/*` image or background sources. `srcset` is dropped. Remote detection is
conservative and does not decode CSS escapes; the CSP still blocks them.

## Tests

```sh
cargo test -p kitte-render
cargo clippy -p kitte-render --all-targets -- -D warnings
```
