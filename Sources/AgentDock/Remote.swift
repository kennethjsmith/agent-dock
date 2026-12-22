import AppKit
import ClaudeProcess
import Darwin

// Chats on another Mac, run in tmux there and reached from a Terminal tab here over SSH
// (`ssh -t host tmux ...`). The other Mac runs Agent Dock too, with its hooks: there,
// `AgentDock --feed` (Feed) reports its tmux chats that were last attached from this Mac, once a
// second while something changes. Here, RemoteFeed keeps one SSH connection per host open for that
// feed, and RemoteMerge folds its chats in with the local ones: each one under the Terminal tab whose
// ssh connection is attached to its tmux session (matched by the connection's source port, which
// tmux keeps in SSH_CONNECTION).
//
// Settings: `remoteHosts`, a list of SSH host names (`defaults write com.ken.claude-dock remoteHosts
// -array myhost`); `remoteTint`, a hex color for their rows (else the skin's). For tests,
// CLAUDE_DOCK_SSH stands in for ssh, and on the feed's side CLAUDE_DOCK_EVENTS for the event folder,
// CLAUDE_DOCK_TMUX for tmux and CLAUDE_DOCK_TMUX_SOCKET for its -L socket name.

/// A claude in a tmux pane on the other Mac.
struct RemotePane: Codable, Equatable {
    /// The pane's terminal device there.
    var tty: String
    /// Its claude's pid there.
    var pid: Int32
    /// tmux's id for the pane ("%3").
    var pane: String
    var session: String
    /// The pane tmux shows in its session (the active pane of the active window).
    var active: Bool
    /// The pane's title: what Claude Code sets as the terminal title ("✳ Fix the tests").
    var title: String
    /// Source ports of the SSH connections from the asking Mac that have its session open now.
    var ports: [Int]
    var isCodex: Bool?
}

/// One report from the other Mac's feed.
struct FeedSnapshot: Codable, Equatable {
    var v = 1
    var panes: [RemotePane] = []
    /// By pane tty, as on the local side.
    var hooks: [String: HookSession] = [:]
    var interrupts: [String: Double] = [:]
    var steps: [String: Steps] = [:]
    /// Turns finished since the last report (for the progress estimates).
    var turns: [Turn] = []
}

enum Remote {
    /// What the hosts in the `remoteHosts` setting are.
    static func hosts(_ d: UserDefaults = .standard) -> [String] {
        let raw = d.array(forKey: "remoteHosts") as? [String] ?? d.string(forKey: "remoteHosts").map { [$0] } ?? []
        return raw.map { $0.trimmingCharacters(in: .whitespaces) }.filter(validHost)
    }

    /// An SSH host name or alias, never an option or a command.
    static func validHost(_ h: String) -> Bool {
        !h.isEmpty && !h.hasPrefix("-") && h.count <= 253 && h.allSatisfy { $0.isLetter || $0.isNumber || "._-@".contains($0) }
    }

    /// One end of an SSH connection: the client's address and source port.
    struct Conn: Equatable {
        var ip: String
        var port: Int
    }

    /// SSH_CONNECTION ("1.2.3.4 51234 5.6.7.8 22") → the client's end.
    static func parseSSHConnection(_ s: String?) -> Conn? {
        guard let parts = s?.split(separator: " "), parts.count >= 2, let port = Int(parts[1]) else { return nil }
        return Conn(ip: String(parts[0]), port: port)
    }

    /// The local TCP ports of a process's sockets (an ssh client's connection, say). This user's own processes only.
    static func tcpPorts(_ pid: pid_t) -> Set<Int> {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 4)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        var ports = Set<Int>()
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var si = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, size) == size,
                  Int(si.psi.soi_kind) == Int(SOCKINFO_TCP) else { continue }
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: si.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)))
            if port > 0 { ports.insert(port) }
        }
        return ports
    }

    /// Local terminal device → the source ports of the ssh clients running on it.
    static func sshPorts(_ procs: [ClaudeProcess.Info], ports: (pid_t) -> Set<Int> = Remote.tcpPorts,
                         ttyName: (dev_t) -> String? = ClaudeProcess.ttyName) -> [String: Set<Int>] {
        var out: [String: Set<Int>] = [:]
        for p in procs where p.name == "ssh" && p.tdev != -1 {
            guard let tty = ttyName(p.tdev) else { continue }
            out[tty, default: []].formUnion(ports(p.pid))
        }
        return out
    }
}

