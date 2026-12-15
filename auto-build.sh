#!/bin/bash
# Optional, for development: rebuild and relaunch Phototron whenever .rebuild is touched.
#   bash auto-build.sh        turn it on
#   bash auto-build.sh off    turn it off
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
LABEL="dev.phototron.autobuild"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
# Earlier versions used another label; stop that one too.
launchctl bootout "gui/$(id -u)/com.kevintenn.photosweep.autobuild" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/com.kevintenn.photosweep.autobuild.plist"
if [ "${1:-}" = "off" ]; then
    rm -f "$PLIST"
    echo "Auto-build is off."
    exit 0
fi

mkdir -p "$HOME/Library/LaunchAgents"
touch "$DIR/.rebuild"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array><string>/bin/bash</string><string>$DIR/build.sh</string></array>
    <key>WatchPaths</key>
    <array><string>$DIR/.rebuild</string></array>
    <key>ThrottleInterval</key><integer>5</integer>
    <key>StandardOutPath</key><string>$DIR/autobuild.out</string>
    <key>StandardErrorPath</key><string>$DIR/autobuild.out</string>
    <key>EnvironmentVariables</key>
    <dict><key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin</string></dict>
</dict>
</plist>
EOF
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "Auto-build is on. Phototron will rebuild and reopen by itself after each code update."
echo "Turn it off with: bash \"$DIR/auto-build.sh\" off"
