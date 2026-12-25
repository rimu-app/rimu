#!/usr/bin/env python3
"""Refresh Rimu's bundled tracker list from Trocker's upstream list.

Run from the repository root:

    python3 -I scripts/trackers/update_from_trocker.py

What it does, in order:

1. Asks GitHub for the newest commit of ``trockerapp/trocker`` (or uses
   ``--commit``).
2. Downloads that commit's ``LICENSE`` and ``chrome/tracker-data.js`` into a
   new empty temporary directory. Both are only read as text, never run.
3. Stops unless the licence is still the Apache License 2.0.
4. Converts the list with ``seed_from_trocker.py`` and stops if a vendor code
   has no display name yet (add it to ``DISPLAY_NAMES`` there and run again).
5. If the entries are unchanged, says so and writes nothing. Otherwise gives
   the list the next revision (``YYYYMMDDNN``, always larger than the current
   one) and today's date, writes ``crates/rimu-render/trackers/trackers.txt``
   and updates what names it: the commit in ``THIRD_PARTY_NOTICES.md``, and
   the commit, checksum, revision, date and counts of the recipe in this
   folder's ``README.md``. When one of those places cannot be found it
   writes nothing. The list is replaced last, and each file in one step: a
   run that was cut short leaves the old list, so running it again finishes
   the work.

Afterwards run ``cargo test -p rimu-render`` (the bundled list must parse)
and review ``git diff`` before committing. ``--check`` reports what would
change without writing. Only the Python standard library is used.
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import pathlib
import re
import sys
import tempfile
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import pinned_guide  # noqa: E402  (sibling modules, found through the line above)
import seed_from_trocker  # noqa: E402

REPOSITORY = "trockerapp/trocker"
ROOT = pathlib.Path(__file__).resolve().parents[2]
LIST_PATH = ROOT / "crates" / "rimu-render" / "trackers" / "trackers.txt"
NOTICES_PATH = ROOT / "THIRD_PARTY_NOTICES.md"
GUIDE_PATH = ROOT / "scripts" / "trackers" / "README.md"
MAX_BYTES = 2 * 1024 * 1024
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")


def fetch(url: str) -> bytes:
    """Download a URL over HTTPS.

    Input: an ``https://`` URL. Returns the body, at most ``MAX_BYTES`` long.
    Raises ValueError for another scheme or a larger body.
    """
    if not url.startswith("https://"):
        raise ValueError(f"not an https URL: {url}")
    request = urllib.request.Request(url, headers={"User-Agent": "rimu-tracker-list-tool"})
    with urllib.request.urlopen(request, timeout=30) as response:  # noqa: S310 (https only, checked above)
        body = response.read(MAX_BYTES + 1)
    if len(body) > MAX_BYTES:
        raise ValueError(f"{url} is larger than {MAX_BYTES} bytes")
    return body


def latest_commit() -> str:
    """Ask GitHub for the newest commit on Trocker's default branch.

    Returns the 40-character commit id. Raises ValueError when the answer
    does not contain one.
    """
    answer = json.loads(fetch(f"https://api.github.com/repos/{REPOSITORY}/commits?per_page=1"))
    commit = str(answer[0]["sha"]) if isinstance(answer, list) and answer else ""
    if not COMMIT_RE.match(commit):
        raise ValueError("GitHub did not return a commit id")
    return commit


def is_apache_2(license_text: str) -> bool:
    """Whether a licence file is the Apache License, Version 2.0.

    Input: the file's text. Returns True when its opening lines name the
    Apache License and version 2.0.
    """
    head = " ".join(license_text.split()[:40]).lower()
    return "apache license" in head and "version 2.0" in head


def entries(list_text: str) -> list[str]:
    """The vendor and match lines of a list, without header and comments.

    Input: a list in Rimu's format. Returns the lines that decide what is
    blocked, in order.
    """
    return [line for line in list_text.splitlines() if line.startswith(("vendor ", "match "))]


def current_revision(list_text: str) -> int:
    """Read the revision of the current list. Input: its text. Returns 0 when it has none."""
    revision = re.search(r"^revision (\d+)$", list_text, re.MULTILINE)
    return int(revision.group(1)) if revision else 0


def next_revision(current: int, today: datetime.date) -> int:
    """The revision for a list written today.

    Inputs: the current revision and today's date. Returns ``YYYYMMDD00``
    for the first list of a day, else the current revision plus one, so the
    number only ever grows.
    """
    return max(int(today.strftime("%Y%m%d")) * 100, current + 1)


def replace_files(contents: list[tuple[pathlib.Path, str]]) -> None:
    """Replace several files, each in one step and in the given order.

    Input: each file with its new text. Returns nothing. All new texts are
    on disk beside their files before the first one is replaced, so a full
    disk changes nothing. Raises OSError when a file cannot be written; those
    after it are then as before.
    """
    staged: list[tuple[pathlib.Path, pathlib.Path]] = []
    try:
        for path, text in contents:
            incoming = path.with_name(f".{path.name}.new")
            staged.append((incoming, path))
            incoming.write_text(text, encoding="utf-8")
        for incoming, path in staged:
            os.replace(incoming, path)
    finally:
        for incoming, _ in staged:
            incoming.unlink(missing_ok=True)


def main(argv: list[str]) -> int:
    """Run the refresh.

    Input: the command-line arguments. Returns the exit status: 0 when the
    list is up to date or was written, 1 when it would change under
    ``--check``, 2 on an error.
    """
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--commit", help="Trocker commit to use (default: the newest)")
    parser.add_argument("--check", action="store_true", help="report what would change, write nothing")
    args = parser.parse_args(argv)

    old_text = LIST_PATH.read_text(encoding="utf-8")
    try:
        commit = args.commit or latest_commit()
        if not COMMIT_RE.match(commit):
            raise ValueError(f"not a commit id: {commit}")
        base = f"https://raw.githubusercontent.com/{REPOSITORY}/{commit}"
        with tempfile.TemporaryDirectory(prefix="rimu-trocker-") as folder:
            license_path = pathlib.Path(folder) / "LICENSE"
            source_path = pathlib.Path(folder) / "tracker-data.js"
            license_path.write_bytes(fetch(f"{base}/LICENSE"))
            source_path.write_bytes(fetch(f"{base}/chrome/tracker-data.js"))
            if not is_apache_2(license_path.read_text(encoding="utf-8", errors="replace")):
                raise ValueError("Trocker's LICENSE is no longer the Apache License 2.0: do not bundle, review first")
            digest = hashlib.sha256(source_path.read_bytes()).hexdigest()
            source = source_path.read_text(encoding="utf-8")
        try:
            converted = seed_from_trocker.convert(seed_from_trocker.extract_open_trackers(source))
        except KeyError as missing:
            raise ValueError(f"new Trocker vendor code {missing}: add a display name to DISPLAY_NAMES") from missing
    except (OSError, ValueError, json.JSONDecodeError) as problem:
        print(f"error: {problem}", file=sys.stderr)
        return 2

    today = datetime.date.today()
    pin = pinned_guide.Pin(
        commit=commit,
        sha256=digest,
        revision=next_revision(current_revision(old_text), today),
        updated=today.isoformat(),
        vendors=len(converted),
        patterns=sum(len(lines) for _, lines in converted),
    )
    new_text = seed_from_trocker.render(converted, pin.commit, pin.revision, pin.updated)
    print(f"Trocker commit {commit} (tracker-data.js sha256 {digest}): {pin.vendors} vendors, {pin.patterns} patterns")
    if entries(new_text) == entries(old_text):
        print("The bundled list already has these entries. Nothing written.")
        return 0
    added = sorted(set(entries(new_text)) - set(entries(old_text)))
    removed = sorted(set(entries(old_text)) - set(entries(new_text)))
    print(f"{len(added)} lines added, {len(removed)} removed:")
    for line in added:
        print(f"  + {line}")
    for line in removed:
        print(f"  - {line}")
    if args.check:
        return 1
    try:
        guide = pinned_guide.update_guide(GUIDE_PATH.read_text(encoding="utf-8"), pin)
        notices = pinned_guide.update_notices(NOTICES_PATH.read_text(encoding="utf-8"), pin)
    except ValueError as problem:
        print(f"error: {problem}. Nothing written.", file=sys.stderr)
        return 2
    try:
        # The list last: while it is the old one, the next run does all of this again.
        replace_files([(GUIDE_PATH, guide), (NOTICES_PATH, notices), (LIST_PATH, new_text)])
    except OSError as problem:
        print(f"error: {problem}. The list is unchanged: run this again.", file=sys.stderr)
        return 2
    print(f"Wrote {LIST_PATH.relative_to(ROOT)}. Now run: cargo test -p rimu-render, then review git diff.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
