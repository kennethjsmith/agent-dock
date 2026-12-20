import AppKit
import Darwin
import ClaudeProcess

/// Refresh a short lease while Codex owns the foreground process group in the focused pane.
final class DictationFocus: @unchecked Sendable {
    private var timer: DispatchSourceTimer?
    private var expires: Int64 = 0
    private let scanner = ClaudeScanner()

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

    private func hasCodexFocus() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == TerminalBridge.iTermID,
              let tty = TerminalBridge.activeITermTTY(), tty.hasPrefix("/dev/ttys") else { return false }
        let processes = ClaudeProcess.all()
        guard let pid = scanner.scan(processes)[tty] else { return false }
        return processes.contains { $0.pid == pid && $0.name == "codex" && $0.foregroundGroup == getpgid(pid) }
    }

    private func update() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let enabled = hasCodexFocus()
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
