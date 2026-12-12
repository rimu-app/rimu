# Third-party notices

Rimu is MIT licensed. Parts of it are derived from the works below, under
their own licences.

## Trocker (known email tracker list)

The bundled list of known email trackers,
`crates/rimu-render/trackers/trackers.txt`, is derived from the open-tracker
list (`DEFAULT_OPEN_TRACKERS` in `chrome/tracker-data.js`) of Trocker,
<https://github.com/trockerapp/trocker>, commit
`079679ccc46a3fd8b4dc2c6db624d3131e4a6853`.

- Copyright: the Trocker authors.
- Licence: Apache License, Version 2.0. A copy is in
  [`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt), also at
  <http://www.apache.org/licenses/LICENSE-2.0>. Trocker ships no NOTICE file.
- Changes: converted to Rimu's list format by
  `scripts/trackers/seed_from_trocker.py`; only open trackers (images) are
  kept; Trocker's vendor codes are replaced by display names chosen for
  Rimu; match patterns are reduced to a host suffix plus a path prefix.

## Bergamot translation engine

With the cargo feature `engine` (the macOS app is built with it), Rimu
links the Bergamot translator: the `inference` directory of
<https://github.com/mozilla/translations>, commit
`69c16b73f5e907466799d79e14b8df2241479c41`. Its source and the libraries
below are not copied into this repository: they are git submodules under
`crates/rimu-bergamot/vendor`, each pinned to one commit.

- Copyright: the Mozilla Foundation and the Bergamot project contributors.
- Licence: Mozilla Public License 2.0. A copy is in
  [`LICENSES/MPL-2.0.txt`](LICENSES/MPL-2.0.txt), also at
  <https://www.mozilla.org/MPL/2.0/>.
- Changes: the two patches in `crates/rimu-bergamot/patches/`, applied to
  a copy at build time; the files they change stay under their licences.
- Built in with it, each under its own licence: Marian (MIT),
  SentencePiece (Apache-2.0, with its bundled protobuf-lite, BSD-3-Clause),
  ssplit-cpp (Apache-2.0), intgemm (MIT), ruy (Apache-2.0), cpuinfo
  (BSD-2-Clause), simd_utils (BSD-2-Clause), PCRE2 (BSD-3-Clause), and
  the small libraries Marian carries in `src/3rd_party` (MIT or BSD).

## Sparkle (updates of the macOS app)

The macOS app carries Sparkle, <https://github.com/sparkle-project/Sparkle>,
as an unchanged binary framework (`Contents/Frameworks/Sparkle.framework`,
without its two XPC services), fetched by the Swift package manager at the
version in `apps/macos/Package.resolved`.

- Copyright: Andy Matuschak, the Sparkle Project contributors and the
  authors of the code it includes, as listed in its licence file.
- Licence: MIT, with the licences of the code Sparkle includes. A copy is in
  [`LICENSES/Sparkle.txt`](LICENSES/Sparkle.txt).

## Translation models

The translation models are not bundled. The app downloads the ones the user
asks for from <https://github.com/rimu-app/translation-models>, an
unchanged copy of Mozilla's Firefox Translations models, which are under
the Mozilla Public License 2.0.
