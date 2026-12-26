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
# The build for the App Store runs in the App Sandbox and has no Sparkle:
#
#   RIMU_APP_STORE=1 ./package.sh     ad-hoc signed app in ./build/app-store/Rimu.app, to try the
#                                     sandbox on this Mac. Its identity is app.rimu.mail.trial, so
#                                     it has its own data and is never opened in place of Rimu.
#   RIMU_APP_STORE=1 RIMU_SIGN_IDENTITY="Apple Distribution: Name (TEAMID)" \
#   RIMU_INSTALLER_IDENTITY="3rd Party Mac Developer Installer: Name (TEAMID)" \
#   RIMU_PROVISIONING_PROFILE=file.provisionprofile ./package.sh
#                                     also Rimu.pkg beside it, to upload to App Store Connect
#
# Requires Xcode (its actool compiles the icon) and the Rust toolchain.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$here"

identity="${RIMU_SIGN_IDENTITY:--}"
app_store="${RIMU_APP_STORE:-}"
case "$app_store" in
    "" | 1) ;;
    *)
        echo "RIMU_APP_STORE is 1 or not set, not \"$app_store\"." >&2
        exit 1
        ;;
esac
# What differs between the two builds: where SwiftPM and the app go (each build
# keeps its own products), the entitlements, and the bundle's identity.
if [ "$app_store" = 1 ]; then
    if [ -n "${RIMU_NOTARY_PROFILE:-}" ]; then
        echo "An App Store build is not notarized: unset RIMU_NOTARY_PROFILE." >&2
        exit 1
    fi
    if [ "$identity" != "-" ]; then
        for needed in RIMU_INSTALLER_IDENTITY RIMU_PROVISIONING_PROFILE; do
            eval "value=\${$needed:-}"
            if [ -z "$value" ]; then
                echo "A signed App Store build needs $needed." >&2
                exit 1
            fi
        done
        if [ ! -f "$RIMU_PROVISIONING_PROFILE" ]; then
            echo "No provisioning profile at $RIMU_PROVISIONING_PROFILE." >&2
            exit 1
        fi
    fi
    scratch="$here/.build/app-store"
    default_dir="$here/build/app-store"
    entitlements="Packaging/RimuAppStore.entitlements"
else
    scratch="$here/.build"
    default_dir="$here/build"
    entitlements="Packaging/Rimu.entitlements"
fi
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
export RIMU_APP_STORE="$app_store"
swift build -c release --product Rimu --scratch-path "$scratch"
bin_dir="$(swift build -c release --scratch-path "$scratch" --show-bin-path)"

# Files needed only while packaging. A folder of its own for each run: no path
# below may count on ./build being there, and two runs never share a file.
work="$(mktemp -d "${TMPDIR:-/tmp}/rimu-package.XXXXXX")"
trap 'rm -rf "$work"' EXIT

app="${RIMU_PACKAGE_DIR:-$default_dir}/Rimu.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"

cp "$bin_dir/Rimu" "$app/Contents/MacOS/Rimu"
cp "$root/target/release/librimu_ffi.dylib" "$app/Contents/Frameworks/librimu_ffi.dylib"
# Sparkle, which updates the app. Its symlinks are kept as they are (cp -R).
# The two XPC services are only for sandboxed apps, which Rimu is not.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
if [ "$app_store" != 1 ]; then
    cp -R "$bin_dir/Sparkle.framework" "$sparkle"
    rm -rf "$sparkle/Versions/B/XPCServices" "$sparkle/XPCServices"
fi
# SwiftPM resource bundles, if any target has resources.
for bundle in "$bin_dir"/*.bundle; do
    [ -e "$bundle" ] && cp -R "$bundle" "$app/Contents/Resources/"
done
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build_number/" -e "s|__SPARKLE_PUBLIC_KEY__|$sparkle_key|" \
    Packaging/Info.plist > "$app/Contents/Info.plist"
if [ "$app_store" = 1 ]; then
    # Sparkle's keys mean nothing without it.
    for key in SUFeedURL SUPublicEDKey SUEnableAutomaticChecks SUAllowsAutomaticUpdates SUAutomaticallyUpdate \
        SUScheduledCheckInterval; do
        plutil -remove "$key" "$app/Contents/Info.plist"
    done
    if [ "$identity" = "-" ]; then
        plutil -replace CFBundleIdentifier -string app.rimu.mail.trial "$app/Contents/Info.plist"
        plutil -replace CFBundleDisplayName -string "Rimu Trial" "$app/Contents/Info.plist"
    else
        # Takes over the mail of a downloaded Rimu. Never in the trial, which would take it away.
        cp Packaging/container-migration.plist "$app/Contents/Resources/"
    fi
fi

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
    set -- --force --sign -
else
    set -- --force --timestamp --options runtime --sign "$identity"
fi
if [ "$app_store" != 1 ]; then
    codesign "$@" "$sparkle/Versions/B/Autoupdate"
    codesign "$@" "$sparkle/Versions/B/Updater.app"
    codesign "$@" "$sparkle"
fi
codesign "$@" "$app/Contents/Frameworks/librimu_ffi.dylib"
if [ "$app_store" = 1 ] && [ "$identity" != "-" ]; then
    # App Store Connect wants the profile in the bundle and its app and team
    # identifiers among the entitlements.
    cp "$RIMU_PROVISIONING_PROFILE" "$app/Contents/embedded.provisionprofile"
    security cms -D -i "$RIMU_PROVISIONING_PROFILE" > "$work/profile.plist"
    cp "$entitlements" "$work/signed.entitlements"
    entitlements="$work/signed.entitlements"
    for key in com.apple.application-identifier com.apple.developer.team-identifier; do
        value="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:$key" "$work/profile.plist")"
        /usr/libexec/PlistBuddy -c "Add :$key string $value" "$entitlements"
    done
fi
# macOS lets the app that made a Keychain item read it, and knows that app by this
# requirement. The default one names Developer ID alone, so that Rimu from the App
# Store would have to ask for each password a downloaded Rimu saved. This one, which
# Xcode uses too, names both. It holds only for a Developer ID signature.
requirement=""
case "$identity" in
    "Developer ID Application: "*"("*")")
        team="${identity##*\(}"
        team="${team%)}"
        requirement="designated => identifier \"app.rimu.mail\" and anchor apple generic and \
(certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate 1[field.1.2.840.113635.100.6.2.6] and \
certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"$team\")"
        ;;
esac
codesign "$@" ${requirement:+"-r=$requirement"} --entitlements "$entitlements" "$app"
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

if [ "$app_store" = 1 ] && [ "$identity" != "-" ]; then
    pkg="$(dirname "$app")/Rimu.pkg"
    rm -f "$pkg"
    productbuild --component "$app" /Applications --sign "$RIMU_INSTALLER_IDENTITY" "$pkg"
    echo "Built $pkg, to upload to App Store Connect"
fi

if [ "$app_store" != 1 ] && [ -z "$sparkle_key" ]; then
    echo "No Sparkle public key: this build does not look for updates."
fi
echo "Built $app (version $version, build $build_number, signed with: $identity)"
