#!/usr/bin/env python3
"""Add Agent Dock's status hooks to ~/.claude/settings.json (or take them out with --remove).

Every status hook is async, so it never slows Claude down; it just appends a line to
~/Library/Application Support/Claude Dock/events/. One more SessionStart hook (not async, a few
milliseconds) hands Claude a short note asking it to report its steps, but only while that option is
on in Agent Dock's menu; otherwise it prints nothing.

Before changing anything it copies settings.json to
~/.claude/settings.json.before-<change>-<date> (or into --backup-dir DIR).
Running it again is safe: it replaces its own entries and leaves every other hook alone.

    python3 scripts/install-hooks.py                 # install
    python3 scripts/install-hooks.py --remove        # uninstall
    python3 scripts/install-hooks.py --backup-dir ~/Backups
"""
import argparse
import datetime
import json
import os
import shutil

HOME = os.path.expanduser("~")
SETTINGS = os.path.join(HOME, ".claude", "settings.json")
HOOK = os.path.join(HOME, "Applications", "Agent Dock.app", "Contents", "MacOS", "agent-dock-hook")
COMMAND = '"$HOME/Applications/Agent Dock.app/Contents/MacOS/agent-dock-hook"'
MARK = "agent-dock-hook"
EVENTS = [
    "SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse",
    "PostToolUseFailure", "PermissionDenied", "Notification", "Elicitation", "ElicitationResult",
    "PreCompact", "Stop", "StopFailure", "SessionEnd",
]


def main() -> None:
    ap = argparse.ArgumentParser(description="Install or remove Agent Dock's Claude Code hooks.")
    ap.add_argument("--remove", action="store_true", help="take the hooks out again")
    ap.add_argument("--backup-dir", help="where to put the settings.json backup (default: next to it)")
    ap.add_argument("--codex", action="store_true", help="manage Codex CLI status hooks only")
    args = ap.parse_args()
    settings = SETTINGS
    if args.codex:
        settings = os.path.join(os.environ.get("CODEX_HOME") or os.path.join(HOME, ".codex"), "hooks.json")

    if not args.remove and not os.path.exists(HOOK):
        print(f"Note: {HOOK} isn't there yet. Run scripts/build.sh --install first,\n"
              "or Claude Code will report a failing hook until the app is installed.")

    if os.path.exists(settings):
        with open(settings) as f:
            data = json.load(f)
        stamp = datetime.date.today().strftime("%Y%m%d")
        change = "remove-agent-dock-hooks" if args.remove else "agent-dock-hooks"
        if args.backup_dir:
            folder = os.path.expanduser(args.backup_dir)
            os.makedirs(folder, exist_ok=True)
            backup = os.path.join(folder, f"{'codex-hooks' if args.codex else 'claude-settings'}.json.before-{change}-{stamp}")
        else:
            backup = f"{settings}.before-{change}-{stamp}"
        if not os.path.exists(backup):
            shutil.copy2(settings, backup)
            print(f"Backed up settings to {backup}")
    elif args.remove:
        print(f"No {settings}, so there's nothing to remove.")
        return
    else:
        os.makedirs(os.path.dirname(settings), exist_ok=True)
        data = {}

    hooks = data.get("hooks", {})
    # Take out any earlier Agent Dock entries, keeping everything else exactly as it was.
    legacy = COMMAND.replace("Agent Dock.app", "Claude Dock.app").replace(MARK, "claude-dock-hook")
    def owned(h):
        command = h.get("command", "")
        if args.codex and command in (legacy + " --context", COMMAND + " --context"):
            h["command"] = COMMAND + " --context"
            return args.remove
        if args.codex:
            return command in (COMMAND + " --codex", legacy + " --codex")
        return MARK in command or "claude-dock-hook" in command

    for event in list(hooks):
        groups = []
        for group in hooks[event]:
            kept = [h for h in group.get("hooks", []) if not owned(h)]
            if kept:
                groups.append({**group, "hooks": kept})
        if groups:
            hooks[event] = groups
        else:
            del hooks[event]

    if args.codex and not args.remove:
        for event in ("SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop"):
            hook = {"type": "command", "command": COMMAND + " --codex", "timeout": 5}
            hooks.setdefault(event, []).append({"hooks": [hook]})
    elif not args.remove:
        for event in EVENTS:
            hooks.setdefault(event, []).append({"hooks": [{"type": "command", "command": COMMAND, "async": True}]})
        hooks["SessionStart"].append({"hooks": [{"type": "command", "command": COMMAND + " --context", "timeout": 5}]})

    if hooks:
        data["hooks"] = hooks
    else:
        data.pop("hooks", None)

    if args.codex and args.remove and not data and not hooks:
        data["hooks"] = {}
    tmp = settings + ".agent-dock.tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(tmp, settings)
    print(("Removed" if args.remove else "Installed") + f" Agent Dock hooks in {settings}")


if __name__ == "__main__":
    main()
