# Tracker list seeding

`crates/shide-render/trackers/trackers.txt` is generated from Trocker's
open-tracker list (Apache License 2.0, see `THIRD_PARTY_NOTICES.md`) by
`seed_from_trocker.py`. The script only reads the downloaded file as text; it
never runs it.

To regenerate, download the pinned file into an empty directory of its own and
convert it:

```bash
mkdir -p /tmp/trocker && cd /tmp/trocker
curl -fsSL -o tracker-data.js \
  https://raw.githubusercontent.com/trockerapp/trocker/079679ccc46a3fd8b4dc2c6db624d3131e4a6853/chrome/tracker-data.js
shasum -a 256 tracker-data.js   # 79168d5a68cc3e0eaafc16593be2221682d58a27417679b7f2b42bb6ede1657c
```

```bash
python3 -I scripts/trackers/seed_from_trocker.py --source /tmp/trocker/tracker-data.js \
  --commit 079679ccc46a3fd8b4dc2c6db624d3131e4a6853 --revision 2026120100 --updated 2026-12-01 \
  > crates/shide-render/trackers/trackers.txt
```

The command prints the vendor and pattern counts (20 and 79 for this commit).

To move to a newer Trocker commit: re-read its `LICENSE` first, update the
commit in the two commands, `THIRD_PARTY_NOTICES.md` and here, give the list
a larger `--revision` (`YYYYMMDDNN`) and today's `--updated`, and add a
display name to `DISPLAY_NAMES` for any new vendor code (the script stops on
an unknown one). Then run `cargo test -p shide-render`: the bundled list must
parse.

A hand-made entry belongs in the script, not in the generated file, so the
next regeneration keeps it.
