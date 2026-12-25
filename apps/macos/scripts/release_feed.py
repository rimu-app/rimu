#!/usr/bin/env python3
"""Check and replace the update feed (Sparkle's appcast) for release.sh.

    release_feed.py check-build --feed appcast.xml --build 171
    release_feed.py verify --feed new.xml --previous appcast.xml --archive Rimu.zip \\
        --app-version 1.0 --build 171 --url https://... --public-key KEY
    release_feed.py publish --feed new.xml --previous saved.xml --destination appcast.xml \\
        --archive Rimu.zip --updates updates

``check-build`` refuses a build number that is not larger than every one in
the feed. ``verify`` reads the entry of the new build out of the new feed and
compares it with the archive, and makes sure the older entries are still
there unchanged. ``publish`` puts the archive and then the new feed in place,
unless the published feed is no longer the one the new feed was made from. A feed
that does not exist yet counts as empty. Only the Python standard library is
used; it runs with the Python 3.9 of Xcode.
"""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import os
import pathlib
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ElementTree
from typing import Iterator, NamedTuple, Optional

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
VERIFIER = pathlib.Path(__file__).resolve().parent / "verify_signature.swift"


class FeedError(Exception):
    """A feed, build number or archive that must not be released."""


class Entry(NamedTuple):
    """One update in a feed: what Sparkle reads to choose, download and check it."""

    build: int
    app_version: str
    url: str
    length: str
    signature: str
    # The whole item in canonical XML, so that nothing of it changes unnoticed.
    content: str = ""


def canonical(item: ElementTree.Element) -> str:
    """An item of a feed in a form that only its meaning decides.

    Input: the item. Returns it as canonical XML: the order of attributes,
    the prefixes of namespaces, CDATA or escapes and the space around
    elements make no difference, any other change does.
    """
    text = ElementTree.tostring(item, encoding="unicode")
    return ElementTree.canonicalize(text, strip_text=True, rewrite_prefixes=True)


def parse_feed(text: bytes) -> list[Entry]:
    """Read the updates of a feed.

    Input: the feed's bytes. Returns one entry per ``item``, in the order of
    the file. Raises FeedError when it is not a feed, or an item has no whole
    build number or not exactly one enclosure.
    """
    try:
        channel = ElementTree.fromstring(text).find("channel")
    except ElementTree.ParseError as problem:
        raise FeedError(f"the feed is not well-formed XML: {problem}") from problem
    if channel is None:
        raise FeedError("the feed has no channel")
    found = []
    for item in channel.findall("item"):
        enclosures = item.findall("enclosure")
        if len(enclosures) != 1:
            raise FeedError(f"an item of the feed has {len(enclosures)} enclosures, not one")
        enclosure = enclosures[0]

        def value(name: str) -> str:
            """The item's Sparkle value called name, from its element or the enclosure's attribute, or ""."""
            return (item.findtext(SPARKLE + name) or enclosure.get(SPARKLE + name) or "").strip()

        build = value("version")
        if not (build.isascii() and build.isdigit()):
            raise FeedError(f"an item of the feed has no whole build number: {build!r}")
        found.append(
            Entry(
                build=int(build),
                app_version=value("shortVersionString"),
                url=enclosure.get("url", ""),
                length=enclosure.get("length", ""),
                signature=enclosure.get(SPARKLE + "edSignature", ""),
                content=canonical(item),
            )
        )
    return found


def read_feed(path: pathlib.Path) -> list[Entry]:
    """Read the updates of the feed at a path.

    Input: the feed's path. Returns its entries, none when there is no such
    file. Raises FeedError as parse_feed does.
    """
    return parse_feed(path.read_bytes()) if path.exists() else []


def check_build(entries: list[Entry], build: int) -> None:
    """Refuse a build number Sparkle would not see as newer.

    Inputs: the feed's entries and the build number of the next release.
    Returns nothing; raises FeedError when an entry has that number or a
    larger one.
    """
    latest = max((entry.build for entry in entries), default=0)
    if build == latest:
        raise FeedError(f"build {build} is already in the feed: release from a later commit")
    if build < latest:
        raise FeedError(f"build {build} is older than build {latest} in the feed: release from a later commit")


def signature_is_valid(public_key: str, signature: str, archive: pathlib.Path) -> bool:
    """Whether an archive carries a good signature for a public key.

    Inputs: the EdDSA public key and signature in base64, and the archive.
    Returns True when installed copies with that key accept the archive.
    Raises FeedError when the check itself could not run.
    """
    command = ["xcrun", "swift", str(VERIFIER), public_key, signature, str(archive)]
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode not in (0, 1):
        raise FeedError(f"the signature could not be checked: {result.stderr.strip()}")
    # A compiler error also exits with 1, but says so; a bad signature is silent.
    if result.returncode == 1 and "error:" in result.stderr:
        raise FeedError(f"the signature could not be checked: {result.stderr.strip()}")
    return result.returncode == 0


