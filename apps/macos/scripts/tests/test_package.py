"""package.sh with stand-in tools: which folders it needs and what it leaves behind."""

from __future__ import annotations

import pathlib
import unittest

from scratch_checkout import ScratchCheckout


class PackageTests(unittest.TestCase):
    """Packaging from a checkout that has never been built."""

    def setUp(self) -> None:
        """Make a fresh checkout for each test."""
        self.checkout = ScratchCheckout()
        self.addCleanup(self.checkout.cleanup)

    def assert_packaged(self, folder: pathlib.Path) -> None:
        """Fail unless folder holds an app with its icon, core and notices, and no temporary file is left."""
        contents = folder / "Rimu.app" / "Contents"
        for name in ("MacOS/Rimu", "Frameworks/librimu_ffi.dylib", "Resources/Assets.car", "Resources/Rimu.icns",
                     "Resources/THIRD_PARTY_NOTICES.md", "Resources/LICENSES/rust-crates.md", "Info.plist"):
            self.assertTrue((contents / name).is_file(), name)
        self.assertEqual(list(self.checkout.temporary.iterdir()), [])

    def test_packages_into_the_default_folder(self) -> None:
        """The build folder is made when it is missing and holds the app alone."""
        result = self.checkout.run("package.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_packaged(self.checkout.macos / "build")
        self.assertEqual([path.name for path in (self.checkout.macos / "build").iterdir()], ["Rimu.app"])

    def test_packages_into_another_folder_without_a_build_folder(self) -> None:
        """RIMU_PACKAGE_DIR, here with spaces and missing parents, is the only folder written to."""
        folder = self.checkout.base / "some other" / "place for it"
        result = self.checkout.run("package.sh", RIMU_PACKAGE_DIR=str(folder))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_packaged(folder)
        self.assertFalse((self.checkout.macos / "build").exists())

    def test_notarizes_without_a_build_folder(self) -> None:
        """The archive for the notary service goes to a temporary folder too (the service is a stand-in)."""
        folder = self.checkout.base / "elsewhere"
        result = self.checkout.run(
            "package.sh", RIMU_PACKAGE_DIR=str(folder), RIMU_SIGN_IDENTITY="Nobody", RIMU_NOTARY_PROFILE="none"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("xcrun notarytool submit", self.checkout.log.read_text(encoding="utf-8"))
        self.assert_packaged(folder)
        self.assertFalse((self.checkout.macos / "build").exists())


if __name__ == "__main__":
    unittest.main()
