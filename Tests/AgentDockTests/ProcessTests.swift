import Darwin
import Foundation
import Testing
@testable import ClaudeProcess

/// Finding claude processes and their terminals (shared by the app and the hook).
struct ProcessTests {
    typealias Info = ClaudeProcess.Info

    @Test(arguments: [
        ("claude", nil, true),                                                        // npm install
        ("2.1.332", "/Users/a/.local/share/claude/versions/2.1.332", true),           // native installer
        ("claude-wrap", "/opt/tools/bin/claude", true),
        ("zsh", "/bin/zsh", false),
        ("agent-dock-hook", "/Users/a/Applications/Agent Dock.app/Contents/MacOS/agent-dock-hook", false),
        ("node", nil, false),
    ] as [(String, String?, Bool)])
    func recognizesClaude(name: String, path: String?, expected: Bool) {
        #expect(ClaudeProcess.isClaude(name: name, path: { path }) == expected)
    }

    @Test func commandLines() {
        // argc, the executable path, padding, then the arguments (and the environment, which is ignored).
        var buf = withUnsafeBytes(of: Int32(3)) { Array($0) }
        buf += Array("/usr/local/bin/claude".utf8) + [0, 0, 0]
        for a in ["claude", "-p", "fix it", "HOME=/Users/a"] { buf += Array(a.utf8) + [0] }
        #expect(ClaudeProcess.parseProcArgs(buf) == ["claude", "-p", "fix it"])
        #expect(ClaudeProcess.parseProcArgs([1, 0]) == nil)
        #expect(ClaudeProcess.arguments(getpid())?.isEmpty == false)   // this test run's own

        #expect(ClaudeProcess.isScripted(["claude", "-p", "fix it"]))
        #expect(ClaudeProcess.isScripted(["claude", "--print"]))
        #expect(ClaudeProcess.isScripted(["node", "cli.js", "--output-format", "stream-json"]))
        #expect(!ClaudeProcess.isScripted(["claude"]))
        #expect(!ClaudeProcess.isScripted(["claude", "--resume", "explain -p"]))
    }

    /// The bug: a claude started while the app runs is first seen as the shell that's about to become
    /// it. Remembering "not claude" by pid alone hid that session for as long as it ran.
    @Test func aShellThatBecomesClaudeShowsUp() {
        var path = "/bin/zsh"
        let scanner = ClaudeScanner(path: { _ in path }, ttyName: { "/dev/ttys\($0)" })
        #expect(scanner.scan([Info(pid: 500, ppid: 400, tdev: 7, name: "zsh")]).isEmpty)
        path = "/Users/a/.local/share/claude/versions/2.1.332"
        #expect(scanner.scan([Info(pid: 500, ppid: 400, tdev: 7, name: "2.1.332")]) == ["/dev/ttys7": 500])
    }

    @Test func scannerKeepsTheOlderClaudePerTerminalAndSkipsDetachedOnes() {
        var lookups = 0
        let scanner = ClaudeScanner(path: { _ in lookups += 1; return "/x/claude/versions/2.1.332" },
                                    ttyName: { "/dev/ttys\($0)" })
        let procs = [Info(pid: 900, ppid: 800, tdev: 3, name: "2.1.332"),
                     Info(pid: 800, ppid: 700, tdev: 3, name: "2.1.332"),
                     Info(pid: 950, ppid: 1, tdev: -1, name: "2.1.332"),
                     Info(pid: 960, ppid: 1, tdev: 4, name: "claude")]
        #expect(scanner.scan(procs) == ["/dev/ttys3": 800, "/dev/ttys4": 960])
        #expect(scanner.scan(procs) == ["/dev/ttys3": 800, "/dev/ttys4": 960])
        #expect(lookups == 2)   // each process's path looked up once; "claude" never needs it
    }

