import Foundation

/// Claude's own progress report: a "⏱ 2/5" line in its reply (steps done / steps planned). It only
/// writes those when "Ask Claude to report its steps" has put ClaudeNote.text in its session.
struct Steps: Codable, Equatable {
    var done: Int
    var total: Int
    /// Unix time of the message the marker was in.
    var at: Double

    /// "⏱ 2/5" at the start of a line (a leading ` or ** is fine). Mid-line mentions don't count.
    static func parse(_ text: String, at: Double) -> Steps? {
        var found: Steps?
        for raw in text.split(whereSeparator: \.isNewline) {
            var l = Substring(raw).drop { $0 == " " || $0 == "`" || $0 == "*" || $0 == ">" }
            // Compare the code point: "⏱" plus an emoji-style selector is one Character, "⏱️".
            guard l.first?.unicodeScalars.first == "\u{23F1}" else { continue }
            l = l.dropFirst().drop { $0 == " " }
            let nums = l.split(separator: "/", maxSplits: 1)
            guard nums.count == 2, let d = Int(nums[0].trimmingCharacters(in: .whitespaces)),
                  let t = Int(nums[1].prefix { $0.isNumber || $0 == " " }.trimmingCharacters(in: .whitespaces)),
                  d >= 0, t > 0, d <= 999, t <= 999 else { continue }
            found = Steps(done: d, total: max(t, d), at: at)
        }
        return found
    }
}

/// How far along a working turn looks, for the bar and the "~3m left" next to it.
struct Estimate: Equatable {
    /// How full the bar is, 0...1. It never fills up on a guess.
    var fraction: Double
    /// Seconds left, if there's anything honest to say.
    var remaining: Double?
    /// Claude's own count, when it reported one this turn.
    var steps: Steps?
    /// Already longer than nearly all your past turns.
    var long = false

    /// Below this many past turns the history says too little to show anything.
    static let minHistory = 8

    /// - history: past turn lengths in seconds, sorted.
    static func make(turnStart: Date?, steps: Steps?, history: [Double], now: Date) -> Estimate? {
        guard let turnStart else { return nil }
        let start = turnStart.timeIntervalSince1970
        let elapsed = max(0, now.timeIntervalSince(turnStart))
        let enough = history.count >= minHistory

        if let s = steps, s.at >= start - 1 {
            let done = min(s.done, s.total)
            // Pace from the steps finished so far; time into the current step counts toward it.
            let pace = done > 0 ? (s.at - start) / Double(done) : nil
            let inStep = max(0, now.timeIntervalSince1970 - s.at)
            var e = Estimate(fraction: 0, steps: s)
            if let pace, pace > 0 {
                e.fraction = min(1, (Double(done) + min(inStep / pace, 0.9)) / Double(s.total))
                e.remaining = done == s.total ? 0 : max(0, pace * Double(s.total - done) - min(inStep, 0.8 * pace))
            } else {
                e.fraction = Double(done) / Double(s.total)
                if enough { e.remaining = remaining(after: elapsed, history) }
            }
            return e
        }

        guard enough else { return nil }
        let left = remaining(after: elapsed, history)
        return Estimate(fraction: min(0.97, cdf(elapsed, history)), remaining: left, long: left == nil)
    }

    /// Share of past turns that were over by `t`, joined up between them so the bar creeps rather than jumps.
    static func cdf(_ t: Double, _ sorted: [Double]) -> Double {
        let n = Double(sorted.count)
        guard !sorted.isEmpty, t > 0 else { return 0 }
        let i = upperBound(t, sorted)
        if i == sorted.count { return 1 }
        let (x0, y0) = i == 0 ? (0.0, 0.0) : (sorted[i - 1], Double(i) / n)
        let (x1, y1) = (sorted[i], Double(i + 1) / n)
        return y0 + (y1 - y0) * (t - x0) / max(x1 - x0, 0.001)
    }

    /// The typical time left: the median of how much longer past turns ran, among those that ran
    /// at least this long. nil when too few did.
    static func remaining(after t: Double, _ sorted: [Double]) -> Double? {
        let i = upperBound(t, sorted)
        let longer = sorted.count - i
        guard longer >= 3 else { return nil }
        return sorted[i + longer / 2] - t
    }

    /// Index of the first value > t.
    private static func upperBound(_ t: Double, _ sorted: [Double]) -> Int {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// "2/5 · ~3m", "~3m left", "<1m left", "running long".
    func label() -> String {
        var parts: [String] = []
        if let s = steps { parts.append("\(min(s.done, s.total))/\(s.total)") }
        if long {
            parts.append("running long")
        } else if let r = remaining {
            let t = r < 60 ? "<1m" : "~" + Fmt.short((r / 60).rounded() * 60)
            parts.append(steps == nil ? "\(t) left" : t)
        }
        return parts.joined(separator: " · ")
    }
}

/// One finished turn: when you sent the prompt, and how long Claude took to finish it.
struct Turn: Codable, Hashable {
    var session: String
    var start: Double
    var length: Double
}

/// How long your past turns took, kept across launches (event files only last three days).
/// Main thread only.
final class TurnHistory {
    static let keep = 500
    /// Longer than this, the turn was most likely waiting on you, not working.
    static let maxLength: Double = 2 * 3600

    private let file: URL?
    private(set) var turns: [Turn] = []
    private var seen: Set<String> = []
    /// Turn lengths, sorted, for Estimate.
    private(set) var sorted: [Double] = []

    /// nil file: memory only (tests, dev modes).
    init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let t = try? JSONDecoder().decode([Turn].self, from: data) {
            turns = t
            seen = Set(t.map(Self.key))
            sorted = t.map(\.length).sorted()
        }
    }

    private static func key(_ t: Turn) -> String { "\(t.session)@\(t.start)" }

    /// Adds the ones it hasn't got (on launch the event files report the last three days' turns again).
    @discardableResult
    func add(_ new: [Turn]) -> Bool {
        let fresh = new.filter { $0.length > 1 && $0.length <= Self.maxLength && !seen.contains(Self.key($0)) }
        guard !fresh.isEmpty else { return false }
        turns = Array((turns + fresh).sorted { $0.start < $1.start }.suffix(Self.keep))
        seen = Set(turns.map(Self.key))
        sorted = turns.map(\.length).sorted()
        if let file, let data = try? JSONEncoder().encode(turns) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return true
    }
}

/// The note "Ask Claude to report its steps" puts in each new Claude session. The app leaves it in a
/// file; the hook (`claude-dock-hook --context`, at session start) hands it to Claude if it's there.
enum ClaudeNote {
    static let file = Paths.support.appendingPathComponent("claude-note.md")

    static let text = """
        Claude Dock, a progress display on this Mac, shows how far along this session is. When a request \
        will take more than a minute, put a line like ⏱ 0/5 at the start of your first message, where 5 is the \
        number of steps you expect. Each time you finish a step, start your next message with the count so far, \
        e.g. ⏱ 2/5, and change the total if the plan changes. Keep each marker on its own line. Skip this for \
        quick answers, and don't ask subagents to do it.
        """

    static func sync(on: Bool) {
        if on {
            try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
            try? text.write(to: file, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
