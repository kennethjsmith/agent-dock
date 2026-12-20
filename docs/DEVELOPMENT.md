# Developing Agent Dock

How detection works is in the [README](../README.md#how-it-knows).

## Build and test

```sh
swift build
scripts/tests.sh                             # the tests (Swift Testing); extra arguments go to swift test
scripts/tests.sh --filter SessionStore
.build/debug/AgentDock --dump 5             # print what detection sees, once a second
.build/debug/AgentDock --snapshot <dir>     # render every skin (panel + peek tabs) to PNGs
.build/debug/AgentDock --snapshot <dir> --large
.build/debug/AgentDock --snapshot <dir> --wallpaper <image>   # with that picture behind, for screenshots
.build/debug/AgentDock --focus /dev/ttys003 # bring that tab forward
.build/debug/AgentDock --quit /dev/ttys003  # end the claude on that terminal (add --close to close its tab)
.build/debug/AgentDock --feed --once        # what this Mac's feed would tell another Mac (one JSON line)
.build/debug/AgentDock --check-remote -remoteHosts myhost   # connect to that host's feed once
.build/debug/AgentDock --swipe-test         # its own dock: fakes drags, swipes and × clicks on
                                             # whatever starts peeking, prints what's left each time
```

`scripts/tests.sh` exists because with only the Command Line Tools installed (no Xcode), plain
`swift test` can't find Swift Testing's macro plugin; the script points the compiler at it. The tests
cover the hook's summaries, the event state machine, how hooks, tab titles and transcripts merge into
one status (including what's flagged, what peeks and what makes a sound), dismissing and bringing back,
tab-title parsing, text formatting, the peek tabs' animation and gestures, panel and peek layout, process
detection and command lines, the check before a chat is quit, the progress estimate (step counts, turn
history, the bar and the time left), who gets the step-count note, the sound menu's ▶,
`install-hooks.py` (run against a throwaway home folder), and chats on another Mac (tmux lists, SSH
connections, the feed's commands, matching to tabs, no sound for what a new connection's first report shows).

To try the feed end to end without another Mac: start a tmux server of your own (`tmux -L test …`) with a
program named `claude` in a pane (a compiled one: a copy of `/bin/sleep` is killed when run from elsewhere),
set that session's `SSH_CONNECTION`, and run the feed with `CLAUDE_DOCK_TMUX_SOCKET=test`,
`CLAUDE_DOCK_EVENTS=<a folder of event files>` and `SSH_CONNECTION` set as SSH would. For the app's side,
`CLAUDE_DOCK_SSH` names a stand-in for ssh. A stand-in that runs the command locally must set `HOME` to a
throwaway folder too, not just change into it, or the feed reads your real event files.

## Files

- `Sources/ClaudeProcess/`: finding claude processes and their terminals (used by the app and the hook)
- `Sources/AgentDockHook/`: the hook (`HookLine.swift`: stdin JSON → one summarized line)
- `Sources/AgentDock/EventLog.swift`: reads event files; per-session state machine
- `Sources/AgentDock/TranscriptCheck.swift`: spots rejections, Esc and step counts in the transcript
- `Sources/AgentDock/Progress.swift`: step counts, turn history, the estimate, the note for Claude
- `Sources/AgentDock/TerminalBridge.swift`: Apple Events to Terminal
- `Sources/AgentDock/Remote.swift`: chats on another Mac: the feed (there), the SSH connection (here), matching to tabs
- `Sources/AgentDock/SessionStore.swift`: merges it all; attention/seen logic; sound cues
- `Sources/AgentDock/DockController.swift`: windows, edge reveal, peek strip, clicks, swipes, menu
- `Sources/AgentDock/PeekMotion.swift`: peek tab animation timing, gesture thresholds and layout
- `Sources/AgentDock/Sounds.swift`: the sound list and playback
- `Sources/AgentDock/MenuViews.swift`: the menu's volume slider and sound rows
- `Sources/AgentDock/PanelView.swift`, `Skins.swift`: the looks
- `Tests/AgentDockTests/`: the tests
- `scripts/build.sh`, `scripts/tests.sh`, `scripts/install-hooks.py`, `Install.command`, `Uninstall.command`
