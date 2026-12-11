import AppKit

private extension NSTouchBarItem.Identifier {
    static let tray        = Self("dev.claudebar.tray")
    static let main        = Self("dev.claudebar.main")
    static let details     = Self("dev.claudebar.details")
    static let usage       = Self("dev.claudebar.usage")
    static let back        = Self("dev.claudebar.back")
    static let permDeny    = Self("dev.claudebar.perm.deny")
    static let permAllow   = Self("dev.claudebar.perm.allow")
    static let sessionList = Self("dev.claudebar.sessions")
}

/// Builds and updates the Touch Bar.
///
///   main       Clawd · big word · subtitle · plan meter          (tap → details, hold Clawd → sessions)
///   permission Clawd · Needs you · Bash · npm test · Deny · Allow (hold)
///   details    MODEL · CONTEXT · 5 HOURS · WEEK · PROJECT        (tap context / usage → usage)
///   usage      Back · context and every limit with reset times
///   sessions   Back · one button per running chat
final class TouchBarController: NSObject, NSTouchBarDelegate {
    enum Mode { case main, permission, details, usage, sessions }

    private let store: SessionStore
    private let usage: UsageFetcher
    private let bar = NSTouchBar()
    private var items: [NSTouchBarItem.Identifier: NSTouchBarItem] = [:]
    private(set) var mode: Mode = .main

    private var trayItem: NSCustomTouchBarItem?
    private var watchdog: Timer?
    private let trayButton = NSButton(title: "", target: nil, action: nil)
    private let mainView = MainView(frame: .zero)
    private let detailsView = ColumnsView(frame: .zero)
    private let usageView = ColumnsView(frame: .zero)
    private let denyButton = DenyButton(width: 190)
    private let allowButton = HoldButton(title: "Allow", color: Palette.claude, width: 190)
    private let sessionStack = NSStackView()

    private var answered = Set<String>()     // permission ids answered from the bar or terminal
    private var autoPresented = false
    private var toast: (text: String, until: Date)?
    private var permissionShownAt: Date?
    private var notBlockedCount = 0
    private var herdrPollTimer: Timer?
    private var tickTimer: Timer?
    private var spinner: (sessionID: String, verb: String, at: Date)?
    private var spinnerInFlight = false
    private var modeTimeout: DispatchWorkItem?

    init(store: SessionStore, usage: UsageFetcher) {
        self.store = store
        self.usage = usage
        super.init()
        bar.delegate = self
        buildItems()
        setMode(.main)
    }

    // MARK: Setup

    func install() {
        // Keep the tray item alive for the life of the app: the system does not reliably
        // retain it, and once it is released the Control Strip icon silently disappears.
        if trayItem == nil {
            let tray = NSCustomTouchBarItem(identifier: .tray)
            trayButton.isBordered = false
            trayButton.imagePosition = .imageOnly
            trayButton.target = self
            trayButton.action = #selector(trayTapped)
            tray.view = trayButton
            trayItem = tray
        }
        PrivateTouchBar.addSystemTrayItem(trayItem!)
        PrivateTouchBar.setControlStripPresence(.tray, true)
        PrivateTouchBar.showCloseBox(true)
        update()
        startWatchdog()
    }

