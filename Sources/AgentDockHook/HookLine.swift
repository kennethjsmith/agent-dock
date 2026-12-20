import Foundation

/// Boils one hook event down to the line the app reads: which session, what happened, and a short
/// summary of it. Everything is clipped so the event files stay small.
enum HookLine {
    static func make(_ obj: [String: Any], ts: Double, tty: String?, claudePID: Int32?) -> [String: Any] {
        var out: [String: Any] = ["ts": ts]
        out["session_id"] = (obj["session_id"] as? String) ?? "unknown"
        out["event"] = obj["hook_event_name"] as? String ?? ""
        for k in ["cwd", "transcript_path", "notification_type", "tool_name", "tool_use_id", "source", "agent_type"] {
            if let v = obj[k] as? String, !v.isEmpty { out[k] = v }
        }
        if let v = obj["session_title"] as? String, !v.isEmpty { out["session_title"] = oneLine(v, 120) }
        if obj["agent_id"] != nil { out["subagent"] = true }
        if let v = obj["is_interrupt"] as? Bool { out["is_interrupt"] = v }
        if let v = obj["message"] as? String { out["message"] = oneLine(v, 200) }
        if let v = obj["title"] as? String { out["title"] = oneLine(v, 120) }
        if let v = obj["reason"] as? String { out["reason"] = oneLine(v, 160) }
        if let v = obj["error"] as? String { out["error"] = oneLine(v, 200) }
        if let v = obj["error_details"] as? String { out["error_details"] = oneLine(v, 200) }
        if let v = obj["prompt"] as? String { out["prompt"] = oneLine(v, 160) }
        if let v = obj["last_assistant_message"] as? String { out["last_message"] = clip(v, 1200) }
        if let tool = obj["tool_name"] as? String { out["detail"] = summarize(tool, obj["tool_input"] as? [String: Any]) }
        if let tty { out["tty"] = tty }
        if let claudePID { out["claude_pid"] = Int(claudePID) }
        return out
    }

    /// What `agent-dock-hook --context` prints at SessionStart: Agent Dock's note for Claude (see
    /// ClaudeNote in the app), for chats in a terminal only. nil: print nothing.
    static func sessionContext(_ obj: [String: Any], note: String, interactive: Bool) -> [String: Any]? {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard interactive, !note.isEmpty, obj["agent_id"] == nil,
              (obj["hook_event_name"] as? String ?? "SessionStart") == "SessionStart" else { return nil }
        return ["hookSpecificOutput": ["hookEventName": "SessionStart", "additionalContext": note]]
    }

    /// The event file for a session: its id with anything unusual replaced, so it's always a plain name.
    /// Append one line to an event file. The lines hold snippets of prompts and commands, so the
    /// file and its folder are readable by this user only (older ones are tightened on the way).
    static func append(_ line: Data, to name: String, in dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        let fd = open(dir.appendingPathComponent(name).path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        fchmod(fd, 0o600)
        // One write() of a short line with O_APPEND, so concurrent hooks don't interleave.
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    static func fileName(_ sessionID: String) -> String {
        String(sessionID.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "_" }) + ".jsonl"
    }

    static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    static func oneLine(_ s: String, _ n: Int) -> String {
        let parts = s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return clip(parts.joined(separator: " ⏎ "), n)
    }

    /// A one-line description of what a tool call is doing, e.g. "npm test" or "README.md".
    static func summarize(_ tool: String, _ input: [String: Any]?) -> String {
        let i = input ?? [:]
        func s(_ k: String) -> String? {
            guard let v = i[k] as? String, !v.isEmpty else { return nil }
            return v
        }
        switch tool {
        case "Bash", "PowerShell":
            return oneLine(s("command") ?? s("description") ?? "", 140)
        case "Read", "Write", "Edit", "MultiEdit", "NotebookEdit":
            return (s("file_path") ?? s("notebook_path")).map { ($0 as NSString).lastPathComponent } ?? ""
        case "Grep", "Glob":
            return oneLine(s("pattern") ?? "", 100)
        case "WebFetch":
            return s("url").flatMap { URL(string: $0)?.host } ?? ""
        case "WebSearch":
            return oneLine(s("query") ?? "", 100)
        case "Agent", "Task":
            return oneLine(s("description") ?? s("prompt") ?? "", 100)
        case "AskUserQuestion":
            if let qs = i["questions"] as? [[String: Any]], let q = qs.first?["question"] as? String {
                return oneLine(q, 160)
            }
            return oneLine(s("question") ?? "", 160)
        case "Skill":
            return s("skill") ?? s("command") ?? ""
        default:
            for k in ["file_path", "path", "url", "query", "command", "description", "name"] {
                if let v = s(k) { return oneLine(v, 100) }
            }
            return ""
        }
    }
}
