import Foundation

/// Watches ~/.claude/claudebar/sessions and keeps the list of live Claude Code sessions.
final class SessionStore {
    private(set) var sessions: [Session] = []
    var onChange: (() -> Void)?

    /// Session the user picked from the chat overview; nil = follow the most important one.
    var pinnedID: String?

    private var dirSource: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var transcriptCache: [String: (mtime: Date, model: String?, tokens: Int?)] = [:]

    static var defaultModelIs1M: Bool = {
        guard let data = try? Data(contentsOf: Paths.settings),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = json["model"] as? String else { return false }
        return model.contains("[1m]")
    }()

    static func effort(forModel model: String?) -> String? {
        guard let data = try? Data(contentsOf: Paths.settings),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let model, let per = (json["modelSettings"] as? [String: Any])?[model] as? [String: Any],
           let e = per["effortLevel"] as? String { return e }
        return json["effortLevel"] as? String
    }

    func start() {
        try? FileManager.default.createDirectory(at: Paths.sessions, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: Paths.responses, withIntermediateDirectories: true)

        let fd = open(Paths.sessions.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            src.setEventHandler { [weak self] in self?.reload() }
            src.setCancelHandler { close(fd) }
            src.resume()
            dirSource = src
        }
        // Liveness checks and transcript (context) refresh.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.reload() }
        reload()
    }

    /// The session the bar is about.
    var active: Session? {
        if let pinnedID, let s = sessions.first(where: { $0.id == pinnedID }) {
            // A permission prompt elsewhere still takes over.
            if s.state != .needsPermission, let p = sessions.first(where: { $0.state == .needsPermission }) { return p }
            return s
        }
        return sessions.first
    }

    func reload() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Paths.sessions, includingPropertiesForKeys: nil)) ?? []
        var list: [Session] = []
        let now = Date().timeIntervalSince1970
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  var s = try? JSONDecoder().decode(Session.self, from: data) else { continue }
            if let pid = s.pid, pid > 0 {
                if kill(pid, 0) != 0 && errno == ESRCH { try? fm.removeItem(at: url); continue }
            } else if now - s.updated > 6 * 3600 {
                continue
            }
            if let path = s.transcript_path, !path.isEmpty {
                let info = transcriptInfo(path)
                s.model = info.model
                s.contextTokens = info.tokens
            }
            list.append(s)
        }
        list.sort {
            $0.state.priority != $1.state.priority ? $0.state.priority > $1.state.priority : $0.updated > $1.updated
        }
        if let pinnedID, !list.contains(where: { $0.id == pinnedID }) { self.pinnedID = nil }

        let changed = list.map(fingerprint) != sessions.map(fingerprint)
        sessions = list
        if changed { onChange?() }
    }

    private func fingerprint(_ s: Session) -> String {
        "\(s.id)|\(s.state.rawValue)|\(s.tool ?? "")|\(s.detail ?? "")|\(s.permission?.id ?? "")|\(s.permission?.mode ?? "")|\(s.model ?? "")|\(s.contextTokens ?? -1)"
    }

    /// Model and context size from the last assistant message in the transcript.
    private func transcriptInfo(_ path: String) -> (model: String?, tokens: Int?) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date else { return (nil, nil) }
        if let cached = transcriptCache[path], cached.mtime == mtime { return (cached.model, cached.tokens) }

        var model: String? = nil
        var tokens: Int? = nil
        if let fh = FileHandle(forReadingAtPath: path) {
            defer { try? fh.close() }
            let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            let window: UInt64 = 512 * 1024
            try? fh.seek(toOffset: size > window ? size - window : 0)
            let data = (try? fh.readToEnd()) ?? Data()
            let lines = data.split(separator: UInt8(ascii: "\n"))
            for line in lines.reversed() {
                guard line.count < 400_000,
                      let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      obj["type"] as? String == "assistant",
                      obj["isSidechain"] as? Bool != true,
                      let msg = obj["message"] as? [String: Any],
                      let usage = msg["usage"] as? [String: Any] else { continue }
                let n = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                    .compactMap { (usage[$0] as? NSNumber)?.intValue }.reduce(0, +)
                if n == 0 { continue }
                tokens = n
                model = msg["model"] as? String
                break
            }
        }
        transcriptCache[path] = (mtime, model, tokens)
        return (model, tokens)
    }
}
