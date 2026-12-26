"""package.sh with stand-in tools: which folders it needs and what it leaves behind."""

from __future__ import annotations

import pathlib
import plistlib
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

    def info(self, folder: pathlib.Path) -> dict[str, object]:
        """Read the Info.plist of the app in a folder. Input: the folder. Returns its keys and values."""
        return plistlib.loads((folder / "Rimu.app" / "Contents" / "Info.plist").read_bytes())

    def test_the_download_has_sparkle_and_its_own_identity(self) -> None:
        """Without RIMU_APP_STORE the app carries Sparkle, its settings, and Rimu's identity."""
        result = self.checkout.run("package.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        folder = self.checkout.macos / "build"
        self.assertTrue((folder / "Rimu.app/Contents/Frameworks/Sparkle.framework").is_dir())
        self.assertEqual(self.info(folder)["CFBundleIdentifier"], "app.rimu.mail")
        self.assertIn("SUFeedURL", self.info(folder))
        calls = self.checkout.log.read_text(encoding="utf-8")
        self.assertIn("--entitlements Packaging/Rimu.entitlements", calls)
        self.assertNotIn("productbuild", calls)

    def test_an_app_store_trial_is_sandboxed_and_kept_apart(self) -> None:
        """An ad-hoc App Store build has no Sparkle, runs in the sandbox, and is not mistaken for Rimu."""
        result = self.checkout.run("package.sh", RIMU_APP_STORE="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        folder = self.checkout.macos / "build" / "app-store"
        self.assert_packaged(folder)
        self.assertFalse((folder / "Rimu.app/Contents/Frameworks/Sparkle.framework").exists())
        info = self.info(folder)
        self.assertEqual(info["CFBundleIdentifier"], "app.rimu.mail.trial")
        self.assertEqual([key for key in info if key.startswith("SU")], [])
        calls = self.checkout.log.read_text(encoding="utf-8")
        self.assertIn("--entitlements Packaging/RimuAppStore.entitlements", calls)
        self.assertNotIn("Sparkle", calls)
        self.assertFalse((folder / "Rimu.pkg").exists())
        self.assertFalse((folder / "Rimu.app/Contents/Resources/container-migration.plist").exists())

    def test_a_signed_app_store_build_makes_a_package_to_upload(self) -> None:
        """With both certificates and a profile, the app has Rimu's identity and the profile, and a .pkg is made."""
        profile = self.checkout.base / "store.provisionprofile"
        identifiers = {
            "com.apple.application-identifier": "TEAM.app.rimu.mail", "com.apple.developer.team-identifier": "TEAM"}
        profile.write_bytes(plistlib.dumps({"Entitlements": identifiers}))
        result = self.checkout.run(
            "package.sh", RIMU_APP_STORE="1", RIMU_SIGN_IDENTITY="Nobody", RIMU_INSTALLER_IDENTITY="Nobody Installer",
            RIMU_PROVISIONING_PROFILE=str(profile), STUB_ENTITLEMENTS=str(self.checkout.base / "used.entitlements"))
        self.assertEqual(result.returncode, 0, result.stderr)
        folder = self.checkout.macos / "build" / "app-store"
        self.assert_packaged(folder)
        self.assertTrue((folder / "Rimu.pkg").is_file())
        self.assertTrue((folder / "Rimu.app/Contents/embedded.provisionprofile").is_file())
        self.assertEqual(self.info(folder)["CFBundleIdentifier"], "app.rimu.mail")
        moved = plistlib.loads((folder / "Rimu.app/Contents/Resources/container-migration.plist").read_bytes())
        self.assertEqual(moved, {"Move": ["${ApplicationSupport}/Rimu"]})
        used = plistlib.loads((self.checkout.base / "used.entitlements").read_bytes())
        self.assertLessEqual(identifiers.items(), used.items())
        self.assertTrue(used["com.apple.security.app-sandbox"])
        self.assertIn("--sign Nobody Installer", self.checkout.log.read_text(encoding="utf-8"))

    def test_a_developer_id_app_shares_its_keychain_items_with_the_app_store(self) -> None:
        """The app's requirement names the App Store and the certificate's team; other certificates keep the default."""
        result = self.checkout.run("package.sh", RIMU_SIGN_IDENTITY="Developer ID Application: No (Body) (TEAM123456)")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.checkout.log.read_text(encoding="utf-8")
        self.assertEqual(calls.count("-r=designated => identifier \"app.rimu.mail\""), 1)
        self.assertIn("field.1.2.840.113635.100.6.1.9]", calls)
        self.assertIn('certificate leaf[subject.OU] = "TEAM123456")', calls)
        self.assertFalse((self.checkout.macos / "build/Rimu.app/Contents/Resources/container-migration.plist").exists())
        self.checkout.log.write_text("", encoding="utf-8")
        self.assertEqual(self.checkout.run("package.sh").returncode, 0)
        self.assertNotIn("-r=", self.checkout.log.read_text(encoding="utf-8"))

    def test_refuses_an_app_store_build_that_could_not_be_uploaded(self) -> None:
        """A missing certificate or profile, a notary profile, and a misspelt switch stop before any build."""
        for name, extra in {
            "RIMU_INSTALLER_IDENTITY": {"RIMU_APP_STORE": "1", "RIMU_SIGN_IDENTITY": "Nobody"},
            "RIMU_PROVISIONING_PROFILE": {
                "RIMU_APP_STORE": "1", "RIMU_SIGN_IDENTITY": "Nobody", "RIMU_INSTALLER_IDENTITY": "Nobody"},
            "RIMU_NOTARY_PROFILE": {"RIMU_APP_STORE": "1", "RIMU_NOTARY_PROFILE": "none"},
            "RIMU_APP_STORE": {"RIMU_APP_STORE": "yes"},
        }.items():
            with self.subTest(name):
                result = self.checkout.run("package.sh", **extra)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(name, result.stderr)
        self.assertNotIn("swift build", self.checkout.log.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
