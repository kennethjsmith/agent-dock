import Darwin
import Foundation
import Testing
@testable import AgentDock
@testable import ClaudeProcess

/// Chats on another Mac: the feed's side (tmux, SSH connections, commands), the connection's matching to local
/// tabs, and how the store treats them.
struct RemoteTests {
    let sep = String(Feed.sep)

    @Test func processEnvironmentIsReadAfterTheArguments() {
        var buf: [UInt8] = []
        withUnsafeBytes(of: Int32(2)) { buf += $0 }
        buf += Array("/usr/bin/tmux".utf8) + [0, 0, 0]
        for s in ["tmux", "attach", "SSH_CONNECTION=100.64.0.2 51234 100.64.0.1 22", "X=a=b", "X=second", "noequals"] {
            buf += Array(s.utf8) + [0]
        }
        buf += [0] + Array("ignored=after the end".utf8) + [0]
        #expect(ClaudeProcess.parseProcArgs(buf) == ["tmux", "attach"])
        let env = ClaudeProcess.parseProcEnv(buf)
        #expect(env?["SSH_CONNECTION"] == "100.64.0.2 51234 100.64.0.1 22")
        #expect(env?["X"] == "a=b")
        #expect(env?["ignored"] == nil && env?.count == 2)
        #expect(ClaudeProcess.environment(getpid())?["HOME"] == ProcessInfo.processInfo.environment["HOME"])
    }

    @Test func sshConnectionsAndHostNames() {
        #expect(Remote.parseSSHConnection("100.64.0.2 51234 100.64.0.1 22") == Remote.Conn(ip: "100.64.0.2", port: 51234))
        #expect(Remote.parseSSHConnection("") == nil && Remote.parseSSHConnection(nil) == nil)
        #expect(Remote.parseSSHConnection("1.2.3.4 x 5 6") == nil)
        let d = UserDefaults(suiteName: "agent-dock-test-\(UUID().uuidString)")!
        d.set(["devbox", " mini.local ", "-oProxyCommand=sh", "a b", "me@box"], forKey: "remoteHosts")
        #expect(Remote.hosts(d) == ["devbox", "mini.local", "me@box"])
        d.set("devbox", forKey: "remoteHosts")
        #expect(Remote.hosts(d) == ["devbox"])
    }