/// A chat on another Mac, as the store needs it to act on it.
struct RemoteRef: Equatable {
    var host: String
    var tty: String
    var pid: Int32
    var pane: String
    /// The Terminal tab here that has its tmux session open; nil when none does.
    var localTTY: String?
}

/// Folds the feeds' chats in with the local ones. Each remote chat gets a key of its own ("host:/dev/ttys004",
/// as its tty might also be in use here) and, when a tab here has its tmux session open, a stand-in for that tab
/// carrying the pane's title, so the store's merge treats it like any other tab.
enum RemoteMerge {
    struct Feed {
        var host: String
        var snapshot: FeedSnapshot
        /// The first report on a new connection: what it shows already happened, so no sounds or flags for it.
        var first: Bool
        var turns: [Turn] = []
    }

    struct Result: Equatable {
        var ttys: [String: pid_t] = [:]
        var hooks: [String: HookSession] = [:]
        var interrupts: [String: Double] = [:]
        var steps: [String: Steps] = [:]
        var turns: [Turn] = []
        var tabs: [TermTab] = []
        var codex: Set<String> = []
        var refs: [String: RemoteRef] = [:]
        var initial: Set<String> = []
        /// Terminal devices here whose tab is showing one of these chats right now.
        var shownTTYs: Set<String> = []
    }

    static func key(_ host: String, _ tty: String) -> String { "\(host):\(tty)" }

    static func build(_ feeds: [Feed], tabs: [TermTab], sshPorts: [String: Set<Int>]) -> Result {
        var r = Result()
        for f in feeds {
            r.turns += f.turns
            for p in f.snapshot.panes {
                let k = key(f.host, p.tty)
                let tab = tabs.first { t in !(sshPorts[t.tty] ?? []).isDisjoint(with: p.ports) }
                r.ttys[k] = p.pid
                if p.isCodex ?? (f.snapshot.hooks[p.tty]?.codexPID == p.pid) { r.codex.insert(k) }
                if let h = f.snapshot.hooks[p.tty] { r.hooks[k] = h }
                if let i = f.snapshot.interrupts[p.tty] { r.interrupts[k] = i }
                if let s = f.snapshot.steps[p.tty] { r.steps[k] = s }
                if let tab {
                    if p.active { r.shownTTYs.insert(tab.tty) }
                    r.tabs.append(TermTab(windowID: tab.windowID, tabIndex: tab.tabIndex, frontmost: tab.frontmost,
                                          selected: tab.selected && p.active, tty: k, title: p.title))
                }
                r.refs[k] = RemoteRef(host: f.host, tty: p.tty, pid: p.pid, pane: p.pane, localTTY: tab?.tty)
                if f.first { r.initial.insert(k) }
            }
        }
        return r
    }
}

// MARK: - Here: the connection to another Mac's feed

/// Keeps `ssh <host> <Agent Dock there> --feed` running and holds its latest report. Reconnects with a
/// growing pause when the connection drops, and when the feed goes quiet for 45 seconds.
final class RemoteFeed: @unchecked Sendable {
    enum State: Equatable {
        case connecting
        case connected(chats: Int)
        /// SSH printed a sign-in link and is waiting (Tailscale SSH's check mode does).
        case signIn(URL)
        case failed(String)
    }

