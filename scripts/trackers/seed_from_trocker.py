#!/usr/bin/env python3
"""Convert Trocker's open-tracker list into Shide's tracker list format.

Trocker (https://github.com/trockerapp/trocker, Apache License 2.0) keeps
its known email open trackers in ``chrome/tracker-data.js`` as
``DEFAULT_OPEN_TRACKERS``. This script reads that file as TEXT (it is never
executed), extracts each vendor's code, ``domains`` and ``patterns``, and
writes Shide's list (format 1, see docs/architecture.md, "Tracker list").

Only open trackers (images) are converted: Shide matches remote images, and
never unwraps click-tracking redirects. Trocker names vendors by short codes;
the display names below are Shide's own.

Usage (see scripts/trackers/README.md for the pinned download):

    python3 -I scripts/trackers/seed_from_trocker.py \\
        --source /path/to/tracker-data.js --commit <sha> \\
        --revision 2026120100 --updated 2026-12-01 \\
        > crates/shide-render/trackers/trackers.txt
"""

from __future__ import annotations

import argparse
import re
import sys

# Display names for Trocker's vendor codes. A code missing here fails the
# conversion, so a new upstream vendor is named deliberately.
DISPLAY_NAMES: dict[str, str] = {
    "YW": "Yesware",
    "SK": "HubSpot Sales (Sidekick)",
    "MT": "Mailtrack",
    "MC": "Mailchimp",
    "SG": "SendGrid",
    "IC": "iContact",
    "BT": "Bananatag",
    "MM": "Mixmax",
    "MTA": "MailTracker",
    "CC": "Constant Contact",
    "GA": "Google Analytics",
    "IB": "Acoustic (IBM Marketing Cloud)",
    "MP": "Mixpanel",
    "GN": "GetNotify",
    "SV": "StrongView",
    # Upstream gives no vendor for these two codes: they are named by host.
    "GM": "ec2-52-26-194-35 (AWS host)",
    "CM": "pixel.watch",
    "SS": "Substack",
    "BR": "Brevo",
    "BH": "beehiiv",
}

HOST_RE = re.compile(r"^[a-z0-9-]+(\.[a-z0-9-]+)+$")
STRING_RE = re.compile(r"'([^'\\]*)'")


def extract_open_trackers(source: str) -> list[dict[str, object]]:
    """Find the DEFAULT_OPEN_TRACKERS array and parse its vendor objects.

    Input: the text of tracker-data.js. Returns a list of dicts with the keys
    ``name`` (str), ``domains`` (list[str]) and ``patterns`` (list[str]).
    Raises ValueError when the array or a field cannot be found.
    """
    start = source.find("DEFAULT_OPEN_TRACKERS = [")
    if start < 0:
        raise ValueError("DEFAULT_OPEN_TRACKERS not found")
    end = source.find("\n];", start)
    if end < 0:
        raise ValueError("end of DEFAULT_OPEN_TRACKERS not found")
    body = source[start:end]
    vendors: list[dict[str, object]] = []
    for block in re.split(r"\n\t\{", body)[1:]:
        name = re.search(r"name:\s*'([^']+)'", block)
        domains = re.search(r"domains:\s*\[(.*?)\]", block, re.S)
        patterns = re.search(r"patterns:\s*\[(.*?)\]", block, re.S)
        if not (name and domains and patterns):
            raise ValueError(f"unexpected vendor block: {block[:80]!r}")
        vendors.append(
            {
                "name": name.group(1),
                "domains": STRING_RE.findall(domains.group(1)),
                "patterns": STRING_RE.findall(patterns.group(1)),
            }
        )
    return vendors


def split_host_path(text: str) -> tuple[str, str]:
    """Split ``host/path`` into a checked host suffix and a path prefix.

    Input: a host with an optional path (no scheme). Returns the lower-cased
    host and the path prefix (empty, or starting with ``/``). Raises
    ValueError for a host Shide's format would reject.
    """
    host, slash, path = text.partition("/")
    host = host.lower()
    if not HOST_RE.match(host):
        raise ValueError(f"bad host {host!r} in {text!r}")
    return host, (slash + path) if slash else ""


