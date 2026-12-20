import AppKit
import CoreServices

struct TermTab: Equatable {
    let windowID: Int32
    let tabIndex: Int32
    let frontmost: Bool
    let selected: Bool
    let tty: String
    let title: String
}

/// Talks to Terminal.app with raw Apple Events (no AppleScript interpreter, which isn't safe off the
/// main thread and is ~15x slower). Reads every tab's tty/title, and brings a tab forward.
/// macOS tabs are separate windows under the hood, so each tab shows up as its own window.
final class TerminalBridge: @unchecked Sendable {
    static let bundleID = "com.apple.Terminal"
    static let notAuthorized = -1743   // errAEEventNotPermitted

    struct ScanResult {
        var tabs: [TermTab]
        var error: Int?
    }

    private let queue = DispatchQueue(label: "agent-dock.terminal", qos: .userInitiated)
    private var permissionChecked = false

    // MARK: Apple Event plumbing

    private static func fcc(_ s: String) -> FourCharCode { s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

    private static func spec(_ want: String, _ form: String, _ seld: NSAppleEventDescriptor,
                             _ from: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let r = NSAppleEventDescriptor.record()
        r.setDescriptor(NSAppleEventDescriptor(typeCode: fcc(want)), forKeyword: fcc("want"))
        r.setDescriptor(NSAppleEventDescriptor(enumCode: fcc(form)), forKeyword: fcc("form"))
        r.setDescriptor(seld, forKeyword: fcc("seld"))
        r.setDescriptor(from, forKeyword: fcc("from"))
        return r.coerce(toDescriptorType: fcc("obj ")) ?? r
    }

    private static let every: NSAppleEventDescriptor = {
        var all = fcc("all ")
        return NSAppleEventDescriptor(descriptorType: fcc("abso"), bytes: &all, length: 4) ?? .null()
    }()
    private static let windows = spec("cwin", "indx", every, .null())
    private static let tabs = spec("ttab", "indx", every, windows)

    private static func prop(_ code: String, of obj: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        spec("prop", "prop", NSAppleEventDescriptor(typeCode: fcc(code)), obj)
    }

    private static func window(id: Int32) -> NSAppleEventDescriptor {
        spec("cwin", "ID  ", NSAppleEventDescriptor(int32: id), .null())
    }

    private static var target: NSAppleEventDescriptor { NSAppleEventDescriptor(bundleIdentifier: bundleID) }

    private static func event(_ cls: String, _ id: String) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(eventClass: fcc(cls), eventID: fcc(id), targetDescriptor: target,
                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    private static func get(_ obj: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let e = event("core", "getd")
        e.setParam(obj, forKeyword: fcc("----"))
        let reply = try e.sendEvent(options: [.waitForReply], timeout: 3)
        return reply.paramDescriptor(forKeyword: fcc("----")) ?? .null()
    }

    private static func set(_ obj: NSAppleEventDescriptor, to value: NSAppleEventDescriptor) throws {
        let e = event("core", "setd")
        e.setParam(obj, forKeyword: fcc("----"))
        e.setParam(value, forKeyword: fcc("data"))
        _ = try e.sendEvent(options: [.waitForReply], timeout: 3)
    }

    private static func items(_ d: NSAppleEventDescriptor) -> [NSAppleEventDescriptor] {
        guard d.descriptorType == fcc("list"), d.numberOfItems > 0 else { return [] }
        return (1...d.numberOfItems).map { d.atIndex($0) ?? .null() }
    }

    private static func isMissing(_ d: NSAppleEventDescriptor) -> Bool {
        d.descriptorType == fcc("null") || (d.descriptorType == fcc("type") && d.typeCodeValue == fcc("msng"))
    }

    static let iTermID = "com.googlecode.iterm2"

    private static func iTermEvent(_ cls: String, _ id: String, _ object: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let e = NSAppleEventDescriptor(eventClass: fcc(cls), eventID: fcc(id),
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: iTermID),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        e.setParam(object, forKeyword: fcc("----"))
        return try e.sendEvent(options: [.waitForReply], timeout: 1).paramDescriptor(forKeyword: fcc("----")) ?? .null()
    }

    private static func iTermGet(_ property: String, _ object: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        try iTermEvent("core", "getd", prop(property, of: object))
    }

    private static var iTermRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: iTermID).isEmpty
    }

    static func activeITermTTY() -> String? {
        let frontWindow = spec("cwin", "indx", NSAppleEventDescriptor(int32: 1), .null())
        return try? iTermGet("Stty", prop("Wcsn", of: frontWindow)).stringValue
    }

    private func iTermTabs() throws -> [TermTab] {
        let tabs = Self.spec("Trmt", "indx", Self.every, Self.windows)
        let panes = Self.spec("Trms", "indx", Self.every, tabs)
        let ttys = Self.items(try Self.iTermGet("Stty", panes))
        let titles = Self.items(try Self.iTermGet("pnam", panes))
        let ids = Self.items(try Self.iTermGet("ID  ", Self.windows))
        let active = Self.activeITermTTY()
        var result: [TermTab] = []
        for w in 0..<min(ids.count, ttys.count) {
            for (t, tab) in Self.items(ttys[w]).enumerated() {
                for (p, pane) in Self.items(tab).enumerated() {
                    guard let tty = pane.stringValue else { continue }
                    let title = titles.indices.contains(w) ? titles[w].atIndex(t+1)?.atIndex(p+1)?.stringValue : nil
                    result.append(TermTab(windowID: ids[w].int32Value, tabIndex: Int32(t+1),
                        frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.iTermID && active == tty,
                        selected: active == tty, tty: tty, title: title ?? ""))
                }
            }
        }
        return result
    }

