import AppKit
import CoreImage
import SwiftUI

/// `AgentDock --snapshot <dir> [--large]` renders every skin (panel + peek tabs) with sample
/// sessions to PNGs, so looks can be checked without touching the real screen. Add
/// `--wallpaper <image>` to put that picture behind them, blurred under the panels the way
/// frosted glass shows it, for README screenshots.
/// `AgentDock --dump [seconds]` prints what the live detection sees, once a second.
@MainActor
enum DevModes {
    static func snapshot(dir: String, large: Bool, wallpaper: String? = nil) {
        RenderEnv.snapshot = true
        let now = Date()
        func ago(_ s: Double) -> Date { now.addingTimeInterval(-s) }
        let sessions = [
            Session(tty: "/dev/ttys000", number: 1, name: "Fix flaky login test", status: .working,
                    detail: "Bash: swift build -c release", since: ago(42), needsYou: false, isViewed: false, hooked: true,
                    turnStart: ago(140), isCodex: true),
            Session(tty: "/dev/ttys003", number: 2, name: "api-server", status: .approval,
                    detail: "Bash: rm -rf out/cache", since: ago(185), needsYou: true, isViewed: false, hooked: true,
                    remote: "devbox"),
            Session(tty: "/dev/ttys004", number: 3, name: "Write release notes for v2.3", status: .done,
                    detail: "The release notes are in CHANGELOG.md, ready for review.", since: ago(727), needsYou: true, isViewed: false, hooked: true, isCodex: true),
            Session(tty: "/dev/ttys010", number: 4, name: "docs-site", status: .question,
                    detail: "Which page should the new guide link from?", since: ago(64), needsYou: true, isViewed: false, hooked: true),
            Session(tty: "/dev/ttys014", number: 5, name: "dotfiles", status: .done,
                    detail: "Symlinks updated; nothing else changed.", since: ago(3795), needsYou: false, isViewed: false, hooked: true,
                    remote: "devbox"),
            Session(tty: "/dev/ttys008", number: 6, name: "data-pipeline", status: .error,
                    detail: "rate limit: Too many requests", since: ago(20), needsYou: true, isViewed: false, hooked: true),
            Session(tty: "/dev/ttys005", number: 7, name: "Migrate config loading to TOML", status: .plan,
                    detail: "Plan ready for your review", since: ago(300), needsYou: true, isViewed: false, hooked: true),
            Session(tty: "/dev/ttys006", number: 8, name: "Refactor the billing module", status: .working,
                    detail: "Edit: Invoice.swift", since: ago(8), needsYou: false, isViewed: true, hooked: true,
                    turnStart: ago(380), steps: Steps(done: 3, total: 7, at: now.timeIntervalSince1970 - 60), remote: "devbox"),
        ]
        let peekItems = sessions.filter { $0.needsYou && !$0.isViewed }
            .sorted { ($0.status.priority, $0.since) < ($1.status.priority, $1.since) }
        // Made-up past turns: half done within ~80 s, a long tail out to half an hour.
        let history = (1...100).map { 80 * exp(1.3 * sqrt(2) * erfInverse(2 * (Double($0) - 0.5) / 100 - 1)) }.sorted()
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        for skin in Skin.all {
            let m = Metrics(skin: skin, large: large)
            let peekH = CGFloat(peekItems.count) * m.peekH + CGFloat(peekItems.count - 1) * m.peekGap + m.peekPad * 2
            let view = HStack(alignment: .top, spacing: 40) {
                PanelBody(sessions: sessions, skin: skin, m: m, t: 0.9, now: now, hoveredID: sessions[4].id, history: history)
                PeekStack(items: peekItems, skin: skin, m: m, t: 0.9,
                          motion: PeekMotion(hoverID: peekItems.first?.id, hoverAt: -1))
                    .frame(width: m.peekW + m.peekPad, height: peekH)
            }
            .padding(30)
            .background {
                if wallpaper == nil {
                    LinearGradient(colors: [Color(hex: "2B4C7E"), Color(hex: "6B8FC4")], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            let r = ImageRenderer(content: view)
            r.scale = 2
            guard let drawn = r.cgImage else { continue }
            let cg = wallpaper.flatMap { onWallpaper(drawn, $0) } ?? drawn
            guard let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { continue }
            let file = out.appendingPathComponent("\(skin.id)\(large ? "-large" : "").png")
            try? png.write(to: file)
            print(file.path)
        }
    }

    /// Puts the picture behind what was drawn, blurred wherever a panel covers it.
    private static func onWallpaper(_ drawn: CGImage, _ path: String) -> CGImage? {
        guard let wall = CIImage(contentsOf: URL(fileURLWithPath: path), options: [.applyOrientationProperty: true]) else { return nil }
        let top = CIImage(cgImage: drawn)
        let box = top.extent
        let k = max(box.width / wall.extent.width, box.height / wall.extent.height)
        let scaled = wall.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let back = scaled.transformed(by: CGAffineTransform(translationX: (box.width - scaled.extent.width) / 2 - scaled.extent.minX,
                                                            y: (box.height - scaled.extent.height) / 2 - scaled.extent.minY))
            .cropped(to: box)
        let frosted = back.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 44])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5])
            .cropped(to: box)
        // White where a panel is (its fill is over half opaque), black elsewhere, glows included.
        let a = CIVector(x: 0, y: 0, z: 0, w: 10), bias = CIVector(x: -4.5, y: -4.5, z: -4.5, w: 1)
        let mask = top.applyingFilter("CIColorMatrix", parameters: ["inputRVector": a, "inputGVector": a, "inputBVector": a,
                                                                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": bias])
            .applyingFilter("CIColorClamp")
        let under = frosted.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: back, kCIInputMaskImageKey: mask])
        return CIContext().createCGImage(top.composited(over: under), from: box)
    }

    /// `AgentDock --check-remote`: connect to each host's feed once and say what came back.
    static func checkRemote(_ hosts: [String]) -> Bool {
        if hosts.isEmpty { print("Agent Dock: no remoteHosts setting, so it shows this Mac's chats only"); return true }
        var ok = true
        for host in hosts {
            let feed = RemoteFeed(host: host, retry: false)
            feed.start()
            let end = Date().addingTimeInterval(90)
            var said = false
            while Date() < end {
                Thread.sleep(forTimeInterval: 0.25)
                switch feed.state {
                case .connected(let n):
                    print("Agent Dock: \(host) answers (\(n) Claude chat\(n == 1 ? "" : "s") open from this Mac in tmux there)")
                    feed.stop()
                    said = true
                case .failed(let why):
                    print("Agent Dock: can't reach \(host)'s feed: \(why)")
                    ok = false
                    said = true
                case .signIn(let url):
                    if !said { print("Agent Dock: \(host) asks to sign in first: \(url.absoluteString)") }
                    said = true
                    continue
                case .connecting:
                    continue
                }
                break
            }
            if case .connected = feed.state {} else if case .failed = feed.state {} else {
                print("Agent Dock: no answer from \(host)")
                ok = false
            }
            feed.stop()
        }
        return ok
    }

    static func dump(seconds: Double) {
        let store = SessionStore(remotes: Remote.hosts())
        store.start()
        let end = Date().addingTimeInterval(seconds)
        var n = 0
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            n += 1
            print("— tick \(n)")
            for s in store.sessions {
                let flags = (s.needsYou ? " NEEDS-YOU" : "") + (s.isViewed ? " viewed" : "") + (s.hooked ? " hooked" : "")
                print("  \(s.number). [\(s.status.rawValue)]\(flags) \(s.name) — \(s.detail.prefix(70)) (\(Fmt.short(Date().timeIntervalSince(s.since))))")
                if let e = Estimate.make(turnStart: s.turnStart, steps: s.steps, history: store.turnLengths, now: Date()) {
                    print("     progress: \(e.label()), bar \(Int(e.fraction * 100))%, turn \(Fmt.short(Date().timeIntervalSince(s.turnStart!)))")
                }
            }
            if store.automationBlocked { print("  ! Terminal automation not allowed") }
            if n == 1 { print("  past turns known: \(store.turnLengths.count)") }
        }
    }

    /// `AgentDock --swipe-test`: runs its own dock, waits for peek tabs, then feeds synthetic drags,
    /// swipes and clicks through the app's event monitor and prints what's still peeking after each.
    static func swipeTest() {
        let store = SessionStore()
        let dock = DockController(store: store, prefs: Prefs.shared)
        store.start()
        dock.start()
        let w = dock.peekWindow
        let m = Metrics(skin: Prefs.shared.skin, large: Prefs.shared.large)
        func names() -> String { store.peekSessions.map(\.name).joined(separator: ", ") }
        func tabY(_ i: Int) -> CGFloat { w.frame.height - (m.peekPad + CGFloat(i) * (m.peekH + m.peekGap) + m.peekH / 2) }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ i: Int) {
            NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: tabY(i)), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        }
        func scroll(_ phase: Int64, _ dx: Int32, _ i: Int) {
            let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)!
            e.location = CGPoint(x: w.frame.minX + 150, y: (NSScreen.screens.first?.frame.maxY ?? 0) - (w.frame.minY + tabY(i)))
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(w.windowNumber))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(w.windowNumber))
            if let ns = NSEvent(cgEvent: e) { NSApp.postEvent(ns, atStart: false) }
        }
        func wait(_ s: Double) {
            let end = Date().addingTimeInterval(s)
            while let e = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
        }

        wait(3)
        print("peeking:", names())
        print("-- short drag (should spring back)")
        mouse(.leftMouseDown, 150, 0)
        for x in stride(from: 146, through: 134, by: -4) { wait(0.03); mouse(.leftMouseDragged, CGFloat(x), 0) }
        wait(0.2)
        mouse(.leftMouseUp, 134, 0)
        wait(0.6)
        print("peeking:", names())
        print("-- drag into the edge")
        mouse(.leftMouseDown, 150, 0)
        for x in stride(from: 140, through: 0, by: -10) { wait(0.016); mouse(.leftMouseDragged, CGFloat(x), 0) }
        mouse(.leftMouseUp, 0, 0)
        wait(0.6)
        print("peeking:", names(), "| undo:", store.undoLabel ?? "-")
        print("-- vertical two-finger scroll and a rightward swipe (both should leave it alone)")
        scroll(1, 0, 0)
        for _ in 0..<10 {
            wait(0.016)
            let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 14, wheel2: 0, wheel3: 0)!
            e.location = CGPoint(x: w.frame.minX + 150, y: (NSScreen.screens.first?.frame.maxY ?? 0) - (w.frame.minY + tabY(0)))
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
            e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 14)
            if let ns = NSEvent(cgEvent: e) { NSApp.postEvent(ns, atStart: false) }
        }
        scroll(4, 0, 0)
        wait(0.4)
        scroll(1, 0, 0)
        for _ in 0..<10 { wait(0.016); scroll(2, -12, 0) }
        scroll(4, 0, 0)
        wait(0.6)
        print("peeking:", names())
        print("-- two-finger swipe")
        scroll(1, 0, 0)
        for _ in 0..<10 { wait(0.016); scroll(2, 12, 0) }
        scroll(4, 0, 0)
        wait(0.6)
        print("peeking:", names())
        print("-- click the ×")
        mouse(.leftMouseDown, m.peekW - m.peekClose / 2, 0)
        mouse(.leftMouseUp, m.peekW - m.peekClose / 2, 0)
        wait(0.6)
        print("peeking:", names(), "| undo:", store.undoLabel ?? "-")
        print("still flagged in the panel:", store.sessions.filter(\.needsYou).map { "\($0.name) [\($0.status.rawValue)\($0.quiet ? ", hidden" : "")]" }.joined(separator: ", "))
        store.undoDismiss()
        wait(0.3)
        print("after undo:", names())
    }
}

/// Inverse of erf (Winitzki's approximation), for spreading the snapshot's made-up turn lengths.
private func erfInverse(_ x: Double) -> Double {
    let a = 0.147, ln = log(1 - x * x)
    let t = 2 / (Double.pi * a) + ln / 2
    return (x < 0 ? -1 : 1) * sqrt(sqrt(t * t - ln / a) - t)
}
