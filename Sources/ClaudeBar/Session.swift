import Foundation

/// Where the bar files live: ~/.claude/claudebar
enum Paths {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/claudebar")
    static let sessions = root.appendingPathComponent("sessions")
    static let responses = root.appendingPathComponent("responses")
    static let settings = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/settings.json")
}

enum SessionState: String, Decodable {
    case ready, working, done, error
    case needsPermission = "needs_permission"
    case needsInput = "needs_input"

    var title: String {
        switch self {
        case .ready: return "Ready"
        case .working: return "Working"
        case .done: return "Done"
        case .error: return "Error"
        case .needsPermission, .needsInput: return "Needs you"
        }
    }

    /// Higher wins when picking which session the bar shows.
    var priority: Int {
        switch self {
        case .needsPermission: return 5
        case .needsInput: return 4
        case .error: return 3
        case .working: return 2
        case .done: return 1
        case .ready: return 0
        }
    }
}

struct PermissionRequest: Decodable, Equatable {
    /// "herdr"    – answered by sending keys to the Herdr pane
    /// "blocking" – the hook is waiting for a file in ~/.claude/claudebar/responses
    /// "terminal" – the hook gave up waiting; only the terminal dialog can answer it
    let id: String
    let tool: String
    let detail: String
    let mode: String
}

struct Session: Decodable {
    let session_id: String
    let state: SessionState
    let tool: String?
    let detail: String?
    let cwd: String?
    let transcript_path: String?
    let herdr_pane: String?
    let herdr_socket: String?
    let pid: Int32?
    let permission: PermissionRequest?
    let event: String?
    let turn_started: TimeInterval?
    let updated: TimeInterval

    // Filled in by SessionStore from the transcript.
    var model: String? = nil
    var contextTokens: Int? = nil

    enum CodingKeys: String, CodingKey {
        case session_id, state, tool, detail, cwd, transcript_path, herdr_pane, herdr_socket, pid, permission, event, turn_started, updated
    }

    var id: String { session_id }
    var project: String {
        guard let cwd, !cwd.isEmpty else { return "claude" }
        return (cwd as NSString).lastPathComponent
    }
    var hasHerdr: Bool { !(herdr_pane ?? "").isEmpty }

    /// "opus", "sonnet", "haiku", "fable" or nil.
    var modelFamily: String? {
        guard let m = model?.lowercased() else { return nil }
        for f in ["opus", "sonnet", "haiku", "fable"] where m.contains(f) { return f }
        return nil
    }

    /// e.g. "Opus 5.5" from "claude-opus-5-5".
    var modelDisplay: String {
        guard let model else { return "Model" }
        let parts = model.replacingOccurrences(of: "claude-", with: "").split(separator: "-")
        guard let name = parts.first else { return model }
        let version = parts.dropFirst().prefix { $0.count <= 2 && Int($0) != nil }.joined(separator: ".")
        return name.capitalized + (version.isEmpty ? "" : " " + version)
    }

    /// What the terminal shows for the current step, e.g. "Bash(npm test)" or "Thinking… (12s)".
    var activity: String {
        switch state {
        case .working:
            if event == "PreToolUse" || event == "PreCompact", let tool, !tool.isEmpty {
                return Self.toolLabel(tool, detail ?? "")
            }
            return "Thinking… (\(Self.elapsed(since: turn_started ?? updated)))"
        case .needsInput, .error:
            return detail?.isEmpty == false ? detail! : state.title
        case .needsPermission:
            return "Needs permission" + (tool.map { " · \($0)" } ?? "")
        case .done:
            return "Done" + (turn_started.map { " · \(Self.elapsed(since: $0, until: updated))" } ?? "")
        case .ready:
            return "Ready"
        }
    }

    /// Claude Code's own names for tool calls.
    static func toolLabel(_ tool: String, _ detail: String) -> String {
        let names = ["Edit": "Update", "MultiEdit": "Update", "WebFetch": "Fetch", "WebSearch": "Web Search",
                     "Grep": "Search", "Glob": "Search", "Agent": "Task", "Compact": "Compacting"]
        let name = names[tool] ?? tool
        if tool == "Compact" { return "Compacting conversation…" }
        return detail.isEmpty ? name : "\(name)(\(detail))"
    }

    /// Subtitle while working, e.g. "Editing main.swift", "Running npm test", "Thinking".
    var doing: String {
        guard event == "PreToolUse" || event == "PreCompact", let tool, !tool.isEmpty else { return "Thinking" }
        let d = Self.clip(detail ?? "", 46)
        switch tool {
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return d.isEmpty ? "Editing files" : "Editing \(d)"
        case "Read": return d.isEmpty ? "Reading files" : "Reading \(d)"
        case "Bash": return d.isEmpty ? "Running a command" : "Running \(d)"
        case "Grep", "Glob": return d.isEmpty ? "Searching" : "Searching \(d)"
        case "WebFetch": return "Fetching \(d)"
        case "WebSearch": return "Searching the web"
        case "Task", "Agent": return d.isEmpty ? "Running an agent" : "Agent: \(d)"
        case "TodoWrite": return "Updating the plan"
        case "Compact": return "Compacting conversation"
        default: return d.isEmpty ? tool : "\(tool) · \(d)"
        }
    }

    /// Claude Code's spinner words; a new one every few seconds while working.
    static let words = ["Accomplishing", "Baking", "Brewing", "Calculating", "Cerebrating", "Churning", "Clauding",
                        "Coalescing", "Cogitating", "Computing", "Conjuring", "Considering", "Cooking", "Crafting",
                        "Crunching", "Deliberating", "Finagling", "Forging", "Generating", "Hatching", "Herding",
                        "Honking", "Hustling", "Ideating", "Inferring", "Manifesting", "Marinating", "Moseying",
                        "Mulling", "Mustering", "Musing", "Noodling", "Percolating", "Pondering", "Processing",
                        "Puttering", "Reticulating", "Ruminating", "Schlepping", "Simmering", "Smooshing",
                        "Spinning", "Stewing", "Synthesizing", "Transmuting", "Vibing", "Wrangling"]

    var spinnerWord: String {
        let slot = Int(Date().timeIntervalSince1970 / 4) &+ abs(session_id.hashValue % 97)
        return Self.words[slot % Self.words.count] + "…"
    }

    /// Effort level for this session's model from ~/.claude/settings.json.
    var effort: String? { SessionStore.effort(forModel: model) }

    static func clip(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n - 1)) + "…" : s
    }

    static func elapsed(since start: TimeInterval, until end: TimeInterval = Date().timeIntervalSince1970) -> String {
        let s = max(0, Int(end - start))
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m \(s % 60)s" : "\(s / 3600)h \(s % 3600 / 60)m"
    }

    /// Context window: 1M for the Claude 5 Opus / Sonnet / Fable models (and anything marked [1m]
    /// or already past 200k), 200k otherwise.
    var contextLimit: Int {
        if let t = contextTokens, t > 200_000 { return 1_000_000 }
        if SessionStore.defaultModelIs1M { return 1_000_000 }
        if let m = model?.lowercased(), let fam = modelFamily, fam != "haiku" {
            let version = m.replacingOccurrences(of: "claude-", with: "").split(separator: "-").dropFirst().first.flatMap { Int($0) } ?? 0
            if version >= 5 { return 1_000_000 }
        }
        return 200_000
    }

    var contextFraction: Double? {
        guard let t = contextTokens else { return nil }
        return min(1, Double(t) / Double(contextLimit))
    }
}
