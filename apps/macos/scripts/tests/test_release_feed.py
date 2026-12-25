"""release_feed.py: reading a feed, build numbers, and replacing it in one step."""

from __future__ import annotations

import os
import pathlib
import sys
import tempfile
import threading
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import release_feed  # noqa: E402  (sibling folder, found through the line above)


def feed(*items: str) -> bytes:
    """A feed with the given items. Input: the inside of each item. Returns its bytes."""
    inside = "".join(f"<item>{item}</item>" for item in items)
    namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    return f'<rss xmlns:sparkle="{namespace}"><channel>{inside}</channel></rss>'.encode()


class ParseTests(unittest.TestCase):
    """What counts as a feed."""

    def test_reads_versions_from_elements_and_from_the_enclosure(self) -> None:
        """Sparkle accepts the version in either place, so both are read."""
        entries = release_feed.parse_feed(
            feed(
                "<sparkle:version>171</sparkle:version>"
                "<sparkle:shortVersionString>1.0</sparkle:shortVersionString>"
                '<enclosure url="u" length="5" sparkle:edSignature="s"/>',
                '<enclosure url="v" length="6" sparkle:version="160" sparkle:shortVersionString="0.9"/>',
            )
        )
        self.assertEqual(
            [entry._replace(content="") for entry in entries],
            [release_feed.Entry(171, "1.0", "u", "5", "s"), release_feed.Entry(160, "0.9", "v", "6", "")],
        )

    def test_refuses_what_it_cannot_compare(self) -> None:
        """Broken XML, no channel, a build that is not a number, and an item without a download stop the release."""
        for text in (b"<rss>", b"<rss/>", feed('<enclosure sparkle:version="1.2"/>'), feed("<sparkle:version>1</sparkle:version>")):
            with self.subTest(text=text), self.assertRaises(release_feed.FeedError):
                release_feed.parse_feed(text)

    def test_a_missing_feed_accepts_any_build(self) -> None:
        """The first release has no feed yet."""
        entries = release_feed.read_feed(pathlib.Path("/nowhere/appcast.xml"))
        release_feed.check_build(entries, 1)


class HistoryTests(unittest.TestCase):
    """The older entries of a new feed."""

    OLD = (
        "<title>1</title><sparkle:version>1</sparkle:version>"
        "<sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>"
        "<description><![CDATA[<p>First</p>]]></description>"
        '<enclosure url="u" length="5" sparkle:edSignature="s"/>'
    )
    NEW = "<sparkle:version>2</sparkle:version>" '<enclosure url="v" length="0" sparkle:edSignature="t"/>'

    def verify(self, old: str) -> None:
        """Verify a feed of the new item and an older one against the feed so far. Input: the older item."""
        with tempfile.NamedTemporaryFile() as archive, mock.patch.object(
            release_feed, "signature_is_valid", return_value=True
        ):
            release_feed.verify_release(
                release_feed.parse_feed(feed(self.NEW, old)),
                release_feed.parse_feed(feed(self.OLD)),
                release_feed.Entry(2, "", "v", "0", ""),
                pathlib.Path(archive.name),
                "key",
            )

    def test_any_change_of_an_older_entry_stops_the_release(self) -> None:
        """Who is offered an old build and what is said about it stay as they were."""
        for old, new in (("14.0", "15.0"), ("First", "Second"), ("<title>1</title>", "")):
            with self.subTest(change=new), self.assertRaises(release_feed.FeedError):
                self.verify(self.OLD.replace(old, new))

    def test_other_formatting_of_an_older_entry_does_not(self) -> None:
        """Line breaks, the order of attributes, and escapes for CDATA mean the same."""
        self.verify(self.OLD)
        self.verify(
            self.OLD.replace("><", ">\n  <")
            .replace("<![CDATA[<p>First</p>]]>", "&lt;p&gt;First&lt;/p&gt;")
            .replace('url="u" length="5"', 'length="5"  url="u"')
        )


class PublishTests(unittest.TestCase):
    """Replacing the feed."""

    def setUp(self) -> None:
        """Lay out a folder for the feeds of two releases and the published one."""
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)
        self.destination = self.folder / "site" / "appcast.xml"
        self.updates = self.folder / "updates"
        self.updates.mkdir()

    def publish(self, feed: pathlib.Path, previous: pathlib.Path) -> None:
        """Publish a feed with an archive that holds the feed's own text.

        Inputs: the new feed and the saved copy of the one before it. Returns
        nothing. Every release names its archive Rimu.zip, as two runs for one
        build do.
        """
        staging = self.folder / f"staging-{feed.name}"
        staging.mkdir(exist_ok=True)
        archive = staging / "Rimu.zip"
        archive.write_bytes(feed.read_bytes())
        release_feed.publish(feed, previous, self.destination, archive, self.updates)

    def assert_published(self, text: str) -> None:
        """Fail unless both the feed and the archive are the ones made with text."""
        self.assertEqual(self.destination.read_text(encoding="utf-8"), text)
        self.assertEqual((self.updates / "Rimu.zip").read_text(encoding="utf-8"), text)

    def write(self, name: str, text: str) -> pathlib.Path:
        """Write a file in the folder. Inputs: its name and text. Returns its path."""
        path = self.folder / name
        path.write_text(text, encoding="utf-8")
        return path

    def test_a_slower_release_does_not_replace_a_newer_feed(self) -> None:
        """Of two releases made from one feed, or from none, the second to finish is refused."""
        for start in ("1", None):
            with self.subTest(start=start):
                self.destination.unlink(missing_ok=True)
                saved = self.folder / "nothing.xml"
                if start:
                    self.destination.parent.mkdir(exist_ok=True)
                    self.destination.write_text(start, encoding="utf-8")
                    saved = self.write("saved.xml", start)
                self.publish(self.write("three.xml", "3 1"), saved)
                with self.assertRaises(release_feed.FeedError):
                    self.publish(self.write("two.xml", "2 1"), saved)
                self.assert_published("3 1")

    def test_releases_at_the_same_moment_take_turns(self) -> None:
        """Exactly one of many that started from the same feed is published."""
        done: list[str] = []

        def release(name: str) -> None:
            """Publish one feed and note it when it was not refused."""
            try:
                self.publish(self.write(f"{name}.xml", name), self.folder / "nothing.xml")
            except release_feed.FeedError:
                return
            done.append(name)

        threads = [threading.Thread(target=release, args=(str(number),)) for number in range(8)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(len(done), 1)
        self.assert_published(done[0])

    def test_a_failure_leaves_the_old_feed(self) -> None:
        """When either rename fails the old feed is whole, no partial copy stays, and a new try works."""
        new, saved = self.write("new.xml", "new"), self.write("saved.xml", "old")
        self.destination.parent.mkdir()
        self.destination.write_text("old", encoding="utf-8")
        rename = os.replace
        for failing in ("Rimu.zip", "appcast.xml"):

            def replace(source: pathlib.Path, target: pathlib.Path, failing: str = failing) -> None:
                """Rename source to target, but fail for the file named by failing."""
                if pathlib.Path(target).name == failing:
                    raise OSError("no")
                rename(source, target)

            with self.subTest(failing=failing):
                with mock.patch("os.replace", side_effect=replace), self.assertRaises(OSError):
                    self.publish(new, saved)
                self.assertEqual(self.destination.read_text(encoding="utf-8"), "old")
                self.assertEqual(list(self.destination.parent.iterdir()), [self.destination])
        self.publish(new, saved)
        self.assert_published("new")


if __name__ == "__main__":
    unittest.main()
