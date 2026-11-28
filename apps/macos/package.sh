#!/bin/sh
# Build Shide.app: release build, bundle layout, embedded Rust core, icon,
# code signature, and optionally notarization.
#
#   ./package.sh                      ad-hoc signed app in ./build/Shide.app (runs on this Mac)
#   SHIDE_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./package.sh
#                                     signed with the hardened runtime, ready to notarize
#   SHIDE_NOTARY_PROFILE=profile ...  also notarize and staple; the profile is one stored
#                                     with `xcrun notarytool store-credentials profile`
#
# Requires Xcode command line tools and the Rust toolchain.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$here"

identity="${SHIDE_SIGN_IDENTITY:--}"
version="$(sed -n 's/^version = "\(.*\)"/\1/p' "$root/Cargo.toml" | head -1)"
build_number="$(git -C "$root" rev-list --count HEAD 2>/dev/null || echo 1)"

# Sign in with Google needs an OAuth client. For a build that should carry
# one, put the JSON from Google's console at
# Packaging/google-oauth-client.local.json (git-ignored); its id and secret
# are compiled into the core. Without the file the build still works and
# looks for google-oauth-client.json in the data directory at run time.
oauth_file="$here/Packaging/google-oauth-client.local.json"
if [ -f "$oauth_file" ]; then
    SHIDE_GOOGLE_CLIENT_ID="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["installed"]["client_id"])' "$oauth_file")"
    SHIDE_GOOGLE_CLIENT_SECRET="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["installed"]["client_secret"])' "$oauth_file")"
    export SHIDE_GOOGLE_CLIENT_ID SHIDE_GOOGLE_CLIENT_SECRET
    # The values are read with option_env!, which cargo does not track: rebuild the crate that holds them.
    touch "$root/crates/shide-sync/src/oauth.rs"
fi

./build-core.sh
swift build -c release --product Shide
bin_dir="$(swift build -c release --show-bin-path)"

app="$here/build/Shide.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"

cp "$bin_dir/Shide" "$app/Contents/MacOS/Shide"
cp "$root/target/release/libshide_ffi.dylib" "$app/Contents/Frameworks/libshide_ffi.dylib"
# SwiftPM resource bundles, if any target has resources.
for bundle in "$bin_dir"/*.bundle; do
    [ -e "$bundle" ] && cp -R "$bundle" "$app/Contents/Resources/"
done
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build_number/" Packaging/Info.plist > "$app/Contents/Info.plist"

# Point the executable at the embedded core instead of the build directory.
old_name="$(otool -D "$app/Contents/Frameworks/libshide_ffi.dylib" | tail -1)"
install_name_tool -id "@rpath/libshide_ffi.dylib" "$app/Contents/Frameworks/libshide_ffi.dylib"
install_name_tool -change "$old_name" "@rpath/libshide_ffi.dylib" "$app/Contents/MacOS/Shide"
# Drop the development rpaths and add the bundle's Frameworks directory.
otool -l "$app/Contents/MacOS/Shide" | awk '/LC_RPATH/ {getline; getline; print $2}' | while read -r rpath; do
    case "$rpath" in
        /usr/lib/swift | @loader_path*) ;;
        *) install_name_tool -delete_rpath "$rpath" "$app/Contents/MacOS/Shide" ;;
    esac
done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$app/Contents/MacOS/Shide"

# Icon, drawn from the Figma component's geometry.
iconset="$here/build/AppIcon.iconset"
rm -rf "$iconset"
swift scripts/make-icon.swift "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
rm -rf "$iconset"

# Sign inside out. An ad-hoc signature ("-") runs on this Mac only.
if [ "$identity" = "-" ]; then
    codesign --force --sign - "$app/Contents/Frameworks/libshide_ffi.dylib"
    codesign --force --sign - --entitlements Packaging/Shide.entitlements "$app"
else
    codesign --force --timestamp --options runtime --sign "$identity" "$app/Contents/Frameworks/libshide_ffi.dylib"
    codesign --force --timestamp --options runtime --sign "$identity" --entitlements Packaging/Shide.entitlements "$app"
fi
codesign --verify --deep --strict "$app"

if [ -n "${SHIDE_NOTARY_PROFILE:-}" ]; then
    if [ "$identity" = "-" ]; then
        echo "Notarization needs SHIDE_SIGN_IDENTITY set to a Developer ID Application certificate." >&2
        exit 1
    fi
    zip="$here/build/Shide.zip"
    rm -f "$zip"
    ditto -c -k --keepParent "$app" "$zip"
    xcrun notarytool submit "$zip" --keychain-profile "$SHIDE_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    rm -f "$zip"
fi

echo "Built $app (version $version, build $build_number, signed with: $identity)"
