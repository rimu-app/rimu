"""rust_notices.py: choosing a licence, collecting its texts and writing the document."""

from __future__ import annotations

import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import rust_notices  # noqa: E402  (parent folder, found through the line above)


class ChooseTests(unittest.TestCase):
    """The licence a crate is used under."""

    def test_picks_one_of_a_choice_and_all_of_a_union(self) -> None:
        """OR and the old slash give one licence, AND gives every one, exceptions stay with theirs."""
        expected = {
            "MIT": ["MIT"],
            "MIT OR Apache-2.0": ["Apache-2.0"],
            "MIT/Apache-2.0": ["Apache-2.0"],
            "Apache-2.0 / MIT / MPL-2.0": ["Apache-2.0"],
            "Apache-2.0 OR GPL-2.0-only": ["Apache-2.0"],
            "GPL-2.0-only OR MIT": ["MIT"],
            "Unlicense OR MIT": ["MIT"],
            "Apache-2.0 AND ISC": ["Apache-2.0", "ISC"],
            "(MIT OR Apache-2.0) AND Unicode-3.0": ["Apache-2.0", "Unicode-3.0"],
            "Apache-2.0 WITH LLVM-exception": ["Apache-2.0 WITH LLVM-exception"],
            "CC0-1.0 OR Apache-2.0 WITH LLVM-exception OR Apache-2.0": ["Apache-2.0"],
        }
        for expression, used in expected.items():
            with self.subTest(expression=expression):
                self.assertEqual(rust_notices.choose(expression), used)

    def test_refuses_a_malformed_expression(self) -> None:
        """A licence that cannot be read is an error, not a guess."""
        for expression in ("", "MIT OR", "(MIT", "MIT Apache-2.0", "AND MIT"):
            with self.subTest(expression=expression), self.assertRaises(ValueError):
                rust_notices.choose(expression)


