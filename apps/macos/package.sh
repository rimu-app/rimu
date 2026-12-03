#!/bin/sh
# Build Kitte.app: release build, bundle layout, embedded Rust core, icon,
# code signature, and optionally notarization.
#
#   ./package.sh                      ad-hoc signed app in ./build/Kitte.app (runs on this Mac)
#   KITTE_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./package.sh
#                                     signed with the hardened runtime, ready to notarize
#   KITTE_NOTARY_PROFILE=profile ...  also notarize and staple; the profile is one stored
#                                     with `xcrun notarytool store-credentials profile`
#
# Requires Xcode command line tools and the Rust toolchain.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$here"

identity="${KITTE_SIGN_IDENTITY:--}"
version="$(sed -n 's/^version = "\(.*\)"/\1/p' "$root/Cargo.toml" | head -1)"
build_number="$(git -C "$root" rev-list --count HEAD 2>/dev/null || echo 1)"

# Sign in with Google needs an OAuth client. For a build that should carry
# one, put the JSON from Google's console at
# Packaging/google-oauth-client.local.json (git-ignored); its id and secret
# are compiled into the core. Without the file the build still works and
# looks for google-oauth-client.json in the data directory at run time.
oauth_file="$here/Packaging/google-oauth-client.local.json"
if [ -f "$oauth_file" ]; then
    KITTE_GOOGLE_CLIENT_ID="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["installed"]["client_id"])' "$oauth_file")"
    KITTE_GOOGLE_CLIENT_SECRET="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["installed"]["client_secret"])' "$oauth_file")"
    export KITTE_GOOGLE_CLIENT_ID KITTE_GOOGLE_CLIENT_SECRET
    # The values are read with option_env!, which cargo does not track: rebuild the crate that holds them.
    touch "$root/crates/kitte-sync/src/oauth.rs"
fi

./build-core.sh
swift build -c release --product Kitte
swift build -c release --product kitte-legacy-spotlight
bin_dir="$(swift build -c release --show-bin-path)"

app="$here/build/Kitte.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources" "$app/Contents/Helpers"

cp "$bin_dir/Kitte" "$app/Contents/MacOS/Kitte"
cp "$root/target/release/libkitte_ffi.dylib" "$app/Contents/Frameworks/libkitte_ffi.dylib"
# Removes the Spotlight entries the app made while it was called Shide. Spotlight
# lets only the identity that indexed them delete them, and that identity is the
# code-signing identifier, so this tool is signed as app.shide.mail below.
legacy_tool="$app/Contents/Helpers/kitte-legacy-spotlight"
legacy_identifier="app.shide.mail"
cp "$bin_dir/kitte-legacy-spotlight" "$legacy_tool"
# SwiftPM resource bundles, if any target has resources.
for bundle in "$bin_dir"/*.bundle; do
    [ -e "$bundle" ] && cp -R "$bundle" "$app/Contents/Resources/"
done
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build_number/" Packaging/Info.plist > "$app/Contents/Info.plist"

# Point the executable at the embedded core instead of the build directory.
old_name="$(otool -D "$app/Contents/Frameworks/libkitte_ffi.dylib" | tail -1)"
install_name_tool -id "@rpath/libkitte_ffi.dylib" "$app/Contents/Frameworks/libkitte_ffi.dylib"
install_name_tool -change "$old_name" "@rpath/libkitte_ffi.dylib" "$app/Contents/MacOS/Kitte"
# Drop the development rpaths and add the bundle's Frameworks directory.
otool -l "$app/Contents/MacOS/Kitte" | awk '/LC_RPATH/ {getline; getline; print $2}' | while read -r rpath; do
    case "$rpath" in
        /usr/lib/swift | @loader_path*) ;;
        *) install_name_tool -delete_rpath "$rpath" "$app/Contents/MacOS/Kitte" ;;
    esac
done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$app/Contents/MacOS/Kitte"

# Icon, drawn from the Figma component's geometry.
iconset="$here/build/AppIcon.iconset"
rm -rf "$iconset"
swift scripts/make-icon.swift "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
rm -rf "$iconset"

# Sign inside out. An ad-hoc signature ("-") runs on this Mac only.
if [ "$identity" = "-" ]; then
    codesign --force --sign - "$app/Contents/Frameworks/libkitte_ffi.dylib"
    codesign --force --sign - --identifier "$legacy_identifier" "$legacy_tool"
    codesign --force --sign - --entitlements Packaging/Kitte.entitlements "$app"
else
    codesign --force --timestamp --options runtime --sign "$identity" "$app/Contents/Frameworks/libkitte_ffi.dylib"
    codesign --force --timestamp --options runtime --sign "$identity" --identifier "$legacy_identifier" "$legacy_tool"
    codesign --force --timestamp --options runtime --sign "$identity" --entitlements Packaging/Kitte.entitlements "$app"
fi
codesign --verify --deep --strict "$app"

if [ -n "${KITTE_NOTARY_PROFILE:-}" ]; then
    if [ "$identity" = "-" ]; then
        echo "Notarization needs KITTE_SIGN_IDENTITY set to a Developer ID Application certificate." >&2
        exit 1
    fi
    zip="$here/build/Kitte.zip"
    rm -f "$zip"
    ditto -c -k --keepParent "$app" "$zip"
    xcrun notarytool submit "$zip" --keychain-profile "$KITTE_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    rm -f "$zip"
fi

echo "Built $app (version $version, build $build_number, signed with: $identity)"
