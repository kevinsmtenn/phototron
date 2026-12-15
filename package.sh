#!/bin/bash
# Makes a zip of Phototron to share with testers, in dist/.
#
#   bash package.sh            Apple silicon only
#   bash package.sh universal  Apple silicon and Intel
#
# With DEVELOPER_ID and NOTARY_PROFILE set in local.env, the app is signed for distribution,
# notarized by Apple and stapled, so it opens normally on anyone's Mac. Without them the zip
# still works, but each tester has to allow it once in System Settings → Privacy & Security.
set -uo pipefail
source "$(dirname "$0")/scripts/common.sh"
# Testers get the public identity, never a personal one set in local.env for your own builds.
BUNDLE_ID="${PACKAGE_BUNDLE_ID:-dev.phototron.app}"

echo "Packaging Phototron $VERSION..."
compile "${1:-}" || exit 1
mkdir -p "$ROOT/dist"
APP="$ROOT/dist/Phototron.app"
assemble "$APP"
ZIP="$ROOT/dist/Phototron-$VERSION.zip"
rm -f "$ZIP"

if [ -n "${DEVELOPER_ID:-}" ]; then
    codesign --force --options runtime --timestamp \
        --entitlements "$ROOT/Phototron.entitlements" \
        --sign "$DEVELOPER_ID" "$APP" || { echo "Signing failed."; exit 1; }
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        ditto -c -k --keepParent "$APP" "$ZIP"
        echo "Sending to Apple for notarization (usually a few minutes)..."
        xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait || { echo "Notarization failed."; exit 1; }
        xcrun stapler staple "$APP" || exit 1
        rm -f "$ZIP"
        STATUS="signed and notarized: opens normally on any Mac"
    else
        STATUS="signed but not notarized: set NOTARY_PROFILE to finish"
    fi
else
    # Ad-hoc signed. Testers must allow it once: System Settings → Privacy & Security → Open Anyway.
    codesign --force --sign - "$APP" >> build.log 2>&1
    STATUS="not notarized: testers must allow it once in System Settings → Privacy & Security"
fi

ditto -c -k --keepParent "$APP" "$ZIP"
echo "Made $ZIP ($STATUS)"
open -R "$ZIP"
