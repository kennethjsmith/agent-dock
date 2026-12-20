import AppKit
import ServiceManagement

@MainActor
final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let defaults = UserDefaults.standard

    @Published var skinID: String { didSet { defaults.set(skinID, forKey: "skin") } }
    @Published var large: Bool { didSet { defaults.set(large, forKey: "large") } }
    @Published var peek: Bool { didSet { defaults.set(peek, forKey: "peek") } }
    /// A bar and a time estimate on working rows.
    @Published var progress: Bool { didSet { defaults.set(progress, forKey: "progress") } }
    /// Hand Claude a note asking for "⏱ 2/5" progress lines (see ClaudeNote).
    @Published var claudeReportsSteps: Bool { didSet { defaults.set(claudeReportsSteps, forKey: "claudeReportsSteps") } }
    /// Sound names (see Sounds); "" is off.
    @Published var finishSound: String { didSet { defaults.set(finishSound, forKey: "finishSound") } }
    @Published var askSound: String { didSet { defaults.set(askSound, forKey: "askSound") } }
    /// Where the volume slider sits, 0...1 (Sounds.gain turns it into loudness).
    @Published var soundVolume: Double { didSet { defaults.set(soundVolume, forKey: "soundVolume") } }
    /// No sound for the Terminal tab you're looking at, like the peek tabs. Off: a sound every time.
    @Published var soundOnlyWhenAway: Bool { didSet { defaults.set(soundOnlyWhenAway, forKey: "soundOnlyWhenAway") } }

    private init() {
        skinID = defaults.string(forKey: "skin") ?? Skin.glass.id
        large = defaults.bool(forKey: "large")
        peek = defaults.object(forKey: "peek") as? Bool ?? true
        progress = defaults.object(forKey: "progress") as? Bool ?? true
        claudeReportsSteps = defaults.bool(forKey: "claudeReportsSteps")
        finishSound = defaults.string(forKey: "finishSound") ?? "Pop"
        askSound = defaults.string(forKey: "askSound") ?? "Glass"
        soundVolume = min(1, max(0, defaults.object(forKey: "soundVolume") as? Double ?? 1))
        soundOnlyWhenAway = defaults.object(forKey: "soundOnlyWhenAway") as? Bool ?? true
    }

    var skin: Skin { Skin.byID(skinID) }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Agent Dock: login item change failed: \(error)")
        }
    }

    /// Turn "open at login" on the first time the installed app runs.
    static func enableOnFirstRun() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let key = "loginItemOffered"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        set(true)
    }
}
