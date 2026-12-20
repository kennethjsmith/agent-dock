import Darwin

/// Finding running Claude Code processes and the terminals they're on. The app lists every claude
/// that has a terminal; the hook walks up from itself to the claude that started it.
public enum ClaudeProcess {
    /// One process, as the kernel describes it.
    public struct Info: Equatable {
        public var pid: pid_t
        public var ppid: pid_t
        /// Controlling terminal device, or -1 for none.
        public var tdev: dev_t
        /// The kernel's short name for it (p_comm, at most 16 characters).
        public var name: String
        /// It has exited and is waiting for its parent to collect it.
        public var foregroundGroup: pid_t = 0
        public var zombie = false

        public init(pid: pid_t, ppid: pid_t, tdev: dev_t, name: String, zombie: Bool = false) {
            self.pid = pid
            self.ppid = ppid
            self.tdev = tdev
            self.name = name
            self.zombie = zombie
        }

        init(_ kp: kinfo_proc) {
            foregroundGroup = kp.kp_eproc.e_tpgid
            pid = kp.kp_proc.p_pid
            ppid = kp.kp_eproc.e_ppid
            tdev = kp.kp_eproc.e_tdev
            name = withUnsafeBytes(of: kp.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            zombie = kp.kp_proc.p_stat == SZOMB
        }
    }

    /// An npm install is called "claude". The native installer runs Claude from
    /// ~/.local/share/claude/versions/<version>, so its kernel name is the version ("2.1.332"):
    /// for anything not called "claude", check the executable's path.
    public static func isCodexChat(_ args: [String]) -> Bool {
        guard let first = args.dropFirst().first else { return true }
        return !["exec", "e", "review", "app-server", "app", "mcp", "mcp-server", "login", "logout",
                 "sandbox", "debug", "remote-control", "completion", "update", "doctor", "plugin",
                 "features", "cloud", "apply", "help", "--help", "-h", "--version", "-V"].contains(first)
    }

    public static func isClaude(name: String, path: () -> String?) -> Bool {
        if name == "claude" { return true }
        guard let p = path() else { return false }
        return p.hasSuffix("/claude") || p.contains("/claude/versions/")
    }

    /// Whether `pid` is still a claude on this terminal. Asked before signalling a pid remembered from
    /// an earlier scan: that claude may have exited since, and its pid gone to another process.
    public static func isClaude(_ pid: pid_t, on tty: String,
                                info: (pid_t) -> Info? = ClaudeProcess.info,
                                path: (pid_t) -> String? = ClaudeProcess.path,
                                ttyName: (dev_t) -> String? = ClaudeProcess.ttyName) -> Bool {
        guard pid > 1, let p = info(pid), !p.zombie, ttyName(p.tdev) == tty else { return false }
        if p.name == "codex" { return arguments(pid).map(isCodexChat) == true }
        return isClaude(name: p.name, path: { path(pid) })
    }

    public static func info(_ pid: pid_t) -> Info? {
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        return Info(kp)
    }

    /// Every process on the machine.
    public static func all() -> [Info] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
        size = procs.count * stride
        guard sysctl(&mib, 3, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / stride).map(Info.init)
    }

    public static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// A process's command line, from the kernel (KERN_PROCARGS2). nil if it can't be read.
    public static func arguments(_ pid: pid_t) -> [String]? {
        procArgs(pid).flatMap(parseProcArgs)
    }

    /// A process's environment (KERN_PROCARGS2; only this user's own processes). nil if it can't be read.
    public static func environment(_ pid: pid_t) -> [String: String]? {
        procArgs(pid).flatMap(parseProcEnv)
    }

