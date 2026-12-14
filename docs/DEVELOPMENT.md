# Developing Claude Dock

How detection works is in the [README](../README.md#how-it-knows).

## Build and test

```sh
swift build
scripts/tests.sh                             # the tests (Swift Testing); extra arguments go to swift test
scripts/tests.sh --filter SessionStore
.build/debug/ClaudeDock --dump 5             # print what detection sees, once a second
.build/debug/ClaudeDock --snapshot <dir>     # render every skin (panel + peek tabs) to PNGs
.build/debug/ClaudeDock --snapshot <dir> --large
.build/debug/ClaudeDock --snapshot <dir> --wallpaper <image>   # with that picture behind, for screenshots
.build/debug/ClaudeDock --focus /dev/ttys003 # bring that tab forward
.build/debug/ClaudeDock --quit /dev/ttys003  # end the claude on that terminal (add --close to close its tab)
.build/debug/ClaudeDock --swipe-test         # its own dock: fakes drags, swipes and × clicks on
                                             # whatever starts peeking, prints what's left each time
```

`scripts/tests.sh` exists because with only the Command Line Tools installed (no Xcode), plain
`swift test` can't find Swift Testing's macro plugin; the script points the compiler at it. The tests
cover the hook's summaries, the event state machine, how hooks, tab titles and transcripts merge into
one status (including what's flagged, what peeks and what makes a sound), dismissing and bringing back,
tab-title parsing, text formatting, the peek tabs' animation and gestures, panel and peek layout, process
detection and command lines, the check before a chat is quit, the progress estimate (step counts, turn
history, the bar and the time left), who gets the step-count note, the sound menu's ▶, and
`install-hooks.py` (run against a throwaway home folder).

## Files

- `Sources/ClaudeProcess/`: finding claude processes and their terminals (used by the app and the hook)
- `Sources/ClaudeDockHook/`: the hook (`HookLine.swift`: stdin JSON → one summarized line)
- `Sources/ClaudeDock/EventLog.swift`: reads event files; per-session state machine
- `Sources/ClaudeDock/TranscriptCheck.swift`: spots rejections, Esc and step counts in the transcript
- `Sources/ClaudeDock/Progress.swift`: step counts, turn history, the estimate, the note for Claude
- `Sources/ClaudeDock/TerminalBridge.swift`: Apple Events to Terminal
- `Sources/ClaudeDock/SessionStore.swift`: merges it all; attention/seen logic; sound cues
- `Sources/ClaudeDock/DockController.swift`: windows, edge reveal, peek strip, clicks, swipes, menu
- `Sources/ClaudeDock/PeekMotion.swift`: peek tab animation timing, gesture thresholds and layout
- `Sources/ClaudeDock/Sounds.swift`: the sound list and playback
- `Sources/ClaudeDock/MenuViews.swift`: the menu's volume slider and sound rows
- `Sources/ClaudeDock/PanelView.swift`, `Skins.swift`: the looks
- `Tests/ClaudeDockTests/`: the tests
- `scripts/build.sh`, `scripts/tests.sh`, `scripts/install-hooks.py`, `Install.command`, `Uninstall.command`
