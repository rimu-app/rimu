"""Keep the documents that name the pinned Trocker file in step with the list.

The guide (``scripts/trackers/README.md``) shows how to download and convert
the pinned file by hand: its commit, checksum, revision, date and counts must
belong together, or following it does not give the tracked list. The notices
name the commit only.
"""

from __future__ import annotations

import re
from typing import NamedTuple


class Pin(NamedTuple):
    """One version of the bundled list: the source file and what it was converted to."""

    commit: str
    sha256: str
    revision: int
    updated: str
    vendors: int
    patterns: int


def replace_fields(text: str, fields: list[tuple[str, str]]) -> str:
    """Replace each field of a document, which must be there exactly once.

    Inputs: the document, and for each field a regular expression whose
    groups 1 and 2 are the text before and after the value, and the new
    value. Returns the new document. Raises ValueError when a field is
    missing or found twice, so that a reworded document is noticed instead of
    left half updated.
    """
    for pattern, value in fields:
        text, count = re.subn(pattern, lambda match, value=value: match[1] + value + match[2], text)
        if count != 1:
            raise ValueError(f"expected one place for {pattern!r}, found {count}")
    return text


def update_guide(text: str, pin: Pin) -> str:
    """Put a pin into the guide's recipe.

    Inputs: the guide's text and the new pin. Returns the new text. Raises
    ValueError when the recipe does not have every field once.
    """
    return replace_fields(
        text,
        [
            (r"(raw\.githubusercontent\.com/trockerapp/trocker/)[0-9a-f]{40}(/chrome/tracker-data\.js)", pin.commit),
            (r"(shasum -a 256 \S+ +# )[0-9a-f]{64}()\b", pin.sha256),
            (r"(--commit )[0-9a-f]{40}()\b", pin.commit),
            (r"(--revision )\d{10}()\b", str(pin.revision)),
            (r"(--updated )\d{4}-\d{2}-\d{2}()\b", pin.updated),
            (r"(pattern counts \()\d+ and \d+( for this commit\))", f"{pin.vendors} and {pin.patterns}"),
        ],
    )


def update_notices(text: str, pin: Pin) -> str:
    """Put a pin's commit into the third-party notices.

    Inputs: the notices' text and the new pin. Returns the new text. Raises
    ValueError when Trocker's commit is not named once.
    """
    return replace_fields(text, [(r"(<https://github\.com/trockerapp/trocker>, commit\s+`)[0-9a-f]{40}(`)", pin.commit)])
