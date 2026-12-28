# Third-party notices

Rimu is MIT licensed. The macOS app contains, or is derived from, the works
below, under their own licences. `package.sh` puts this file and `LICENSES/`
into the app (`Contents/Resources`).

This is an inventory for a build with the `engine` feature on Apple silicon,
not legal advice, and it has had no legal review. When a dependency changes:
run `python3 scripts/notices/rust_notices.py` for the Rust crates and check
the sections below by hand against `.gitmodules`,
`apps/macos/Package.resolved` and the `ort-sys` version in `Cargo.lock`.

| Part | In the app | Where its notice is |
| --- | --- | --- |
| Rust crates, with the C libraries inside them (SQLite, Oniguruma, zstd, ring) | linked in | [Rust crates](#rust-crates) |
| ONNX Runtime | linked in | [ONNX Runtime](#onnx-runtime) |
| Bergamot engine and its libraries | linked in | [Bergamot](#bergamot-translation-engine) |
| Sparkle | framework | [Sparkle](#sparkle-updates-of-the-macos-app) |
| Tracker list | data | [Trocker](#trocker-known-email-tracker-list) |
| Search model, translation models | no: downloaded when asked for | [Search model](#search-model), [Translation models](#translation-models) |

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

## Rust crates

[`LICENSES/rust-crates.md`](LICENSES/rust-crates.md) lists every crate that
is compiled into the app, with its version, licence and source, and the
licence texts the crates carry. It is generated from `Cargo.lock` by
`scripts/notices/rust_notices.py`. SQLite, inside `libsqlite3-sys`, is in the
public domain.

## ONNX Runtime

The search model runs on ONNX Runtime 1.31.0,
<https://github.com/microsoft/onnxruntime>, linked in as a static library
that the crate `ort-sys` downloads, already built by pyke.io, during the
build.

- Copyright: Microsoft Corporation.
- Licence: MIT. A copy is in
  [`LICENSES/ONNX-Runtime.txt`](LICENSES/ONNX-Runtime.txt).
- It contains other libraries under their own licences, which Microsoft lists
  in [`LICENSES/ONNX-Runtime-third-party.txt`](LICENSES/ONNX-Runtime-third-party.txt).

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
  ssplit-cpp (Apache-2.0; its `nonbreaking_prefixes` files, LGPL-2.1, are
  neither used nor in the app), intgemm (MIT), ruy (Apache-2.0), cpuinfo
  (BSD-2-Clause), simd_utils (BSD-2-Clause), PCRE2 10.39 (BSD-3-Clause;
  downloaded during the engine's build), and the small libraries Marian
  carries in `src/3rd_party` (MIT, BSD or zlib). Their texts are in
  [`LICENSES/Bergamot.txt`](LICENSES/Bergamot.txt), and that of the Apache
  License in [`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt).

## Sparkle (updates of the macOS app)

The macOS app carries Sparkle, <https://github.com/sparkle-project/Sparkle>,
as an unchanged binary framework (`Contents/Frameworks/Sparkle.framework`,
without its two XPC services), fetched by the Swift package manager at the
version in `apps/macos/Package.resolved`.

- Copyright: Andy Matuschak, the Sparkle Project contributors and the
  authors of the code it includes, as listed in its licence file.
- Licence: MIT, with the licences of the code Sparkle includes. A copy is in
  [`LICENSES/Sparkle.txt`](LICENSES/Sparkle.txt).

## Search model

The model for search by meaning is not bundled. When the user turns it on,
the app downloads multilingual-e5-small from
<https://huggingface.co/intfloat/multilingual-e5-small> at the commit pinned
in `crates/rimu-embed/src/model_files.rs`. Its page gives the MIT licence.

## Translation models

The translation models are not bundled. The app downloads the ones the user
asks for from <https://github.com/rimu-app/translation-models>, an
unchanged copy of Mozilla's Firefox Translations models, which are under
the Mozilla Public License 2.0.
