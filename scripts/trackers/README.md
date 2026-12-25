# Tracker list seeding

`crates/rimu-render/trackers/trackers.txt` is generated from Trocker's
open-tracker list (Apache License 2.0, see `THIRD_PARTY_NOTICES.md`) by
`seed_from_trocker.py`. The script only reads the downloaded file as text; it
never runs it.

## Refreshing from Trocker

```bash
python3 -I scripts/trackers/update_from_trocker.py
```

This asks GitHub for Trocker's newest commit, downloads its `LICENSE` and
`chrome/tracker-data.js` into a temporary folder (read as text only), stops
if the licence is no longer Apache 2.0 or a vendor code has no display name,
and otherwise rewrites the list with a larger revision and today's date and
updates the pinned commit in `THIRD_PARTY_NOTICES.md` and the whole recipe
below (commit, checksum, revision, date, counts; it finds them by the words
around them, so reword the recipe together with `pinned_guide.py`). When the
entries are unchanged it writes nothing. The list is written last, so after a
run that was cut short run it again. `--check` only reports what would
change (exit status 1 when something would); `--commit <id>` uses a given
commit. Afterwards run `cargo test -p rimu-render` and review `git diff`.

The script's tests need no network:

```bash
python3 -m unittest discover -s scripts/trackers/tests
```

## By hand

To regenerate by hand, download the pinned file into an empty directory of its own and
convert it. Run both commands from the repository root:

```bash
mkdir -p /tmp/trocker
curl -fsSL -o /tmp/trocker/tracker-data.js \
  https://raw.githubusercontent.com/trockerapp/trocker/079679ccc46a3fd8b4dc2c6db624d3131e4a6853/chrome/tracker-data.js
shasum -a 256 /tmp/trocker/tracker-data.js   # 79168d5a68cc3e0eaafc16593be2221682d58a27417679b7f2b42bb6ede1657c
```

```bash
python3 -I scripts/trackers/seed_from_trocker.py --source /tmp/trocker/tracker-data.js \
  --commit 079679ccc46a3fd8b4dc2c6db624d3131e4a6853 --revision 2026120100 --updated 2026-12-01 \
  > crates/rimu-render/trackers/trackers.txt
```

The command prints the vendor and pattern counts (20 and 79 for this commit).

To move to a newer Trocker commit: re-read its `LICENSE` first, update the
commit in the two commands, `THIRD_PARTY_NOTICES.md` and here, give the list
a larger `--revision` (`YYYYMMDDNN`) and today's `--updated`, and add a
display name to `DISPLAY_NAMES` for any new vendor code (the script stops on
an unknown one). Then run `cargo test -p rimu-render`: the bundled list must
parse.

A hand-made entry belongs in the script, not in the generated file, so the
next regeneration keeps it.
