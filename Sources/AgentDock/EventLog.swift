import Foundation

enum Paths {
    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude Dock", isDirectory: true)
    static let events = support.appendingPathComponent("events", isDirectory: true)
    static let turnHistory = support.appendingPathComponent("turns.json")
}

/// Something Claude is waiting on you for.
struct PendingAsk: Codable, Equatable {
    var status: Status   // .approval, .question or .plan
    var tool: String?
    var detail: String
    var ts: Double
}

/// What the hook events say about one Claude session. (Codable: another Mac's feed sends these.)
struct HookSession: Codable, Equatable {
    let id: String
    var codexPID: Int32?
    var tty: String?
    var cwd: String?
    var transcript: String?
    var title: String?
    var activity: Status = .idle
    var activityDetail = ""
    var activityTS: Double = 0
    var pending: PendingAsk?
    var lastTS: Double = 0
    var ended = false
    /// When the current stretch of work began: your prompt, or Claude picking up again by itself
    /// (say, when a background agent it started finishes). nil while it isn't working.
    var turnStart: Double?
    /// When you sent the prompt the current turn answers. The Stop that ends it makes a Turn.
    var promptTS: Double?

    static func toolText(_ tool: String?, _ detail: String) -> String {
        guard let tool, !tool.isEmpty else { return detail }
        var name = tool
        if tool.hasPrefix("mcp__") {
            let parts = tool.components(separatedBy: "__")
            if parts.count >= 3 {
                let server = parts[1].replacingOccurrences(of: "claude_ai_", with: "")
                name = "\(server) \(parts[2...].joined(separator: "_"))"
            }
        }
        return detail.isEmpty ? name : "\(name): \(detail)"
    }

    /// Returns the turn this event finished, if it finished one you'd prompted.
    @discardableResult
    mutating func apply(_ o: [String: Any]) -> Turn? {
        let ts = o["ts"] as? Double ?? 0
        if let v = o["tty"] as? String { tty = v }
        if let v = o["cwd"] as? String { cwd = v }
        if let v = o["transcript_path"] as? String { transcript = v }
        if let v = o["session_title"] as? String { title = v }
        // Hooks run async, so lines can land slightly out of order. Ignore stale ones.
        guard ts >= lastTS else { return nil }
        lastTS = ts
        if o["provider"] as? String == "codex" { codexPID = o["claude_pid"] as? Int32 }
        var finished: Turn?

        let event = o["event"] as? String ?? ""
        let tool = o["tool_name"] as? String
        let detail = o["detail"] as? String ?? ""
        let toolText = Self.toolText(tool, detail)
        let message = o["message"] as? String ?? ""

        func act(_ s: Status, _ d: String) {
            activity = s
            activityDetail = d
            activityTS = ts
        }

        switch event {
        case "SessionStart":
            pending = nil
            ended = false
            act(.idle, "Ready")
        case "UserPromptSubmit":
            pending = nil
            act(.working, "Thinking…")
            turnStart = ts
            promptTS = ts
        case "PreToolUse":
            switch tool {
            case "AskUserQuestion":
                pending = PendingAsk(status: .question, tool: tool,
                                     detail: detail.isEmpty ? "Claude has a question" : detail, ts: ts)
            case "ExitPlanMode":
                pending = PendingAsk(status: .plan, tool: tool, detail: "Plan ready for your review", ts: ts)
            default:
                act(.working, toolText)
            }
        case "PermissionRequest":
            if tool == "AskUserQuestion" || tool == "ExitPlanMode" { break }
            pending = PendingAsk(status: .approval, tool: tool, detail: toolText, ts: ts)
        case "Notification":
            switch o["notification_type"] as? String ?? "" {
            case "permission_prompt":
                if pending == nil {
                    pending = PendingAsk(status: .approval, tool: nil,
                                         detail: message.isEmpty ? "Waiting for permission" : message, ts: ts)
                }
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input":
                if pending == nil {
                    pending = PendingAsk(status: .question, tool: nil,
                                         detail: message.isEmpty ? "Waiting for your input" : message, ts: ts)
                }
            case "elicitation_complete", "elicitation_response":
                if pending?.status == .question && pending?.tool == nil { pending = nil }
            default:
                break
            }
        case "Elicitation":
            pending = PendingAsk(status: .question, tool: nil,
                                 detail: message.isEmpty ? "A tool is asking for input" : message, ts: ts)
        case "ElicitationResult":
            if pending?.status == .question { pending = nil }
        case "PostToolUse", "PostToolUseFailure":
            if let p = pending, p.tool == nil || (p.tool == tool && (p.status != .approval || p.detail == toolText)) {
                pending = nil
            }
            if (o["is_interrupt"] as? Bool) == true {
                pending = nil
                act(.idle, "Interrupted")
            } else if activity != .working {
                act(.working, toolText)
            }
        case "PermissionDenied":
            act(.working, "Auto mode blocked " + toolText)
        case "PreCompact":
            act(.working, "Compacting conversation…")
        case "Stop":
            pending = nil
            act(.done, o["last_message"] as? String ?? "")
            if let p = promptTS, o["subagent"] as? Bool != true { finished = Turn(session: id, start: p, length: ts - p) }
            promptTS = nil
        case "StopFailure":
            pending = nil
            let err = (o["error"] as? String ?? "error").replacingOccurrences(of: "_", with: " ")
            let more = o["error_details"] as? String ?? o["last_message"] as? String ?? ""
            act(.error, more.isEmpty ? err : "\(err): \(more)")
        case "SessionEnd":
            pending = nil
            ended = true
        default:
            break
        }
        if activity == .working {
            if turnStart == nil { turnStart = ts }
        } else {
            turnStart = nil
            if activity != .done { promptTS = nil }   // failed or interrupted: not a turn to learn from
        }
        return finished
    }
}