    let host: String
    private let command: String
    private let retry: Bool
    private let lock = NSLock()
    private var snapshot: FeedSnapshot?
    private var fresh = false
    private var turns: [Turn] = []
    private var _state = State.connecting
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var lastLine = Date()
    private var startedAt = Date()
    private var failures = 0
    private var stopped = false
    private var problem = ""
    private var watchdog: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "agent-dock.remote")

    /// What runs there: the first installed Agent Dock that has a feed (newer than this feature: its Info.plist
    /// says ClaudeDockFeed), so an older copy never starts as a second app over SSH.
    static let defaultCommand = #"for d in "$HOME/Applications" /Applications; do for name in Agent Claude; do a="$d/$name Dock.app"; if grep -q ClaudeDockFeed "$a/Contents/Info.plist" 2>/dev/null; then exec "$a/Contents/MacOS/${name}Dock" --feed; fi; done; done; echo "no Agent Dock with a feed on this Mac (update it there)" >&2; exit 127"#

    /// retry: reconnect after it drops (the app); false for a one-off check.
    init(host: String, command: String = RemoteFeed.defaultCommand, retry: Bool = true) {
        self.host = host
        self.command = command
        self.retry = retry
    }

    var state: State { lock.withLock { _state } }

    /// The latest report, whether it's the first on this connection, and the turns finished since the last take.
    /// Keeps returning the last report while disconnected, so the chats don't blink away on a dropped connection.
    func take() -> RemoteMerge.Feed? {
        lock.withLock {
            guard let s = snapshot else { return nil }
            defer { fresh = false; turns = [] }
            return RemoteMerge.Feed(host: host, snapshot: s, first: fresh, turns: turns)
        }
    }

    func start() {
        queue.async { self.launch() }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 10, repeating: 10)
        t.setEventHandler { [weak self] in self?.check() }
        t.resume()
        watchdog = t
    }

    func stop() {
        queue.sync {
            stopped = true
            watchdog?.cancel()
            process?.terminate()
        }
    }

    /// One line to the feed: "focus %3" (show that pane in its tmux session), "quit /dev/ttys004 1234".
    func send(_ line: String) {
        queue.async {
            guard let input = self.input, !line.contains("\n") else { return }
            try? input.write(contentsOf: Data((line + "\n").utf8))
        }
    }

    private func set(_ s: State) { lock.withLock { _state = s } }

    private func launch() {
        guard !stopped else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAUDE_DOCK_SSH"] ?? "/usr/bin/ssh")
        p.arguments = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=20", "-o", "ServerAliveInterval=15",
                       "-o", "ServerAliveCountMax=3", "--", host, command]
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = inp
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            self?.queue.async { self?.received(d) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            self?.queue.async { self?.complained(d) }
        }
        p.terminationHandler = { [weak self] _ in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            self?.queue.async { self?.ended(p) }
        }
        buffer = Data()
        problem = ""
        startedAt = Date()
        lastLine = Date()
        set(.connecting)
        // A write after the other end has gone fails quietly instead of SIGPIPE ending the whole app.
        _ = fcntl(inp.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try p.run()
            process = p
            input = inp.fileHandleForWriting
        } catch {
            set(.failed("ssh didn't start"))
            again()
        }
    }

    private func received(_ d: Data) {
        guard !d.isEmpty else { return }
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer = Data(buffer[buffer.index(after: nl)...])
            guard let s = try? JSONDecoder().decode(FeedSnapshot.self, from: Data(line)), s.v == 1 else { continue }
            lastLine = Date()
            failures = 0
            lock.withLock {
                if !isConnected { fresh = true }   // the first report on this connection
                snapshot = s
                turns += s.turns
                _state = .connected(chats: s.panes.count)
            }
        }
        if buffer.count > 4 << 20 { buffer = Data() }   // never a line that long: drop it
    }

    /// Under the lock.
    private var isConnected: Bool {
        if case .connected = _state { return true }
        return false
    }

    private func complained(_ d: Data) {
        guard !d.isEmpty else { return }
        let text = String(decoding: d, as: UTF8.self)
        if let r = text.range(of: #"https://[^\s"'<>]+"#, options: .regularExpression), let url = URL(string: String(text[r])) {
            set(.signIn(url))
        }
        if let last = text.split(whereSeparator: \.isNewline).last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            problem = String(last.prefix(200))
        }
    }

    private func ended(_ p: Process) {
        guard p === process else { return }
        process = nil
        input = nil
        // Still waiting on a sign-in: keep offering the link until the next try prints a new one.
        if case .signIn = state {} else { set(.failed(problem.isEmpty ? "the connection closed" : problem)) }
        again()
    }

    private func again() {
        guard retry, !stopped else { return }
        failures += 1
        let pause = min(60.0, 5 * pow(2, Double(min(failures - 1, 4))))
        queue.asyncAfter(deadline: .now() + pause) { [weak self] in self?.launch() }
    }

    /// Every 10 s: a connection that's gone quiet (or a sign-in nobody finished) is closed, to start again.
    private func check() {
        guard let p = process, p.isRunning else { return }
        let quiet = Date().timeIntervalSince(lastLine)
        if case .signIn = state {
            if Date().timeIntervalSince(startedAt) > 180 { p.terminate() }
        } else if quiet > 45 {
            problem = "the feed went quiet"
            p.terminate()
        }
    }
}

// MARK: - There: the feed

/// `AgentDock --feed`: run over SSH by another Mac's Agent Dock. Writes a FeedSnapshot as one JSON line when
/// something changes (and every 15 s regardless), and takes "focus <pane>" and "quit <tty> <pid>" lines on
/// stdin. Only tmux chats whose session was last attached from the asking Mac's address are reported, and only
/// those can be focused or quit. Ends when stdin closes (the connection went away). `--once`: one report.
enum Feed {
    static let sep: Character = "\u{1F}"

