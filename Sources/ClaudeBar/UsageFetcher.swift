import Foundation

struct PlanUsage {
    struct Window { let percent: Double; let resetsAt: Date? }
    /// Every limit window in the response, keyed by name ("five_hour", "seven_day", "seven_day_opus", …).
    var windows: [String: Window] = [:]
    var error: String?
    var fetchedAt: Date?

    var fiveHour: Window? { windows["five_hour"] }
    var weekly: Window? { windows["seven_day"] }
    /// Weekly limit of one model family, when the plan has one.
    func modelWeekly(_ family: String?) -> Window? { family.flatMap { windows["seven_day_\($0)"] } }
}

/// Polls plan usage every 3 minutes with the OAuth token Claude Code keeps in the Keychain.
///
/// The token is only read, never refreshed: refreshing would rotate Claude Code's refresh
/// token and log it out. When the token has expired we wait for Claude Code to renew it.
final class UsageFetcher {
    private(set) var usage = PlanUsage()
    var onChange: (() -> Void)?
    private var timer: Timer?
    private let queue = DispatchQueue(label: "claudebar.usage")

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        queue.async { [weak self] in
            let result = Self.fetch()
            DispatchQueue.main.async {
                guard let self else { return }
                if result.error != nil, self.usage.fiveHour != nil {
                    // Keep the last good numbers, just note the error.
                    self.usage.error = result.error
                } else {
                    self.usage = result
                }
                self.onChange?()
            }
        }
    }

    private static func fetch() -> PlanUsage {
        guard let token = readToken() else {
            return PlanUsage(error: "Not logged in")
        }
        if let exp = token.expiresAt, exp < Date() {
            return PlanUsage(error: "Token expired – use Claude Code to renew")
        }

        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.timeoutInterval = 15
        req.setValue("Bearer \(token.access)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("claude-code-touchbar/1.0", forHTTPHeaderField: "User-Agent")

        let sem = DispatchSemaphore(value: 0)
        var out = PlanUsage(error: "No response")
        URLSession.shared.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err { out = PlanUsage(error: err.localizedDescription); return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                out = PlanUsage(error: "Usage HTTP \(code)")
                return
            }
            var windows: [String: PlanUsage.Window] = [:]
            for (key, value) in json { if let w = window(value) { windows[key] = w } }
            out = PlanUsage(windows: windows, error: nil, fetchedAt: Date())
        }.resume()
        _ = sem.wait(timeout: .now() + 20)
        return out
    }

    private static func window(_ any: Any?) -> PlanUsage.Window? {
        guard let obj = any as? [String: Any] else { return nil }
        let raw = (obj["utilization"] as? NSNumber)?.doubleValue
            ?? (obj["used_percent"] as? NSNumber)?.doubleValue
        guard let raw else { return nil }
        var reset: Date? = nil
        if let s = obj["resets_at"] as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            reset = f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        }
        return .init(percent: raw, resetsAt: reset)
    }

    private struct Token { let access: String; let expiresAt: Date? }

    private static func readToken() -> Token? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let access = oauth["accessToken"] as? String else { return nil }
        let exp = (oauth["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        return Token(access: access, expiresAt: exp)
    }
}
