import AppKit
import Combine
import SwiftUI

@MainActor
final class DockUIState: ObservableObject {
    @Published var panelVisible = false
    @Published var peekVisible = false
    @Published var hoveredID: String?
    @Published var maxRows = 30
    @Published var motion = PeekMotion()
}

/// Borderless, never takes focus, floats over everything (full-screen apps included), on every Space.
final class DockPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click on an inactive panel go straight to its buttons.
final class ClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the two windows: the full panel (slides out when the mouse touches the left edge) and the
/// peek strip (tabs for sessions that need you, shown while the panel is tucked away).
@MainActor
final class DockController {
    private let store: SessionStore
    private let prefs: Prefs
    let ui = DockUIState()
    private let panel = DockPanel()
    private let peek = DockPanel()
    private var timer: Timer?
    private var edgeSince: Date?
    private var lastInside = Date.distantPast
    private var menuOpen = false
    private var bag = Set<AnyCancellable>()
    private var monitor: Any?
    private var grab: Grab?
    /// After a tab is dragged into the edge, the pointer is sitting on the edge: don't treat that as
    /// "open the panel" until it has moved away once.
    private var suppressReveal = false

    /// A peek tab held by the mouse (click or drag) or by two fingers on a trackpad.
    private struct Grab {
        let id: String
        let swipe: Bool
        var startX: CGFloat = 0
        var onClose = false
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var moved = false
        var vertical = false
        var samples: [(t: Double, dx: CGFloat)] = []
    }

    init(store: SessionStore, prefs: Prefs) {
        self.store = store
        self.prefs = prefs
    }

    private var screen: NSScreen? { NSScreen.screens.first }
    private var metrics: Metrics { Metrics(skin: prefs.skin, large: prefs.large) }
    private var rows: [Session] { Array(store.sessions.prefix(ui.maxRows)) }

