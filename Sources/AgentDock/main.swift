import AppKit
import ClaudeProcess
import Combine
import ServiceManagement

let arguments = CommandLine.arguments

if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    NSApplication.shared.setActivationPolicy(.prohibited)
    MainActor.assumeIsolated { DevModes.snapshot(dir: arguments[i + 1], large: arguments.contains("--large"),
                                                 wallpaper: arguments.firstIndex(of: "--wallpaper").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }) }
    exit(0)
}
if let i = arguments.firstIndex(of: "--focus"), i + 1 < arguments.count {
    TerminalBridge().focus(tty: arguments[i + 1])
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    exit(0)
}
if let i = arguments.firstIndex(of: "--quit"), i + 1 < arguments.count {
    let tty = arguments[i + 1]
    guard let pid = ClaudeScanner().scan()[tty] else {
        print("no claude on \(tty)")
        exit(1)
    }
    SessionStore.endChat(pid, on: tty, closeTab: arguments.contains("--close"), terminal: TerminalBridge())
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))   // the tab closes on the bridge's queue
    exit(0)
}
if arguments.contains("--swipe-test") {
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        DevModes.swipeTest()
    }
    exit(0)
}
if arguments.contains("--feed") {   // run over SSH by Agent Dock on another Mac (Remote.swift)
    Feed.run(once: arguments.contains("--once"))
}
if arguments.contains("--check-remote") {   // can each remoteHosts Mac be reached? No window.
    let ok = MainActor.assumeIsolated { DevModes.checkRemote(Remote.hosts()) }
    exit(ok ? 0 : 1)
}
if arguments.contains("--unregister-login-item") {   // used by Uninstall.command
    try? SMAppService.mainApp.unregister()
    exit(0)
}
if let i = arguments.firstIndex(of: "--dump") {
    let secs = i + 1 < arguments.count ? Double(arguments[i + 1]) ?? 5 : 5
    MainActor.assumeIsolated { DevModes.dump(seconds: secs) }
    exit(0)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: SessionStore?
    private var controller: DockController?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil)
            return
        }
        EventLog.cleanup()
        let store = SessionStore(history: TurnHistory(file: Paths.turnHistory), remotes: Remote.hosts())
        let controller = DockController(store: store, prefs: Prefs.shared)
        let prefs = Prefs.shared
        store.onCue = { cue in
            Sounds.play(cue == .needsYou ? prefs.askSound : prefs.finishSound, volume: prefs.soundVolume)
        }
        prefs.$soundOnlyWhenAway.sink { store.cuesForViewedTab = !$0 }.store(in: &bag)
        prefs.$progress.combineLatest(prefs.$claudeReportsSteps).sink { ClaudeNote.sync(on: $0 && $1) }.store(in: &bag)
        store.start()
        controller.start()
        self.store = store
        self.controller = controller
        LoginItem.enableOnFirstRun()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
