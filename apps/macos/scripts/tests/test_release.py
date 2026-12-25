"""release.sh with stand-in tools: where a trial and a release write."""

from __future__ import annotations

import subprocess
import unittest

from scratch_checkout import ScratchCheckout, make_key

EMPTY_FEED = (
    '<?xml version="1.0"?><rss version="2.0" '
    'xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel></channel></rss>'
)


class ReleaseTestCase(unittest.TestCase):
    """A checkout beside a website checkout, and a throwaway key."""

    @classmethod
    def setUpClass(cls) -> None:
        """Make the key once: starting the Swift interpreter takes a moment."""
        cls.seed, cls.public_key = make_key()

    def setUp(self) -> None:
        """Make a fresh checkout with an empty feed and an archive of an earlier release."""
        self.checkout = ScratchCheckout()
        self.addCleanup(self.checkout.cleanup)
        self.checkout.website.mkdir(parents=True)
        self.feed = self.checkout.website / "appcast.xml"
        self.feed.write_text(EMPTY_FEED, encoding="utf-8")
        self.updates = self.checkout.macos / "build" / "updates"
        self.updates.mkdir(parents=True)
        self.sentinel = self.updates / "Rimu-0.0-0.zip"
        self.sentinel.write_text("an earlier archive", encoding="utf-8")
        self.key_file = self.checkout.base / "throwaway.key"
        self.key_file.write_text(self.seed, encoding="utf-8")

    def release(self, **extra: str) -> subprocess.CompletedProcess[str]:
        """Run a release with stand-in signing. Input: variables to add. Returns the finished process."""
        variables = {
            "RIMU_SIGN_IDENTITY": "Nobody",
            "RIMU_NOTARY_PROFILE": "none",
            "RIMU_SPARKLE_PUBLIC_KEY": self.public_key,
            "RIMU_SPARKLE_KEY_FILE": str(self.key_file),
            **extra,
        }
        return self.checkout.run("release.sh", **variables)

    def updates_names(self) -> list[str]:
        """The names in build/updates, sorted."""
        return sorted(path.name for path in self.updates.iterdir())


class ReleaseFolderTests(ReleaseTestCase):
    """What a run may write to."""

    def test_a_trial_leaves_the_feed_and_staged_archives_alone(self) -> None:
        """A trial writes to a folder of its own, also when RIMU_RELEASE_SITE names the real feed."""
        for site in ({}, {"RIMU_RELEASE_SITE": str(self.checkout.website)}):
            with self.subTest(site=site):
                result = self.release(RIMU_RELEASE_UNSIGNED="1", **site)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.feed.read_text(encoding="utf-8"), EMPTY_FEED)
                self.assertEqual(self.updates_names(), ["Rimu-0.0-0.zip"])
                self.assertFalse((self.checkout.macos / "build" / "Rimu.app").exists())
        trials = list(self.checkout.temporary.glob("rimu-release-trial.*"))
        self.assertEqual(len(trials), 2)
        for trial in trials:
            self.assertEqual(sorted(path.name for path in trial.iterdir()), ["Rimu.app", "appcast.xml", "updates"])
            self.assertEqual([path.name for path in (trial / "updates").iterdir()], ["Rimu-0.1.0-1.zip"])

    def test_a_trial_never_signs_with_the_real_identity(self) -> None:
        """A certificate and notary profile set in the shell are not used by a trial."""
        result = self.release(RIMU_RELEASE_UNSIGNED="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.checkout.log.read_text(encoding="utf-8")
        self.assertNotIn("Nobody", calls)
        self.assertNotIn("notarytool", calls)

    def test_a_trial_needs_a_throwaway_key(self) -> None:
        """Without a key file Sparkle would read the real key from the Keychain, so the trial stops."""
        result = self.release(RIMU_RELEASE_UNSIGNED="1", RIMU_SPARKLE_KEY_FILE="")
        self.assertEqual(result.returncode, 1)
        self.assertIn("throwaway key", result.stderr)

    def test_a_release_adds_its_archive_to_the_earlier_ones(self) -> None:
        """A release keeps archives staged before it and leaves no staging folder."""
        result = self.release()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.updates_names(), ["Rimu-0.0-0.zip", "Rimu-0.1.0-1.zip"])
        self.assertEqual(self.sentinel.read_text(encoding="utf-8"), "an earlier archive")
        self.assertIn("Rimu-0.1.0-1.zip", self.feed.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