    struct Tmux {
        var binary: String
        var socket: String?

        static func find() -> Tmux? {
            let env = ProcessInfo.processInfo.environment
            let paths = [env["CLAUDE_DOCK_TMUX"], "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].compactMap { $0 }
            guard let b = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
            return Tmux(binary: b, socket: env["CLAUDE_DOCK_TMUX_SOCKET"])
        }

        /// stdout, or nil when tmux failed (no server running, say).
        func run(_ args: [String]) -> String? {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: binary)
            p.arguments = (socket.map { ["-L", $0] } ?? []) + args
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        }
    }

    struct PaneLine: Equatable {
        var tty, pane, sessionID, session: String
        var active: Bool
        var title: String
    }

    struct ClientLine: Equatable {
        var pid: pid_t
        var sessionID: String
    }

    static let paneFormat = ["P", "#{pane_tty}", "#{pane_id}", "#{session_id}", "#{session_name}",
                             "#{pane_active}", "#{window_active}", "#{pane_title}"].joined(separator: String(sep))
    static let clientFormat = ["C", "#{client_pid}", "#{session_id}"].joined(separator: String(sep))

    /// Both lists come from one tmux call: list-panes -a, then list-clients.
    static func parse(_ out: String) -> (panes: [PaneLine], clients: [ClientLine]) {
        var panes: [PaneLine] = [], clients: [ClientLine] = []
        for line in out.split(separator: "\n") {
            let f = line.split(separator: sep, omittingEmptySubsequences: false).map(String.init)
            if f.first == "P", f.count >= 8 {
                panes.append(PaneLine(tty: f[1], pane: f[2], sessionID: f[3], session: f[4],
                                      active: f[5] == "1" && f[6] == "1", title: f[7...].joined(separator: String(sep))))
            } else if f.first == "C", f.count >= 3, let pid = pid_t(f[1]) {
                clients.append(ClientLine(pid: pid, sessionID: f[2]))
            }
        }
        return (panes, clients)
    }

    /// Who has a tmux session open over SSH: the connections attached now, and the one that attached last.
    struct SessionConns: Equatable {
        var attached: [Remote.Conn] = []
        var last: Remote.Conn?
    }

    /// The SSH connections that have each session open (from its clients' environments); for a session nobody has
    /// open, the one that last did (tmux keeps it in the session's environment), looked up once and remembered.
    final class Connections {
        private var detached: [String: Remote.Conn?] = [:]
        var environment: (pid_t) -> [String: String]? = ClaudeProcess.environment
        var sessionEnv: (String) -> String? = { _ in nil }

        func of(panes: [PaneLine], clients: [ClientLine]) -> [String: SessionConns] {
            var out: [String: SessionConns] = [:]
            var bySession: [String: [Remote.Conn]] = [:]
            for c in clients {
                if let conn = Remote.parseSSHConnection(environment(c.pid)?["SSH_CONNECTION"]) { bySession[c.sessionID, default: []].append(conn) }
            }
            let attachedIDs = Set(clients.map(\.sessionID))
            for id in Set(panes.map(\.sessionID)) {
                if attachedIDs.contains(id) {
                    detached[id] = nil
                    let a = bySession[id] ?? []
                    out[id] = SessionConns(attached: a, last: a.last)
                } else {
                    if detached[id] == nil { detached[id] = .some(Remote.parseSSHConnection(sessionEnv(id))) }
                    out[id] = SessionConns(last: detached[id] ?? nil)
                }
            }
            detached = detached.filter { k, _ in out[k] != nil }
            return out
        }
    }

    /// The panes with a claude in them whose session belongs to `from` (the asking Mac's address: open from there
    /// now, or last opened from there). nil: every pane with a claude (a feed run without SSH).
    static func panes(_ lines: [PaneLine], claudes: [String: pid_t], connections: [String: SessionConns],
                      from ip: String?) -> [RemotePane] {
        lines.compactMap { l in
            guard let pid = claudes[l.tty] else { return nil }
            let c = connections[l.sessionID] ?? SessionConns()
            let mine = ip.map { ip in c.attached.filter { $0.ip == ip } } ?? c.attached
            if let ip, mine.isEmpty && c.last?.ip != ip { return nil }
            return RemotePane(tty: l.tty, pid: pid, pane: l.pane, session: l.session, active: l.active,
                              title: l.title, ports: mine.map(\.port).sorted())
        }
    }

