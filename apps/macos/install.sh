#!/bin/sh
# Build Rimu, sign it with the Developer ID certificate, have Apple notarize
# it, and install it: quit the running Rimu, replace the installed copy and
# open the new one.
#
#   ./install.sh
#
# Uses the first "Developer ID Application" certificate in the Keychain and
# the notarytool profile "rimu" (`xcrun notarytool store-credentials rimu`).
#
#   RIMU_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ...   another certificate
#   RIMU_NOTARY_PROFILE=profile ...   another notary profile
#   RIMU_INSTALL_DIR=dir ...          install into dir instead of ~/Applications
#   RIMU_INSTALL_OPEN=0 ...           do not open the installed app
#   RIMU_PACKAGE_DIR=dir ...          build into dir instead of ./build (see package.sh)
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
cd "$here"

if [ -z "${RIMU_SIGN_IDENTITY:-}" ]; then
    RIMU_SIGN_IDENTITY="$(security find-identity -v -p codesigning \
        | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
    if [ -z "$RIMU_SIGN_IDENTITY" ]; then
        echo "No \"Developer ID Application\" certificate in the Keychain; set RIMU_SIGN_IDENTITY." >&2
        exit 1
    fi
fi
RIMU_NOTARY_PROFILE="${RIMU_NOTARY_PROFILE:-rimu}"
export RIMU_SIGN_IDENTITY RIMU_NOTARY_PROFILE

./package.sh

built="${RIMU_PACKAGE_DIR:-$here/build}/Rimu.app"
install_dir="${RIMU_INSTALL_DIR:-$HOME/Applications}"
installed="$install_dir/Rimu.app"

# Quit the Rimu that runs from the installed copy or from the build folder,
# and wait for it: it saves open drafts before it goes.
for running in "$installed" "$built"; do
    if pgrep -f "$running/Contents/MacOS/Rimu" > /dev/null; then
        osascript -e "tell application \"$running\" to quit" > /dev/null 2>&1 || true
        waited=0
        while pgrep -f "$running/Contents/MacOS/Rimu" > /dev/null; do
            if [ "$waited" -ge 20 ]; then
                echo "Rimu at $running did not quit; quit it and run this again." >&2
                exit 1
            fi
            sleep 1
            waited=$((waited + 1))
        done
    fi
done

mkdir -p "$installed"
rsync -a --delete "$built/" "$installed/"
codesign --verify --deep --strict "$installed"
echo "Installed $installed"

if [ "${RIMU_INSTALL_OPEN:-1}" != "0" ]; then
    open "$installed"
fi
