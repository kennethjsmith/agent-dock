import AppKit
import Darwin
import ClaudeProcess

/// Refresh a short lease while the focused iTerm2 pane wants OpenAI dictation: Codex owns its foreground process
/// group, or it shows a chat on another Mac over SSH (Claude or Codex: neither can hear this Mac's microphone there).
final class DictationFocus: @unchecked Sendable {
    private var timer: DispatchSourceTimer?
    private var expires: Int64 = 0
    private let scanner = ClaudeScanner()
    private let lock = NSLock()
    private var _remoteTTYs: Set<String> = []

    /// Terminal devices here whose tab is showing another Mac's chat (RemoteMerge.Result.shownTTYs).
    var remoteTTYs: Set<String> {
        get { lock.withLock { _remoteTTYs } }
        set { lock.withLock { _remoteTTYs = newValue } }
    }

    private let cli = "/Applications/Karabiner-Elements.app/Contents/Helpers/karabiner_cli"

    func start() {
        guard self.timer == nil, FileManager.default.isExecutableFile(atPath: cli) else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "agent-dock.dictation"))
        self.timer = timer
        timer.schedule(deadline: .now(), repeating: .milliseconds(120), leeway: .milliseconds(15))
        timer.setEventHandler { [weak self] in self?.update() }
        timer.resume()
    }

    deinit { timer?.cancel() }

    private func wantsDictation() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == TerminalBridge.iTermID,
              let tty = TerminalBridge.activeITermTTY(), tty.hasPrefix("/dev/ttys") else { return false }
        if remoteTTYs.contains(tty) { return true }
        let processes = ClaudeProcess.all()
        guard let pid = scanner.scan(processes)[tty] else { return false }
        return processes.contains { $0.pid == pid && $0.name == "codex" && $0.foregroundGroup == getpgid(pid) }
    }

    private func update() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let enabled = wantsDictation()
        if enabled ? expires > now + 400 : expires == 0 { return }
        let value = enabled ? now + 1500 : 0
        let command = Process()
        command.executableURL = URL(fileURLWithPath: cli)
        command.arguments = ["--set-variables", "{\"agent_dock_iterm_codex_until\":\(value)}"]
        do {
            try command.run()
            command.waitUntilExit()
            if command.terminationStatus == 0 { expires = value }
        } catch { expires = 0 }
    }
}
