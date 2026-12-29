#!/usr/bin/env python3
"""List the Rust crates compiled into the macOS app, with their licence texts.

Run from anywhere:

    python3 scripts/notices/rust_notices.py            write LICENSES/rust-crates.md
    python3 scripts/notices/rust_notices.py --check    fail when that file is out of date

``cargo tree`` gives the crates: the normal dependencies of ``rimu-ffi`` with
the ``engine`` feature on Apple silicon, as ``build-core.sh`` builds it,
without build scripts' and procedural macros' own dependencies, which run
only while building. ``cargo metadata`` gives each one's declared licence
and its folder, whose licence files are copied. Both run offline from
``Cargo.lock``: run ``cargo fetch --locked`` first when crates are missing.

Where a crate offers several licences this picks one, in the order of
``PREFERRED``. A crate used under the Apache License alone needs no copy of
its own text (``LICENSES/Apache-2.0.txt``); its NOTICE file, if any, is
copied, and so is what its licence file says beyond the shared text. A list of
authors that a copied text refers to is copied too. This is an inventory made
by a program, not legal advice. Only the Python standard library is used.
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
from typing import NamedTuple

ROOT = pathlib.Path(__file__).resolve().parents[2]
LICENCES = ROOT / "LICENSES"
OUTPUT = LICENCES / "rust-crates.md"
TARGET = "aarch64-apple-darwin"
# The wording of the MIT licence, for the crates that name it and carry no copy.
MIT_TEXT = """\
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."""
# The licence taken where a crate offers a choice, first match first.
PREFERRED = ["Apache-2.0", "MIT", "BSD-3-Clause", "BSD-2-Clause", "ISC", "Zlib", "MPL-2.0"]
LICENCE_FILE = re.compile(r"^(licen[cs]e|copying|copyright|notice|unlicense)", re.IGNORECASE)
# How a licence text refers to a list of authors, and what that file is called.
NAMES_AUTHORS = re.compile(r"\bAUTHORS\s+file\b|\bfile\s+AUTHORS\b")
AUTHORS_FILE = re.compile(r"^authors(\.(md|txt))?$", re.IGNORECASE)
# A copyright line in a readme, from the sign or word on.
CREDIT = re.compile(r"(?:©|\bcopyright\s+(?:©|\(c\)|[12][0-9]{3})).*", re.IGNORECASE)
# Folders of a crate that are not compiled into the app ("eml": sample mail for tests).
SKIPPED_FOLDERS = {"tests", "test", "test_data", "eml", "benches", "examples", "fuzz", "doc", "docs", "node_modules"}


class Crate(NamedTuple):
    """A crate in the app: what it is and the licence texts it carries."""

    name: str
    version: str
    declared: str
    used: list[str]
    source: str
    texts: list[tuple[str, str]]
    authors: list[str] = []
    credit: str = ""


def choose(expression: str) -> list[str]:
    """Pick the licences to use a crate under.

    Input: its SPDX expression; the old ``MIT/Apache-2.0`` form means OR.
    Returns the picked licences, sorted: all of the parts joined by AND, and
    of parts joined by OR the one that comes first in PREFERRED (the first
    listed when none is there). Raises ValueError for a malformed expression.
    """
    tokens = re.findall(r"[()]|[^\s()]+", expression.replace("/", " OR "))
    position = 0

    def take() -> str:
        """The next token; raises ValueError at the end."""
        nonlocal position
        if position >= len(tokens):
            raise ValueError(f"incomplete licence expression: {expression!r}")
        position += 1
        return tokens[position - 1]

    def next_is(word: str) -> bool:
        """Whether the next token is the given one."""
        return position < len(tokens) and tokens[position] == word

    def rank(names: set[str]) -> int:
        """How much a set of licences is preferred, by its least preferred one; lower is better."""
        return max(PREFERRED.index(name) if name in PREFERRED else len(PREFERRED) for name in names)

    def one() -> set[str]:
        """A licence with its exception, or an expression in parentheses."""
        name = take()
        if name == "(":
            inner = either()
            if take() != ")":
                raise ValueError(f"missing parenthesis: {expression!r}")
            return inner
        if name in {")", "AND", "OR", "WITH"}:
            raise ValueError(f"unexpected {name} in {expression!r}")
        if next_is("WITH"):
            take()
            name = f"{name} WITH {take()}"
        return {name}

    def every() -> set[str]:
        """Parts joined by AND."""
        names = one()
        while next_is("AND"):
            take()
            names = names | one()
        return names

    def either() -> set[str]:
        """Parts joined by OR."""
        names = every()
        while next_is("OR"):
            take()
            other = every()
            if rank(other) < rank(names):
                names = other
        return names

    chosen = either()
    if position != len(tokens):
        raise ValueError(f"unexpected {tokens[position]} in {expression!r}")
    return sorted(chosen)


def kept_beside(text: str) -> pathlib.Path | None:
    """The one copy in LICENSES/ of the licence a file begins with.

    Input: the file's text. Returns the path of the Apache License 2.0 or the
    MPL 2.0 when the file opens with it, else None.
    """
    head = " ".join(text.split()[:12]).lower()
    if "version 2.0" not in head:
        return None
    if "apache license" in head:
        return LICENCES / "Apache-2.0.txt"
    return LICENCES / "MPL-2.0.txt" if "mozilla public license" in head else None


def letters(text: str) -> str:
    """A text's letters and digits in lower case, to compare wording whatever the layout.

    Input: the text. Returns them without spaces and punctuation, with
    ``https`` as ``http``: copies of a licence differ in that too.
    """
    return "".join(character for character in text.lower().replace("https:", "http:") if character.isalnum())


def beyond(text: str, shared: str) -> str:
    """What a licence file says that the shared copy of the licence does not.

    Inputs: the file's text and the shared licence's. Returns the file's
    paragraphs whose wording is not in the shared text, in order: further
    licences, credits, a filled-in copyright line. Empty when there is none.
    """
    known = letters(shared)

    def is_known(part: str) -> bool:
        """Whether the shared text has a paragraph, as a whole or line by line (its heading, laid out anew)."""
        return letters(part) in known or all(letters(line) in known for line in part.splitlines())

    paragraphs = re.split(r"\n[ \t]*\n", text.replace("\r\n", "\n"))
    return "\n\n".join(part.strip("\n") for part in paragraphs if not is_known(part))


def is_gpl_text(text: str) -> bool:
    """Whether a file is a version of the GNU General Public License itself. Input: its text."""
    return "gnu general public license" in " ".join(text.split()[:12]).lower()


def licence_texts(folder: pathlib.Path, used: list[str]) -> list[tuple[str, str]]:
    """Read the licence files of a crate.

    Inputs: the crate's folder and the licences it is used under. Returns
    (path in the crate, text) pairs, by path. Left out are the Apache License
    and the MPL themselves (one copy is enough; what a file adds to them is
    kept) and the texts of a choice not taken: at the
    top of a crate all of them when it is used under the Apache License, and
    anywhere a GPL that lies beside another licence. Files further down are
    of C libraries inside the crate and are kept. A list of authors comes
    along when a kept text beside it refers to it.
    """
    found: dict[str, str] = {}
    for path in sorted(folder.rglob("*")):
        inside = path.relative_to(folder)
        if not LICENCE_FILE.match(path.name) or path.suffix in {".rs", ".c", ".h", ".py"} or not path.is_file():
            continue
        if SKIPPED_FOLDERS & set(inside.parts[:-1]):
            continue
        text = path.read_text(encoding="utf-8", errors="replace").strip()
        shared = kept_beside(text)
        if shared:
            text = beyond(text, shared.read_text(encoding="utf-8")).strip()
        if not text:
            continue
        if path.name.upper().startswith("UNLICENSE") and "Unlicense" not in used:
            continue
        if is_gpl_text(text) and any(LICENCE_FILE.match(other.name) for other in path.parent.iterdir() if other != path):
            continue
        is_notice = path.name.upper().startswith(("NOTICE", "COPYRIGHT"))
        if len(inside.parts) == 1 and used == ["Apache-2.0"] and not is_notice and not shared:
            continue
        beside = path.parent.iterdir() if NAMES_AUTHORS.search(text) else []
        for kept in [path, *(other for other in beside if AUTHORS_FILE.match(other.name))]:
            whole = text if kept == path else kept.read_text(encoding="utf-8", errors="replace").strip()
            found[kept.relative_to(folder).as_posix()] = "\n".join(line.rstrip() for line in whole.splitlines())
    return sorted(found.items())


def readme_credit(folder: pathlib.Path) -> str:
    """The copyright line in a crate's readme.

    Input: the crate's folder. Returns the first one, from its sign or word
    on and with Markdown links as their text, or an empty string.
    """
    for path in sorted(folder.glob("README*")):
        for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
            found = CREDIT.search(re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", line))
            if found:
                return found.group().strip()
    return ""


def cargo(*arguments: str) -> str:
    """Run cargo in this repository. Input: its arguments. Returns its output; raises when it fails."""
    command = [os.environ.get("CARGO", "cargo"), *arguments]
    return subprocess.run(command, cwd=ROOT, check=True, stdout=subprocess.PIPE, text=True).stdout


def shipped() -> set[tuple[str, str]]:
    """The (name, version) of every crate compiled into the app, Rimu's own among them."""
    tree = cargo(
        "tree", "--locked", "--offline", "--package", "rimu-ffi", "--features", "engine", "--target", TARGET,
        "--edges", "normal,no-proc-macro", "--prefix", "none", "--format", "{p}",
    )  # fmt: skip
    return {(name, version[1:]) for name, version in (line.split()[:2] for line in tree.splitlines() if line)}


