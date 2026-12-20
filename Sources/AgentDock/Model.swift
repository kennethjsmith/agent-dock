import Foundation

/// What a Claude session is up to, most urgent first.
enum Status: String, Codable {
    case approval, question, plan, error, done, working, idle

    /// Claude is blocked on you. These stay flagged until answered, even after you've looked.
    var isAsk: Bool { self == .approval || self == .question || self == .plan }
    /// Worth flagging when it happens (asks, plus finished or failed turns you haven't seen yet).
    var wantsAttention: Bool { isAsk || self == .done || self == .error }

    var priority: Int {
        switch self {
        case .approval: return 0
        case .question: return 1
        case .plan: return 2
        case .error: return 3
        case .done: return 4
        case .working: return 5
        case .idle: return 6
        }
    }

    var label: String {
        switch self {
        case .approval: return "Needs approval"
        case .question: return "Question for you"
        case .plan: return "Plan to review"
        case .error: return "Error"
        case .done: return "Done"
        case .working: return "Working"
        case .idle: return "Idle"
        }
    }
}

struct Session: Identifiable, Equatable {
    var id: String { tty }
    let tty: String
    var number: Int
    var name: String
    var status: Status
    var detail: String
    var since: Date
    /// Flagged: an ask, or a finished/failed turn you haven't looked at yet.
    var needsYou: Bool
    /// This tab is the one on screen right now (Terminal in front, tab selected).
    var isViewed: Bool
    /// Hook events have arrived for this session (so approvals/questions can be told apart).
    var hooked: Bool
    /// False when the state predates the app (no event time), so there's no honest clock to show.
    var sinceKnown = true
    /// An ask you swiped away: it stops peeking out, but stays flagged in the panel until it's answered.
    var quiet = false
    /// While working: when this stretch of work began, for the progress estimate.
    var turnStart: Date?
    /// While working: Claude's own "⏱ 2/5" count from this turn, if it gave one.
    var steps: Steps?
    /// It's in a Terminal.app tab (so the tab can be brought forward or closed).
    var inTerminal = false
    /// On another Mac (this is its SSH host name): a chat in tmux there, shown through Remote.swift.
    var remote: String?
    var isCodex = false
}

enum Fmt {
    /// Winamp-style clock: 0:42, 12:07, 1:03:15.
    static func clock(_ seconds: TimeInterval) -> String {
        let n = max(0, Int(seconds))
        let h = n / 3600, m = n % 3600 / 60, s = n % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Compact: 42s, 12m, 1h 3m, 2d.
    static func short(_ seconds: TimeInterval) -> String {
        let n = max(0, Int(seconds))
        if n < 60 { return "\(n)s" }
        if n < 3600 { return "\(n / 60)m" }
        if n < 86400 {
            let h = n / 3600, m = n % 3600 / 60
            return m > 0 ? "\(h)h \(m)m" : "\(h)h"
        }
        return "\(n / 86400)d"
    }

    /// First meaningful line of a Markdown-ish message, with list/heading markers removed.
    static func firstLine(_ text: String) -> String {
        for raw in text.split(whereSeparator: \.isNewline) {
            var l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("```") || l.hasPrefix("---") || l.hasPrefix("|") { continue }
            while let f = l.first, "#>*-•".contains(f) {
                l.removeFirst()
                l = l.trimmingCharacters(in: .whitespaces)
            }
            l = l.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if !l.isEmpty { return l }
        }
        return ""
    }

    static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Claude Code puts a status glyph at the start of the tab title: ✳ when idle (and while a
/// permission dialog is up), a spinning half-circle (◐ ◑) while it works.
enum TitleGlyph {
    static func working(_ title: String) -> Bool? {
        guard let c = title.unicodeScalars.first else { return nil }
        switch c.value {
        case 0x2733: return false
        case 0x25D0...0x25D3, 0x2800...0x28FF, 0x2722, 0x2736, 0x273B, 0x273D: return true
        default: return nil
        }
    }

    static func strip(_ title: String) -> String {
        var t = title
        if working(t) != nil { t.removeFirst() }
        return t.trimmingCharacters(in: .whitespaces)
    }
}
