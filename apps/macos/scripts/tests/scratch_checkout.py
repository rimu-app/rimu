"""A throwaway copy of the packaging scripts for the tests to run.

Everything a build or a release writes lands in one temporary folder whose
path contains spaces. The compilers, the signing tools, Apple's notary
service and Sparkle's generator are stand-ins found first on PATH (or at the
place release.sh looks), so no test builds, signs with a real identity,
publishes, or reads the Keychain.
"""

from __future__ import annotations

import os
import pathlib
import re
import shutil
import subprocess
import tempfile

MACOS = pathlib.Path(__file__).resolve().parents[2]
ROOT = MACOS.parents[1]
KEY_TOOL = pathlib.Path(__file__).resolve().parent / "throwaway_key.swift"
RELEASES = "https://github.com/rimu-app/rimu/releases/download"

# The version every scratch checkout has, whatever the real one is by now.
VERSION = "0.1.0"

# Stand-ins for the tools package.sh runs. Every call is logged to $STUB_LOG.
# The one for actool fails, as the real one does, when the folder of the
# partial Info.plist does not exist.
STUBS = {
    "swift": """case "$*" in *--show-bin-path*) echo "$STUB_BIN" ;; esac""",
    # Keeps the entitlements an app is signed with where $STUB_ENTITLEMENTS says.
    "codesign": """while [ $# -gt 0 ]; do
    [ "$1" = --entitlements ] && [ -n "$STUB_ENTITLEMENTS" ] && cp "$2" "$STUB_ENTITLEMENTS"
    shift
done
exit 0""",
    "install_name_tool": "exit 0",
    "productbuild": """for last in "$@"; do :; done; echo pkg > "$last\"""",
    # `security cms -D -i profile`: the profile of the tests is the property list itself.
    "security": """[ "$1 $2 $3" = "cms -D -i" ] || exit 64; cat "$4\"""",
    "otool": """if [ "$1" = -D ]; then echo "$2:"; echo /old/librimu_ffi.dylib; fi""",
    "xcrun": """case "$1" in
actool)
    shift
    while [ $# -gt 0 ]; do
        case "$1" in
            --compile) out="$2"; shift ;;
            --output-partial-info-plist) info="$2"; shift ;;
        esac
        shift
    done
    [ -d "$(dirname "$info")" ] || { echo "no folder for $info" >&2; exit 1; }
    echo info > "$info"; echo car > "$out/Assets.car"; echo icns > "$out/Rimu.icns" ;;
notarytool) [ -s "$3" ] || { echo "no archive at $3" >&2; exit 1; } ;;
stapler) ;;
swift) exec /usr/bin/xcrun "$@" ;;
*) exit 64 ;;
esac""",
}

# Stand-in for Sparkle's generate_appcast: adds one item for the archive in
# the folder to the feed there, signed with the throwaway key. $STUB_FEED
# makes it misbehave in one way.
GENERATOR = '''#!/usr/bin/env python3
import glob, os, pathlib, subprocess, sys
arguments = sys.argv[1:]
def option(name):
    return arguments[arguments.index(name) + 1]
fault = os.environ.get("STUB_FEED", "")
folder = pathlib.Path(arguments[-1])
feed = pathlib.Path(option("-o"))
archive = pathlib.Path(glob.glob(glob.escape(str(folder)) + "/*.zip")[0])
_, version, build = archive.stem.split("-")
seed = pathlib.Path(option("--ed-key-file")).read_text().strip()
signature = subprocess.run(["/usr/bin/xcrun", "swift", os.environ["STUB_KEY_TOOL"], "sign", seed, str(archive)],
                           capture_output=True, text=True, check=True).stdout.strip()
length = archive.stat().st_size + (1 if fault == "length" else 0)
if fault == "version":
    version = "9.9"
if fault == "signature":
    signature = "A" * 86 + "=="
item = f"""<item><sparkle:version>{build}</sparkle:version>
<sparkle:shortVersionString>{version}</sparkle:shortVersionString>
<enclosure url="{option("--download-url-prefix")}{archive.name}" length="{length}" sparkle:edSignature="{signature}"/></item>"""
if feed.exists() and fault != "drop-old":
    text = feed.read_text()
else:
    text = ('<?xml version="1.0"?><rss version="2.0" '
            'xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel></channel></rss>')
feed.write_text(text if fault == "missing" else text.replace("<channel>", "<channel>" + item))
'''