    @Test func tmuxListsParse() {
        let out = ["P", "/dev/ttys004", "%3", "$1", "work", "1", "1", "✳ Fix the tests"].joined(separator: sep) + "\n"
            + ["P", "/dev/ttys005", "%4", "$1", "work", "1", "0", "odd\(sep)title"].joined(separator: sep) + "\n"
            + ["C", "4242", "$1"].joined(separator: sep) + "\n" + "garbage\n"
        let (panes, clients) = Feed.parse(out)
        #expect(panes == [Feed.PaneLine(tty: "/dev/ttys004", pane: "%3", sessionID: "$1", session: "work", active: true, title: "✳ Fix the tests"),
                          Feed.PaneLine(tty: "/dev/ttys005", pane: "%4", sessionID: "$1", session: "work", active: false, title: "odd\(sep)title")])
        #expect(clients == [Feed.ClientLine(pid: 4242, sessionID: "$1")])
    }

    @Test func connectionsComeFromClientsOrTheSessionsLastAttach() {
        let c = Feed.Connections()
        var asked: [String] = []
        c.environment = { pid in pid == 10 ? ["SSH_CONNECTION": "100.64.0.2 50001 100.64.0.1 22"] : [:] }
        c.sessionEnv = { id in asked.append(id); return "100.64.0.2 50000 100.64.0.1 22" }
        let panes = [Feed.PaneLine(tty: "/dev/ttys004", pane: "%3", sessionID: "$1", session: "a", active: true, title: ""),
                     Feed.PaneLine(tty: "/dev/ttys006", pane: "%5", sessionID: "$2", session: "b", active: true, title: "")]
        let first = c.of(panes: panes, clients: [Feed.ClientLine(pid: 10, sessionID: "$1")])
        #expect(first["$1"] == Feed.SessionConns(attached: [Remote.Conn(ip: "100.64.0.2", port: 50001)], last: Remote.Conn(ip: "100.64.0.2", port: 50001)))
        #expect(first["$2"] == Feed.SessionConns(attached: [], last: Remote.Conn(ip: "100.64.0.2", port: 50000)))
        _ = c.of(panes: panes, clients: [Feed.ClientLine(pid: 10, sessionID: "$1")])
        #expect(asked == ["$2"])   // looked up once, then remembered while nobody has it open
    }

    @Test func onlyTheAskingMacsChatsAreReported() {
        let lines = [Feed.PaneLine(tty: "/dev/ttys004", pane: "%3", sessionID: "$1", session: "a", active: true, title: "✳ a"),
                     Feed.PaneLine(tty: "/dev/ttys005", pane: "%4", sessionID: "$2", session: "b", active: true, title: "✳ b"),
                     Feed.PaneLine(tty: "/dev/ttys006", pane: "%5", sessionID: "$3", session: "c", active: false, title: "✳ c"),
                     Feed.PaneLine(tty: "/dev/ttys007", pane: "%6", sessionID: "$1", session: "a", active: false, title: "shell")]
        let here = Remote.Conn(ip: "100.64.0.2", port: 50001), there = Remote.Conn(ip: "100.64.0.9", port: 40000)
        let conns = ["$1": Feed.SessionConns(attached: [here, there], last: there),
                     "$2": Feed.SessionConns(attached: [], last: Remote.Conn(ip: "100.64.0.2", port: 49999)),
                     "$3": Feed.SessionConns(attached: [there], last: there)]
        let claudes: [String: pid_t] = ["/dev/ttys004": 100, "/dev/ttys005": 101, "/dev/ttys006": 102]
        let mine = Feed.panes(lines, claudes: claudes, connections: conns, from: "100.64.0.2")
        #expect(mine.map(\.pane) == ["%3", "%4"])               // open from here; last opened from here
        #expect(mine.map(\.ports) == [[50001], []])
        #expect(Feed.panes(lines, claudes: claudes, connections: conns, from: nil).map(\.pane) == ["%3", "%4", "%5"])
    }

    @Test func feedCommandsOnlyTouchWhatItReported() {
        let reported = Feed.Reported()
        reported.set([RemotePane(tty: "/dev/ttys004", pid: 100, pane: "%3", session: "a", active: true, title: "", ports: [])])
        var killed: [pid_t] = []
        func run(_ line: String, claude: Bool = true) -> String? {
            Feed.command(line, reported: reported, tmux: nil, isClaude: { _, _ in claude }, signal: { killed.append($0) })
        }
        #expect(run("focus %3") == "focus %3")
        #expect(run("focus %9") == nil)
        #expect(run("quit /dev/ttys004 100") == "quit 100")
        #expect(run("quit /dev/ttys004 101") == nil)            // not the pid it reported
        #expect(run("quit /dev/ttys009 100") == nil)
        #expect(run("quit /dev/ttys004 100", claude: false) == nil)   // that pid isn't a claude any more
        #expect(run("rm -rf /") == nil)
        #expect(killed == [100])
    }

    @Test func snapshotsRoundTrip() throws {
        var snap = FeedSnapshot(panes: [RemotePane(tty: "/dev/ttys004", pid: 100, pane: "%3", session: "a", active: true,
                                                   title: "✳ x", ports: [50001])])
        snap.hooks["/dev/ttys004"] = hook([ev("UserPromptSubmit", 1000, tty: "/dev/ttys004"),
                                           ev("PermissionRequest", 1010, ["tool_name": "Bash", "detail": "make"], tty: "/dev/ttys004")])
        snap.steps["/dev/ttys004"] = Steps(done: 2, total: 5, at: 1005)
        snap.turns = [Turn(session: "s1", start: 900, length: 30)]
        let back = try JSONDecoder().decode(FeedSnapshot.self, from: JSONEncoder().encode(snap))
        #expect(back == snap)
        #expect(back.hooks["/dev/ttys004"]?.pending?.status == .approval)
    }

    @Test func chatsGoUnderTheTabWhoseSSHHasTheirSession() {
        let tabs = [TermTab(windowID: 7, tabIndex: 1, frontmost: true, selected: true, tty: "/dev/ttys001", title: "devbox: proj"),
                    TermTab(windowID: 7, tabIndex: 2, frontmost: true, selected: false, tty: "/dev/ttys002", title: "zsh")]
        var snap = FeedSnapshot(panes: [
            RemotePane(tty: "/dev/ttys004", pid: 100, pane: "%3", session: "a", active: true, title: "✳ Fix", ports: [50001]),
            RemotePane(tty: "/dev/ttys005", pid: 101, pane: "%4", session: "a", active: false, title: "◐ Other", ports: [50001], isCodex: true),
            RemotePane(tty: "/dev/ttys001", pid: 102, pane: "%5", session: "b", active: true, title: "✳ Gone", ports: []),
        ])
        snap.hooks["/dev/ttys004"] = hook([ev("SessionStart", 1000, tty: "/dev/ttys004")])
        let r = RemoteMerge.build([.init(host: "devbox", snapshot: snap, first: true, turns: [Turn(session: "s1", start: 1, length: 9)])],
                                  tabs: tabs, sshPorts: ["/dev/ttys001": [50001, 22], "/dev/ttys002": [60000]])
        #expect(r.codex == ["devbox:/dev/ttys005"])
        #expect(r.ttys == ["devbox:/dev/ttys004": 100, "devbox:/dev/ttys005": 101, "devbox:/dev/ttys001": 102])
        #expect(r.hooks.keys.sorted() == ["devbox:/dev/ttys004"])
        #expect(r.tabs == [TermTab(windowID: 7, tabIndex: 1, frontmost: true, selected: true, tty: "devbox:/dev/ttys004", title: "✳ Fix"),
                           TermTab(windowID: 7, tabIndex: 1, frontmost: true, selected: false, tty: "devbox:/dev/ttys005", title: "◐ Other")])
        #expect(r.refs["devbox:/dev/ttys004"] == RemoteRef(host: "devbox", tty: "/dev/ttys004", pid: 100, pane: "%3", localTTY: "/dev/ttys001"))
        #expect(r.refs["devbox:/dev/ttys001"]?.localTTY == nil)   // nobody here has its session open
        #expect(r.initial.count == 3 && r.turns.count == 1)
        #expect(r.shownTTYs == ["/dev/ttys001"])   // where holding Space dictates into the chat
        var hidden = snap
        for i in hidden.panes.indices { hidden.panes[i].active = false }
        #expect(RemoteMerge.build([.init(host: "devbox", snapshot: hidden, first: false)], tabs: tabs,
                                  sshPorts: ["/dev/ttys001": [50001]]).shownTTYs.isEmpty)
        #expect(RemoteMerge.build([.init(host: "devbox", snapshot: snap, first: false)], tabs: tabs, sshPorts: [:]).initial.isEmpty)
    }

    @Test func sshClientPortsAreFoundPerTerminal() throws {
        let procs = [ClaudeProcess.Info(pid: 10, ppid: 1, tdev: 1, name: "ssh"), ClaudeProcess.Info(pid: 11, ppid: 1, tdev: 2, name: "zsh"),
                     ClaudeProcess.Info(pid: 12, ppid: 1, tdev: -1, name: "ssh")]
        let found = Remote.sshPorts(procs, ports: { $0 == 10 ? [50001] : [9] }, ttyName: { "/dev/ttys00\($0)" })
        #expect(found == ["/dev/ttys001": [50001]])

        // The real lookup, on a connection of our own.
        let server = socket(AF_INET, SOCK_STREAM, 0), client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(server); close(client) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p -> Bool in
            bind(server, p, len) == 0 && listen(server, 1) == 0 && getsockname(server, p, &len) == 0 && connect(client, p, len) == 0
        } }
        #expect(bound)
        var mine = sockaddr_in()
        var mlen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &mine) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(client, $0, &mlen) } }
        #expect(Remote.tcpPorts(getpid()).contains(Int(UInt16(bigEndian: mine.sin_port))))
    }
}

