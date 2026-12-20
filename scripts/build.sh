#!/bin/bash
# Package a zip, or install and restart with --install. Only the installed app persists.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
# Stage outside the project so macOS won't find a second launchable app after a build.
stage=$(mktemp -d "${TMPDIR:-/tmp}/agent-dock.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
APP="$stage/Agent Dock.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/AgentDock "$APP/Contents/MacOS/AgentDock"
cp .build/release/agent-dock-hook "$APP/Contents/MacOS/agent-dock-hook"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/SessionLights.icns "$APP/Contents/Resources/"

# Ad-hoc signature with a designated requirement that names only the bundle id, so macOS can keep
# the "control Terminal" permission across rebuilds instead of asking again each time.
codesign --force -s - "$APP/Contents/MacOS/agent-dock-hook"
codesign --force -s - -i com.ken.claude-dock -r='designated => identifier "com.ken.claude-dock"' "$APP"
codesign --verify --strict "$APP"

if [ "${1:-}" = "--install" ]; then
    DEST="$HOME/Applications/Agent Dock.app"
    pkill -x AgentDock 2>/dev/null && sleep 0.5 || true
    rm -rf "$DEST"
    mkdir -p "$HOME/Applications"
    ditto "$APP" "$DEST"
    legacy="$HOME/Applications/Claude Dock.app"
    if [[ -d "$legacy" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$legacy/Contents/Info.plist")" == com.ken.claude-dock ]]; then
        pkill -x ClaudeDock 2>/dev/null || true
        mv "$legacy" "$stage/legacy.backup"
    fi
    open "$DEST"
    echo "Installed and started $DEST"
else
    mkdir -p build
    ditto -c -k --keepParent "$APP" "$stage/Agent Dock.zip"
    mv -f "$stage/Agent Dock.zip" build/
    echo "Built build/Agent Dock.zip"
fi
