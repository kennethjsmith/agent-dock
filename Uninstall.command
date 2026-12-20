#!/bin/bash
# Double-click to remove Agent Dock: its hooks, the app, its login item, settings and event files.
# A log is kept in ~/Library/Logs/Agent Dock install.log.
cd "$(dirname "$0")" || exit 1
LOG="$HOME/Library/Logs/Agent Dock install.log"
APP="$HOME/Applications/Agent Dock.app"
ID="com.ken.claude-dock"
mkdir -p "$(dirname "$LOG")"
read -r -p "Remove Agent Dock and its Claude Code hooks? [y/N] " answer
case "$answer" in [yY]*) ;; *) echo "Nothing changed."; exit 0 ;; esac
{
    echo "== Agent Dock uninstall, $(date)"
    python3 scripts/install-hooks.py --remove --codex
    python3 scripts/install-hooks.py --remove
    pkill -x AgentDock 2>/dev/null && sleep 0.5
    [ -x "$APP/Contents/MacOS/AgentDock" ] && "$APP/Contents/MacOS/AgentDock" --unregister-login-item
    rm -rf "$APP" "$HOME/Library/Application Support/Claude Dock"
    defaults delete "$ID" 2>/dev/null
    tccutil reset AppleEvents "$ID" >/dev/null 2>&1
    echo "Removed Agent Dock."
} 2>&1 | tee -a "$LOG"
