#!/bin/sh
# Prepare a release of Rimu for its updater (Sparkle): a signed and notarized
# Rimu.app, the zip archive users download, and the update feed.
#
#   RIMU_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" RIMU_NOTARY_PROFILE=profile ./release.sh
#
# Writes
#   build/updates/Rimu-<version>-<build>.zip   the archive, to upload as an asset of the release
#                                              v<version>-<build> of github.com/rimu-app/rimu
#   ../../site/public/appcast.xml              the feed, published with the site at
#                                              https://rimu.email/appcast.xml
# It uploads nothing and publishes nothing: see "Releasing" in README.md.
#
# The archive is signed with the private EdDSA key that Sparkle's
# generate_keys put in the login Keychain; RIMU_SPARKLE_KEY_FILE names a file
# to read it from instead. The matching public key must be in the build
# (Packaging/sparkle-public-key.txt or RIMU_SPARKLE_PUBLIC_KEY, see package.sh).
#
#   RIMU_RELEASE_NOTES=notes.md ...   release notes (Markdown, HTML or text) shown in the update window
#   RIMU_RELEASE_UNSIGNED=1 ...       try the script with an ad-hoc signed build. Such a
#                                     build must not be published: other Macs refuse it.
#   RIMU_RELEASE_SITE=dir ...         write appcast.xml to dir instead of the site (for trying)
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$here"

releases_url="https://github.com/rimu-app/rimu/releases/download"
site_dir="${RIMU_RELEASE_SITE:-$root/site/public}"
tools="$here/.build/artifacts/sparkle/Sparkle/bin"

if [ "${RIMU_RELEASE_UNSIGNED:-}" != "1" ]; then
    if [ -z "${RIMU_SIGN_IDENTITY:-}" ] || [ -z "${RIMU_NOTARY_PROFILE:-}" ]; then
        echo "A release needs RIMU_SIGN_IDENTITY (a Developer ID Application certificate) and RIMU_NOTARY_PROFILE." >&2
        exit 1
    fi
fi
if [ -z "${RIMU_SPARKLE_PUBLIC_KEY:-}" ] && [ ! -s "$here/Packaging/sparkle-public-key.txt" ]; then
    echo "A release needs the Sparkle public key: Packaging/sparkle-public-key.txt or RIMU_SPARKLE_PUBLIC_KEY." >&2
    exit 1
fi

./package.sh

if [ ! -x "$tools/generate_appcast" ]; then
    echo "Sparkle's tools are not at $tools (swift build fetches them)." >&2
    exit 1
fi

app="${RIMU_PACKAGE_DIR:-$here/build}/Rimu.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
build_number="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")"
name="Rimu-$version-$build_number"
tag="v$version-$build_number"

# generate_appcast works on a folder: the new archive, its notes, and the
# feed so far, whose entries it keeps.
updates="$here/build/updates"
rm -rf "$updates"
mkdir -p "$updates"
if [ -f "$site_dir/appcast.xml" ]; then
    cp "$site_dir/appcast.xml" "$updates/appcast.xml"
fi
ditto -c -k --sequesterRsrc --keepParent "$app" "$updates/$name.zip"
if [ -n "${RIMU_RELEASE_NOTES:-}" ]; then
    cp "$RIMU_RELEASE_NOTES" "$updates/$name.${RIMU_RELEASE_NOTES##*.}"
fi

set -- --download-url-prefix "$releases_url/$tag/" --link "https://rimu.email/" \
    --embed-release-notes --maximum-deltas 0 --maximum-versions 0 -o "$updates/appcast.xml"
if [ -n "${RIMU_SPARKLE_KEY_FILE:-}" ]; then
    set -- --ed-key-file "$RIMU_SPARKLE_KEY_FILE" "$@"
fi
"$tools/generate_appcast" "$@" "$updates"

if ! grep -q "$releases_url/$tag/$name.zip" "$updates/appcast.xml"; then
    echo "The feed does not name $name.zip: is build $build_number newer than the feed's latest?" >&2
    exit 1
fi
mkdir -p "$site_dir"
cp "$updates/appcast.xml" "$site_dir/appcast.xml"

echo "Archive: $updates/$name.zip"
echo "Feed:    $site_dir/appcast.xml"
echo "Next: create the release $tag (a tag on this commit) in rimu-app/rimu with the archive as its asset, then publish the site."
