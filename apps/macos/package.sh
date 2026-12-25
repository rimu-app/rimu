#!/bin/sh
# Build Rimu.app: release build, bundle layout, embedded Rust core, icon,
# code signature, and optionally notarization.
#
#   ./package.sh                      ad-hoc signed app in ./build/Rimu.app (runs on this Mac)
#   RIMU_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./package.sh
#                                     signed with the hardened runtime, ready to notarize
#   RIMU_NOTARY_PROFILE=profile ...  also notarize and staple; the profile is one stored
#                                     with `xcrun notarytool store-credentials profile`
#   RIMU_PACKAGE_DIR=dir ...         put Rimu.app in dir instead of ./build
#   RIMU_SPARKLE_PUBLIC_KEY=key ...  the public key updates are checked with (see below)
#
# Requires Xcode (its actool compiles the icon) and the Rust toolchain.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$here"

identity="${RIMU_SIGN_IDENTITY:--}"
version="$(sed -n 's/^version = "\(.*\)"/\1/p' "$root/Cargo.toml" | head -1)"
# A build for other Macs needs a real build number; an ad-hoc one may lack the history for it.
if [ "$identity" = "-" ]; then
    build_number="$(scripts/build_number.sh)"
else
    build_number="$(scripts/build_number.sh --signed)"
fi

# Sign in with Google needs an OAuth client. For a build that should carry
# one, put the JSON from Google's console at
# Packaging/google-oauth-client.local.json (git-ignored); its id and secret
# are compiled into the core. Without the file the build still works and
# looks for google-oauth-client.json in the data directory at run time.
oauth_file="$here/Packaging/google-oauth-client.local.json"
if [ -f "$oauth_file" ]; then
    RIMU_GOOGLE_CLIENT_ID="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["installed"]["client_id"])' "$oauth_file")"
    RIMU_GOOGLE_CLIENT_SECRET="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["installed"]["client_secret"])' "$oauth_file")"
    export RIMU_GOOGLE_CLIENT_ID RIMU_GOOGLE_CLIENT_SECRET
    # The values are read with option_env!, which cargo does not track: rebuild the crate that holds them.
    touch "$root/crates/rimu-sync/src/oauth.rs"
fi

# Sign in with Microsoft needs the client id of an app registration (a
# public client: there is no secret). For a build that should carry one, put
# {"client_id": "…"} at Packaging/microsoft-oauth-client.local.json
# (git-ignored); the id is compiled into the core. Without the file the build
# still works and looks for microsoft-oauth-client.json in the data directory
# at run time.
microsoft_oauth_file="$here/Packaging/microsoft-oauth-client.local.json"
if [ -f "$microsoft_oauth_file" ]; then
    RIMU_MICROSOFT_CLIENT_ID="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["client_id"])' "$microsoft_oauth_file")"
    export RIMU_MICROSOFT_CLIENT_ID
    # Read with option_env! too: rebuild the crate that holds it.
    touch "$root/crates/rimu-sync/src/oauth.rs"
fi

# Updates (Sparkle) are checked against an EdDSA public key in Info.plist.
# It comes from RIMU_SPARKLE_PUBLIC_KEY, else from the first line of
# Packaging/sparkle-public-key.txt (a public key: it may be committed).
# Without one the build works and never looks for updates.
sparkle_key="${RIMU_SPARKLE_PUBLIC_KEY:-}"
sparkle_key_file="$here/Packaging/sparkle-public-key.txt"
if [ -z "$sparkle_key" ] && [ -f "$sparkle_key_file" ]; then
    sparkle_key="$(head -1 "$sparkle_key_file" | tr -d '[:space:]')"
fi
case "$sparkle_key" in
    *[!A-Za-z0-9+/=]*)
        echo "The Sparkle public key is not base64: $sparkle_key" >&2
        exit 1
        ;;
esac

./build-core.sh
swift build -c release --product Rimu
swift build -c release --product rimu-legacy-spotlight
bin_dir="$(swift build -c release --show-bin-path)"

# Files needed only while packaging. A folder of its own for each run: no path
# below may count on ./build being there, and two runs never share a file.
work="$(mktemp -d "${TMPDIR:-/tmp}/rimu-package.XXXXXX")"
trap 'rm -rf "$work"' EXIT

app="${RIMU_PACKAGE_DIR:-$here/build}/Rimu.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources" "$app/Contents/Helpers"

cp "$bin_dir/Rimu" "$app/Contents/MacOS/Rimu"
cp "$root/target/release/librimu_ffi.dylib" "$app/Contents/Frameworks/librimu_ffi.dylib"
# Sparkle, which updates the app. Its symlinks are kept as they are (cp -R).
# The two XPC services are only for sandboxed apps, which Rimu is not.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
cp -R "$bin_dir/Sparkle.framework" "$sparkle"
rm -rf "$sparkle/Versions/B/XPCServices" "$sparkle/XPCServices"
# Removes the Spotlight entries the app made while it was called Kitte and Shide.
# Spotlight lets only the identity that indexed them delete them, and that
# identity is the code-signing identifier, so one copy of the tool per former
# name is signed with that name's identifier below (app.kitte.mail, app.shide.mail).
legacy_names="kitte shide"
for legacy_name in $legacy_names; do
    cp "$bin_dir/rimu-legacy-spotlight" "$app/Contents/Helpers/rimu-legacy-spotlight-$legacy_name"
