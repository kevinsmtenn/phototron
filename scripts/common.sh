#!/bin/bash
# Shared by build.sh and package.sh. Builds Phototron and assembles Phototron.app.
#
# Settings come from local.env if present (it is git-ignored), otherwise these defaults:
#   BUNDLE_ID          app identity; keep it the same across builds so permissions stick
#   LOCAL_SIGN_NAME    name of the private signing certificate made for local builds
#   DEVELOPER_ID       "Developer ID Application: Your Name (TEAMID)", for builds to share
#   NOTARY_PROFILE     keychain profile created with `xcrun notarytool store-credentials`

cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$(pwd)"
[ -f "$ROOT/local.env" ] && source "$ROOT/local.env"
BUNDLE_ID="${BUNDLE_ID:-dev.phototron.app}"
LOCAL_SIGN_NAME="${LOCAL_SIGN_NAME:-Phototron Local Signing}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Info.plist")"

notify() {
    osascript -e "display notification \"$1\" with title \"Phototron\"" 2>/dev/null || true
}

# compile [universal]  — builds the release binary, printing errors on failure.
compile() {
    local args=(-c release)
    [ "${1:-}" = "universal" ] && args+=(--arch arm64 --arch x86_64)
    if ! swift build "${args[@]}" > "$ROOT/build.log" 2>&1; then
        echo "Build failed. Errors:"
        grep -E "error:" "$ROOT/build.log" | head -40
        echo "(full log: $ROOT/build.log)"
        notify "The build failed. Claude can read the log and fix it."
        return 1
    fi
    BIN="$(swift build "${args[@]}" --show-bin-path 2>/dev/null)/Phototron"
}

# assemble APP_PATH  — lays out the .app bundle with its Info.plist and icon.
assemble() {
    local app="$1"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$BIN" "$app/Contents/MacOS/Phototron"
    cp "$ROOT/Info.plist" "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$app/Contents/Info.plist"
    if [ -f "$ROOT/icon.png" ]; then
        local set
        set="$(mktemp -d)/AppIcon.iconset"
        mkdir -p "$set"
        for s in 16 32 128 256 512; do
            sips -z $s $s "$ROOT/icon.png" --out "$set/icon_${s}x${s}.png" >/dev/null 2>&1
            sips -z $((s * 2)) $((s * 2)) "$ROOT/icon.png" --out "$set/icon_${s}x${s}@2x.png" >/dev/null 2>&1
        done
        iconutil -c icns "$set" -o "$app/Contents/Resources/AppIcon.icns" >> "$ROOT/build.log" 2>&1 \
            || echo "Icon step failed (see build.log)"
    fi
}

# local_identity  — finds or makes a private signing certificate in the login keychain, so a
# local build keeps one identity and macOS stops re-asking for Photos and Keychain access.
local_identity() {
    local found
    found="$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -E "Apple Development|Developer ID Application|Mac Developer" | head -1 | sed -E 's/.*"(.*)".*/\1/')"
    if [ -n "$found" ]; then echo "$found"; return; fi
    if ! security find-identity -p codesigning 2>/dev/null | grep -q "$LOCAL_SIGN_NAME"; then
        local tmp pass
        tmp="$(mktemp -d)"
        pass="$(openssl rand -hex 12)"
        {
            /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/k.pem" -out "$tmp/c.pem" \
                -days 3650 -subj "/CN=$LOCAL_SIGN_NAME" \
                -addext "keyUsage=critical,digitalSignature" \
                -addext "extendedKeyUsage=critical,codeSigning" \
                -addext "basicConstraints=critical,CA:false" \
            && /usr/bin/openssl pkcs12 -export -inkey "$tmp/k.pem" -in "$tmp/c.pem" -out "$tmp/id.p12" \
                -passout "pass:$pass" -name "$LOCAL_SIGN_NAME" \
            && security import "$tmp/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
                -P "$pass" -T /usr/bin/codesign
        } >> "$ROOT/build.log" 2>&1 || echo "Could not create a local signing identity (see build.log)" >&2
        rm -rf "$tmp"
    fi
    security find-identity -p codesigning 2>/dev/null | grep -q "$LOCAL_SIGN_NAME" && echo "$LOCAL_SIGN_NAME"
}