class TextTests(unittest.TestCase):
    """The licence texts copied from a crate."""

    def setUp(self) -> None:
        """Lay out a crate with a choice at the top and a C library inside."""
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)
        for name, text in {
            "LICENSE-APACHE": "Apache License\nVersion 2.0, January 2004",
            "LICENSE-MIT": "MIT License\nCopyright A",
            "NOTICE": "This product includes B",
            "src/license.rs": "// code",
            "tests/LICENSE": "for a fixture",
            "library/LICENSE": "BSD License\nCopyright C  ",
            "library/COPYING": "GNU GENERAL PUBLIC LICENSE\nVersion 2",
        }.items():
            path = self.folder / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")

    def names(self, used: list[str]) -> list[str]:
        """The files copied when the crate is used under the given licences."""
        return [name for name, _ in rust_notices.licence_texts(self.folder, used)]

    def test_copies_what_the_choice_needs(self) -> None:
        """The notice and the C library's licence always; the crate's own text unless it is the Apache License."""
        self.assertEqual(self.names(["Apache-2.0"]), ["NOTICE", "library/LICENSE"])
        self.assertEqual(self.names(["MIT"]), ["LICENSE-MIT", "NOTICE", "library/LICENSE"])

    def test_copies_the_authors_a_text_refers_to(self) -> None:
        """A list of authors comes along with a text that names it, and only then and from beside it."""
        for name in ("AUTHORS", "library/AUTHORS.md"):
            (self.folder / name).write_text("A. Author\nB. Author", encoding="utf-8")
        self.assertEqual(self.names(["MIT"]), ["LICENSE-MIT", "NOTICE", "library/LICENSE"])
        (self.folder / "LICENSE-MIT").write_text("Copyright the authors, as listed in the AUTHORS file.", encoding="utf-8")
        self.assertEqual(self.names(["MIT"]), ["AUTHORS", "LICENSE-MIT", "NOTICE", "library/LICENSE"])
        self.assertEqual(self.names(["Apache-2.0"]), ["NOTICE", "library/LICENSE"], "the text that names it is not used")
        (self.folder / "library/LICENSE").write_text("Copyright C (see the\nAUTHORS file)", encoding="utf-8")
        self.assertEqual(self.names(["Apache-2.0"]), ["NOTICE", "library/AUTHORS.md", "library/LICENSE"])

    def test_reads_the_copyright_line_of_a_readme(self) -> None:
        """The line counts from its sign, without links; talk of copyright does not count."""
        for text, credit in {
            "# A\n\n[MIT](https://example.com/LICENSE) © [A. Author](https://example.com/)\n": "© A. Author",
            "Copyright (c) 2020 B. Author": "Copyright (c) 2020 B. Author",
            "Detects copyright notices.": "",
        }.items():
            with self.subTest(text=text):
                (self.folder / "README.md").write_text(text, encoding="utf-8")
                self.assertEqual(rust_notices.readme_credit(self.folder), credit)

    def test_keeps_what_follows_a_shared_licence(self) -> None:
        """Of the Apache License and the MPL only what a file adds is kept: further licences and a filled-in credit."""
        go = "Parts are under the Go license:\n\nCopyright (c) 2009 The Go Authors. All rights reserved."
        for name in ("Apache-2.0.txt", "MPL-2.0.txt"):
            shared = (rust_notices.LICENCES / name).read_text(encoding="utf-8")
            with self.subTest(licence=name):
                reflowed = "\n\n".join(" ".join(part.split()) for part in shared.split("\n\n"))
                for text, kept in ((shared, None), (reflowed.replace("http:", "https:"), None), (f"{shared}\n\n{go}\n", go)):
                    (self.folder / "LICENSE-APACHE").write_text(text, encoding="utf-8")
                    found = dict(rust_notices.licence_texts(self.folder, ["Apache-2.0"]))
                    self.assertEqual(found.get("LICENSE-APACHE"), kept)
        apache = (rust_notices.LICENCES / "Apache-2.0.txt").read_text(encoding="utf-8")
        filled = apache.replace("Copyright {yyyy} {name of copyright owner}", "Copyright 2019 A. Author")
        self.assertNotEqual(filled, apache)
        (self.folder / "LICENSE-APACHE").write_text(filled, encoding="utf-8")
        self.assertEqual(
            dict(rust_notices.licence_texts(self.folder, ["Apache-2.0"]))["LICENSE-APACHE"], "Copyright 2019 A. Author"
        )

    def test_the_document_has_each_text_once_and_names_what_is_missing(self) -> None:
        """Two crates with one text share it, and a crate without its text is listed."""
        text = [("LICENSE", "MIT License\n```\nCopyright A")]
        listed = [
            rust_notices.Crate("one", "1.0.0", "MIT", ["MIT"], "https://example.com/one", text),
            rust_notices.Crate("three", "3.0.0", "MIT", ["MIT"], "https://example.com/three", [], ["T. Hree <t@example.com>"]),
            rust_notices.Crate("four", "4.0.0", "MIT", ["MIT"], "https://example.com/four", [], ["F. Our"], "© Four Authors"),
            rust_notices.Crate("two", "2.0.0", "MIT", ["MIT"], "https://example.com/two", text),
            rust_notices.Crate("zero", "0.1.0", "MPL-2.0", ["MPL-2.0"], "https://example.com/zero", []),
        ]
        document = rust_notices.render(listed)
        self.assertEqual(document.count("Copyright A"), 1)
        self.assertIn("### one 1.0.0 (`LICENSE`), two 2.0.0 (`LICENSE`)\n\n````text\n", document)
        self.assertIn("- three 3.0.0 (MIT), by T. Hree\n", document)
        self.assertIn("- four 4.0.0 (MIT), © Four Authors\n", document)
        self.assertEqual(document.count(rust_notices.MIT_TEXT), 1)
        self.assertNotIn("- zero", document)
        self.assertNotIn(rust_notices.MIT_TEXT, rust_notices.render(listed[:1]))


if __name__ == "__main__":
    unittest.main()