done
# SwiftPM resource bundles, if any target has resources.
for bundle in "$bin_dir"/*.bundle; do
    [ -e "$bundle" ] && cp -R "$bundle" "$app/Contents/Resources/"
done
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build_number/" -e "s|__SPARKLE_PUBLIC_KEY__|$sparkle_key|" \
    Packaging/Info.plist > "$app/Contents/Info.plist"

# Point the executable at the embedded core instead of the build directory.
old_name="$(otool -D "$app/Contents/Frameworks/librimu_ffi.dylib" | tail -1)"
install_name_tool -id "@rpath/librimu_ffi.dylib" "$app/Contents/Frameworks/librimu_ffi.dylib"
install_name_tool -change "$old_name" "@rpath/librimu_ffi.dylib" "$app/Contents/MacOS/Rimu"
# Drop the development rpaths and add the bundle's Frameworks directory.
otool -l "$app/Contents/MacOS/Rimu" | awk '/LC_RPATH/ {getline; getline; print $2}' | while read -r rpath; do
    case "$rpath" in
        /usr/lib/swift | @loader_path*) ;;
        *) install_name_tool -delete_rpath "$rpath" "$app/Contents/MacOS/Rimu" ;;
    esac
done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$app/Contents/MacOS/Rimu"

# Icon: Packaging/Rimu.icon is an Icon Composer document (the layered icon of
# macOS 26 and later, with its dark, clear and tinted looks). actool compiles
# it into Assets.car, plus Rimu.icns for older systems; Info.plist names both
# (CFBundleIconName, CFBundleIconFile). actool comes with Xcode, not with the
# command line tools alone.
xcrun actool Packaging/Rimu.icon --compile "$app/Contents/Resources" --app-icon Rimu \
    --platform macosx --target-device mac --minimum-deployment-target 14.0 \
    --output-partial-info-plist "$work/icon-info.plist" --errors --warnings > /dev/null
for icon_file in Assets.car Rimu.icns; do
    if [ ! -s "$app/Contents/Resources/$icon_file" ]; then
        echo "actool did not produce $icon_file from Packaging/Rimu.icon." >&2
        exit 1
    fi
done

# Licence texts and third-party notices travel with the app.
cp "$root/LICENSE" "$root/THIRD_PARTY_NOTICES.md" "$app/Contents/Resources/"
cp -R "$root/LICENSES" "$app/Contents/Resources/LICENSES"

# Sign inside out. An ad-hoc signature ("-") runs on this Mac only.
# Sparkle's helpers are signed one by one, as its documentation says, never with --deep.
if [ "$identity" = "-" ]; then
    codesign --force --sign - "$sparkle/Versions/B/Autoupdate"
    codesign --force --sign - "$sparkle/Versions/B/Updater.app"
    codesign --force --sign - "$sparkle"
    codesign --force --sign - "$app/Contents/Frameworks/librimu_ffi.dylib"
    for legacy_name in $legacy_names; do
        codesign --force --sign - --identifier "app.$legacy_name.mail" "$app/Contents/Helpers/rimu-legacy-spotlight-$legacy_name"
    done
    codesign --force --sign - --entitlements Packaging/Rimu.entitlements "$app"
else
    codesign --force --timestamp --options runtime --sign "$identity" "$sparkle/Versions/B/Autoupdate"
    codesign --force --timestamp --options runtime --sign "$identity" "$sparkle/Versions/B/Updater.app"
    codesign --force --timestamp --options runtime --sign "$identity" "$sparkle"
    codesign --force --timestamp --options runtime --sign "$identity" "$app/Contents/Frameworks/librimu_ffi.dylib"
    for legacy_name in $legacy_names; do
        codesign --force --timestamp --options runtime --sign "$identity" --identifier "app.$legacy_name.mail" \
            "$app/Contents/Helpers/rimu-legacy-spotlight-$legacy_name"
    done
    codesign --force --timestamp --options runtime --sign "$identity" --entitlements Packaging/Rimu.entitlements "$app"
fi
codesign --verify --deep --strict "$app"

if [ -n "${RIMU_NOTARY_PROFILE:-}" ]; then
    if [ "$identity" = "-" ]; then
        echo "Notarization needs RIMU_SIGN_IDENTITY set to a Developer ID Application certificate." >&2
        exit 1
    fi
    zip="$work/Rimu.zip"
    ditto -c -k --keepParent "$app" "$zip"
    xcrun notarytool submit "$zip" --keychain-profile "$RIMU_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
fi

if [ -z "$sparkle_key" ]; then
    echo "No Sparkle public key: this build does not look for updates."
fi
echo "Built $app (version $version, build $build_number, signed with: $identity)"
