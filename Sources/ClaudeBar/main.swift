import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = SessionStore()
    let usage = UsageFetcher()
    var touchBar: TouchBarController!
    var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        touchBar = TouchBarController(store: store, usage: usage)
        store.onChange = { [weak self] in self?.touchBar.update() }
        usage.onChange = { [weak self] in self?.touchBar.update() }
        touchBar.install()
        store.start()
        usage.start()

        // Small menu bar item so the app can be quit / inspected.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.and.hand.point.up.left", accessibilityDescription: "ClaudeBar")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.touchBar.install()
            self?.usage.refresh()
        }
        // Locking the screen, the screensaver, the display sleeping and switching users all reset
        // the Control Strip, so put the icon back as soon as the user is back.
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.touchBar.install()
            }
        }
        for name in ["com.apple.screenIsUnlocked", "com.apple.screensaver.didstop"] {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.touchBar.install()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        touchBar.uninstall()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if store.sessions.isEmpty {
            menu.addItem(withTitle: "No Claude Code sessions", action: nil, keyEquivalent: "")
        }
        for s in store.sessions {
            let herdr = s.hasHerdr ? " [herdr \(s.herdr_pane!)]" : ""
            menu.addItem(withTitle: "\(s.project) — \(s.state.title)\(herdr)", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        let u = usage.usage
        let usageText = u.error.map { "Usage: \($0)" }
            ?? "Usage: 5h \(u.fiveHour.map { "\(Int($0.percent))%" } ?? "–") · week \(u.weekly.map { "\(Int($0.percent))%" } ?? "–")"
        menu.addItem(withTitle: usageText, action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Refresh Usage", action: #selector(refreshUsage), keyEquivalent: "r").target = self
        menu.addItem(withTitle: "Re-add Touch Bar Icon", action: #selector(reinstall), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ClaudeBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc func refreshUsage() { usage.refresh() }
    @objc func reinstall() { touchBar.install() }
}

let app = NSApplication.shared
if let i = CommandLine.arguments.firstIndex(of: "--render") {
    let dir = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : "render"
    Render.run(to: dir)
    exit(0)
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