def verify_release(
    entries: list[Entry], previous: list[Entry], expected: Entry, archive: pathlib.Path, public_key: str
) -> None:
    """Compare the new build's entry in the new feed with its archive.

    Inputs: the new feed's entries, those of the feed before, the entry the
    release should have (its signature and content are not read), the archive and the
    public key in the app. Returns nothing; raises FeedError when the entry
    is missing, doubled or differs, when the archive's signature is not good,
    or when an older entry was changed or dropped.
    """
    check_build(previous, expected.build)
    matching = [entry for entry in entries if entry.build == expected.build]
    if len(matching) != 1:
        raise FeedError(f"the new feed has {len(matching)} entries for build {expected.build}, not one")
    actual = matching[0]
    for field in ("app_version", "url", "length"):
        got, wanted = getattr(actual, field), getattr(expected, field)
        if got != wanted:
            raise FeedError(f"the feed's {field} for build {expected.build} is {got!r}, not {wanted!r}")
    if not actual.signature:
        raise FeedError(f"the feed's entry for build {expected.build} has no signature")
    if not signature_is_valid(public_key, actual.signature, archive):
        raise FeedError("the archive's signature does not match the public key in the app")
    if sorted(entry for entry in entries if entry.build != expected.build) != sorted(previous):
        raise FeedError("the older entries of the feed changed")


@contextlib.contextmanager
def locked(folder: pathlib.Path) -> Iterator[None]:
    """Hold a folder for one release at a time.

    Input: the folder. Waits while another process holds it; nothing is
    written, and the lock ends with the block or the process.
    """
    handle = os.open(folder, os.O_RDONLY)
    try:
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield
    finally:
        os.close(handle)


def feed_bytes(path: pathlib.Path) -> Optional[bytes]:
    """The content of the feed at a path. Input: the path. Returns None when there is no such file."""
    try:
        return path.read_bytes()
    except FileNotFoundError:
        return None


def publish(
    feed: pathlib.Path,
    previous: pathlib.Path,
    destination: pathlib.Path,
    archive: pathlib.Path,
    updates: pathlib.Path,
) -> None:
    """Put an archive and its feed in place, if the published feed is still the one the new feed was made from.

    Inputs: the new feed, the saved copy of the feed it was made from (no
    such file when there was none), the path the feed goes to, the archive and
    the folder it is moved to, on the same disk. Returns nothing. Raises
    FeedError, with nothing moved, when another release changed the published
    feed meanwhile. Comparing and moving happen under a lock. The archive goes
    first and the feed is renamed over the old one last, so a failure at any
    point leaves the old feed, which does not name the new archive.
    """
    destination.parent.mkdir(parents=True, exist_ok=True)
    with locked(destination.parent):
        if feed_bytes(destination) != feed_bytes(previous):
            raise FeedError(f"{destination} changed while this release was made: run the release again")
        handle, name = tempfile.mkstemp(prefix=f".{destination.name}.", dir=destination.parent)
        incoming = pathlib.Path(name)
        try:
            with os.fdopen(handle, "wb") as output:
                output.write(feed.read_bytes())
                output.flush()
                os.fsync(output.fileno())
            incoming.chmod(0o644)
            os.replace(archive, updates / archive.name)
            os.replace(incoming, destination)
        except BaseException:
            incoming.unlink(missing_ok=True)
            raise


def main(argv: list[str]) -> int:
    """Run one of the commands in the module's description.

    Input: the command-line arguments. Returns the exit status: 0, or 1 with
    a message on standard error when the release must stop.
    """
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    check = commands.add_parser("check-build", help="refuse a build number that is not newer than the feed's")
    check.add_argument("--feed", type=pathlib.Path, required=True)
    check.add_argument("--build", type=int, required=True)
    verify = commands.add_parser("verify", help="compare the new entry with the archive")
    verify.add_argument("--feed", type=pathlib.Path, required=True)
    verify.add_argument("--previous", type=pathlib.Path, required=True)
    verify.add_argument("--archive", type=pathlib.Path, required=True)
    verify.add_argument("--app-version", required=True)
    verify.add_argument("--build", type=int, required=True)
    verify.add_argument("--url", required=True)
    verify.add_argument("--public-key", required=True)
    put = commands.add_parser("publish", help="put the archive and the feed in place")
    put.add_argument("--feed", type=pathlib.Path, required=True)
    put.add_argument("--previous", type=pathlib.Path, required=True)
    put.add_argument("--destination", type=pathlib.Path, required=True)
    put.add_argument("--archive", type=pathlib.Path, required=True)
    put.add_argument("--updates", type=pathlib.Path, required=True)
    args = parser.parse_args(argv)
    try:
        if args.command == "check-build":
            check_build(read_feed(args.feed), args.build)
        elif args.command == "verify":
            length = str(args.archive.stat().st_size)
            expected = Entry(args.build, args.app_version, args.url, length, signature="")
            verify_release(read_feed(args.feed), read_feed(args.previous), expected, args.archive, args.public_key)
        elif args.command == "publish":
            publish(args.feed, args.previous, args.destination, args.archive, args.updates)
        else:
            raise ValueError(f"Unhandled command: {args.command!r}")
    except (FeedError, OSError) as problem:
        print(f"error: {problem}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