def crates(names: set[tuple[str, str]]) -> list[Crate]:
    """Describe the crates that are not Rimu's own.

    Input: the names and versions wanted. Returns them by name and version.
    Raises ValueError when one is missing or declares no licence.
    """
    metadata = json.loads(cargo("metadata", "--locked", "--offline", "--format-version", "1", "--filter-platform", TARGET))
    found = []
    seen = set()
    for package in metadata["packages"]:
        key = (package["name"], package["version"])
        if key not in names:
            continue
        seen.add(key)
        if package["source"] is None:
            continue
        if not package["license"]:
            raise ValueError(f"{package['name']} {package['version']} declares no licence expression: look at it by hand")
        used = choose(package["license"])
        folder = pathlib.Path(package["manifest_path"]).parent
        source = package["repository"] or f"https://crates.io/crates/{package['name']}"
        texts = licence_texts(folder, used)
        credit = "" if texts else readme_credit(folder)
        found.append(Crate(*key, package["license"], used, source, texts, package["authors"], credit))
    if seen != names:
        raise ValueError(f"cargo metadata does not know {sorted(names - seen)}")
    return sorted(found, key=lambda crate: (crate.name, crate.version))


def render(listed: list[Crate]) -> str:
    """Write the notices.

    Input: the crates. Returns the document: a table of all of them, the
    crates whose text is missing with their copyright line or else their
    authors and the MIT licence's wording, and every distinct licence text once under the names of the
    crates that carry it.
    """
    out = [
        "# Rust crates in the macOS app",
        "",
        "Generated by `scripts/notices/rust_notices.py` from `Cargo.lock`; do not edit.",
        "\"Used under\" is the licence taken where a crate offers a choice. The Apache",
        "License 2.0 and the Mozilla Public License 2.0 are in `Apache-2.0.txt` and",
        "`MPL-2.0.txt` beside this file; of a crate's own copy of them only what it",
        "adds is below. The source of every crate is at the address given, and as",
        "`https://crates.io/crates/<name>/<version>`.",
        "",
        "| Crate | Version | Licence | Used under | Source |",
        "| --- | --- | --- | --- | --- |",
    ]
    for crate in listed:
        cells = [crate.name, crate.version, crate.declared, " and ".join(crate.used), f"<{crate.source}>"]
        out.append(f"| {' | '.join(cells)} |")
    beside = {"Apache-2.0", "MPL-2.0"}
    missing = [crate for crate in listed if not crate.texts and not beside.issuperset(crate.used)]
    out += ["", "## Without a licence file", "", "These crates name their licence but carry no copy of its text:", ""]
    for crate in missing:
        authors = ", ".join(re.sub(r" *<[^>]*>", "", author) for author in crate.authors)
        credit = crate.credit or (f"by {authors}" if authors else "")
        out.append(f"- {crate.name} {crate.version} ({' and '.join(crate.used)})" + (f", {credit}" if credit else ""))
    if not missing:
        out.append("None.")
    if any("MIT" in crate.used for crate in missing):
        out += ["", "The MIT licence says:", "", "```text", MIT_TEXT, "```"]
    owners: dict[str, list[str]] = {}
    for crate in listed:
        for path, text in crate.texts:
            owners.setdefault(text, []).append(f"{crate.name} {crate.version} (`{path}`)")
    out += ["", "## Licence texts"]
    for text, names in owners.items():
        fence = "`" * max(3, 1 + max((len(run) for run in re.findall(r"`+", text)), default=0))
        out += ["", "### " + ", ".join(names), "", f"{fence}text", text, fence]
    return "\n".join(out) + "\n"


def main(argv: list[str]) -> int:
    """Write or check the notices.

    Input: the command-line arguments. Returns the exit status: 0 when the
    file was written or is up to date, 1 when --check finds it out of date,
    2 when the crates could not be read.
    """
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="compare with the tracked file, write nothing")
    args = parser.parse_args(argv)
    try:
        listed = crates(shipped())
    except (OSError, ValueError, subprocess.CalledProcessError) as problem:
        print(f"error: {problem}", file=sys.stderr)
        return 2
    text = render(listed)
    if args.check:
        if OUTPUT.exists() and OUTPUT.read_text(encoding="utf-8") == text:
            return 0
        print(f"{OUTPUT.relative_to(ROOT)} is out of date: run scripts/notices/rust_notices.py", file=sys.stderr)
        return 1
    OUTPUT.write_text(text, encoding="utf-8")
    print(f"Wrote {OUTPUT.relative_to(ROOT)}: {len(listed)} crates")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