/// The store with chats from another Mac in it.
@MainActor
final class RemoteStoreTests {
    let store = SessionStore()
    var cues: [SessionStore.Cue] = []
    let key = "devbox:/dev/ttys004"

    init() {
        store.onCue = { [unowned self] in self.cues.append($0) }
    }

    func pass(_ events: [[String: Any]], title: String, first: Bool, at t: Double, looking: Bool = false) {
        var snap = FeedSnapshot(panes: [RemotePane(tty: "/dev/ttys004", pid: 100, pane: "%3", session: "a", active: true,
                                                   title: title, ports: [50001])])
        snap.hooks["/dev/ttys004"] = hook(events)
        let local = [TermTab(windowID: 7, tabIndex: 1, frontmost: true, selected: looking, tty: "/dev/ttys001", title: "devbox: a")]
        let r = RemoteMerge.build([.init(host: "devbox", snapshot: snap, first: first)], tabs: local, sshPorts: ["/dev/ttys001": [50001]])
        var s = SessionStore.Snap(ttys: r.ttys, hooks: r.hooks, interrupts: r.interrupts,
                                  scan: TerminalBridge.ScanResult(tabs: local + r.tabs, error: nil))
        s.remote = r.refs
        s.initial = r.initial
        store.merge(s, terminalFront: looking, now: Date(timeIntervalSince1970: t))
    }

    @Test func whatTheFirstReportShowsMakesNoSound_laterChangesDo() {
        let start = [ev("SessionStart", 900), ev("UserPromptSubmit", 950), ev("Stop", 990, ["last_message": "Old news"])]
        // The store's own first pass, before the feed has answered: nothing from the other Mac yet.
        store.merge(SessionStore.Snap(ttys: [:], hooks: [:], interrupts: [:], scan: TerminalBridge.ScanResult(tabs: [], error: nil)),
                    terminalFront: false, now: Date(timeIntervalSince1970: 999))
        pass(start, title: "✳ Fix the tests", first: true, at: 1000)
        let s = store.sessions[0]
        #expect(s.id == key && s.remote == "devbox" && s.inTerminal)
        #expect(s.name == "Fix the tests")
        #expect(s.status == .done && !s.needsYou)
        #expect(cues.isEmpty)
        let more = start + [ev("UserPromptSubmit", 1001), ev("PermissionRequest", 1005, ["tool_name": "Bash", "detail": "make"])]
        pass(more, title: "✳ Fix the tests", first: false, at: 1006)
        #expect(store.sessions[0].status == .approval && store.sessions[0].needsYou)
        #expect(store.peekSessions.map(\.id) == [key])
        #expect(cues == [.needsYou])
    }

    @Test func aRemoteChatIsViewedOnlyWhenItsPaneIsTheOneShowing() {
        pass([ev("SessionStart", 900)], title: "✳ a", first: true, at: 1000, looking: true)
        #expect(store.sessions[0].isViewed)
    }
}
