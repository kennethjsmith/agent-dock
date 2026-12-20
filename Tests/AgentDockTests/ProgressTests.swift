import Foundation
import Testing
@testable import AgentDock

/// The progress estimate: Claude's "⏱ 2/5" lines, past turn lengths, and the bar and time drawn from them.
struct ProgressTests {
    /// 20 past turns: 10 s, 20 s, … 200 s.
    let history = (1...20).map { Double($0) * 10 }
    let t0 = Date(timeIntervalSince1970: 1000)

    @Test func stepMarkersAreReadAtTheStartOfALineOnly() {
        #expect(Steps.parse("⏱ 2/5\nEditing the parser next.", at: 1) == Steps(done: 2, total: 5, at: 1))
        #expect(Steps.parse("`⏱ 0/3` planning", at: 1)?.total == 3)
        #expect(Steps.parse("**⏱ 4 / 9**", at: 1)?.done == 4)
        #expect(Steps.parse("⏱️ 1/2", at: 1)?.done == 1)                       // with the emoji variation selector
        #expect(Steps.parse("⏱ 1/4\nlater\n⏱ 2/4", at: 1)?.done == 2)          // the last one counts
        #expect(Steps.parse("⏱ 6/5", at: 1)?.total == 6)                       // more done than planned: the plan grew
        #expect(Steps.parse("start with a line like `⏱ 2/6`", at: 1) == nil)  // mentioned, not reported
        #expect(Steps.parse("⏱ ~6 steps", at: 1) == nil)
        #expect(Steps.parse("⏱ 2/0", at: 1) == nil)
    }

    @Test func historyBarFollowsHowManyPastTurnsWereDoneByNow() {
        #expect(Estimate.cdf(0, history) == 0)
        #expect(abs(Estimate.cdf(100, history) - 0.5) < 0.001)   // half the turns took ≤ 100 s
        #expect(abs(Estimate.cdf(105, history) - 0.525) < 0.001) // creeps between them
        #expect(Estimate.cdf(500, history) == 1)
        #expect(Estimate.remaining(after: 0, history) == 110)    // median of everything
        #expect(Estimate.remaining(after: 100, history) == 60)   // of the turns that ran past 100 s: median 160 s
        #expect(Estimate.remaining(after: 185, history) == nil)  // only 2 ever ran this long
    }

    @Test func historyEstimate() {
        let e = Estimate.make(turnStart: t0, steps: nil, history: history, now: t0.addingTimeInterval(100))
        #expect(e?.steps == nil)
        #expect(e?.remaining == 60)
        #expect(e?.label() == "~1m left")
        let late = Estimate.make(turnStart: t0, steps: nil, history: history, now: t0.addingTimeInterval(900))
        #expect(late?.long == true)
        #expect(late?.fraction == 0.97)                          // a guess never fills the bar
        #expect(late?.label() == "running long")
        // Too few past turns to say anything; not working, nothing at all.
        #expect(Estimate.make(turnStart: t0, steps: nil, history: [10, 20, 30], now: t0.addingTimeInterval(5)) == nil)
        #expect(Estimate.make(turnStart: nil, steps: nil, history: history, now: t0) == nil)
    }

    @Test func claudesStepsSetTheBarAndThePace() {
        // 2 of 5 done after 120 s: 60 s a step, 3 to go, 30 s into the third.
        let steps = Steps(done: 2, total: 5, at: 1120)
        let e = Estimate.make(turnStart: t0, steps: steps, history: [], now: Date(timeIntervalSince1970: 1150))
        #expect(e?.remaining == 150)
        #expect(abs((e?.fraction ?? 0) - 2.5 / 5) < 0.001)
        #expect(e?.label() == "2/5 · ~3m")
        // Nothing done yet: no pace, so the time comes from history (if there's enough).
        let start = Estimate.make(turnStart: t0, steps: Steps(done: 0, total: 4, at: 1005), history: history,
                                  now: t0.addingTimeInterval(100))
        #expect(start?.fraction == 0)
        #expect(start?.label() == "0/4 · ~1m")
        // All done, still wrapping up.
        let end = Estimate.make(turnStart: t0, steps: Steps(done: 4, total: 4, at: 1200), history: [], now: Date(timeIntervalSince1970: 1210))
        #expect(end?.fraction == 1)
        #expect(end?.label() == "4/4 · <1m")
        // A count from an earlier turn doesn't count.
        let old = Estimate.make(turnStart: t0, steps: Steps(done: 3, total: 4, at: 900), history: history, now: t0.addingTimeInterval(10))
        #expect(old?.steps == nil)
    }

    // MARK: Where the numbers come from

