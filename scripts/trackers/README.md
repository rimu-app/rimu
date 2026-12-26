# Tracker list

`crates/rimu-render/trackers/trackers.txt` is generated from the open-tracker
list of [Trocker](https://github.com/trockerapp/trocker) (Apache License 2.0,
see [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md)). The scripts read
the downloaded file as text and never run it.

An entry of our own belongs in `seed_from_trocker.py`, not in the generated
file, so that the next refresh keeps it.

## Refreshing

```bash
python3 -I scripts/trackers/update_from_trocker.py
```

This takes Trocker's newest commit (`--commit <id>`: a given one), rewrites the
list with a larger revision and today's date, and updates the pinned commit in
`THIRD_PARTY_NOTICES.md` and the recipe below. It stops if the licence is no
longer Apache 2.0 or a vendor code has no name in `DISPLAY_NAMES`
(`seed_from_trocker.py`). When the entries are unchanged it writes nothing;
`--check` only reports, with exit status 1 when something would change. The
list is written last, so after a run that was cut short run it again.

Afterwards run `cargo test -p rimu-render` and review `git diff`.

## By hand

This makes the current list from the pinned file. Run both commands from the
root of the repository. `update_from_trocker.py` finds the values by the words
around them, so reword the recipe together with `pinned_guide.py`.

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

## Tests

They need no network:

```bash
python3 -m unittest discover -s scripts/trackers/tests
```
