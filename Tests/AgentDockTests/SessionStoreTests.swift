import Foundation
import Testing
@testable import AgentDock

/// Merging hooks, tab titles and transcripts into one status per tab: what's flagged, what peeks,
/// what makes a sound.
@MainActor
final class SessionStoreTests {
    let tty = "/dev/ttys001"
    let store = SessionStore()
    var cues: [SessionStore.Cue] = []

    init() {
        store.onCue = { [unowned self] in self.cues.append($0) }
    }

    /// One pass: the hook state so far, the tab's title, and when.
    func pass(_ events: [[String: Any]], title: String?, at t: Double, looking: Bool = false,
              interrupt: Double? = nil, codex: Bool = false) {
        let tabs = title.map { [TermTab(windowID: 1, tabIndex: 1, frontmost: true, selected: looking, tty: tty, title: $0)] } ?? []
        let snap = SessionStore.Snap(codex: codex ? [tty] : [], ttys: [tty: 100], hooks: events.isEmpty ? [:] : [tty: hook(events)],
                                     interrupts: interrupt.map { [tty: $0] } ?? [:],
                                     scan: TerminalBridge.ScanResult(tabs: tabs, error: nil))
        store.merge(snap, terminalFront: looking, now: Date(timeIntervalSince1970: t))
    }

    var session: Session { store.sessions[0] }
    let bash: [String: Any] = ["tool_name": "Bash", "detail": "rm -rf out"]

    @Test func codexSharedServerWithoutHooks() {
        pass([], title: "workspace", at: 1000, codex: true)
        #expect(session.status == .idle)
        pass([], title: "⠋ workspace", at: 1001, codex: true)
        #expect(session.status == .working)
        #expect(session.name == "workspace")
        #expect(session.isCodex)
        pass([], title: "⠹ workspace", at: 1002, codex: true)
        #expect(session.status == .working)
        pass([], title: "workspace", at: 1003, codex: true)
        #expect(session.status == .done)
    }

    @Test func approvalFlagsPeeksAndCues_thenClearsWhenTheTitleSpinsAgain() {
        var events = [ev("SessionStart", 1000)]
        pass(events, title: "✳ proj", at: 1001)
        events.append(ev("PermissionRequest", 1010, bash))
        pass(events, title: "✳ proj", at: 1011)
        #expect(session.status == .approval)
        #expect(session.detail == "Bash: rm -rf out")
        #expect(session.needsYou)
        #expect(store.peekSessions.map(\.id) == [tty])
        #expect(cues == [.needsYou])
        // You approved it in Terminal: Claude starts working again before any hook says so.
        pass(events, title: "◐ proj", at: 1013)
        #expect(session.status == .working)
        #expect(!session.needsYou)
        #expect(cues == [.needsYou])
    }

    @Test func rejectedApprovalShowsYouSaidNo() {
        let events = [ev("UserPromptSubmit", 1000), ev("PreToolUse", 1009, bash), ev("PermissionRequest", 1010, bash)]
        pass(events, title: "✳ proj", at: 1010.5)
        pass(events, title: "✳ proj", at: 1013, interrupt: 1012)
        #expect(session.status == .idle)
        #expect(session.detail == "You said no")
        #expect(!session.needsYou)
    }

    @Test func doneStaysFlaggedUntilYouLookAtTheTab() {
        var events = [ev("UserPromptSubmit", 1000)]
        pass(events, title: "◐ proj", at: 1001)
        events.append(ev("Stop", 1005, ["last_message": "## Summary\n- All tests pass."]))
        pass(events, title: "✳ proj", at: 1006)
        #expect(session.status == .done)
        #expect(session.detail == "Summary")
        #expect(session.needsYou)
        #expect(cues == [.finished])
        pass(events, title: "✳ proj", at: 1007, looking: true)
        #expect(session.needsYou)    // a glance while switching tabs doesn't count
        pass(events, title: "✳ proj", at: 1008, looking: true)
        #expect(!session.needsYou)
    }

    @Test func whatWasAlreadyThereAtLaunchIsNotFlagged() {
        pass([ev("Stop", 900, ["last_message": "Done"])], title: "✳ proj", at: 1000)
        #expect(session.status == .done)
        #expect(!session.needsYou)
        #expect(cues.isEmpty)
    }

    @Test func aFinishReportedTwiceMakesOneSound() {
        var events = [ev("UserPromptSubmit", 1000)]
        pass(events, title: "◐ proj", at: 1001)
        pass(events, title: "✳ proj", at: 1010)   // title went idle, no Stop yet
        pass(events, title: "✳ proj", at: 1014)   // still none after 3 s: call it finished
        #expect(session.status == .done)
        events.append(ev("Stop", 1014.5, ["last_message": "Done"]))
        pass(events, title: "✳ proj", at: 1015)
        #expect(session.detail == "Done")
        #expect(cues == [.finished])
    }

    @Test(arguments: [true, false])
    func theTabYouAreLookingAtMakesASoundOnlyIfAllowed(forViewedTab: Bool) {
        store.cuesForViewedTab = forViewedTab
        var events = [ev("UserPromptSubmit", 1000)]
        pass(events, title: "◐ proj", at: 1001, looking: true)
        events.append(ev("Stop", 1005, ["last_message": "Done"]))
        pass(events, title: "✳ proj", at: 1006, looking: true)
        #expect(session.status == .done)
        #expect(store.peekSessions.isEmpty)
        #expect(cues == (forViewedTab ? [.finished] : []))
        // Off in another app: the next question makes a sound either way.
        events += [ev("UserPromptSubmit", 1010), ev("PermissionRequest", 1012, bash)]
        pass(events, title: "✳ proj", at: 1013, looking: false)
        #expect(session.status == .approval)
        #expect(cues == (forViewedTab ? [.finished, .needsYou] : [.needsYou]))
    }