    @Test func hookWalksUpToItsClaudeAndBorrowsTheTerminal() {
        let tree: [pid_t: Info] = [
            500: Info(pid: 500, ppid: 400, tdev: -1, name: "agent-dock-hook"),
            400: Info(pid: 400, ppid: 300, tdev: -1, name: "sh"),
            300: Info(pid: 300, ppid: 200, tdev: 3, name: "2.1.332"),
            200: Info(pid: 200, ppid: 100, tdev: 3, name: "zsh"),
            100: Info(pid: 100, ppid: 1, tdev: 3, name: "login"),
        ]
        let found = ClaudeProcess.claudeAbove(500, info: { tree[$0] },
                                              path: { $0 == 300 ? "/x/claude/versions/2.1.332" : "/bin/\(tree[$0]!.name)" },
                                              ttyName: { $0 == -1 ? nil : "/dev/ttys00\($0)" })
        #expect(found.tty == "/dev/ttys003")
        #expect(found.claude == 300)
        let none = ClaudeProcess.claudeAbove(200, info: { tree[$0] }, path: { _ in "/bin/zsh" },
                                             ttyName: { $0 == -1 ? nil : "/dev/ttys00\($0)" })
        #expect(none.claude == nil)
        #expect(none.tty == "/dev/ttys003")
    }

    /// "Quit this chat" signals a pid from the last scan, so it first checks that pid is still a claude on
    /// that terminal: the claude may have exited since, or its pid gone to another process.
    @Test func onlyTheClaudeStillOnThatTerminalGetsQuit() {
        let claude = Info(pid: 300, ppid: 200, tdev: 3, name: "2.1.332")
        var procs: [pid_t: Info] = [300: claude, 0: claude, -1: claude]
        func check(_ pid: pid_t, _ tty: String = "/dev/ttys3") -> Bool {
            ClaudeProcess.isClaude(pid, on: tty, info: { procs[$0] },
                                   path: { procs[$0]?.name == "zsh" ? "/bin/zsh" : "/x/claude/versions/2.1.332" },
                                   ttyName: { $0 == -1 ? nil : "/dev/ttys\($0)" })
        }
        #expect(check(300))
        #expect(!check(300, "/dev/ttys4"))
        #expect(!check(0) && !check(-1))   // kill() reads these as "every process in the group" and "every process"
        procs[300] = Info(pid: 300, ppid: 200, tdev: 3, name: "2.1.332", zombie: true)
        #expect(!check(300))
        procs[300] = Info(pid: 300, ppid: 1, tdev: 3, name: "zsh")
        #expect(!check(300))
        procs[300] = nil
        #expect(!check(300))
    }

    @Test func seesAProcessThatHasExited() throws {
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
        defer { argv.forEach { free($0) } }
        try #require(posix_spawn(&pid, "/usr/bin/true", nil, nil, argv, nil) == 0)
        var si = siginfo_t()
        try #require(waitid(P_PID, id_t(pid), &si, WEXITED | WNOWAIT) == 0)   // exited, not yet collected
        #expect(ClaudeProcess.info(pid)?.zombie == true)
        waitpid(pid, nil, 0)
        #expect(ClaudeProcess.info(getpid())?.zombie == false)
    }

    @Test func readsRealProcesses() {
        let me = ClaudeProcess.info(getpid())
        #expect(me?.pid == getpid())
        #expect(me?.ppid == getppid())
        #expect(ClaudeProcess.all().contains { $0.pid == getpid() })
        #expect(ClaudeProcess.path(getpid()) != nil)
        #expect(ClaudeProcess.ttyName(-1) == nil)
    }
}

@Test func codexCommands() {
    for command in ["exec", "app-server", "review", "login", "--help"] {
        #expect(!ClaudeProcess.isCodexChat(["codex", command]))
    }
    for args in [["codex"], ["codex", "resume"], ["codex", "-p", "work"], ["codex", "fix tests"]] {
        #expect(ClaudeProcess.isCodexChat(args))
    }
}