    private func actOnITerm(_ tty: String, close: Bool) -> Bool {
        guard Self.iTermRunning, let tab = try? iTermTabs().first(where: { $0.tty == tty }) else { return false }
        let win = Self.window(id: tab.windowID)
        let tabObject = Self.spec("Trmt", "indx", NSAppleEventDescriptor(int32: tab.tabIndex), win)
        let panes = Self.spec("Trms", "indx", Self.every, tabObject)
        guard let devices = try? Self.items(Self.iTermGet("Stty", panes)),
              let index = devices.firstIndex(where: { $0.stringValue == tty }) else { return true }
        let pane = Self.spec("Trms", "indx", NSAppleEventDescriptor(int32: Int32(index+1)), tabObject)
        guard (try? Self.iTermGet("Stty", pane).stringValue) == tty else { return true }
        if close { _ = try? Self.iTermEvent("core", "clos", pane) }
        else {
            for object in [win, tabObject, pane] { _ = try? Self.iTermEvent("Itrm", "slct", object) }
            NSRunningApplication.runningApplications(withBundleIdentifier: Self.iTermID).first?.activate()
        }
        return true
    }

    // MARK: Public

    /// Blocking; call off the main thread. The first call may show the "control Terminal" prompt.
    func scan() -> ScanResult {
        queue.sync {
            var extra: [TermTab] = []
            var extraError: Int?
            if Self.iTermRunning {
                do { extra = try iTermTabs() } catch { extraError = (error as NSError).code }
            }
            if NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty {
                return ScanResult(tabs: extra, error: extraError)
            }
            if !permissionChecked {
                let status = AEDeterminePermissionToAutomateTarget(Self.target.aeDesc, typeWildCard, typeWildCard, true)
                if status == Self.notAuthorized { return ScanResult(tabs: extra, error: Int(status)) }
                if status == noErr { permissionChecked = true }
            }
            do {
                let ids = Self.items(try Self.get(Self.prop("ID  ", of: Self.windows)))
                let front = Self.items(try Self.get(Self.prop("pisf", of: Self.windows)))
                let ttys = Self.items(try Self.get(Self.prop("ttty", of: Self.tabs)))
                let titles = Self.items(try Self.get(Self.prop("titl", of: Self.tabs)))
                let selected = Self.items(try Self.get(Self.prop("tbsl", of: Self.tabs)))
                var out: [TermTab] = []
                for w in 0..<min(ids.count, ttys.count) {
                    guard !Self.isMissing(ids[w]) else { continue }   // e.g. Settings window
                    let wt = Self.items(ttys[w])
                    let wn = w < titles.count ? Self.items(titles[w]) : []
                    let ws = w < selected.count ? Self.items(selected[w]) : []
                    for t in 0..<wt.count {
                        guard let tty = wt[t].stringValue else { continue }
                        out.append(TermTab(windowID: ids[w].int32Value, tabIndex: Int32(t + 1),
                                           frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID && w < front.count && front[w].booleanValue,
                                           selected: t < ws.count && ws[t].booleanValue,
                                           tty: tty, title: t < wn.count ? wn[t].stringValue ?? "" : ""))
                    }
                }
                return ScanResult(tabs: out + extra, error: extraError)
            } catch {
                let code = (error as NSError).code
                if code == Self.notAuthorized { permissionChecked = false }
                return ScanResult(tabs: extra, error: code)
            }
        }
    }

    /// Bring the tab on this terminal device to the front, un-minimizing its window if needed.
    func focus(tty: String) {
        queue.async {
            if self.actOnITerm(tty, close: false) { return }
            let tabs = self.scanUnlocked()
            if let tab = tabs.first(where: { $0.tty == tty }) {
                let win = Self.window(id: tab.windowID)
                try? Self.set(Self.prop("pmnd", of: win), to: NSAppleEventDescriptor(boolean: false))
                try? Self.set(Self.prop("tbsl", of: Self.spec("ttab", "indx", NSAppleEventDescriptor(int32: tab.tabIndex), win)),
                              to: NSAppleEventDescriptor(boolean: true))
                try? Self.set(Self.prop("pidx", of: win), to: NSAppleEventDescriptor(int32: 1))
            }
            _ = try? Self.event("misc", "actv").sendEvent(options: [.waitForReply], timeout: 3)
        }
    }

    /// Close the tab on this terminal device. To scripting, each Terminal tab is a window of its own, so
    /// this closes that window, and only if it holds just this one tab. If something besides the shell is
    /// still running in it, Terminal asks first, as it does when you close a tab yourself.
    func close(tty: String) {
        queue.async {
            if self.actOnITerm(tty, close: true) { return }
            let tabs = self.scanUnlocked()
            guard let tab = tabs.first(where: { $0.tty == tty }),
                  tabs.filter({ $0.windowID == tab.windowID }).count == 1 else { return }
            let e = Self.event("core", "clos")
            e.setParam(Self.window(id: tab.windowID), forKeyword: Self.fcc("----"))
            _ = try? e.sendEvent(options: [.waitForReply], timeout: 3)
        }
    }

    /// scan() for use inside the queue.
    private func scanUnlocked() -> [TermTab] {
        var result: [TermTab] = []
        do {
            let ids = Self.items(try Self.get(Self.prop("ID  ", of: Self.windows)))
            let ttys = Self.items(try Self.get(Self.prop("ttty", of: Self.tabs)))
            for w in 0..<min(ids.count, ttys.count) where !Self.isMissing(ids[w]) {
                for (t, d) in Self.items(ttys[w]).enumerated() {
                    if let tty = d.stringValue {
                        result.append(TermTab(windowID: ids[w].int32Value, tabIndex: Int32(t + 1), frontmost: false,
                                              selected: false, tty: tty, title: ""))
                    }
                }
            }
        } catch {}
        return result
    }
}
