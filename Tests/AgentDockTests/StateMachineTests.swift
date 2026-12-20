import Foundation
import Testing
@testable import AgentDock

func ev(_ event: String, _ ts: Double, _ extra: [String: Any] = [:], session: String = "s1",
        tty: String = "/dev/ttys001") -> [String: Any] {
    var o: [String: Any] = ["event": event, "ts": ts, "session_id": session, "tty": tty]
    o.merge(extra) { $1 }
    return o
}

func hook(_ events: [[String: Any]], id: String = "s1") -> HookSession {
    var h = HookSession(id: id)
    for e in events { h.apply(e) }
    return h
}

/// What the hook events say a session is doing.
struct StateMachineTests {
    @Test func toolUseMeansWorking() {
        let h = hook([ev("UserPromptSubmit", 1), ev("PreToolUse", 2, ["tool_name": "Bash", "detail": "npm test"])])
        #expect(h.activity == .working)
        #expect(h.activityDetail == "Bash: npm test")
        #expect(h.pending == nil)
    }

    @Test func approvalWaitsUntilTheToolRuns() {
        let bash: [String: Any] = ["tool_name": "Bash", "detail": "rm -rf out"]
        var h = hook([ev("PreToolUse", 1, bash), ev("PermissionRequest", 2, bash)])
        #expect(h.pending?.status == .approval)
        #expect(h.pending?.detail == "Bash: rm -rf out")
        // A different Bash command finishing (say, a subagent's) doesn't answer it.
        h.apply(ev("PostToolUse", 3, ["tool_name": "Bash", "detail": "ls"]))
        #expect(h.pending != nil)
        h.apply(ev("PostToolUse", 4, bash))
        #expect(h.pending == nil)
    }

    @Test func questionsAndPlans() {
        var h = hook([ev("PreToolUse", 1, ["tool_name": "AskUserQuestion", "detail": "Tabs or spaces?"]),
                      ev("PermissionRequest", 2, ["tool_name": "AskUserQuestion"])])
        #expect(h.pending?.status == .question)   // not turned into an approval
        #expect(h.pending?.detail == "Tabs or spaces?")
        h.apply(ev("PostToolUse", 3, ["tool_name": "AskUserQuestion"]))
        h.apply(ev("PreToolUse", 4, ["tool_name": "ExitPlanMode"]))
        #expect(h.pending?.status == .plan)
    }

    @Test func notificationsOpenAndCloseAsks() {
        var h = hook([ev("Notification", 1, ["notification_type": "permission_prompt", "message": "Claude needs your permission"])])
        #expect(h.pending?.status == .approval)
        #expect(h.pending?.detail == "Claude needs your permission")
        h = hook([ev("Notification", 1, ["notification_type": "elicitation_dialog"])])
        #expect(h.pending?.status == .question)
        h.apply(ev("Notification", 2, ["notification_type": "elicitation_complete"]))
        #expect(h.pending == nil)
    }

    @Test func stopAndStopFailure() {
        var h = hook([ev("PermissionRequest", 1, ["tool_name": "Bash"]),
                      ev("Stop", 2, ["last_message": "All tests pass."])])
        #expect(h.pending == nil)
        #expect(h.activity == .done)
        #expect(h.activityDetail == "All tests pass.")
        h.apply(ev("StopFailure", 3, ["error": "rate_limit", "error_details": "Too many requests"]))
        #expect(h.activity == .error)
        #expect(h.activityDetail == "rate limit: Too many requests")
    }

    @Test func lateLinesAreIgnored() {
        // Hooks run async, so an older line can land after a newer one.
        let h = hook([ev("Stop", 5, ["last_message": "Done"]), ev("PreToolUse", 4, ["tool_name": "Read"])])
        #expect(h.activity == .done)
    }

    @Test func escDuringAToolIsAnInterrupt() {
        let h = hook([ev("PreToolUse", 1, ["tool_name": "Bash"]),
                      ev("PostToolUseFailure", 2, ["tool_name": "Bash", "is_interrupt": true])])
        #expect(h.activity == .idle)
        #expect(h.activityDetail == "Interrupted")
    }

    @Test func mcpToolNamesAreShortened() {
        #expect(HookSession.toolText("mcp__claude_ai_Slack__send_message", "general") == "Slack send_message: general")
        #expect(HookSession.toolText("mcp__github__create_pull_request", "") == "github create_pull_request")
        #expect(HookSession.toolText(nil, "plain") == "plain")
    }

    @Test func eventLogReadsIncrementallyAndPicksTheLiveSessionPerTab() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dock-events-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func line(_ o: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: o) + Data([0x0A]) }

        let old = dir.appendingPathComponent("old.jsonl")
        try (line(ev("SessionStart", 1, session: "old")) + line(ev("SessionEnd", 2, session: "old"))).write(to: old)
        let cur = dir.appendingPathComponent("cur.jsonl")
        let second = line(ev("Stop", 4, ["last_message": "Done"], session: "cur"))
        // The second line is only half written when the app first reads the file.
        try (line(ev("UserPromptSubmit", 3, session: "cur")) + second.prefix(10)).write(to: cur)

        let log = EventLog(dir: dir)
        log.poll()
        #expect(log.latestByTTY()["/dev/ttys001"]?.id == "cur")
        #expect(log.latestByTTY()["/dev/ttys001"]?.activity == .working)

        let fh = try FileHandle(forWritingTo: cur)
        try fh.seekToEnd()
        try fh.write(contentsOf: second.dropFirst(10))
        try fh.close()
        log.poll()
        #expect(log.latestByTTY()["/dev/ttys001"]?.activity == .done)
        #expect(log.sessions["old"]?.ended == true)
    }
}
