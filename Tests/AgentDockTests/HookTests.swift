import Foundation
import Testing
@testable import agent_dock_hook

/// The hook: turning Claude Code's event JSON into one short line.
struct HookTests {
    @Test func bashCommandsBecomeOneLine() {
        #expect(HookLine.summarize("Bash", ["command": "cd app\n  npm test\n\n"]) == "cd app ⏎ npm test")
        #expect(HookLine.summarize("Bash", ["description": "Run the tests"]) == "Run the tests")
    }

    @Test func toolSummaries() {
        #expect(HookLine.summarize("Edit", ["file_path": "/a/b/README.md"]) == "README.md")
        #expect(HookLine.summarize("NotebookEdit", ["notebook_path": "/x/plot.ipynb"]) == "plot.ipynb")
        #expect(HookLine.summarize("WebFetch", ["url": "https://example.com/a?b=c"]) == "example.com")
        #expect(HookLine.summarize("Grep", ["pattern": "TODO|FIXME"]) == "TODO|FIXME")
        #expect(HookLine.summarize("Skill", ["skill": "review"]) == "review")
        #expect(HookLine.summarize("AskUserQuestion", ["questions": [["question": "Which one?"], ["question": "And?"]]]) == "Which one?")
        // Unknown tools: the first familiar-looking field.
        #expect(HookLine.summarize("mcp__x__y", ["path": "/tmp/f", "name": "n"]) == "/tmp/f")
        #expect(HookLine.summarize("Mystery", nil) == "")
    }

    @Test func eventFilesAreForThisUserOnly() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("agent-dock-test-\(UUID().uuidString)/events")
        defer { try? fm.removeItem(at: dir.deletingLastPathComponent()) }
        func mode(_ url: URL) throws -> Int { (try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? -1 }
        let file = dir.appendingPathComponent("abc.jsonl")

        HookLine.append(Data("one\n".utf8), to: "abc.jsonl", in: dir)
        #expect(try mode(dir) == 0o700)
        #expect(try mode(file) == 0o600)

        // Files and folders from before, readable by everyone, are tightened by the next event.
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        HookLine.append(Data("two\n".utf8), to: "abc.jsonl", in: dir)
        #expect(try mode(dir) == 0o700)
        #expect(try mode(file) == 0o600)
        #expect(try String(contentsOf: file, encoding: .utf8) == "one\ntwo\n")
    }

    @Test func clipping() {
        #expect(HookLine.clip("  hello  ", 10) == "hello")
        #expect(HookLine.clip("abcdef", 3) == "abc…")
        #expect(HookLine.oneLine(String(repeating: "x", count: 300), 140).count == 141)
    }

    @Test func eventLineKeepsWhatTheAppNeeds() {
        let event: [String: Any] = [
            "session_id": "abc-123", "hook_event_name": "PreToolUse", "cwd": "/w/proj",
            "tool_name": "Bash", "tool_input": ["command": "swift build"], "agent_id": "sub-1",
            "last_assistant_message": String(repeating: "y", count: 2000), "transcript_path": "",
            "secret_field": "not copied",
        ]
        let line = HookLine.make(event, ts: 42, tty: "/dev/ttys003", claudePID: 777)
        #expect(line["ts"] as? Double == 42)
        #expect(line["session_id"] as? String == "abc-123")
        #expect(line["event"] as? String == "PreToolUse")
        #expect(line["detail"] as? String == "swift build")
        #expect(line["subagent"] as? Bool == true)
        #expect(line["tty"] as? String == "/dev/ttys003")
        #expect(line["claude_pid"] as? Int == 777)
        #expect((line["last_message"] as? String)?.count == 1201)
        #expect(line["transcript_path"] == nil)   // empty strings are left out
        #expect(line["secret_field"] == nil)
        #expect(line["tool_input"] == nil)        // only the summary is kept
    }

    @Test func theNoteGoesOnlyToChatsInATerminal() {
        let start: [String: Any] = ["hook_event_name": "SessionStart", "source": "startup", "session_id": "s1"]
        let out = HookLine.sessionContext(start, note: "Report your steps.\n", interactive: true)
        let inner = out?["hookSpecificOutput"] as? [String: Any]
        #expect(inner?["hookEventName"] as? String == "SessionStart")
        #expect(inner?["additionalContext"] as? String == "Report your steps.")
        #expect(HookLine.sessionContext(start, note: "Report your steps.", interactive: false) == nil)   // claude -p
        #expect(HookLine.sessionContext(start, note: "  ", interactive: true) == nil)                     // option off
        var sub = start
        sub["agent_id"] = "a1"
        #expect(HookLine.sessionContext(sub, note: "Report your steps.", interactive: true) == nil)       // a subagent
    }

    @Test func eventFileNamesAreAlwaysPlain() {
        #expect(HookLine.fileName("0b9c-41aa") == "0b9c-41aa.jsonl")
        #expect(HookLine.fileName("../../etc/x y") == "______etc_x_y.jsonl")
    }
}
