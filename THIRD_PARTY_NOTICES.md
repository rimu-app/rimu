# Third-party notices

Kitte is MIT licensed. Parts of it are derived from the works below, under
their own licences.

## Trocker (known email tracker list)

The bundled list of known email trackers,
`crates/kitte-render/trackers/trackers.txt`, is derived from the open-tracker
list (`DEFAULT_OPEN_TRACKERS` in `chrome/tracker-data.js`) of Trocker,
<https://github.com/trockerapp/trocker>, commit
`079679ccc46a3fd8b4dc2c6db624d3131e4a6853`.

- Copyright: the Trocker authors.
- Licence: Apache License, Version 2.0. A copy is in
  [`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt), also at
  <http://www.apache.org/licenses/LICENSE-2.0>. Trocker ships no NOTICE file.
- Changes: converted to Kitte's list format by
  `scripts/trackers/seed_from_trocker.py`; only open trackers (images) are
  kept; Trocker's vendor codes are replaced by display names chosen for
  Kitte; match patterns are reduced to a host suffix plus a path prefix.