    /// The Control Strip drops third-party icons after a lock, screensaver, Fn-key mode switch,
    /// Control Strip customisation or a ControlStrip restart. Re-asserting presence is cheap and
    /// idempotent, so do it on a timer as well as on the system events we can observe.
    private func startWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            PrivateTouchBar.setControlStripPresence(.tray, true)
        }
    }

    func uninstall() {
        watchdog?.invalidate(); watchdog = nil
        PrivateTouchBar.setControlStripPresence(.tray, false)
    }

    private func buildItems() {
        func custom(_ id: NSTouchBarItem.Identifier, _ view: NSView) {
            let item = NSCustomTouchBarItem(identifier: id)
            item.view = view
            items[id] = item
        }

        mainView.onTap = { [weak self] in self?.showDetails() }
        mainView.onSessions = { [weak self] in self?.setMode(.sessions) }
        custom(.main, mainView)

        detailsView.onTap = { [weak self] id in self?.detailsTapped(id) }
        custom(.details, detailsView)

        usageView.showClawd = false
        usageView.onTap = { [weak self] _ in self?.armTimeout() }
        custom(.usage, usageView)


        let back = NSButton(title: "Back", image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!, target: self, action: #selector(backTapped))
        back.imagePosition = .imageLeading
        custom(.back, back)

        denyButton.onTap = { [weak self] in self?.answer(allow: false) }
        custom(.permDeny, denyButton)
        allowButton.onComplete = { [weak self] in self?.answer(allow: true) }
        custom(.permAllow, allowButton)

        sessionStack.orientation = .horizontal
        sessionStack.spacing = 8
        let scroll = NSScrollView()
        scroll.documentView = sessionStack
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        custom(.sessionList, scroll)

    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        items[identifier]
    }

    private func setMode(_ m: Mode) {
        mode = m
        modeTimeout?.cancel()
        switch m {
        case .main:       bar.defaultItemIdentifiers = [.main]
        case .permission: bar.defaultItemIdentifiers = [.main, .permDeny, .fixedSpaceSmall, .permAllow]
        case .details:    bar.defaultItemIdentifiers = [.details]; armTimeout()
        case .usage:      bar.defaultItemIdentifiers = [.back, .fixedSpaceSmall, .usage]; armTimeout()
        case .sessions:   rebuildSessionButtons(); bar.defaultItemIdentifiers = [.back, .sessionList]; armTimeout()
        }
        update()
    }

    /// Detail-type views close by themselves after 15 s.
    private func armTimeout() {
        modeTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.mode != .main, self.mode != .permission else { return }
            self.setMode(.main)
        }
        modeTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }

    // MARK: Updates

    func update() {
        let active = store.active
        let pending = active?.permission.flatMap { answered.contains($0.id) ? nil : $0 }

        trayButton.image = Self.trayImage(outfit: active?.modelFamily, dot: Self.stateColor(pending != nil ? .needsPermission : active?.state))

        // Permission prompts take over the bar.
        if let pending {
            if mode != .permission {
                permissionShownAt = Date()
                notBlockedCount = 0
                mode = .permission
                bar.defaultItemIdentifiers = [.main, .permDeny, .fixedSpaceSmall, .permAllow]
                PrivateTouchBar.present(bar, trayIdentifier: .tray)
                autoPresented = true
                NSSound(named: "Tink")?.play()
            }
            startHerdrPolling(pending.mode == "herdr")
        } else {
            startHerdrPolling(false)
            if mode == .permission {
                mode = .main
                bar.defaultItemIdentifiers = [.main]
                if autoPresented { PrivateTouchBar.minimize(bar); autoPresented = false }
            }
        }

        updateMain(active, pending: pending)
        if mode == .details { updateDetails(active) }
        if mode == .usage { updateUsage(active) }
        if mode == .sessions { rebuildSessionButtons() }
        startTicking(active?.state == .working)
    }

    private func updateMain(_ s: Session?, pending: PermissionRequest?) {
        mainView.outfit = s?.modelFamily
        mainView.extraSessions = max(0, store.sessions.count - 1)

        var title: String, subtitle: String, mood: Clawd.Mood
        switch (s, pending) {
        case (nil, _):
            (title, subtitle, mood) = ("Ready", "No Claude Code session yet", .idle)
        case let (s?, p?):
            (title, subtitle, mood) = ("Needs you", "\(p.tool) · \(Session.clip(p.detail, 70))", .needsYou)
            _ = s
        case let (s?, nil):
            switch s.state {
            case .working:
                let verb = (spinner?.sessionID == s.id && Date().timeIntervalSince(spinner!.at) < 4) ? spinner!.verb : s.spinnerWord
                title = verb
                subtitle = "\(s.doing) · \(Session.elapsed(since: s.turn_started ?? s.updated))"
                mood = .working
            case .needsInput, .needsPermission:
                (title, subtitle, mood) = ("Needs you", s.detail ?? "Claude is waiting for you", .needsYou)
            case .done:
                title = "Done!"
                subtitle = s.turn_started.map { "Finished in \(Session.elapsed(since: $0, until: s.updated))" } ?? "Finished"
                mood = .done
            case .error:
                (title, subtitle, mood) = ("Error", s.detail ?? "Request failed", .error)
            case .ready:
                (title, subtitle, mood) = ("Ready", "Waiting for your prompt", .idle)
            }
        }
        if let toast, toast.until > Date() { subtitle = toast.text }
        mainView.title = title
        mainView.subtitle = subtitle
        mainView.mood = mood
        mainView.meters = pending != nil ? [] : mainMeters(s)
    }

    /// The 5-hour window, plus the session model's own weekly limit when that one is tighter.
    private func mainMeters(_ s: Session?) -> [MainView.Meter] {
        let u = usage.usage
        var meters: [MainView.Meter] = []
        if let w = u.fiveHour { meters.append(.init(label: "5H", fraction: w.percent / 100)) }
        else if let w = u.weekly { meters.append(.init(label: "WEEK", fraction: w.percent / 100)) }
        else { meters.append(.init(label: u.error == nil ? "5H" : "5H !", fraction: nil)) }
        if let fam = s?.modelFamily, let mw = u.modelWeekly(fam),
           mw.percent > (u.fiveHour?.percent ?? u.weekly?.percent ?? 0) {
            meters.append(.init(label: fam.uppercased(), fraction: mw.percent / 100))
        }
        return meters
    }

    private func updateDetails(_ s: Session?) {
        let u = usage.usage
        detailsView.outfit = s?.modelFamily
        var cols: [ColumnsView.Column] = []
        let effort = s?.effort.map { " · \($0.uppercased())" } ?? ""
        cols.append(.init(id: "model", label: "MODEL" + effort, value: s?.modelDisplay ?? "–", width: 130))
        cols.append(.init(id: "context", label: "CONTEXT", value: contextValue(s), fraction: s?.contextFraction, width: 160))
        cols.append(.init(id: "usage", label: "5 HOURS" + Self.resetText(u.fiveHour?.resetsAt),
                          value: u.fiveHour.map { "\(Int($0.percent.rounded()))%" } ?? (u.error == nil ? "–" : "!"),
                          fraction: u.fiveHour.map { $0.percent / 100 }, width: 160))
        cols.append(.init(id: "usage", label: "WEEK" + Self.resetText(u.weekly?.resetsAt, weekly: true),
                          value: u.weekly.map { "\(Int($0.percent.rounded()))%" } ?? "–",
                          fraction: u.weekly.map { $0.percent / 100 }, width: 150))
        cols.append(.init(id: "project", label: "PROJECT", value: s?.project ?? "–", width: 140))
        detailsView.columns = cols
    }

    private func updateUsage(_ s: Session?) {
        let u = usage.usage
        var cols: [ColumnsView.Column] = [
            .init(id: "context", label: "CONTEXT", value: contextValue(s), fraction: s?.contextFraction, width: 170)
        ]
        if let fam = s?.modelFamily, let mw = u.modelWeekly(fam) {
            cols.append(.init(id: "m", label: fam.uppercased() + Self.resetText(mw.resetsAt, weekly: true), value: "\(Int(mw.percent.rounded()))%", fraction: mw.percent / 100, width: 130))
        }
        if let w = u.fiveHour {
            cols.append(.init(id: "5h", label: "5 HOURS" + Self.resetText(w.resetsAt), value: "\(Int(w.percent.rounded()))%", fraction: w.percent / 100, width: 135))
        }
        if let w = u.weekly {
            cols.append(.init(id: "w", label: "WEEK" + Self.resetText(w.resetsAt, weekly: true), value: "\(Int(w.percent.rounded()))%", fraction: w.percent / 100, width: 130))
        }
        if u.fiveHour == nil && u.weekly == nil {
            cols.append(.init(id: "err", label: "PLAN USAGE", value: u.error ?? "Loading…", width: 260))
        }
        usageView.columns = cols
    }

    private func contextValue(_ s: Session?) -> String {
        guard let s, let t = s.contextTokens else { return "–" }
        return "\(Self.shortTokens(t))/\(Self.shortTokens(s.contextLimit))"
    }

    private func flash(_ text: String) {
        toast = (text, Date().addingTimeInterval(3.5))
        update()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { [weak self] in self?.update() }
    }

    /// Once a second while working: refresh the elapsed time and, for Herdr panes,
    /// pick up the spinner word the terminal is showing.
    private func startTicking(_ on: Bool) {
        if !on { tickTimer?.invalidate(); tickTimer = nil; spinner = nil; return }
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if let s = self.store.active, s.state == .working, s.hasHerdr, !self.spinnerInFlight {
                self.spinnerInFlight = true
                Actions.herdrSpinnerLine(s) { line in
                    self.spinnerInFlight = false
                    if let line {
                        let verb = line.components(separatedBy: " (").first ?? line
                        self.spinner = (s.id, verb, Date())
                    }
                    self.update()
                }
            } else {
                self.update()
            }
        }
    }

    /// While a Herdr-mode prompt shows, notice when it was answered in the terminal instead.
    private func startHerdrPolling(_ on: Bool) {
        if !on { herdrPollTimer?.invalidate(); herdrPollTimer = nil; return }
        guard herdrPollTimer == nil else { return }
        herdrPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self, let s = self.store.active, let req = s.permission, req.mode == "herdr",
                  let shown = self.permissionShownAt, Date().timeIntervalSince(shown) > 2 else { return }
            Actions.herdrAgentStatusAsync(s) { status in
                guard let status else { return }
                self.notBlockedCount = status == "blocked" ? 0 : self.notBlockedCount + 1
                if self.notBlockedCount >= 2 {
                    self.answered.insert(req.id)
                    self.update()
                }
            }
        }
    }

    // MARK: Actions

    @objc private func trayTapped() {
        if mode == .permission { autoPresented = false } else { setMode(.main) }
        PrivateTouchBar.present(bar, trayIdentifier: .tray)
    }

    private func showDetails() {
        usage.refresh()
        setMode(.details)
    }

    private func detailsTapped(_ id: String) {
        switch id {
        case "context", "usage": setMode(.usage)
        case "project", "clawd": Actions.focus(store.active); setMode(.main)
        default: setMode(.main)
        }
    }

    private func answer(allow: Bool) {
        guard let s = store.active, let req = s.permission else { return }
        Actions.answer(s, allow: allow) { [weak self] err in
            guard let self else { return }
            if let err { self.flash(err); return }
            self.answered.insert(req.id)
            self.update()
            self.flash(allow ? "Allowed \(req.tool)" : "Denied \(req.tool)")
        }
    }

    @objc private func backTapped() {
        setMode(mode == .usage ? .details : .main)
    }

    @objc private func sessionPicked(_ sender: NSButton) {
        let list = store.sessions
        guard sender.tag < list.count else { return }
        store.pinnedID = list[sender.tag].id
        setMode(.main)
    }

    private func rebuildSessionButtons() {
        sessionStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, s) in store.sessions.enumerated() {
            let fam = s.modelFamily.map { " · \($0.capitalized)" } ?? ""
            let b = NSButton(title: "\(s.project) · \(s.state.title)\(fam)", target: self, action: #selector(sessionPicked(_:)))
            b.tag = i
            b.bezelColor = Self.stateColor(s.state).withAlphaComponent(0.55)
            if s.id == store.active?.id { b.title = "● " + b.title }
            sessionStack.addArrangedSubview(b)
        }
        sessionStack.layoutSubtreeIfNeeded()
        sessionStack.frame.size = sessionStack.fittingSize
    }

    // MARK: Helpers

    static func stateColor(_ s: SessionState?) -> NSColor {
        switch s {
        case .working: return Palette.claude
        case .needsPermission, .needsInput: return Palette.gold
        case .done: return Palette.green
        case .error: return Palette.red
        default: return Palette.dim
        }
    }

    static func shortTokens(_ n: Int) -> String {
        n >= 1_000_000 ? (n % 1_000_000 == 0 ? "\(n / 1_000_000)M" : String(format: "%.1fM", Double(n) / 1_000_000))
            : n >= 1000 ? "\(n / 1000)k" : "\(n)"
    }

    private static let ist = TimeZone(identifier: "Asia/Kolkata")!

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ist
        f.amSymbol = "am"; f.pmSymbol = "pm"
        f.dateFormat = format
        return f
    }
    private static let hourMinute = formatter("h:mma")
    private static let hourOnly = formatter("ha")
    private static let dayMonth = formatter("d MMM")

    /// Reset moment in Indian Standard Time: " ↻ 4pm" / " ↻ 1:30am" for the 5-hour window,
    /// " ↻ 5 Dec" for weekly ones.
    static func resetText(_ date: Date?, weekly: Bool = false) -> String {
        guard let date else { return "" }
        if weekly { return " ↻ " + dayMonth.string(from: date) }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = ist
        let onTheHour = cal.component(.minute, from: date) == 0
        return " ↻ " + (onTheHour ? hourOnly : hourMinute).string(from: date)
    }

    static func trayImage(outfit: String?, dot: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 40, height: 30), flipped: false) { _ in
            let px: CGFloat = 2
            let size = Clawd.size(pixel: px)
            Clawd.draw(at: NSPoint(x: 4, y: (30 - size.height) / 2), pixel: px, outfit: outfit, mood: .idle, frame: 1)
            dot.setFill()
            NSBezierPath(ovalIn: NSRect(x: 32, y: 3, width: 6, height: 6)).fill()
            return true
        }
    }
}
