import AppKit
import Foundation
import Testing
@testable import AgentDock

/// Text formatting, tab-title glyphs, statuses, sounds.
struct FormattingTests {
    @Test func clocks() {
        #expect(Fmt.clock(42) == "0:42")
        #expect(Fmt.clock(727) == "12:07")
        #expect(Fmt.clock(3795) == "1:03:15")
        #expect(Fmt.short(42) == "42s")
        #expect(Fmt.short(720) == "12m")
        #expect(Fmt.short(3600) == "1h")
        #expect(Fmt.short(3780) == "1h 3m")
        #expect(Fmt.short(2 * 86400 + 5) == "2d")
        #expect(Fmt.short(-5) == "0s")
    }

    @Test func firstLineOfAMessage() {
        #expect(Fmt.firstLine("```swift\nlet x = 1\n```") == "let x = 1")
        #expect(Fmt.firstLine("\n\n## **Done**: `swift build` passes\nmore") == "Done: swift build passes")
        #expect(Fmt.firstLine("- first bullet\n- second") == "first bullet")
        #expect(Fmt.firstLine("| a | b |\n---\nText") == "Text")
        #expect(Fmt.singleLine("one\n\n  two  \nthree") == "one two three")
    }

    @Test(arguments: [
        ("✳ Fix login", false), ("◐ Fix login", true), ("◓ x", true), ("⠋ x", true),
        ("Fix login", nil), ("", nil),
    ] as [(String, Bool?)])
    func tabTitleGlyphs(title: String, working: Bool?) {
        #expect(TitleGlyph.working(title) == working)
    }

    @Test func titlesLoseTheirGlyph() {
        #expect(TitleGlyph.strip("✳ Fix login") == "Fix login")
        #expect(TitleGlyph.strip("◐  api-server ") == "api-server")
        #expect(TitleGlyph.strip("Plain") == "Plain")
    }

    @Test func statuses() {
        let byUrgency = [Status.approval, .question, .plan, .error, .done, .working, .idle]
        #expect(byUrgency.map(\.priority) == Array(0..<7))
        #expect(byUrgency.filter(\.isAsk) == [.approval, .question, .plan])
        #expect(byUrgency.filter(\.wantsAttention) == [.approval, .question, .plan, .error, .done])
    }

    @Test func soundsFolderListing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dock-sounds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for f in ["Zap.mp3", "airhorn.WAV", "notes.txt", "Bell 2.aiff", "Bell 10.aiff"] {
            try Data().write(to: dir.appendingPathComponent(f))
        }
        #expect(Sounds.names(in: dir) == ["airhorn", "Bell 2", "Bell 10", "Zap"])
        #expect(Sounds.file(named: "Zap", in: [dir])?.lastPathComponent == "Zap.mp3")
        #expect(Sounds.file(named: "notes", in: [dir]) == nil)
        #expect(Sounds.names(in: dir.appendingPathComponent("missing")).isEmpty)
    }

    @Test func volumeSliderIsEvenToTheEar() {
        #expect(Sounds.gain(1) == 1)
        #expect(Sounds.gain(0.5) == 0.25)      // -12 dB halfway
        #expect(Sounds.gain(0) == 0)
        #expect(Sounds.gain(-1) == 0)
        #expect(Sounds.gain(2) == 1)
    }

    @MainActor @Test func soundRowPlayButtonPreviewsAndTheNameChooses() {
        var log: [String] = []
        let row = SoundRowView(title: "Glass", checked: false, onChoose: { log.append("choose") }, onPreview: { log.append("preview") })
        row.setFrameSize(NSSize(width: 260, height: SoundRowView.rowHeight))
        func click(_ x: CGFloat) {
            row.mouseUp(with: NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: x, y: row.bounds.midY), modifierFlags: [],
                                                 timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!)
        }
        click(260 - 15 - 8)   // the ▶
        click(40)             // the name
        #expect(log == ["preview", "choose"])
        let off = SoundRowView(title: "Off", checked: true, onChoose: { log.append("off") }, onPreview: nil)
        off.setFrameSize(NSSize(width: 260, height: SoundRowView.rowHeight))
        off.mouseUp(with: NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 260 - 23, y: 10), modifierFlags: [],
                                             timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!)
        #expect(log.last == "off")   // no ▶ on Off: the whole row chooses
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Library/Sounds/Glass.aiff")))
    func defaultSoundsExist() {
        let system = Sounds.names(in: Sounds.systemFolder)
        #expect(system.contains("Glass"))
        #expect(system.contains("Pop"))
    }
}

/// scripts/install-hooks.py, run against a throwaway home folder.
struct InstallHooksTests {
    static let python = "/usr/bin/python3"
    static let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../scripts/install-hooks.py").standardized.path

    let home = FileManager.default.temporaryDirectory.appendingPathComponent("dock-home-\(UUID().uuidString)")
    var settings: URL { home.appendingPathComponent(".claude/settings.json") }

    @discardableResult
    func run(_ args: String...) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.python)
        p.arguments = [Self.script] + args
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    func hooks() throws -> [String: [[String: Any]]] {
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any]
        return obj?["hooks"] as? [String: [[String: Any]]] ?? [:]
    }

    func ours(_ hooks: [String: [[String: Any]]]) -> Int {
        hooks.values.flatMap { $0 }.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
            .filter { ($0["command"] as? String ?? "").contains("agent-dock-hook") }.count
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: python)))
    func installIsIdempotentAndRemoveLeavesOtherHooksAlone() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mine: [String: Any] = ["model": "opus", "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]]]
        try JSONSerialization.data(withJSONObject: mine).write(to: settings)

        #expect(try run() == 0)
        #expect(try run() == 0)
        var h = try hooks()
        #expect(ours(h) == 15)                       // once per event plus the note, even after installing twice
        #expect(h.count == 14)
        #expect(h["Stop"]?.count == 2)               // yours, then ours
        let entry = h["PermissionRequest"]?.first?["hooks"] as? [[String: Any]]
        #expect(entry?.first?["async"] as? Bool == true)
        // At session start: the async status hook, then the note hook, which has to run in step to be heard.
        let start = (h["SessionStart"] ?? []).compactMap { ($0["hooks"] as? [[String: Any]])?.first }
        #expect(start.map { $0["async"] as? Bool } == [true, nil])
        #expect((start.last?["command"] as? String)?.hasSuffix("agent-dock-hook\" --context") == true)
        let backups = try FileManager.default.contentsOfDirectory(atPath: settings.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("settings.json.before-agent-dock-hooks-") }
        #expect(backups.count == 1)

        #expect(try run("--remove") == 0)
        h = try hooks()
        #expect(ours(h) == 0)
        #expect(Array(h.keys) == ["Stop"])
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any]
        #expect(obj?["model"] as? String == "opus")
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: python)))
    func installCreatesSettingsWhenThereAreNone() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        #expect(try run("--remove") == 0)            // nothing to remove: no file appears
        #expect(!FileManager.default.fileExists(atPath: settings.path))
        #expect(try run() == 0)
        #expect(ours(try hooks()) == 15)
    }
}
