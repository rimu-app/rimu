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

# Put a whole new copy beside the installed one and swap them: macOS does
# not let another program change the files inside an installed app ("App
# Management"), so the copy is never updated in place. The old copy goes
# to the Trash.
mkdir -p "$install_dir"
incoming="$install_dir/.Rimu.app.installing"
rm -rf "$incoming"
if ! ditto "$built" "$incoming" || ! codesign --verify --deep --strict "$incoming"; then
    rm -rf "$incoming"
    echo "Could not make a good copy of $built in $install_dir; the installed Rimu was not touched." >&2
    exit 1
fi
old=""
if [ -e "$installed" ]; then
    old="$HOME/.Trash/Rimu $(date +%Y-%m-%d-%H%M%S).app"
    if ! mv "$installed" "$old"; then
        rm -rf "$incoming"
        echo "Could not move $installed to the Trash; it was not touched. Allow your terminal under System Settings > Privacy & Security > App Management, or drag Rimu to the Trash, and run this again." >&2
        exit 1
    fi
    echo "Moved the old copy to the Trash: $old"
fi
if ! mv "$incoming" "$installed"; then
    # Never leave the Mac without the app: put the old copy back.
    if [ -n "$old" ] && mv "$old" "$installed"; then
        echo "Could not put the new copy in place; the old copy is back at $installed." >&2
    else
        echo "Could not put the new copy in place. The new copy is at $incoming${old:+ and the old one at $old}." >&2
    fi
    exit 1
fi
codesign --verify --deep --strict "$installed"
spctl --assess --type execute "$installed"
echo "Installed $installed"

if [ "${RIMU_INSTALL_OPEN:-1}" != "0" ]; then
    open "$installed"
fi
