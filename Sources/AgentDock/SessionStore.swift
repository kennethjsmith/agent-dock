import AppKit
import ClaudeProcess
import Combine

/// Once a second: find every running claude, read hook events, Terminal tab titles and
/// transcripts, and boil it all down to one status per tab.
@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var automationBlocked = false
    /// Your past turn lengths, sorted, for the progress estimates.
    @Published private(set) var turnLengths: [Double] = []

    /// Something just happened that's worth a sound: a turn finished (or failed), or Claude is waiting on you.
    enum Cue { case finished, needsYou }
    /// Called at most once a second, with the most urgent cue of that second.
    var onCue: (@MainActor (Cue) -> Void)?
    /// False: a session in the tab you're looking at makes no sound (it doesn't peek out either).
    var cuesForViewedTab = true

    /// Sessions that should peek out from the edge: flagged, not dismissed, and not the tab you're looking at.
    var peekSessions: [Session] {
        sessions.filter { $0.needsYou && !$0.isViewed && !$0.quiet }
            .sorted { ($0.status.priority, $0.since) < ($1.status.priority, $1.since) }
    }
    var workingCount: Int { sessions.filter { $0.status == .working }.count }
    var needsYouCount: Int { sessions.filter { $0.needsYou }.count }

    private struct Track {
        var status: Status = .idle
        var statusTS: Double = 0
        var since = Date()
        var seen = true
        var viewedSince: Date?
        var lastTitleWorking: Bool?
        var titleWorkingSince: Date?
        var titleIdleSince: Date?
        var titleDoneAt: Date?
        var resolvedAsk: Double?
        var sinceKnown = false
        var quiet = false
        var cuedAt: Date?
    }

    struct Snap {
        var codex: Set<String> = []
        var ttys: [String: pid_t]
        var hooks: [String: HookSession]
        var interrupts: [String: Double]
        var scan: TerminalBridge.ScanResult
        var steps: [String: Steps] = [:]
        var turns: [Turn] = []
        /// Chats on other Macs (by their keys, see RemoteMerge) ...
        var remote: [String: RemoteRef] = [:]
        /// ... and those first seen in a connection's first report: already there, so no sound or flag for them.
        var initial: Set<String> = []
    }

    private let history: TurnHistory
    private let terminal = TerminalBridge()
    private let log = EventLog()
    private let scanner = ClaudeScanner()
    /// One connection per other Mac in the remoteHosts setting (Remote.swift).
    let feeds: [RemoteFeed]
    private var remoteRefs: [String: RemoteRef] = [:]
    private let io = DispatchQueue(label: "agent-dock.io", qos: .utility)
    private var tracks: [String: Track] = [:]
    /// Terminal device → the claude running on it, as of the last scan.
    private var pids: [String: pid_t] = [:]
    private var timer: Timer?
    private let dictationFocus = DictationFocus()
    private var busy = false
    private var firstPass = true
    /// The last dismissal, for "Bring back": which tabs, and the status event each one was showing.
    private var lastDismissed: [(tty: String, ts: Double)] = []

    /// history: where past turn lengths are kept. The default keeps them in memory only.
    /// remotes: SSH hosts whose tmux chats opened from this Mac are shown too.
    init(history: TurnHistory = TurnHistory(file: nil), remotes: [String] = []) {
        self.history = history
        turnLengths = history.sorted
        feeds = remotes.map { RemoteFeed(host: $0) }
    }

    func start() {
        dictationFocus.start()
        feeds.forEach { $0.start() }
        tick()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func focus(_ s: Session) {
        if var tr = tracks[s.tty] {
            tr.seen = true
            tracks[s.tty] = tr
        }
        if let i = sessions.firstIndex(where: { $0.id == s.id }), !sessions[i].status.isAsk {
            sessions[i].needsYou = false
        }
        if let r = remoteRefs[s.tty] {
            // The tab here that has its tmux session open, and that pane in tmux.
            if let local = r.localTTY { terminal.focus(tty: local) }
            feeds.first { $0.host == r.host }?.send("focus \(r.pane)")
            return
        }
        terminal.focus(tty: s.tty)
    }

    /// End this chat with SIGTERM, which Claude Code handles by putting the terminal back as it found it and
    /// exiting (`claude --resume` picks the chat up again). closeTab: then close its Terminal tab, once Claude
    /// has gone (or after 5 seconds; Terminal asks first if something is still running in it).
    func quit(_ s: Session, closeTab: Bool) {
        if let r = remoteRefs[s.tty] {   // the other Mac's feed checks it's still that claude, then ends it
            feeds.first { $0.host == r.host }?.send("quit \(r.tty) \(r.pid)")
            return
        }
        guard let pid = pids[s.tty] else { return }
        let tty = s.tty, terminal = self.terminal
        DispatchQueue.global(qos: .userInitiated).async {
            Self.endChat(pid, on: tty, closeTab: closeTab, terminal: terminal)
        }
    }

    /// quit(), given the claude's pid. Blocks for up to 5 seconds when closing the tab: call off the main thread.
    nonisolated static func endChat(_ pid: pid_t, on tty: String, closeTab: Bool, terminal: TerminalBridge) {
        // The pid comes from a scan up to a second old: make sure it's still this tab's claude.
        guard ClaudeProcess.isClaude(pid, on: tty) else { return }
        kill(pid, SIGTERM)
        guard closeTab else { return }
        let deadline = Date().addingTimeInterval(5)
        while ClaudeProcess.isClaude(pid, on: tty) && Date() < deadline { usleep(100_000) }
        terminal.close(tty: tty)
    }

    /// Swiped away without going to the tab. A finished or failed turn counts as seen. An ask stops
    /// peeking out but stays flagged in the panel until it's answered; a new ask peeks out again.
    func dismiss(_ ids: [String]) {
        var undo: [(tty: String, ts: Double)] = []
        for id in ids {
            guard var tr = tracks[id], let i = sessions.firstIndex(where: { $0.id == id }), sessions[i].needsYou else { continue }
            if sessions[i].status.isAsk {
                tr.quiet = true
                sessions[i].quiet = true
            } else {
                tr.seen = true
                sessions[i].needsYou = false
            }
            tracks[id] = tr
            undo.append((id, tr.statusTS))
        }
        if !undo.isEmpty { lastDismissed = undo }
    }

    /// Dismissed sessions that are still showing the same thing they were dismissed for.
    private var undoable: [Session] {
        lastDismissed.compactMap { d in
            guard let tr = tracks[d.tty], tr.statusTS == d.ts, tr.status.wantsAttention,
                  tr.status.isAsk ? tr.quiet : tr.seen, let s = sessions.first(where: { $0.id == d.tty }) else { return nil }
            return s
        }
    }

    var undoLabel: String? {
        let u = undoable
        if u.count == 1 { return "Bring back \u{201C}\(u[0].name)\u{201D}" }
        return u.count > 1 ? "Bring back \(u.count) dismissed" : nil
    }

    func undoDismiss() {
        for s in undoable {
            guard var tr = tracks[s.tty], let i = sessions.firstIndex(where: { $0.id == s.id }) else { continue }
            if s.status.isAsk {
                tr.quiet = false
                sessions[i].quiet = false
            } else {
                tr.seen = false
                sessions[i].needsYou = true
            }
            tracks[s.tty] = tr
        }
        lastDismissed = []
    }

    private func tick() {
        guard !busy else { return }
        busy = true
        let terminalIDs = [TerminalBridge.bundleID, TerminalBridge.iTermID]
        let front = terminalIDs.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
        let running = terminalIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
        let log = self.log, terminal = self.terminal, scanner = self.scanner, feeds = self.feeds
        let dictation = dictationFocus
        io.async {
            let procs = ClaudeProcess.all()
            let ttys = scanner.scan(procs)
            log.poll()
            let codex = Set(procs.compactMap { $0.name == "codex" ? $0.pid : nil })
            let hooks = log.latestByTTY().filter { tty, hook in
                guard let pid = ttys[tty] else { return false }
                return codex.contains(pid) ? hook.codexPID == pid : hook.codexPID == nil
            }
            var interrupts: [String: Double] = [:]
            var steps: [String: Steps] = [:]
            for (tty, h) in hooks where ttys[tty] != nil && (h.pending != nil || h.activity == .working) {
                guard let path = h.transcript else { continue }
                let tail = TranscriptCheck.tail(path: path)
                interrupts[tty] = tail.interrupt
                steps[tty] = tail.steps
            }
            let remote = feeds.compactMap { $0.take() }
            let anyRemote = remote.contains { !$0.snapshot.panes.isEmpty }
            let scan = running && (!ttys.isEmpty || anyRemote) ? terminal.scan() : TerminalBridge.ScanResult(tabs: [], error: nil)
            let r = RemoteMerge.build(remote, tabs: scan.tabs, sshPorts: anyRemote ? Remote.sshPorts(procs) : [:])
            dictation.remoteTTYs = r.shownTTYs
            var snap = Snap(ttys: ttys.merging(r.ttys) { a, _ in a }, hooks: hooks.merging(r.hooks) { a, _ in a },
                            interrupts: interrupts.merging(r.interrupts) { a, _ in a },
                            scan: TerminalBridge.ScanResult(tabs: scan.tabs + r.tabs, error: scan.error),
                            steps: steps.merging(r.steps) { a, _ in a }, turns: log.takeTurns() + r.turns)
            snap.codex = Set(ttys.filter { codex.contains($0.value) }.keys).union(r.codex)
            snap.remote = r.refs
            snap.initial = r.initial
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.merge(snap, terminalFront: front)
                    self.busy = false
                }
            }
        }
    }

    private static func ttyNumber(_ tty: String) -> Int {
        Int(tty.drop { !$0.isNumber }) ?? Int.max
    }

    func merge(_ s: Snap, terminalFront: Bool, now: Date = Date()) {
        automationBlocked = s.scan.error == TerminalBridge.notAuthorized
        pids = s.ttys
        remoteRefs = s.remote
        if history.add(s.turns) { turnLengths = history.sorted }
        let tabByTTY = Dictionary(s.scan.tabs.map { ($0.tty, $0) }, uniquingKeysWith: { a, _ in a })
        let order = s.ttys.keys.sorted { a, b in
            let ta = tabByTTY[a], tb = tabByTTY[b]
            // Window ids only ever go up, so this is roughly the order the tabs were opened in.
            return (ta.map { Int($0.windowID) } ?? Int.max, ta.map { Int($0.tabIndex) } ?? 0, Self.ttyNumber(a))
                < (tb.map { Int($0.windowID) } ?? Int.max, tb.map { Int($0.tabIndex) } ?? 0, Self.ttyNumber(b))
        }

        var out: [Session] = []
        var cue: Cue?
        for tty in order {
            let tab = tabByTTY[tty]
            let hook = s.hooks[tty]
            // Already there when we first looked (at launch, or in another Mac's first report): no sound or flag.
            let first = firstPass || (s.initial.contains(tty) && tracks[tty] == nil)
            var tr = tracks[tty] ?? Track(sinceKnown: !first)   // a claude that starts later: clock from now
            // With a shared Codex server the hooks have no tty. The TUI itself
            // prefixes the tab title with a braille spinner and removes it at rest.
            let titleWorking: Bool? = tab.flatMap { tab in
                if let working = TitleGlyph.working(tab.title) { return working }
                return s.codex.contains(tty) && !tab.title.isEmpty ? false : nil
            }

            if let w = titleWorking {
                if w {
                    tr.titleIdleSince = nil
                    if tr.titleWorkingSince == nil { tr.titleWorkingSince = now }
                    tr.titleDoneAt = nil
                } else {
                    tr.titleWorkingSince = nil
                    if tr.titleIdleSince == nil { tr.titleIdleSince = now }
                    if tr.lastTitleWorking == true { tr.titleDoneAt = now }
                }
                tr.lastTitleWorking = w
            }

            // An open ask stays up until Claude moves on. Two things no hook reports: you approved
            // it (the title starts spinning again) or you rejected it / pressed Esc (transcript).
            var pending = hook?.pending
            var rejected = false
            if let p = pending {
                if tr.resolvedAsk == p.ts {
                    pending = nil
                } else if let i = s.interrupts[tty], i >= p.ts - 1 {
                    tr.resolvedAsk = p.ts
                    pending = nil
                    rejected = true
                } else if let ws = tr.titleWorkingSince, ws.timeIntervalSince1970 > p.ts + 1 {
                    tr.resolvedAsk = p.ts
                    pending = nil
                }
            }

            var st = Status.idle
            var detail = ""
            var ts: Double?
            if let p = pending {
                (st, detail, ts) = (p.status, p.detail, p.ts)
            } else if titleWorking == true {
                st = .working
                if let h = hook, h.activity == .working {
                    detail = h.activityDetail
                    ts = h.activityTS
                } else {
                    detail = "Working…"
                }
            } else if let h = hook, h.activityTS > 0 {
                (st, detail, ts) = (h.activity, h.activityDetail, h.activityTS)
                if h.activity == .working, titleWorking == false,
                   let idle = tr.titleIdleSince, now.timeIntervalSince(idle) > 3 {
                    // The title went idle but no Stop arrived: you pressed Esc, or hooks are lagging.
                    if let i = s.interrupts[tty], i >= h.activityTS - 1 {
                        (st, detail, ts) = (.idle, "Interrupted", i)
                    } else {
                        (st, detail, ts) = (.done, "Finished", idle.timeIntervalSince1970)
                    }
                }
                if rejected { (st, detail) = (.idle, "You said no") }
            } else if let d = tr.titleDoneAt {
                (st, detail, ts) = (.done, "Finished", d.timeIntervalSince1970)
            } else if rejected {
                (st, detail) = (.idle, "You said no")
            }

            let viewed = terminalFront && (tab?.frontmost ?? false) && (tab?.selected ?? false)
            let changed = st != tr.status || (st.wantsAttention && (ts ?? 0) != tr.statusTS)
            if changed {
                let before = tr.status
                tr.status = st
                tr.statusTS = ts ?? 0
                tr.since = min(now, ts.map { Date(timeIntervalSince1970: $0) } ?? now)
                tr.sinceKnown = ts != nil || !first
                tr.seen = first || !st.wantsAttention
                tr.quiet = false
                if !first && st.wantsAttention {
                    // A finish can be reported twice a moment apart (the tab title, then the Stop hook): one sound.
                    let echo = !st.isAsk && before.wantsAttention && !before.isAsk
                        && tr.cuedAt.map { now.timeIntervalSince($0) < 5 } == true
                    if !echo {
                        tr.cuedAt = now
                        if cuesForViewedTab || !viewed { cue = st.isAsk ? .needsYou : cue ?? .finished }
                    }
                }
            }

            if viewed {
                if tr.viewedSince == nil { tr.viewedSince = now }
            } else {
                tr.viewedSince = nil
            }
            if let vs = tr.viewedSince, now.timeIntervalSince(max(vs, tr.since)) >= 0.9 { tr.seen = true }

            let needs = st.isAsk || (st.wantsAttention && !tr.seen)
            var turnStart: Date?
            if st == .working {
                turnStart = hook?.turnStart.map { Date(timeIntervalSince1970: $0) } ?? (tr.sinceKnown ? tr.since : nil)
            }
            let steps = turnStart.flatMap { start in s.steps[tty].flatMap { $0.at >= start.timeIntervalSince1970 - 1 ? $0 : nil } }
            let name = Self.pickName(tab.map { TitleGlyph.strip($0.title) } ?? "", hook, tty)
            let shown = st == .done || st == .idle ? Fmt.firstLine(detail) : Fmt.singleLine(detail)
            out.append(Session(tty: tty, number: out.count + 1, name: name, status: st, detail: shown,
                               since: tr.since, needsYou: needs, isViewed: viewed, hooked: hook != nil,
                               sinceKnown: tr.sinceKnown, quiet: tr.quiet && st.isAsk, turnStart: turnStart, steps: steps,
                               inTerminal: tab != nil, remote: s.remote[tty]?.host, isCodex: s.codex.contains(tty)))
            tracks[tty] = tr
        }
        tracks = tracks.filter { s.ttys[$0.key] != nil }
        firstPass = false
        if out != sessions { sessions = out }
        if let cue { onCue?(cue) }
    }

    private static func pickName(_ title: String, _ hook: HookSession?, _ tty: String) -> String {
        if !title.isEmpty && title != "Claude Code" { return title }
        if let t = hook?.title, !t.isEmpty { return t }
        if let cwd = hook?.cwd { return (cwd as NSString).lastPathComponent }
        if !title.isEmpty { return title }
        return "Claude (\((tty as NSString).lastPathComponent))"
    }
}
