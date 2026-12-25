"""update_from_trocker.py on a changed copy of the pinned file, without the network."""

from __future__ import annotations

import contextlib
import hashlib
import io
import os
import pathlib
import re
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

TRACKERS = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TRACKERS))
import update_from_trocker  # noqa: E402  (parent folder, found through the line above)

COMMIT = "0123456789abcdef0123456789abcdef01234567"
LICENSE = b"Apache License\nVersion 2.0, January 2004\n"
# Tabs as in Trocker's file; the second vendor has patterns, which win over its domains.
SOURCE = b"""const DEFAULT_OPEN_TRACKERS = [
\t{
\t\tname: 'YW',
\t\tdomains: ['t.example.com/t', 'u.example.com'],
\t\tpatterns: [],
\t},
\t{
\t\tname: 'MC',
\t\tdomains: ['list.example.net'],
\t\tpatterns: ['*://*.list.example.net/track/open*'],
\t},
];
"""


class UpdateTests(unittest.TestCase):
    """A refresh in a copy of the files it may write."""

    def setUp(self) -> None:
        """Copy the list, the notices and the guide, and point the script at the copies."""
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = pathlib.Path(folder.name)
        self.list_path = self.copy(update_from_trocker.LIST_PATH)
        self.guide = self.copy(update_from_trocker.GUIDE_PATH)
        self.notices = self.copy(update_from_trocker.NOTICES_PATH)
        for name, value in {
            "ROOT": self.root,
            "LIST_PATH": self.list_path,
            "GUIDE_PATH": self.guide,
            "NOTICES_PATH": self.notices,
        }.items():
            patch = mock.patch.object(update_from_trocker, name, value)
            patch.start()
            self.addCleanup(patch.stop)

    def copy(self, path: pathlib.Path) -> pathlib.Path:
        """Copy a tracked file to the same place under the test's root. Returns the copy's path."""
        copy = self.root / path.relative_to(update_from_trocker.ROOT)
        copy.parent.mkdir(parents=True, exist_ok=True)
        copy.write_bytes(path.read_bytes())
        return copy

    def texts(self) -> list[str]:
        """The three files as they are now."""
        return [path.read_text(encoding="utf-8") for path in (self.list_path, self.guide, self.notices)]

    def update(self, *arguments: str, source: bytes = SOURCE, licence: bytes = LICENSE) -> tuple[int, str]:
        """Run the script with downloads answered from here.

        Inputs: extra arguments and the two files it would download. Returns
        its exit status and everything it printed.
        """

        def fetch(url: str) -> bytes:
            """The file for a download address; any other address fails the test."""
            return {"LICENSE": licence, "tracker-data.js": source}[url.rsplit("/", 1)[1]]

        output = io.StringIO()
        with mock.patch.object(update_from_trocker, "fetch", fetch):
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
                status = update_from_trocker.main(["--commit", COMMIT, *arguments])
        return status, output.getvalue()

    def test_the_updated_guide_reproduces_the_list(self) -> None:
        """Following the guide after a refresh gives the written list, checksum and counts."""
        status, output = self.update()
        self.assertEqual(status, 0, output)
        guide = self.guide.read_text(encoding="utf-8")
        self.assertIn(f"trockerapp/trocker/{COMMIT}/chrome/tracker-data.js", guide)
        self.assertIn(hashlib.sha256(SOURCE).hexdigest(), guide)
        downloaded = self.root / "tracker-data.js"
        downloaded.write_bytes(SOURCE)
        recipe = re.search(r"seed_from_trocker\.py (--source [^>]*)>", guide)
        assert recipe is not None
        arguments = shlex.split(recipe[1].replace("\\\n", " ").replace("/tmp/trocker/tracker-data.js", str(downloaded)))
        command = [sys.executable, "-I", str(TRACKERS / "seed_from_trocker.py"), *arguments]
        made = subprocess.run(command, capture_output=True, text=True, check=True)
        self.assertEqual(made.stdout, self.list_path.read_text(encoding="utf-8"))
        self.assertEqual(made.stderr.strip(), "2 vendors, 3 patterns")
        self.assertIn("(2 and 3 for this commit)", guide)
        self.assertIn(COMMIT, self.notices.read_text(encoding="utf-8"))

    def test_nothing_of_the_old_pin_is_left(self) -> None:
        """No commit or checksum of the version before stays in any of the files."""
        listed, guide, _ = self.texts()
        before = set(re.findall(r"\b(?:[0-9a-f]{40}|[0-9a-f]{64})\b", listed + guide))
        self.assertEqual(len(before), 2)
        self.assertEqual(self.update()[0], 0)
        after = "".join(self.texts())
        self.assertEqual([value for value in before if value in after], [])

    def test_a_guide_without_a_field_stops_before_writing(self) -> None:
        """A reworded guide is an error, not a half-made update."""
        self.guide.write_text(self.guide.read_text(encoding="utf-8").replace("--updated", "--date"), encoding="utf-8")
        before = self.texts()
        status, output = self.update()
        self.assertEqual(status, 2)
        self.assertIn("--updated", output)
        self.assertEqual(self.texts(), before)

    def test_a_run_cut_short_is_finished_by_the_next(self) -> None:
        """Whichever file cannot be written or put in place, the list stays old and another run does the rest."""
        before = self.texts()
        paths = [self.guide, self.notices, self.list_path]
        write_text, replace = pathlib.Path.write_text, os.replace
        for failing in paths:

            def full(path: pathlib.Path, *arguments: object, **named: object) -> int:
                """write_text on a disk that is full for one file, whatever the name it is written under."""
                if failing.name in path.name and failing.parent == path.parent:
                    raise OSError("disk full")
                return write_text(path, *arguments, **named)

            def refuse(source: pathlib.Path, target: pathlib.Path) -> None:
                """os.replace that cannot replace one file."""
                if target == failing:
                    raise OSError("not permitted")
                replace(source, target)

            for name, patch in {
                "write": mock.patch.object(pathlib.Path, "write_text", full),
                "replace": mock.patch.object(os, "replace", refuse),
            }.items():
                with self.subTest(file=failing.name, step=name):
                    for path, text in zip([self.list_path, self.guide, self.notices], before):
                        write_text(path, text, encoding="utf-8")
                    with patch:
                        status, output = self.update()
                    self.assertEqual(status, 2, output)
                    self.assertEqual(self.texts()[0], before[0])
                    self.assertEqual([path.name for path in self.root.rglob(".*.new")], [])
                    if name == "write":
                        self.assertEqual(self.texts(), before)
                    self.assertEqual(self.update("--check")[0], 1)
                    self.assertEqual(self.update()[0], 0)
                    after = self.texts()
                    self.assertTrue(all(COMMIT in text for text in after))

    def test_what_stops_or_changes_nothing_writes_nothing(self) -> None:
        """--check, another licence, an unknown vendor and unchanged entries leave every file alone."""
        before = self.texts()
        self.assertEqual(self.update("--check")[0], 1)
        self.assertEqual(self.update(licence=b"All rights reserved")[0], 2)
        status, output = self.update(source=SOURCE.replace(b"'YW'", b"'NEW'"))
        self.assertEqual(status, 2)
        self.assertIn("DISPLAY_NAMES", output)
        self.assertEqual(self.texts(), before)
        self.assertEqual(self.update()[0], 0)
        written = self.texts()
        status, output = self.update()
        self.assertEqual(status, 0)
        self.assertIn("Nothing written", output)
        self.assertEqual(self.texts(), written)


if __name__ == "__main__":
    unittest.main()