def from_pattern(pattern: str) -> tuple[str, str]:
    """Convert a WebExtension match pattern to a host suffix and path prefix.

    Input: ``*://*.host/path*`` or ``*://host/path*``. Shide's host rule
    always includes subdomains, so both forms give the same host suffix. Only
    a trailing ``*`` is allowed in the path. Returns (host, path prefix).
    Raises ValueError for any other shape.
    """
    if not pattern.startswith("*://"):
        raise ValueError(f"unexpected scheme in {pattern!r}")
    rest = pattern[len("*://") :]
    if rest.startswith("*."):
        rest = rest[2:]
    host, path = split_host_path(rest)
    if path.endswith("*"):
        path = path[:-1]
    if "*" in path or "*" in host:
        raise ValueError(f"wildcard inside {pattern!r}")
    return host, "" if path == "/" else path


def convert(vendors: list[dict[str, object]]) -> list[tuple[str, list[str]]]:
    """Turn Trocker vendors into (display name, match lines) pairs.

    Input: the parsed vendors. A vendor's ``patterns`` (made for blocking,
    more precise) are used when present, else its ``domains`` (substrings in
    Trocker, read here as host plus path prefix). Duplicates are dropped and
    order is kept. Returns the vendors in Trocker's order. Raises KeyError
    for a code without a display name.
    """
    out: list[tuple[str, list[str]]] = []
    for vendor in vendors:
        code = str(vendor["name"])
        patterns = list(vendor["patterns"])  # type: ignore[arg-type]
        domains = list(vendor["domains"])  # type: ignore[arg-type]
        pairs = [from_pattern(p) for p in patterns] if patterns else [split_host_path(d) for d in domains]
        lines: list[str] = []
        for host, path in pairs:
            line = f"{host}{path}"
            if line not in lines:
                lines.append(line)
        out.append((DISPLAY_NAMES[code], lines))
    return out


def render(converted: list[tuple[str, list[str]]], commit: str, revision: int, updated: str) -> str:
    """Write the list in Shide's format 1.

    Inputs: the converted vendors, the Trocker commit they came from, the
    list revision and its date (YYYY-MM-DD). Returns the file text.
    """
    out = [
        "# Shide tracker list: known email trackers, matched against remote images.",
        "# Format: docs/architecture.md, \"Tracker list\". Generated by",
        "# scripts/trackers/seed_from_trocker.py; edit the script, not this file.",
        "#",
        "# Derived from Trocker's open-tracker list (chrome/tracker-data.js,",
        f"# https://github.com/trockerapp/trocker, commit {commit}),",
        "# Copyright the Trocker authors, licensed under the Apache License,",
        "# Version 2.0: http://www.apache.org/licenses/LICENSE-2.0",
        "# Changes: converted to this format; vendor codes replaced by display",
        "# names; match patterns reduced to host suffix plus path prefix.",
        "# See THIRD_PARTY_NOTICES.md.",
        "",
        "shide-tracker-list 1",
        f"revision {revision}",
        f"updated {updated}",
    ]
    for name, lines in converted:
        out.append("")
        out.append(f"vendor {name}")
        out.extend(f"match {line}" for line in lines)
    return "\n".join(out) + "\n"


def main(argv: list[str]) -> int:
    """Parse arguments, convert, and print the list to standard output.

    Input: the command-line arguments. Returns the exit status.
    """
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", required=True, help="downloaded chrome/tracker-data.js (read as text)")
    parser.add_argument("--commit", required=True, help="Trocker commit the file was downloaded from")
    parser.add_argument("--revision", required=True, type=int, help="list revision, YYYYMMDDNN")
    parser.add_argument("--updated", required=True, help="list date, YYYY-MM-DD")
    args = parser.parse_args(argv)
    with open(args.source, encoding="utf-8") as handle:
        source = handle.read()
    converted = convert(extract_open_trackers(source))
    sys.stdout.write(render(converted, args.commit, args.revision, args.updated))
    patterns = sum(len(lines) for _, lines in converted)
    print(f"{len(converted)} vendors, {patterns} patterns", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