/// Reads the per-session event files the hook writes, incrementally. Used on one queue only.
final class EventLog: @unchecked Sendable {
    private let dir: URL
    private var offsets: [String: UInt64] = [:]
    private var partial: [String: Data] = [:]
    private(set) var sessions: [String: HookSession] = [:]
    /// Turns finished since the last takeTurns().
    private var turns: [Turn] = []

    init(dir: URL = Paths.events) {
        self.dir = dir
    }

    func poll() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasSuffix(".jsonl") {
            let path = dir.appendingPathComponent(name).path
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let size = (attrs[.size] as? NSNumber)?.uint64Value else { continue }
            var offset = offsets[path] ?? 0
            if size < offset { offset = 0; partial[path] = nil }   // file was replaced
            guard size > offset, let fh = FileHandle(forReadingAtPath: path) else { continue }
            try? fh.seek(toOffset: offset)
            let data = fh.readDataToEndOfFile()
            try? fh.close()
            offsets[path] = offset + UInt64(data.count)

            let chunks = ((partial[path] ?? Data()) + data).split(separator: 0x0A, omittingEmptySubsequences: false)
            partial[path] = chunks.last.map { Data($0) } ?? Data()
            var lines: [[String: Any]] = []
            for chunk in chunks.dropLast() where !chunk.isEmpty {
                if let o = (try? JSONSerialization.jsonObject(with: Data(chunk))) as? [String: Any] { lines.append(o) }
            }
            lines.sort { ($0["ts"] as? Double ?? 0) < ($1["ts"] as? Double ?? 0) }
            for o in lines {
                guard let sid = o["session_id"] as? String else { continue }
                if let t = sessions[sid, default: HookSession(id: sid)].apply(o) { turns.append(t) }
            }
        }
    }

    func takeTurns() -> [Turn] {
        defer { turns = [] }
        return turns
    }

    /// The most recent live session on each terminal.
    func latestByTTY() -> [String: HookSession] {
        var out: [String: HookSession] = [:]
        for s in sessions.values {
            guard let tty = s.tty else { continue }
            if let cur = out[tty], cur.lastTS >= s.lastTS { continue }
            out[tty] = s
        }
        return out.filter { !$0.value.ended }
    }

    /// Drop event files nobody has touched in three days.
    static func cleanup() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.events, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        guard let names = try? fm.contentsOfDirectory(atPath: Paths.events.path) else { return }
        let cutoff = Date().addingTimeInterval(-3 * 86400)
        for name in names {
            let path = Paths.events.appendingPathComponent(name).path
            if let m = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date, m < cutoff {
                try? fm.removeItem(atPath: path)
            }
        }
    }
}
