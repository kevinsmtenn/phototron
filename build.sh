#!/bin/bash
# Builds Phototron for this Mac, installs it in Applications and opens it.
#   bash build.sh
set -uo pipefail
source "$(dirname "$0")/scripts/common.sh"

echo "Building Phototron $VERSION..."
compile || exit 1

if [ -w /Applications ]; then APP="/Applications/Phototron.app"; else APP="$HOME/Applications/Phototron.app"; mkdir -p "$HOME/Applications"; fi
# Remove copies from before the rename, and the other install location, so there is only one.
rm -rf "/Applications/PhotoSweep.app" "$HOME/Applications/PhotoSweep.app" 2>/dev/null || true
[ "$APP" = "/Applications/Phototron.app" ] && rm -rf "$HOME/Applications/Phototron.app"
pkill -x Phototron 2>/dev/null || true
pkill -x PhotoSweep 2>/dev/null || true

assemble "$APP"
IDENTITY="${SIGN_IDENTITY:-$(local_identity)}"
if [ -n "$IDENTITY" ] && codesign --force --sign "$IDENTITY" "$APP" >> build.log 2>&1; then
    echo "Signed as: $IDENTITY (permissions will stick from now on)"
else
    codesign --force --sign - "$APP" >> build.log 2>&1
    echo "Could not sign with a stable identity, so macOS will ask for permissions again after each rebuild."
fi

touch "$APP"
echo "Installed to $APP"
open "$APP"
notify "Updated and reopened."

# A packaging request left by the auto-build workflow: also make the shareable zip.
if [ -f "$ROOT/.package-request" ]; then
    rm -f "$ROOT/.package-request"
    bash "$ROOT/package.sh" > "$ROOT/package.log" 2>&1 && notify "Shareable zip is ready in dist." \
        || notify "Packaging failed. Claude can read package.log."
fi
