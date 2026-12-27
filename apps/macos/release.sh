#!/bin/sh
# Prepare a release of Rimu for its updater (Sparkle): a signed and notarized
# Rimu.app, the zip archive users download, and the update feed.
#
#   RIMU_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" RIMU_NOTARY_PROFILE=profile ./release.sh
#
# Writes
#   build/updates/Rimu-<version>-<build>.zip   the archive, to upload as an asset of the release
#                                              v<version>-<build> of github.com/rimu-app/rimu
#   ../../../website/public/appcast.xml        the feed, in a checkout of the website's
#                                              repository (github.com/rimu-app/website) next
#                                              to this one; the site publishes it at
#                                              https://rimu.email/appcast.xml
# It uploads nothing and publishes nothing: see "Releasing" in
# docs/macos-development.md. It stops when the feed already has this build
# number or a larger one, and replaces the feed only after comparing the new
# entry with the archive (scripts/release_feed.py).
#
# The archive is signed with the private EdDSA key that Sparkle's
# generate_keys put in the login Keychain; RIMU_SPARKLE_KEY_FILE names a file
# to read it from instead. The matching public key must be in the build
# (Packaging/sparkle-public-key.txt or RIMU_SPARKLE_PUBLIC_KEY, see package.sh).
#
#   RIMU_RELEASE_NOTES=notes.md ...   release notes (Markdown, HTML or text) shown in the update window
#   RIMU_RELEASE_SITE=dir ...         the folder of appcast.xml: the public folder of a website
#                                     checkout that is somewhere else
#   RIMU_RELEASE_UNSIGNED=1 ...       try the script with an ad-hoc signed build and a throwaway
#                                     key, which RIMU_SPARKLE_PUBLIC_KEY and RIMU_SPARKLE_KEY_FILE
#                                     must name. Everything a trial writes, the app included unless
#                                     RIMU_PACKAGE_DIR names a folder for it, goes to a new
#                                     temporary folder: the feed in RIMU_RELEASE_SITE is only read,
#                                     and build/updates is not touched. A trial build must not be
#                                     published: other Macs refuse it.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$here"

releases_url="https://github.com/rimu-app/rimu/releases/download"
site_dir="${RIMU_RELEASE_SITE:-$root/../website/public}"
tools="$here/.build/artifacts/sparkle/Sparkle/bin"

if [ "${RIMU_RELEASE_UNSIGNED:-}" = "1" ]; then
    if [ -z "${RIMU_SPARKLE_PUBLIC_KEY:-}" ] || [ -z "${RIMU_SPARKLE_KEY_FILE:-}" ]; then
        echo "A trial needs a throwaway key: RIMU_SPARKLE_PUBLIC_KEY and RIMU_SPARKLE_KEY_FILE." >&2
        exit 1
    fi
    # Never the real certificate, also when the shell has it set.
    unset RIMU_SIGN_IDENTITY RIMU_NOTARY_PROFILE
    output="$(mktemp -d "${TMPDIR:-/tmp}/rimu-release-trial.XXXXXX")"
    RIMU_PACKAGE_DIR="${RIMU_PACKAGE_DIR:-$output}"
    export RIMU_PACKAGE_DIR
    updates="$output/updates"
    build_number="$(scripts/build_number.sh)"
    new_feed="$output/appcast.xml"
    replaces=none.xml
else
    # The feed so far is in the website's repository; without it a release would
    # start a new feed. A folder named by RIMU_RELEASE_SITE is made if missing.
    if [ -z "${RIMU_RELEASE_SITE:-}" ] && [ ! -d "$site_dir" ]; then
        echo "A release needs the website's repository (rimu-app/website) checked out at $root/../website, or RIMU_RELEASE_SITE naming its public folder." >&2
        exit 1
    fi
    if [ -z "${RIMU_SIGN_IDENTITY:-}" ] || [ -z "${RIMU_NOTARY_PROFILE:-}" ]; then
        echo "A release needs RIMU_SIGN_IDENTITY (a Developer ID Application certificate) and RIMU_NOTARY_PROFILE." >&2
        exit 1
    fi
    if [ -z "${RIMU_SPARKLE_PUBLIC_KEY:-}" ] && [ ! -s "$here/Packaging/sparkle-public-key.txt" ]; then
        echo "A release needs the Sparkle public key: Packaging/sparkle-public-key.txt or RIMU_SPARKLE_PUBLIC_KEY." >&2
        exit 1
    fi
    updates="$here/build/updates"
    build_number="$(scripts/build_number.sh --signed)"
    new_feed="$site_dir/appcast.xml"
    replaces=previous.xml
fi

# Sparkle offers only a build with a larger number than the installed one.
# Say so now, before the long build; the check is made again on the result.
scripts/release_feed.py check-build --feed "$site_dir/appcast.xml" --build "$build_number"

./package.sh

if [ ! -x "$tools/generate_appcast" ]; then
    echo "Sparkle's tools are not at $tools (swift build fetches them)." >&2
    exit 1
fi

app="${RIMU_PACKAGE_DIR:-$here/build}/Rimu.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
build_number="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")"
public_key="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$app/Contents/Info.plist")"
name="Rimu-$version-$build_number"
tag="v$version-$build_number"

# generate_appcast works on a folder ($new): the new archive, its notes, and
# the feed so far, whose entries it keeps. That folder is made for each run,
# inside $updates so that the checked archive only has to be renamed; archives
# of earlier runs in $updates stay.
mkdir -p "$updates"
staging="$(mktemp -d "$updates/.staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
new="$staging/new"
mkdir "$new"
if [ -f "$site_dir/appcast.xml" ]; then
    cp "$site_dir/appcast.xml" "$staging/previous.xml"
    cp "$staging/previous.xml" "$new/appcast.xml"
fi
ditto -c -k --sequesterRsrc --keepParent "$app" "$new/$name.zip"
if [ -n "${RIMU_RELEASE_NOTES:-}" ]; then
    cp "$RIMU_RELEASE_NOTES" "$new/$name.${RIMU_RELEASE_NOTES##*.}"
fi

set -- --download-url-prefix "$releases_url/$tag/" --link "https://rimu.email/" \
    --embed-release-notes --maximum-deltas 0 --maximum-versions 0 -o "$new/appcast.xml"
if [ -n "${RIMU_SPARKLE_KEY_FILE:-}" ]; then
    set -- --ed-key-file "$RIMU_SPARKLE_KEY_FILE" "$@"
fi
"$tools/generate_appcast" "$@" "$new"

# The new entry must describe this archive and carry a signature the app's
# own public key accepts, and the older entries must still be there.
scripts/release_feed.py verify --feed "$new/appcast.xml" --previous "$staging/previous.xml" \
    --archive "$new/$name.zip" --app-version "$version" --build "$build_number" \
    --url "$releases_url/$tag/$name.zip" --public-key "$public_key"
# Refused, with neither file moved, when another release replaced the feed since
# it was copied above. A trial's feed is new: nothing is there yet
# ($staging/none.xml does not exist).
scripts/release_feed.py publish --feed "$new/appcast.xml" --previous "$staging/$replaces" --destination "$new_feed" \
    --archive "$new/$name.zip" --updates "$updates"

echo "Archive: $updates/$name.zip"
echo "Feed:    $new_feed"
if [ "${RIMU_RELEASE_UNSIGNED:-}" = "1" ]; then
    echo "This was a trial: publish neither. Delete $output when done."
else
    echo "Next: create the release $tag (a tag on this commit) in rimu-app/rimu with the archive as its asset, then commit and push the feed in the website's repository."
fi