    private static func procArgs(_ pid: pid_t) -> [UInt8]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        return Array(buf.prefix(size))
    }

    /// KERN_PROCARGS2 is argc, the executable path, NUL padding, then argc NUL-terminated arguments,
    /// then the environment as NUL-terminated KEY=value strings, ending at an empty one.
    static func parseProcArgs(_ buf: [UInt8]) -> [String]? {
        splitProcArgs(buf)?.args
    }

    static func parseProcEnv(_ buf: [UInt8]) -> [String: String]? {
        guard let env = splitProcArgs(buf)?.env else { return nil }
        var out: [String: String] = [:]
        for kv in env {
            guard let eq = kv.firstIndex(of: "="), eq != kv.startIndex else { continue }
            let key = String(kv[..<eq])
            if out[key] == nil { out[key] = String(kv[kv.index(after: eq)...]) }   // the first one wins, as in getenv
        }
        return out
    }

    private static func splitProcArgs(_ buf: [UInt8]) -> (args: [String], env: [String])? {
        let head = MemoryLayout<Int32>.size
        guard buf.count > head else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = head
        while i < buf.count && buf[i] != 0 { i += 1 }   // the executable path
        while i < buf.count && buf[i] == 0 { i += 1 }   // padding
        func next() -> String {
            let start = i
            while i < buf.count && buf[i] != 0 { i += 1 }
            defer { i += 1 }
            return String(decoding: buf[start..<i], as: UTF8.self)
        }
        var args: [String] = []
        while args.count < argc && i < buf.count { args.append(next()) }
        var env: [String] = []
        while i < buf.count {
            let s = next()
            if s.isEmpty { break }
            env.append(s)
        }
        return (args, env)
    }

    /// A run that prints a result and exits (`claude -p`, or a program driving claude, as the Agent SDK
    /// does) rather than a chat in a terminal.
    public static func isScripted(_ args: [String]) -> Bool {
        args.contains { a in
            a == "-p" || a == "--print" || ["--print=", "--output-format", "--input-format"].contains { a.hasPrefix($0) }
        }
    }

    /// "/dev/ttys003" for a terminal device; nil for none.
    public static func ttyName(_ tdev: dev_t) -> String? {
        guard tdev != -1, let n = devname(tdev, S_IFCHR) else { return nil }
        let name = String(cString: n)
        return name.isEmpty || name == "??" ? nil : "/dev/" + name
    }

    /// Hooks run in their own session with no terminal, so walk up from `pid` to the claude process
    /// and borrow its terminal. That's how the app matches hook events to Terminal tabs.
    public static func claudeAbove(_ pid: pid_t,
                                   info: (pid_t) -> Info? = ClaudeProcess.info,
                                   path: (pid_t) -> String? = ClaudeProcess.path,
                                   ttyName: (dev_t) -> String? = ClaudeProcess.ttyName) -> (tty: String?, claude: pid_t?) {
        var pid = pid
        var tty: String?
        var claude: pid_t?
        for _ in 0..<12 {
            guard pid > 1, let p = info(pid) else { break }
            if claude == nil && (p.name == "codex" || isClaude(name: p.name, path: { path(p.pid) })) { claude = p.pid }
            if tty == nil { tty = ttyName(p.tdev) }
            if tty != nil && claude != nil { break }
            pid = p.ppid
        }
        return (tty, claude)
    }
}

/// Lists the terminals that have a claude running on them, remembering which processes are claude
/// between scans so each one's path is looked up once. Use from one queue only (hence unchecked Sendable).
public final class ClaudeScanner: @unchecked Sendable {
    private struct Key: Hashable {
        let pid: pid_t
        let name: String
    }

    private var known: [Key: Bool] = [:]
    private let path: (pid_t) -> String?
    private let ttyName: (dev_t) -> String?

    public init(path: @escaping (pid_t) -> String? = ClaudeProcess.path,
                ttyName: @escaping (dev_t) -> String? = ClaudeProcess.ttyName) {
        self.path = path
        self.ttyName = ttyName
    }

    /// Terminal device ("/dev/ttys003") → pid of the claude running on it.
    public func scan(_ procs: [ClaudeProcess.Info] = ClaudeProcess.all()) -> [String: pid_t] {
        var out: [String: pid_t] = [:]
        var alive = Set<Key>()
        for p in procs where p.tdev != -1 {
            // Remembered by pid AND name. A claude started in a new tab is briefly a forked shell
            // ("zsh") before it becomes claude under the same pid; remembering that first "no" by pid
            // alone would hide the session for as long as it runs.
            let key = Key(pid: p.pid, name: p.name)
            alive.insert(key)
            let yes = known[key] ?? (p.name == "codex"
                ? ClaudeProcess.arguments(p.pid).map(ClaudeProcess.isCodexChat) == true
                : ClaudeProcess.isClaude(name: p.name, path: { path(p.pid) }))
            known[key] = yes
            guard yes, let tty = ttyName(p.tdev) else { continue }
            // If a claude runs another claude on the same terminal, the older one is the interactive one.
            if let existing = out[tty], existing < p.pid { continue }
            out[tty] = p.pid
        }
        known = known.filter { alive.contains($0.key) }
        return out
    }
}
