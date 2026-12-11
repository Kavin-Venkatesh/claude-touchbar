import AppKit

/// `ClaudeBar --render <dir>` draws every bar state to PNGs (for checking the design without a Touch Bar).
enum Render {
    static let width: CGFloat = 1000

    static func run(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        func main(_ title: String, _ subtitle: String, _ mood: Clawd.Mood, _ outfit: String?, meters: [MainView.Meter], extra: Int = 0, frame: Int = 3) -> MainView {
            let v = MainView(frame: NSRect(x: 0, y: 0, width: width, height: 30))
            v.animate(false)
            v.outfit = outfit; v.title = title; v.subtitle = subtitle; v.mood = mood
            v.meters = meters; v.extraSessions = extra; v.frameCount = frame
            return v
        }
        let five = MainView.Meter(label: "5H", fraction: 0.34)

        save([main("Ready", "Waiting for your prompt", .idle, "opus", meters: [five])], "1-ready-opus", dir)
        save([main("Hustling…", "Editing main.swift · 2m 14s", .working, "sonnet", meters: [five], extra: 2)], "2-working-sonnet", dir)
        let deny = DenyButton(width: 190), allow = HoldButton(title: "Allow", color: Palette.claude, width: 190)
        deny.frame.size = NSSize(width: 190, height: 30); allow.frame.size = NSSize(width: 190, height: 30)
        let perm = main("Needs you", "Bash · npm test", .needsYou, "haiku", meters: [])
        perm.frame.size.width = width - 400
        save([perm, deny, allow], "3-needs-you-haiku", dir, gaps: [0, 10])
        let done = main("Done!", "Finished in 3m 12s", .done, "fable", meters: [five])
        save([done], "4-done-fable", dir)
        save([main("Ready", "Waiting for your prompt", .idle, "fable",
                   meters: [.init(label: "WEEK", fraction: 0.62), .init(label: "FABLE", fraction: 0.99)])], "5-ready-model-limit", dir)

        let details = ColumnsView(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        details.outfit = "opus"
        details.columns = [
            .init(id: "model", label: "MODEL · HIGH", value: "Opus 5.5", width: 130),
            .init(id: "context", label: "CONTEXT", value: "184k/1M", fraction: 0.184, width: 160),
            .init(id: "usage", label: "5 HOURS ↻ 4pm", value: "34%", fraction: 0.34, width: 160),
            .init(id: "usage", label: "WEEK ↻ 5 Dec", value: "12%", fraction: 0.12, width: 150),
            .init(id: "project", label: "PROJECT", value: "claude-touchbar", width: 170),
        ]
        save([details], "6-details", dir)

        let back = NSButton(title: "Back", image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)!, target: nil, action: nil)
        back.imagePosition = .imageLeading
        back.frame = NSRect(x: 0, y: 0, width: 80, height: 30)
        let usage = ColumnsView(frame: NSRect(x: 0, y: 0, width: 600, height: 30))
        usage.showClawd = false
        usage.columns = [
            .init(id: "c", label: "CONTEXT", value: "612k/1M", fraction: 0.61, width: 170),
            .init(id: "m", label: "FABLE ↻ 6 Dec", value: "99%", fraction: 0.99, width: 130),
            .init(id: "w", label: "WEEK ↻ 6 Dec", value: "68%", fraction: 0.68, width: 130),
        ]
        save([back, usage], "7-usage", dir, gaps: [10])
        print("Rendered to \(dir)")
    }

    private static func save(_ views: [NSView], _ name: String, _ dir: String, gaps: [CGFloat] = []) {
        let scale: CGFloat = 2
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(30 * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: width, height: 30)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: width, height: 30).fill()
        var x: CGFloat = 0
        for (i, v) in views.enumerated() {
            if i > 0 { x += i - 1 < gaps.count ? gaps[i - 1] : 8 }
            let ctx = NSGraphicsContext.current!.cgContext
            ctx.saveGState()
            ctx.translateBy(x: x, y: 0)
            if let b = v as? NSButton { b.cell?.draw(withFrame: b.bounds, in: b) } else { v.draw(v.bounds) }
            ctx.restoreGState()
            x += v.frame.width
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }
}