    @Test func aSilencedFinishIsNotRepeatedByItsEcho() {
        store.cuesForViewedTab = false
        var events = [ev("UserPromptSubmit", 1000)]
        pass(events, title: "◐ proj", at: 1001, looking: true)
        pass(events, title: "✳ proj", at: 1010, looking: true)
        pass(events, title: "✳ proj", at: 1014, looking: true)   // finished, by the title
        events.append(ev("Stop", 1014.5, ["last_message": "Done"]))
        pass(events, title: "✳ proj", at: 1015)                  // the Stop hook, after you've switched away
        #expect(session.detail == "Done")
        #expect(cues.isEmpty)
    }

    @Test func escWhileWorkingIsNotAFinish() {
        let events = [ev("UserPromptSubmit", 1000)]
        pass(events, title: "◐ proj", at: 1001)
        pass(events, title: "✳ proj", at: 1010)
        pass(events, title: "✳ proj", at: 1014, interrupt: 1009.5)
        #expect(session.status == .idle)
        #expect(session.detail == "Interrupted")
        #expect(!session.needsYou)
        #expect(cues.isEmpty)
    }

    @Test func dismissedAskStopsPeekingButStaysListed_andANewAskPeeksAgain() {
        var events = [ev("SessionStart", 1000)]
        pass(events, title: "✳ proj", at: 1001)
        events.append(ev("PermissionRequest", 1010, bash))
        pass(events, title: "✳ proj", at: 1011)
        store.dismiss([tty])
        #expect(session.quiet)
        #expect(session.needsYou)
        #expect(store.peekSessions.isEmpty)
        #expect(store.undoLabel == "Bring back \u{201C}proj\u{201D}")
        store.undoDismiss()
        #expect(store.peekSessions.count == 1)

        store.dismiss([tty])
        pass(events, title: "✳ proj", at: 1012)
        #expect(store.peekSessions.isEmpty)       // still dismissed on the next pass
        events += [ev("PostToolUse", 1013, bash), ev("PermissionRequest", 1014, ["tool_name": "Bash", "detail": "git push"])]
        pass(events, title: "✳ proj", at: 1015)
        #expect(store.peekSessions.count == 1)
        #expect(store.undoLabel == nil)           // what was dismissed is gone
        #expect(cues == [.needsYou, .needsYou])
    }

    @Test func dismissedDoneCountsAsSeen() {
        var events = [ev("UserPromptSubmit", 1000)]
        pass(events, title: "◐ proj", at: 1001)
        events.append(ev("Stop", 1005, ["last_message": "Done"]))
        pass(events, title: "✳ proj", at: 1006)
        store.dismiss([tty])
        #expect(!session.needsYou)
        pass(events, title: "✳ proj", at: 1007)
        #expect(!session.needsYou)
        store.undoDismiss()
        #expect(session.needsYou)
    }

    @Test func withoutHooksTheTitleStillShowsWorkingAndDone() {
        pass([], title: "◐ Refactor billing", at: 1000)
        #expect(session.status == .working)
        #expect(session.name == "Refactor billing")
        #expect(!session.hooked)
        pass([], title: "✳ Refactor billing", at: 1005)
        #expect(session.status == .done)
        #expect(session.needsYou)
        #expect(cues == [.finished])
    }

    /// "Close this tab" is offered only for a session in a Terminal tab (not another terminal app).
    @Test func knowsWhetherTheSessionIsInATerminalTab() {
        pass([], title: "✳ proj", at: 1000)
        #expect(session.inTerminal)
        pass([], title: nil, at: 1001)
        #expect(!session.inTerminal)
    }

    @Test func peekOrderIsMostUrgentFirst() {
        let other = "/dev/ttys002"
        let a = hook([ev("Stop", 1005, ["last_message": "Done"])])
        let b = hook([ev("PermissionRequest", 1006, bash, tty: other)])
        let tabs = [TermTab(windowID: 1, tabIndex: 1, frontmost: true, selected: false, tty: tty, title: "✳ a"),
                    TermTab(windowID: 1, tabIndex: 2, frontmost: true, selected: false, tty: other, title: "✳ b")]
        func snap(_ hooks: [String: HookSession]) -> SessionStore.Snap {
            SessionStore.Snap(ttys: [tty: 100, other: 101], hooks: hooks, interrupts: [:],
                              scan: TerminalBridge.ScanResult(tabs: tabs, error: nil))
        }
        store.merge(snap([:]), terminalFront: false, now: Date(timeIntervalSince1970: 1000))
        store.merge(snap([tty: a, other: b]), terminalFront: false, now: Date(timeIntervalSince1970: 1007))
        #expect(store.sessions.map(\.name) == ["a", "b"])            // panel: tab order
        #expect(store.peekSessions.map(\.name) == ["b", "a"])        // peek: approval before done
        #expect(cues == [.needsYou])                                 // the more urgent of the two
    }
}
