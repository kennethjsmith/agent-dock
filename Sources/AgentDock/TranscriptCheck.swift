import Foundation

/// Looks at the end of a session transcript for what no hook reports: "you rejected that" / "you
/// pressed Esc", and Claude's own "⏱ 2/5" progress lines. Used on one queue only.
enum TranscriptCheck {
    struct Tail: Equatable {
        /// Unix time of the newest rejection/interrupt entry.
        var interrupt: Double?
        /// The newest progress line Claude wrote.
        var steps: Steps?
    }

    private static var cache: [String: (mtime: Date, result: Tail)] = [:]
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func tail(path: String) -> Tail {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date,
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return Tail() }
        let before = cache[path]
        if let c = before, c.mtime == mtime { return c.result }
        guard let fh = FileHandle(forReadingAtPath: path) else { return Tail() }
        defer { try? fh.close() }
        let tail: UInt64 = 256 * 1024
        try? fh.seek(toOffset: size > tail ? size - tail : 0)
        var result = scan(fh.readDataToEndOfFile())
        // A long stretch of output can push the last progress line out of the tail: keep the one we saw.
        if result.steps == nil { result.steps = before?.result.steps }
        cache[path] = (mtime, result)
        return result
    }

    static func scan(_ data: Data) -> Tail {
        var result = Tail()
        for line in data.split(separator: 0x0A).reversed() {
            guard result.interrupt == nil || result.steps == nil else { break }
            guard let s = String(data: Data(line), encoding: .utf8) else { continue }
            // Match the raw JSON keys only; quoted copies of these strings (in tool calls or
            // messages) are escaped and won't match.
            if result.interrupt == nil {
                let denial = s.contains("\"toolDenialKind\":\"")
                let interrupt = s.contains("\"type\":\"user\"") && s.contains("\"text\":\"[Request interrupted by user")
                if denial || interrupt, let ts = timestamp(in: s) { result.interrupt = ts }
            }
            if result.steps == nil, s.contains("\"type\":\"assistant\""), s.contains("⏱") || s.contains("\\u23f1") {
                result.steps = steps(inEntry: line)
            }
        }
        return result
    }

    /// A progress line in one of Claude's own messages. Only the main conversation counts, and only
    /// assistant entries: the transcript also holds copies of messages (API request records) and the note itself.
    private static func steps(inEntry line: Data.SubSequence) -> Steps? {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              o["type"] as? String == "assistant", o["isSidechain"] as? Bool != true,
              let content = (o["message"] as? [String: Any])?["content"] as? [[String: Any]],
              let stamp = o["timestamp"] as? String, let ts = iso.date(from: stamp)?.timeIntervalSince1970 else { return nil }
        let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        return Steps.parse(text, at: ts)
    }

    private static func timestamp(in s: String) -> Double? {
        guard let r = s.range(of: "\"timestamp\":\"", options: .backwards) else { return nil }
        let rest = s[r.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return iso.date(from: String(rest[..<end]))?.timeIntervalSince1970
    }
}
