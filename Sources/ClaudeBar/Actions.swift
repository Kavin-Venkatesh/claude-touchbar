import AppKit
import ApplicationServices

/// Everything that talks back to Claude Code: Herdr pane input, the blocking-hook answer
/// files, and (for sessions outside Herdr) keystrokes into Warp via Accessibility.
enum Actions {
    private static let queue = DispatchQueue(label: "claudebar.actions")
    static let warpBundleIDs = ["dev.warp.Warp-Stable", "dev.warp.Warp", "dev.warp.Warp-Preview"]

    static let herdrPath: String? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/herdr", "/usr/local/bin/herdr", "\(home)/.local/bin/herdr", "\(home)/.cargo/bin/herdr"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    // MARK: Permission

    static func answer(_ session: Session, allow: Bool, completion: @escaping (String?) -> Void) {
        guard let req = session.permission else { return completion(nil) }
        switch req.mode {
        case "blocking":
            let url = Paths.responses.appendingPathComponent(req.id)
            try? (allow ? "allow" : "deny").write(to: url, atomically: true, encoding: .utf8)
            completion(nil)
        case "herdr" where session.hasHerdr:
            queue.async {
                // Only press keys when Herdr also sees the approval dialog.
                let status = herdrAgentStatus(session)
                guard status == "blocked" else {
                    return DispatchQueue.main.async { completion("Dialog not open (\(status ?? "?"))") }
                }
                let ok = herdr(session, ["agent", "send-keys", session.herdr_pane!, allow ? "enter" : "esc"]) != nil
                DispatchQueue.main.async { completion(ok ? nil : "Herdr send failed") }
            }
        default:
            focus(session)
            completion("Answer in terminal")
        }
    }

    // MARK: Slash commands

    static func slash(_ session: Session, _ command: String, completion: @escaping (String?) -> Void = { _ in }) {
        if session.hasHerdr {
            queue.async {
                let ok = herdr(session, ["agent", "prompt", session.herdr_pane!, command]) != nil
                DispatchQueue.main.async { completion(ok ? nil : "Herdr prompt failed") }
            }
        } else {
            typeIntoWarp(command, completion: completion)
        }
    }

    // MARK: Focus

    static func focus(_ session: Session?) {
        if let session, session.hasHerdr {
            queue.async { _ = herdr(session, ["agent", "focus", session.herdr_pane!]) }
        }
        activateWarp()
    }

    @discardableResult
    static func activateWarp() -> Bool {
        for id in warpBundleIDs {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                return app.activate()
            }
        }
        return false
    }

    // MARK: Herdr

    /// Polled while a Herdr-mode prompt is showing, to notice it was answered in the terminal.
    static func herdrAgentStatus(_ session: Session) -> String? {
        guard let pane = session.herdr_pane, !pane.isEmpty,
              let data = herdr(session, ["agent", "get", pane]),
              let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return findValue("agent_status", in: json) as? String
    }

    /// The spinner line Claude Code is showing in its Herdr pane,
    /// e.g. "✶ Pondering… (12s · ↓ 1.2k tokens · esc to interrupt)" → "Pondering… (12s · ↓ 1.2k tokens)".
    static func herdrSpinnerLine(_ session: Session, completion: @escaping (String?) -> Void) {
        guard let pane = session.herdr_pane, !pane.isEmpty else { return completion(nil) }
        queue.async {
            var line: String? = nil
            if let data = herdr(session, ["agent", "read", pane, "--source", "visible"]),
               let text = String(data: data, encoding: .utf8) {
                line = parseSpinner(text)
            }
            DispatchQueue.main.async { completion(line) }
        }
    }

    static func parseSpinner(_ screen: String) -> String? {
        let glyphs = Set("✻✽✶✳✢·*✺❋✦✧⏺")
        for raw in screen.split(separator: "\n").reversed() {
            let t = raw.trimmingCharacters(in: .whitespaces)
            guard let first = t.first, glyphs.contains(first), t.contains("…") else { continue }
            var body = t.dropFirst().trimmingCharacters(in: .whitespaces)
            // Drop "esc to interrupt" and similar hints from the "(…)" part.
            if let open = body.firstIndex(of: "("), let close = body.lastIndex(of: ")"), open < close {
                let inner = body[body.index(after: open)..<close]
                    .components(separatedBy: " · ")
                    .filter { !$0.contains("esc to") && !$0.contains("interrupt") && !$0.contains("ctrl+") }
                let head = body[..<open].trimmingCharacters(in: .whitespaces)
                body = inner.isEmpty ? head : "\(head) (\(inner.joined(separator: " · ")))"
            }
            return body.isEmpty ? nil : body
        }
        return nil
    }

    static func herdrAgentStatusAsync(_ session: Session, completion: @escaping (String?) -> Void) {
        queue.async {
            let s = herdrAgentStatus(session)
            DispatchQueue.main.async { completion(s) }
        }
    }

    @discardableResult
    private static func herdr(_ session: Session, _ args: [String]) -> Data? {
        guard let herdrPath else { return nil }
        var env = ProcessInfo.processInfo.environment
        if let sock = session.herdr_socket, !sock.isEmpty { env["HERDR_SOCKET_PATH"] = sock }
        let r = run(herdrPath, args, env: env)
        return r.status == 0 ? r.output : nil
    }

    private static func findValue(_ key: String, in obj: Any) -> Any? {
        if let d = obj as? [String: Any] {
            if let v = d[key] { return v }
            for v in d.values { if let f = findValue(key, in: v) { return f } }
        } else if let a = obj as? [Any] {
            for v in a { if let f = findValue(key, in: v) { return f } }
        }
        return nil
    }

    static func run(_ path: String, _ args: [String], env: [String: String]? = nil, timeout: TimeInterval = 8) -> (status: Int32, output: Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let env { p.environment = env }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, Data()) }
        let deadline = Date().addingTimeInterval(timeout)
        DispatchQueue.global().async {
            while p.isRunning && Date() < deadline { usleep(50_000) }
            if p.isRunning { p.terminate() }
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }

    // MARK: Warp fallback (sessions not running in Herdr)

    private static func typeIntoWarp(_ text: String, completion: @escaping (String?) -> Void) {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(opts) else { return completion("Allow Accessibility in System Settings") }
        guard activateWarp() else { return completion("Warp is not running") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            let src = CGEventSource(stateID: .hidSystemState)
            for scalar in text.utf16 {
                var ch = scalar
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                    e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &ch)
                    e?.post(tap: .cghidEventTap)
                }
            }
            for down in [true, false] {
                CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: down)?.post(tap: .cghidEventTap) // Return
            }
            completion(nil)
        }
    }
}
