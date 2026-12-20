#!/bin/bash
# Double-click to build Agent Dock, install it to ~/Applications, add its Claude Code hooks and start it.
# Safe to run again to update after a `git pull`. A log is kept in ~/Library/Logs/Agent Dock install.log.
cd "$(dirname "$0")" || exit 1
LOG="$HOME/Library/Logs/Agent Dock install.log"
mkdir -p "$(dirname "$LOG")"
set -o pipefail
{
    echo "== Agent Dock install, $(date)"
    if ! xcode-select -p >/dev/null 2>&1; then
        echo "Swift isn't available. macOS will now offer to install the Command Line Tools;"
        echo "run this again once that has finished."
        xcode-select --install
        exit 1
    fi
    scripts/build.sh --install && python3 scripts/install-hooks.py && { [ ! -d "${CODEX_HOME:-$HOME/.codex}" ] || python3 scripts/install-hooks.py --codex; }
} 2>&1 | tee -a "$LOG"
status=$?
echo
if [ $status -eq 0 ]; then
    echo "Done. Agent Dock is running: touch the left edge of the screen to open it."
    echo "If macOS asks whether Agent Dock may control Terminal, click OK."
    echo "Claude sessions that are already open pick it up the next time they do something."
else
    echo "Something went wrong (log: $LOG)."
fi