    func start() {
        let panelView = ClickHostingView(rootView: PanelHost(
            store: store, prefs: prefs, ui: ui,
            onMenu: { [weak self] in self?.showMenu() },
            onAllow: { Self.openAutomationSettings() }))
        panelView.sizingOptions = []
        panel.contentView = panelView
        panel.hasShadow = true

        let peekView = ClickHostingView(rootView: PeekHost(store: store, prefs: prefs, ui: ui))
        peekView.sizingOptions = []
        peek.contentView = peekView
        peek.hasShadow = false

        relayout()

        store.$sessions.sink { [weak self] _ in self?.relayoutSoon() }.store(in: &bag)
        prefs.objectWillChange.sink { [weak self] _ in self?.relayoutSoon() }.store(in: &bag)

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
        nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuOpen = true }
        }
        nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.menuOpen = false
                self?.lastInside = Date()
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                                             .rightMouseDown, .scrollWheel]) { [weak self] e in
            MainActor.assumeIsolated { () -> NSEvent? in
                guard let self else { return e }
                return self.handle(e)
            }
        }

        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Mouse

    private func tick() {
        guard let screen else { return }
        let p = NSEvent.mouseLocation
        let sf = screen.frame
        let now = Date()
        // Touching the left edge (not while dragging something) reveals the panel, like the Dock.
        let atEdge = p.x <= sf.minX + 1 && p.y >= sf.minY && p.y <= sf.maxY && NSEvent.pressedMouseButtons == 0
        if p.x > sf.minX + 2 { suppressReveal = false }

        if ui.panelVisible {
            if menuOpen || atEdge || panel.frame.insetBy(dx: -24, dy: -24).contains(p) {
                lastInside = now
            } else if now.timeIntervalSince(lastInside) > 0.45 {
                hide()
            }
            var hovered: String?
            let local = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
            if local.x >= 0, local.x <= panel.frame.width, let i = metrics.rowIndex(atY: local.y), i < rows.count {
                hovered = rows[i].id
            }
            if ui.hoveredID != hovered { ui.hoveredID = hovered }
        } else if atEdge && !suppressReveal && grab == nil {
            if edgeSince == nil { edgeSince = now }
            if let since = edgeSince, now.timeIntervalSince(since) >= 0.12 {
                edgeSince = nil
                show()
            }
        } else {
            edgeSince = nil
        }
        updatePeekMotion(p, now.timeIntervalSinceReferenceDate)
        updatePeek()
    }

    /// Finish animations (commit dismissals), forget tabs that went away by themselves, track hover.
    private func updatePeekMotion(_ p: NSPoint, _ t: Double) {
        var mo = ui.motion
        let done = mo.finished(t)
        if !done.out.isEmpty { store.dismiss(done.out) }
        for id in done.out + done.back { mo.releases[id] = nil }
        let items = store.peekSessions
        let ids = Set(items.map(\.id))
        for id in mo.releases.keys where !ids.contains(id) { mo.releases[id] = nil }
        if let g = grab, !ids.contains(g.id) {
            grab = nil
            mo.dragID = nil
        }
        if grab == nil {
            var hit: (s: Session, onClose: Bool)?
            if ui.peekVisible && !ui.panelVisible && peek.frame.contains(p) {
                hit = peekHit(CGPoint(x: p.x - peek.frame.minX, y: peek.frame.maxY - p.y), items, mo, t)
            }
            mo.hover(hit?.s.id, t)
            mo.overClose = hit?.onClose ?? false
        }
        if mo != ui.motion { ui.motion = mo }
    }

    private func handle(_ e: NSEvent) -> NSEvent? {
        let m = metrics
        // A drag that started on a peek tab keeps going wherever the pointer wanders.
        if e.type == .leftMouseDragged || e.type == .leftMouseUp, let g = grab, !g.swipe {
            e.type == .leftMouseDragged ? dragMoved(g, Self.screenX(e)) : dragEnded(g, Self.screenX(e))
            return nil
        }
        if e.type == .scrollWheel, let g = grab, g.swipe {
            swipe(e, nil)
            return nil
        }
        if e.window === panel {
            let p = e.locationInWindow
            let y = panel.frame.height - p.y
            var row: Session?
            if p.x >= m.pad, p.x <= panel.frame.width - m.pad, let i = m.rowIndex(atY: y), i < rows.count { row = rows[i] }
            switch e.type {
            case .rightMouseDown:
                showMenu(for: row)
                return nil
            case .leftMouseDown:
                guard let row else { return e }
                store.focus(row)
                hide()
                return nil
            default:
                return e
            }
        }
        // Scroll events can come without a window; place those by where they happened on screen.
        let loose = e.window == nil && e.type == .scrollWheel && peek.isVisible && peek.frame.contains(e.locationInWindow)
        if e.window === peek || loose {
            let t = now
            let local = loose
                ? CGPoint(x: e.locationInWindow.x - peek.frame.minX, y: peek.frame.maxY - e.locationInWindow.y)
                : CGPoint(x: e.locationInWindow.x, y: peek.frame.height - e.locationInWindow.y)
            let hit = peekHit(local, store.peekSessions, ui.motion, t)
            switch e.type {
            case .rightMouseDown:
                showMenu(in: peek, for: hit?.s)
            case .leftMouseDown:
                if let hit { grab = Grab(id: hit.s.id, swipe: false, startX: Self.screenX(e), onClose: hit.onClose) }
            case .scrollWheel:
                swipe(e, hit?.s)
            default:
                return e
            }
            return nil
        }
        return e
    }

    private var now: Double { Date().timeIntervalSinceReferenceDate }

    /// Where a mouse event happened, in screen x.
    private static func screenX(_ e: NSEvent) -> CGFloat {
        guard let w = e.window else { return e.locationInWindow.x }   // window-less events are in screen coordinates
        return w.frame.minX + e.locationInWindow.x
    }

    /// For `--swipe-test`.
    var peekWindow: NSWindow { peek }

    private func peekHit(_ local: CGPoint, _ items: [Session], _ mo: PeekMotion, _ t: Double) -> (s: Session, onClose: Bool)? {
        guard let hit = PeekLayout(m: metrics).hit(local, items.map(\.id), mo, t),
              let s = items.first(where: { $0.id == hit.id }) else { return nil }
        return (s, hit.onClose)
    }

    // MARK: Swiping tabs away

    private func stretch(_ dx: CGFloat) -> CGFloat { PeekMotion.stretch(dx) }

    private func dragMoved(_ g: Grab, _ x: CGFloat) {
        var g = g
        g.dx = x - g.startX
        if !g.moved && abs(g.dx) < 4 {
            grab = g
            return
        }
        g.moved = true
        g.samples = (g.samples + [(now, g.dx)]).suffix(8)
        grab = g
        var mo = ui.motion
        mo.dragID = g.id
        mo.dragX = stretch(g.dx)
        ui.motion = mo
    }

    private func dragEnded(_ g: Grab, _ x: CGFloat) {
        grab = nil
        if !g.moved {
            // A plain click: the × dismisses, anywhere else goes to the tab.
            if g.onClose {
                letGo(g.id, from: 0, out: true)
            } else if let s = store.peekSessions.first(where: { $0.id == g.id }) {
                store.focus(s)
            }
            return
        }
        suppressReveal = true
        let atEdge = x <= (screen?.frame.minX ?? 0) + 2
        letGo(g.id, from: stretch(g.dx), out: flung(g) || (atEdge && g.dx < -12))
    }

    /// Two-finger swipe on a trackpad (or Magic Mouse). Sideways only; momentum after lifting is ignored.
    private func swipe(_ e: NSEvent, _ s: Session?) {
        guard e.hasPreciseScrollingDeltas, e.momentumPhase.isEmpty else { return }
        if e.phase.contains(.began) {
            grab = s.map { Grab(id: $0.id, swipe: true) }
            return
        }
        guard var g = grab, g.swipe else { return }
        if e.phase.contains(.changed) {
            // With natural scrolling the deltas already follow the fingers; otherwise flip them.
            g.dx += e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX
            g.dy += abs(e.scrollingDeltaY)
            if !g.moved && !g.vertical && abs(g.dx) + g.dy > 6 {
                if abs(g.dx) >= g.dy { g.moved = true } else { g.vertical = true }
            }
            if g.moved {
                g.samples = (g.samples + [(now, g.dx)]).suffix(8)
                var mo = ui.motion
                mo.dragID = g.id
                mo.dragX = stretch(g.dx)
                ui.motion = mo
            }
            grab = g
        } else if e.phase.contains(.ended) || e.phase.contains(.cancelled) {
            grab = nil
            if g.moved { letGo(g.id, from: stretch(g.dx), out: e.phase.contains(.ended) && flung(g)) }
        }
    }

    private func flung(_ g: Grab) -> Bool {
        PeekMotion.isFling(dx: g.dx, samples: g.samples, now: now, width: metrics.peekW)
    }

    private func letGo(_ id: String, from: CGFloat, out: Bool) {
        var mo = ui.motion
        if mo.dragID == id {
            mo.dragID = nil
            mo.dragX = 0
        }
        mo.releases[id] = PeekMotion.Release(from: from, at: now, out: out)
        ui.motion = mo
    }

    /// Slide the peek tabs that are showing off the edge; dismiss the rest straight away.
    private func dismiss(_ ids: [String]) {
        let peeking = Set(store.peekSessions.map(\.id))
        if ui.peekVisible {
            for id in ids where peeking.contains(id) { letGo(id, from: 0, out: true) }
            store.dismiss(ids.filter { !peeking.contains($0) })
        } else {
            store.dismiss(ids)
        }
    }

    // MARK: Showing and hiding

    private func show() {
        guard !ui.panelVisible, screen != nil else { return }
        ui.hoveredID = nil
        ui.panelVisible = true
        lastInside = Date()
        peek.orderOut(nil)
        ui.peekVisible = false
        let target = panelFrame(shown: true)
        panel.setFrame(panelFrame(shown: false), display: true)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
        }
    }

    private func hide() {
        guard ui.panelVisible else { return }
        ui.panelVisible = false
        ui.hoveredID = nil
        let target = panelFrame(shown: false)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.ui.panelVisible else { return }
                self.panel.orderOut(nil)
                self.updatePeek()
            }
        })
    }

    private func panelFrame(shown: Bool) -> NSRect {
        guard let screen else { return .zero }
        let m = metrics
        let vf = screen.visibleFrame
        let h = m.height(rows: rows.count)
        let y = (vf.midY - h / 2).rounded()
        let x = shown ? screen.frame.minX : screen.frame.minX - m.width - 30
        return NSRect(x: x, y: y, width: m.width, height: h)
    }

    /// The peek strip drifts slowly up and down so nothing sits still on screen long enough to burn in.
    private func peekFrame(_ items: [Session]) -> NSRect {
        guard let screen else { return .zero }
        let m = metrics
        let t = now
        let h = PeekLayout(m: m).height(items.map(\.id), ui.motion, t)
        let vf = screen.visibleFrame
        let drift = 0.65 * sin(t / 41) + 0.35 * sin(t / 97 + 1.3)
        let range = max(0, min(180, (vf.height - h) / 2 - 20))
        let y = (vf.midY - h / 2 + CGFloat(drift) * range).rounded()
        return NSRect(x: screen.frame.minX, y: y, width: m.peekW + m.peekPad, height: h)
    }

    private func updatePeek() {
        let items = store.peekSessions
        if prefs.peek && !ui.panelVisible && !items.isEmpty && screen != nil {
            let f = peekFrame(items)
            if peek.frame != f { peek.setFrame(f, display: true) }
            if !peek.isVisible { peek.orderFrontRegardless() }
            if !ui.peekVisible { ui.peekVisible = true }
        } else if peek.isVisible || ui.peekVisible {
            peek.orderOut(nil)
            ui.peekVisible = false
        }
    }

    private func relayoutSoon() {
        // @Published fires before the value changes; lay out on the next turn of the run loop.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.relayout() }
        }
    }

    private func relayout() {
        guard let screen else { return }
        let maxRows = metrics.maxRows(fitting: screen.visibleFrame.height - 40)
        if ui.maxRows != maxRows { ui.maxRows = maxRows }
        if ui.panelVisible {
            panel.setFrame(panelFrame(shown: true), display: true)
        } else if !panel.isVisible {
            panel.setFrame(panelFrame(shown: false), display: false)
        }
        panel.invalidateShadow()
        updatePeek()
    }

    // MARK: Menu

    private func showMenu(in window: NSWindow? = nil, for s: Session? = nil) {
        let win = window ?? panel
        guard let view = win.contentView else { return }
        let menu = NSMenu()
        if let s {
            menu.addItem(ActionItem("Show in Terminal") { [weak self] in
                self?.store.focus(s)
                self?.hide()
            })
            if s.needsYou && !s.quiet {
                menu.addItem(ActionItem(s.status.isAsk ? "Dismiss (stays listed until answered)" : "Dismiss") { [weak self] in
                    self?.dismiss([s.id])
                })
            }
            menu.addItem(.separator())
            addQuitItems(for: s, to: menu)
            menu.addItem(.separator())
        }
        let flagged = store.sessions.filter { $0.needsYou && !$0.quiet }
        if flagged.count > 1 || (s == nil && !flagged.isEmpty) {
            menu.addItem(ActionItem("Dismiss all (\(flagged.count))") { [weak self] in self?.dismiss(flagged.map(\.id)) })
        }
        if let label = store.undoLabel {
            menu.addItem(ActionItem(label) { [weak self] in self?.store.undoDismiss() })
        }
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        addRemoteItems(to: menu)
        let skins = NSMenu()
        for s in Skin.all {
            skins.addItem(ActionItem(s.name, checked: prefs.skinID == s.id) { [weak self] in self?.prefs.skinID = s.id })
        }
        let skinItem = NSMenuItem(title: "Skin", action: nil, keyEquivalent: "")
        skinItem.submenu = skins
        menu.addItem(skinItem)
        menu.addItem(ActionItem("Large size", checked: prefs.large) { [weak self] in self?.prefs.large.toggle() })
        menu.addItem(ActionItem("Peek out when Claude needs you", checked: prefs.peek) { [weak self] in self?.prefs.peek.toggle() })
        addProgressItems(to: menu)
        menu.addItem(.separator())
        addSoundItems(to: menu)
        menu.addItem(.separator())
        if Bundle.main.bundleIdentifier != nil {
            menu.addItem(ActionItem("Open at login", checked: LoginItem.isEnabled) { LoginItem.set(!LoginItem.isEnabled) })
        }
        menu.addItem(ActionItem("Quit Claude Dock") { NSApp.terminate(nil) })
        let p = win.convertPoint(fromScreen: NSEvent.mouseLocation)
        menu.popUp(positioning: nil, at: view.convert(p, from: nil), in: view)
    }

    /// How each other Mac in the remoteHosts setting is doing, with its sign-in link when SSH wants one.
    private func addRemoteItems(to menu: NSMenu) {
        guard !store.feeds.isEmpty else { return }
        for f in store.feeds {
            switch f.state {
            case .connecting:
                menu.addItem(disabled("\(f.host): connecting…"))
            case .connected(let n):
                menu.addItem(disabled("\(f.host): connected, \(n) chat\(n == 1 ? "" : "s") from this Mac"))
            case .signIn(let url):
                let item = ActionItem("\(f.host): sign in to connect…") { NSWorkspace.shared.open(url) }
                item.toolTip = url.absoluteString
                menu.addItem(item)
            case .failed(let why):
                let item = disabled("\(f.host): not connected, trying again")
                item.toolTip = why
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// Ending a chat: quit Claude and leave the tab at the shell, or close the tab as well.
    private func addQuitItems(for s: Session, to menu: NSMenu) {
        let quit = ActionItem("Quit this chat") { [weak self] in self?.store.quit(s, closeTab: false) }
        quit.toolTip = s.remote.map { "Ends Claude on \($0); its tmux window stays open at the shell. claude --resume picks the chat up again." }
            ?? "Ends Claude in this tab, which stays open at the shell. claude --resume picks the chat up again."
        menu.addItem(quit)
        if s.inTerminal && s.remote == nil {
            let close = ActionItem("Close this tab") { [weak self] in self?.store.quit(s, closeTab: true) }
            close.toolTip = "Quits Claude, then closes its Terminal tab. claude --resume picks the chat up again."
            menu.addItem(close)
        }
    }

    /// The progress bar on working rows, and whether to ask Claude for its own step counts.
    private func addProgressItems(to menu: NSMenu) {
        let show = ActionItem("Show progress while Claude works", checked: prefs.progress) { [weak self] in self?.prefs.progress.toggle() }
        show.toolTip = "A bar and a rough time left on each working session, from how long your past turns took "
            + "(or from Claude's own step count, below)."
        menu.addItem(show)
        let steps = ActionItem("Ask Claude to report its steps", checked: prefs.claudeReportsSteps) { [weak self] in
            self?.prefs.claudeReportsSteps.toggle()
        }
        steps.toolTip = "Adds a short note (about 100 tokens) to each new Claude session asking it to start its "
            + "messages with a step count like \u{23F1} 2/5, which makes the bar follow Claude's own plan. Sessions "
            + "already open pick it up after /clear or a restart. Scripted claude -p runs are left alone."
        steps.indentationLevel = 1
        if !prefs.progress {
            menu.autoenablesItems = false
            steps.isEnabled = false
        }
        menu.addItem(steps)
    }

    /// Sounds: which one for a finish and which for an ask, how loud, and whether the tab you're on makes any.
    private func addSoundItems(to menu: NSMenu) {
        menu.addItem(.sectionHeader(title: "Sounds"))
        menu.addItem(soundMenu("When Claude finishes", \.finishSound))
        menu.addItem(soundMenu("When Claude needs you", \.askSound))

        let volume = NSMenuItem()
        let sample = prefs.finishSound.isEmpty ? prefs.askSound : prefs.finishSound
        volume.view = VolumeSliderView(value: prefs.soundVolume, enabled: !sample.isEmpty) { [weak self] v in
            guard let self else { return }
            self.prefs.soundVolume = v
            Sounds.play(sample, volume: v)
        }
        volume.toolTip = "Volume of Claude Dock's sounds, as a share of your Mac's volume."
        menu.addItem(volume)

        let addOwn = ActionItem("Add your own sounds…") { Sounds.revealUserFolder() }
        addOwn.toolTip = "Opens ~/Library/Sounds. Sound files you put there (.aiff, .wav, .mp3, .m4a) show up "
            + "under Yours in both sound menus."
        menu.addItem(addOwn)

        let away = ActionItem("Only for tabs you're not looking at", checked: prefs.soundOnlyWhenAway) { [weak self] in
            self?.prefs.soundOnlyWhenAway.toggle()
        }
        away.toolTip = "Like the peek tabs: no sound from the Terminal tab that's in front of you. "
            + "Turn off to hear every finish and every question, wherever you are."
        menu.addItem(away)
    }

    /// Off, your own sounds (~/Library/Sounds), macOS's alert sounds. Choosing one plays it; its ▶ plays
    /// it without choosing it.
    private func soundMenu(_ title: String, _ key: ReferenceWritableKeyPath<Prefs, String>) -> NSMenuItem {
        let sub = NSMenu()
        let current = prefs[keyPath: key]
        func row(_ name: String, label: String) -> NSMenuItem {
            let item = NSMenuItem()
            item.view = SoundRowView(title: label, checked: current == name, onChoose: { [weak self] in
                guard let self else { return }
                self.prefs[keyPath: key] = name
                Sounds.play(name, volume: self.prefs.soundVolume)
            }, onPreview: name.isEmpty ? nil : { [weak self] in
                Sounds.play(name, volume: self?.prefs.soundVolume ?? 1)
            })
            return item
        }
        sub.addItem(row("", label: "Off"))
        func add(_ header: String, _ names: [String]) {
            guard !names.isEmpty else { return }
            sub.addItem(.separator())
            sub.addItem(.sectionHeader(title: header))
            for n in names { sub.addItem(row(n, label: n)) }
        }
        let yours = Sounds.names(in: Sounds.userFolder)
        add("Yours", yours)
        add("macOS", Sounds.names(in: Sounds.systemFolder).filter { !yours.contains($0) })
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    static func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