def write_tool(path: pathlib.Path, text: str) -> None:
    """Write an executable script. Inputs: its path (folders are made) and its text. Returns nothing."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    path.chmod(0o755)


def make_key() -> tuple[str, str]:
    """Make a throwaway EdDSA key. Returns its seed and its public key, both in base64."""
    made = subprocess.run(["xcrun", "swift", str(KEY_TOOL), "make"], capture_output=True, text=True, check=True)
    seed, public = made.stdout.split()
    return seed, public


class ScratchCheckout:
    """A copy of the packaging scripts in a Git repository, with stand-in tools."""

    def __init__(self) -> None:
        """Lay the checkout out with one commit and no build folder; the website folder is absent too."""
        self._folder = tempfile.TemporaryDirectory(prefix="rimu scripts ")
        self.base = pathlib.Path(self._folder.name).resolve()
        self.root = self.base / "a checkout" / "rimu"
        self.macos = self.root / "apps" / "macos"
        self.website = self.root.parent / "website" / "public"
        self.temporary = self.base / "tmp"
        self.temporary.mkdir()
        self.log = self.base / "calls.log"
        self.log.touch()
        for name in ("package.sh", "release.sh"):
            write_tool(self.macos / name, (MACOS / name).read_text(encoding="utf-8"))
        write_tool(self.macos / "build-core.sh", "#!/bin/sh\n")
        shutil.copytree(MACOS / "scripts", self.macos / "scripts", ignore=shutil.ignore_patterns("tests", "__pycache__"))
        (self.macos / "Packaging").mkdir()
        for name in ("Info.plist", "Rimu.entitlements", "RimuAppStore.entitlements", "container-migration.plist"):
            shutil.copy(MACOS / "Packaging" / name, self.macos / "Packaging" / name)
        for name in ("Cargo.toml", "LICENSE", "THIRD_PARTY_NOTICES.md"):
            shutil.copy(ROOT / name, self.root / name)
        manifest = self.root / "Cargo.toml"
        text, found = re.subn(r'(?m)^version = ".*"', f'version = "{VERSION}"', manifest.read_text(encoding="utf-8"), count=1)
        if found != 1:
            raise ValueError("Cargo.toml names no version")
        manifest.write_text(text, encoding="utf-8")
        shutil.copytree(ROOT / "LICENSES", self.root / "LICENSES")
        (self.root / ".gitignore").write_text("/target\n/apps/macos/build\n/apps/macos/.build\n", encoding="utf-8")
        self._make_built_files()
        for name, body in STUBS.items():
            write_tool(self.base / "stubs" / name, f'#!/bin/sh\necho "{name} $*" >> "$STUB_LOG"\n{body}\n')
        write_tool(self.macos / ".build/artifacts/sparkle/Sparkle/bin/generate_appcast", GENERATOR)
        self.git("init", "--quiet", "--initial-branch=main")
        self.git("add", "--all")
        self.commit()

    def _make_built_files(self) -> None:
        """Put small files where the Rust and Swift builds would leave their products. Returns nothing."""
        self.products = self.base / "swift products"
        framework = self.products / "Sparkle.framework" / "Versions" / "B"
        (framework / "Updater.app").mkdir(parents=True)
        for path in (
            self.products / "Rimu",
            framework / "Autoupdate",
            self.root / "target" / "release" / "librimu_ffi.dylib",
        ):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(path.name, encoding="utf-8")

    def cleanup(self) -> None:
        """Delete the whole folder. Returns nothing."""
        self._folder.cleanup()

    def environment(self, **extra: str) -> dict[str, str]:
        """The variables the scripts run with.

        Input: variables to add. Returns the stand-ins first on PATH, the
        temporary folder of this checkout, and nothing of the caller's own
        RIMU_ or Git settings.
        """
        return {
            "PATH": f"{self.base / 'stubs'}:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": os.environ["HOME"],
            "TMPDIR": str(self.temporary),
            "STUB_LOG": str(self.log),
            "STUB_BIN": str(self.products),
            "STUB_KEY_TOOL": str(KEY_TOOL),
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_SYSTEM": "/dev/null",
            "GIT_AUTHOR_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.com",
            "GIT_COMMITTER_NAME": "Test",
            "GIT_COMMITTER_EMAIL": "test@example.com",
            **extra,
        }

    def git(self, *arguments: str) -> str:
        """Run git in the checkout. Input: its arguments. Returns its output; raises when it fails."""
        command = ["git", "-C", str(self.root), *arguments]
        return subprocess.run(command, env=self.environment(), capture_output=True, text=True, check=True).stdout

    def commit(self) -> None:
        """Add one commit, so that the build number grows by one. Returns nothing."""
        self.git("commit", "--quiet", "--allow-empty", "--message", "A commit")

    def run(self, script: str, *arguments: str, **extra: str) -> subprocess.CompletedProcess[str]:
        """Run a script of apps/macos.

        Inputs: its path from apps/macos, its arguments, and variables to
        add. Returns the finished process with its output.
        """
        command = [str(self.macos / script), *arguments]
        return subprocess.run(command, env=self.environment(**extra), capture_output=True, text=True, check=False)