    /// What the feed has reported, for checking what it's asked to do. Shared with the stdin thread.
    final class Reported: @unchecked Sendable {
        private let lock = NSLock()
        private var panes: [String: RemotePane] = [:]
        func set(_ p: [RemotePane]) { lock.withLock { panes = Dictionary(p.map { ($0.pane, $0) }, uniquingKeysWith: { a, _ in a }) } }
        func pane(_ id: String) -> RemotePane? { lock.withLock { panes[id] } }
        func has(tty: String, pid: pid_t) -> Bool { lock.withLock { panes.values.contains { $0.tty == tty && $0.pid == pid } } }
    }

    /// One line from the asking Mac. Returns what it did, for tests.
    @discardableResult
    static func command(_ line: String, reported: Reported, tmux: Tmux?,
                        isClaude: (pid_t, String) -> Bool = { ClaudeProcess.isClaude($0, on: $1) },
                        signal: (pid_t) -> Void = { kill($0, SIGTERM) }) -> String? {
        let w = line.split(separator: " ").map(String.init)
        if w.count == 2, w[0] == "focus", reported.pane(w[1]) != nil {
            _ = tmux?.run(["select-window", "-t", w[1], ";", "select-pane", "-t", w[1]])
            return "focus \(w[1])"
        }
        // Claude Code handles SIGTERM by putting the terminal back and exiting; claude --resume picks the chat up.
        if w.count == 3, w[0] == "quit", let pid = pid_t(w[2]), reported.has(tty: w[1], pid: pid), isClaude(pid, w[1]) {
            signal(pid)
            return "quit \(pid)"
        }
        return nil
    }

    static func run(once: Bool) -> Never {
        signal(SIGPIPE, SIG_DFL)   // the other end went away: stop
        let env = ProcessInfo.processInfo.environment
        let from = Remote.parseSSHConnection(env["SSH_CONNECTION"])?.ip
        let events = env["CLAUDE_DOCK_EVENTS"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Paths.events
        let tmux = Tmux.find()
        let log = EventLog(dir: events)
        let scanner = ClaudeScanner()
        let connections = Connections()
        connections.sessionEnv = { id in
            tmux?.run(["show-environment", "-t", id, "SSH_CONNECTION"]).flatMap { out in
                out.split(separator: "\n").first { $0.hasPrefix("SSH_CONNECTION=") }.map { String($0.dropFirst(15)) }
            }
        }
        let reported = Reported()
        if !once {
            Thread.detachNewThread {
                while let line = readLine() { command(line, reported: reported, tmux: tmux) }
                exit(0)   // the asking Mac went away
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var last = Data()
        var sentAt = Date.distantPast
        while true {
            let processes = ClaudeProcess.all()
            let claudes = scanner.scan(processes)
            let codex = Set(processes.filter { $0.name == "codex" }.map(\.pid))
            let listed = tmux?.run(["list-panes", "-a", "-F", paneFormat, ";", "list-clients", "-F", clientFormat]) ?? ""
            let (lines, clients) = parse(listed)
            let conns = connections.of(panes: lines, clients: clients)
            var panes = Feed.panes(lines, claudes: claudes, connections: conns, from: from)
            for i in panes.indices { panes[i].isCodex = codex.contains(panes[i].pid) }
            log.poll()
            var snap = FeedSnapshot(panes: panes)
            let hooks = log.latestByTTY()
            let ids = Set(panes.map(\.tty))
            for (tty, h) in hooks where ids.contains(tty) {
                snap.hooks[tty] = h
                if h.pending != nil || h.activity == .working, let path = h.transcript {
                    let tail = TranscriptCheck.tail(path: path)
                    snap.interrupts[tty] = tail.interrupt
                    snap.steps[tty] = tail.steps
                }
            }
            let mine = Set(snap.hooks.values.map(\.id))
            let turns = log.takeTurns().filter { mine.contains($0.session) }
            reported.set(panes)

            let data = (try? encoder.encode(snap)) ?? Data()
            snap.turns = turns
            if data != last || !turns.isEmpty || Date().timeIntervalSince(sentAt) > 15 {
                var line = turns.isEmpty ? data : (try? encoder.encode(snap)) ?? data
                line.append(0x0A)
                FileHandle.standardOutput.write(line)
                last = data
                sentAt = Date()
            }
            if once { exit(0) }
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