    @Test func aPromptedTurnIsTimedFromPromptToStop() {
        var h = HookSession(id: "s1")
        #expect(h.apply(ev("UserPromptSubmit", 1000)) == nil)
        #expect(h.turnStart == 1000)
        h.apply(ev("PreToolUse", 1005, ["tool_name": "Bash"]))
        #expect(h.apply(ev("Stop", 1090, ["last_message": "Done"])) == Turn(session: "s1", start: 1000, length: 90))
        #expect(h.turnStart == nil)
        // A background agent finishing wakes Claude up again: a new stretch of work, but no prompt to time.
        h.apply(ev("PreToolUse", 1200, ["tool_name": "Read"]))
        #expect(h.turnStart == 1200)
        #expect(h.apply(ev("Stop", 1230)) == nil)
        // A turn that fails isn't one to learn from.
        h.apply(ev("UserPromptSubmit", 1300))
        #expect(h.apply(ev("StopFailure", 1302, ["error": "rate_limit"])) == nil)
        h.apply(ev("Stop", 1310))
        #expect(h.promptTS == nil)
    }

    @Test func eventLogHandsOverEachFinishedTurnOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dock-turns-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lines = [ev("UserPromptSubmit", 1000), ev("Stop", 1042)].map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }
        try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("s1.jsonl"), atomically: true, encoding: .utf8)
        let log = EventLog(dir: dir)
        log.poll()
        #expect(log.takeTurns() == [Turn(session: "s1", start: 1000, length: 42)])
        log.poll()
        #expect(log.takeTurns().isEmpty)
    }

    @Test func historyKeepsEachTurnOnceAndSurvivesARestart() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dock-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let h = TurnHistory(file: file)
        let a = Turn(session: "s1", start: 1000, length: 42), b = Turn(session: "s2", start: 1000, length: 7)
        #expect(h.add([a, b]))
        #expect(!h.add([a]))                                                    // seen it
        #expect(!h.add([Turn(session: "s3", start: 1, length: 0.5)]))          // too short to be real
        #expect(!h.add([Turn(session: "s4", start: 1, length: 3 * 3600)]))     // waiting on you, not working
        #expect(h.sorted == [7, 42])
        #expect(TurnHistory(file: file).sorted == [7, 42])
    }

    @Test func transcriptStepsComeOnlyFromClaudesOwnMessages() {
        func entry(_ type: String, _ text: String, ts: String, sidechain: Bool = false) -> String {
            let o: [String: Any] = ["type": type, "isSidechain": sidechain, "timestamp": ts,
                                    "message": ["role": "assistant", "content": [["type": "text", "text": text]]]]
            return String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!
        }
        let lines = [
            entry("assistant", "⏱ 1/4\nReading the code first.", ts: "2026-12-01T10:00:00.000Z"),
            entry("api-request-blob", "⏱ 3/4", ts: "2026-12-01T10:00:05.000Z"),          // a copy sent back to the API
            entry("assistant", "⏱ 9/9", ts: "2026-12-01T10:00:06.000Z", sidechain: true),  // a subagent
            entry("assistant", "Next I'll mention ⏱ 2/4 mid-sentence.", ts: "2026-12-01T10:00:07.000Z"),
        ]
        let tail = TranscriptCheck.scan(Data((lines.joined(separator: "\n") + "\n").utf8))
        #expect(tail.steps?.done == 1)
        #expect(tail.steps?.total == 4)
        #expect(tail.steps?.at == ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z")?.timeIntervalSince1970)
        #expect(tail.interrupt == nil)
    }

    @MainActor @Test func workingSessionsCarryTheirTurnAndSteps() {
        let store = SessionStore()
        let tty = "/dev/ttys001"
        let events = [ev("UserPromptSubmit", 1000), ev("PreToolUse", 1010, ["tool_name": "Bash", "detail": "make"])]
        let tab = TermTab(windowID: 1, tabIndex: 1, frontmost: true, selected: false, tty: tty, title: "◐ proj")
        let snap = SessionStore.Snap(ttys: [tty: 100], hooks: [tty: hook(events)], interrupts: [:],
                                     scan: TerminalBridge.ScanResult(tabs: [tab], error: nil),
                                     steps: [tty: Steps(done: 1, total: 3, at: 1020)],
                                     turns: [Turn(session: "old", start: 500, length: 75)])
        store.merge(snap, terminalFront: false, now: Date(timeIntervalSince1970: 1030))
        #expect(store.sessions[0].turnStart == Date(timeIntervalSince1970: 1000))
        #expect(store.sessions[0].steps?.done == 1)
        #expect(store.turnLengths == [75])
    }
}
