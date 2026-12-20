// agent-dock-hook: Claude Code runs this (async) on hook events. It reads the event JSON on
// stdin, boils it down to a short summary (HookLine), and appends one line to
// ~/Library/Application Support/Claude Dock/events/<session_id>.jsonl.
// `--context` (SessionStart only, not async): print Agent Dock's note for Claude, if there is one.
// It must never get in Claude's way, so every failure path just exits 0.
import ClaudeProcess
import Darwin
import Foundation

let support = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Claude Dock", isDirectory: true)
let input = FileHandle.standardInput.readDataToEndOfFile()
guard let event = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] else { exit(0) }

let term = ClaudeProcess.claudeAbove(getppid())

if CommandLine.arguments.contains("--context") {
    // The app leaves the note only while "Ask Claude to report its steps" is on. Scripted runs
    // (claude -p, the Agent SDK) don't get it: a stray "⏱ 1/3" line would end up in their output.
    let note = (try? String(contentsOf: support.appendingPathComponent("claude-note.md"), encoding: .utf8)) ?? ""
    let interactive = term.tty != nil && term.claude.flatMap(ClaudeProcess.arguments).map { !ClaudeProcess.isScripted($0) } == true
    if let out = HookLine.sessionContext(event, note: note, interactive: interactive),
       let data = try? JSONSerialization.data(withJSONObject: out) {
        FileHandle.standardOutput.write(data)
    }
    exit(0)
}

let codex = CommandLine.arguments.contains("--codex")
if codex {
    guard term.tty != nil, let pid = term.claude, ClaudeProcess.info(pid)?.name == "codex",
          let args = ClaudeProcess.arguments(pid), ClaudeProcess.isCodexChat(args) else { exit(0) }
}
var summary = HookLine.make(event, ts: Date().timeIntervalSince1970, tty: term.tty, claudePID: term.claude)
if codex {
    summary["provider"] = "codex"
    summary.removeValue(forKey: "transcript_path")
}
guard var line = try? JSONSerialization.data(withJSONObject: summary) else { exit(0) }
line.append(0x0A)

HookLine.append(line, to: HookLine.fileName(summary["session_id"] as? String ?? "unknown"),
                in: support.appendingPathComponent("events", isDirectory: true))
exit(0)
