import AppKit

enum Palette {
    static let claude = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)   // #D97757
    static let green  = NSColor(srgbRed: 0.36, green: 0.78, blue: 0.40, alpha: 1)
    static let gold   = NSColor(srgbRed: 0.95, green: 0.75, blue: 0.25, alpha: 1)
    static let red    = NSColor(srgbRed: 0.93, green: 0.30, blue: 0.27, alpha: 1)
    static let dim    = NSColor(white: 0.62, alpha: 1)
    static let faint  = NSColor(white: 0.30, alpha: 1)
    static let chip   = NSColor(white: 0.17, alpha: 1)

    static func level(_ fraction: Double) -> NSColor {
        fraction >= 0.8 ? red : fraction >= 0.5 ? gold : green
    }
}

private func text(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .white,
                  mono: Bool = false, truncate: NSLineBreakMode = .byTruncatingTail) -> [NSAttributedString.Key: Any] {
    let p = NSMutableParagraphStyle(); p.lineBreakMode = truncate
    let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    return [.font: font, .foregroundColor: color, .paragraphStyle: p]
}

/// Base class: an animated Touch Bar view with tap / hold handling.
class TouchView: NSView {
    var frameCount = 0
    private var animTimer: Timer?
    private var touchStart: (at: Date, point: NSPoint)?
    private var holdTimer: Timer?
    private var holdFired = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        allowedTouchTypes = [.direct]
    }
    required init?(coder: NSCoder) { fatalError() }

    func animate(_ on: Bool, fps: Double = 8) {
        if !on { animTimer?.invalidate(); animTimer = nil; return }
        guard animTimer == nil else { return }
        animTimer = Timer.scheduledTimer(withTimeInterval: 1 / fps, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.frameCount &+= 1
            self.tick()
            self.needsDisplay = true
        }
    }
    func tick() {}

    // Subclasses override.
    func tapped(at point: NSPoint) {}
    func held(at point: NSPoint) -> Bool { false }   // return true if a hold is meaningful there
    func heldFired(at point: NSPoint) {}

    override func touchesBegan(with event: NSEvent) {
        guard let t = event.touches(matching: .began, in: self).first else { return }
        let p = t.location(in: self)
        touchStart = (Date(), p)
        holdFired = false
        holdTimer?.invalidate()
        if held(at: p) {
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
                self?.holdFired = true
                self?.heldFired(at: p)
            }
        }
    }

    override func touchesEnded(with event: NSEvent) {
        holdTimer?.invalidate()
        guard let start = touchStart, !holdFired else { touchStart = nil; return }
        touchStart = nil
        tapped(at: start.point)
    }

    override func touchesCancelled(with event: NSEvent) {
        holdTimer?.invalidate(); touchStart = nil
    }
}

/// The main bar: Clawd · big word · subtitle · small plan meters on the right.
final class MainView: TouchView {
    struct Meter { let label: String; let fraction: Double? }

    var mood: Clawd.Mood = .idle { didSet { if mood != oldValue { moodChanged(from: oldValue) } } }
    var outfit: String? { didSet { needsDisplay = true } }
    var title = "Ready" { didSet { if title != oldValue { needsDisplay = true } } }
    var subtitle = "" { didSet { if subtitle != oldValue { needsDisplay = true } } }
    var meters: [Meter] = [] { didSet { needsDisplay = true } }
    var extraSessions = 0 { didSet { needsDisplay = true } }

    var onTap: (() -> Void)?
    var onSessions: (() -> Void)?

    private var confetti = Confetti()
    private let pixel: CGFloat = 2.5
    private let clawdX: CGFloat = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 380).isActive = true
        animate(true)
    }
    required init?(coder: NSCoder) { fatalError() }

    // Leaves room for the Compact button and the close box next to it.
    override var intrinsicContentSize: NSSize { NSSize(width: 800, height: 30) }

    private func moodChanged(from old: Clawd.Mood) {
        if mood == .done && old != .done {
            let s = Clawd.size(pixel: pixel)
            confetti.burst(around: NSPoint(x: clawdX + s.width / 2, y: 20))
        }
        needsDisplay = true
    }

    override func tick() { confetti.step() }

    override func draw(_ dirtyRect: NSRect) {
        let s = Clawd.size(pixel: pixel)
        Clawd.draw(at: NSPoint(x: clawdX, y: (bounds.height - s.height) / 2), pixel: pixel, outfit: outfit, mood: mood, frame: frameCount)
        confetti.draw()

        if extraSessions > 0 {
            ("+\(extraSessions)" as NSString).draw(at: NSPoint(x: clawdX + s.width + 3, y: 17),
                                                   withAttributes: text("", size: 10, weight: .bold, color: Palette.dim))
        }

        // Meters on the right.
        var right = bounds.width - 10
        for m in meters.reversed() {
            let w: CGFloat = 46
            right -= w
            drawMeter(m, x: right, width: w)
            right -= 12
        }

        // Big word + subtitle.
        var x: CGFloat = 76
        let tAttrs = text("", size: 17, weight: .bold)
        let tSize = (title as NSString).size(withAttributes: tAttrs)
        (title as NSString).draw(in: NSRect(x: x, y: (bounds.height - tSize.height) / 2, width: min(tSize.width, right - x), height: tSize.height), withAttributes: tAttrs)
        x += tSize.width + 16
        guard !subtitle.isEmpty, x < right - 20 else { return }
        let sAttrs = text("", size: 14, color: Palette.dim)
        let sh = (subtitle as NSString).size(withAttributes: sAttrs).height
        (subtitle as NSString).draw(in: NSRect(x: x, y: (bounds.height - sh) / 2, width: right - x - 8, height: sh), withAttributes: sAttrs)
    }

    private func drawMeter(_ m: Meter, x: CGFloat, width: CGFloat) {
        (m.label as NSString).draw(at: NSPoint(x: x, y: 16), withAttributes: text("", size: 8.5, weight: .bold, color: Palette.dim))
        let segments = 6
        let gap: CGFloat = 2
        let segW = (width - gap * CGFloat(segments - 1)) / CGFloat(segments)
        let filled = m.fraction.map { Int((Double(segments) * $0).rounded(.up)) } ?? 0
        let color = m.fraction.map(Palette.level) ?? Palette.faint
        for i in 0..<segments {
            (i < filled ? color : Palette.faint).setFill()
            NSRect(x: x + CGFloat(i) * (segW + gap), y: 6, width: segW, height: 6).fill()
        }
    }

    override func tapped(at point: NSPoint) {
        let s = Clawd.size(pixel: pixel)
        if extraSessions > 0, point.x > clawdX + s.width, point.x < 76 { onSessions?(); return }
        onTap?()
    }

    override func held(at point: NSPoint) -> Bool { point.x < 72 }
    override func heldFired(at point: NSPoint) { onSessions?() }
}

/// Labelled columns ("MODEL · HIGH / Opus 5.5", "CONTEXT ▬▬ 184k/1M", …) for the details and usage views.
final class ColumnsView: TouchView {
    struct Column {
        let id: String
        let label: String
        let value: String
        var fraction: Double? = nil
        var width: CGFloat = 150
    }

    var columns: [Column] = [] { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
    var outfit: String? { didSet { needsDisplay = true } }
    var showClawd = true
    var onTap: ((String) -> Void)?

    private let pixel: CGFloat = 2.5
    private var leading: CGFloat { showClawd ? 56 : 8 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: leading + columns.reduce(0) { $0 + $1.width }, height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        if showClawd {
            let s = Clawd.size(pixel: pixel)
            Clawd.draw(at: NSPoint(x: 10, y: (bounds.height - s.height) / 2), pixel: pixel, outfit: outfit, mood: .idle, frame: 1)
        }
        var x = leading
        for (i, c) in columns.enumerated() {
            if i > 0 {
                Palette.faint.setFill()
                NSRect(x: x - 8, y: 4, width: 1, height: 22).fill()
            }
            let w = c.width - 16
            (c.label as NSString).draw(in: NSRect(x: x, y: 18, width: w, height: 12), withAttributes: text("", size: 8.5, weight: .bold, color: Palette.dim))
            let vAttrs = text("", size: 13.5, weight: .semibold, mono: c.fraction != nil)
            if let f = c.fraction {
                let vw = (c.value as NSString).size(withAttributes: vAttrs).width
                let barW = max(24, w - vw - 8)
                NSColor(white: 0.32, alpha: 1).setFill()
                NSRect(x: x, y: 5, width: barW, height: 6).fill()
                Palette.level(f).setFill()
                NSRect(x: x, y: 5, width: max(3, barW * CGFloat(min(1, f))), height: 6).fill()
                (c.value as NSString).draw(at: NSPoint(x: x + barW + 8, y: 1.5), withAttributes: vAttrs)
            } else {
                (c.value as NSString).draw(in: NSRect(x: x, y: 1.5, width: w, height: 18), withAttributes: vAttrs)
            }
            x += c.width
        }
    }

    override func tapped(at point: NSPoint) {
        if showClawd && point.x < leading { onTap?("clawd"); return }
        var x = leading
        for c in columns {
            if point.x < x + c.width { onTap?(c.id); return }
            x += c.width
        }
        onTap?("outside")
    }
}

/// Dark rounded "✕ Deny" button.
final class DenyButton: TouchView {
    var onTap: (() -> Void)?
    private var pressed = false

    init(width: CGFloat = 200) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        (pressed ? NSColor(white: 0.32, alpha: 1) : NSColor(white: 0.22, alpha: 1)).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
        let label = "Deny" as NSString
        let attrs = text("", size: 15, weight: .semibold)
        let ls = label.size(withAttributes: attrs)
        let total = 14 + 8 + ls.width
        let x0 = bounds.midX - total / 2
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: x0, y: bounds.midY - 7)); cross.line(to: NSPoint(x: x0 + 14, y: bounds.midY + 7))
        cross.move(to: NSPoint(x: x0, y: bounds.midY + 7)); cross.line(to: NSPoint(x: x0 + 14, y: bounds.midY - 7))
        cross.lineWidth = 2; NSColor.white.setStroke(); cross.stroke()
        label.draw(at: NSPoint(x: x0 + 22, y: bounds.midY - ls.height / 2), withAttributes: attrs)
    }

    override func touchesBegan(with event: NSEvent) { pressed = true; needsDisplay = true; super.touchesBegan(with: event) }
    override func touchesEnded(with event: NSEvent) { pressed = false; needsDisplay = true; super.touchesEnded(with: event) }
    override func touchesCancelled(with event: NSEvent) { pressed = false; needsDisplay = true; super.touchesCancelled(with: event) }
    override func tapped(at point: NSPoint) { onTap?() }
}

/// Orange "Allow" that fires only after being held for `duration` (0.6 s), filling as you hold.
final class HoldButton: NSView {
    var title: String { didSet { needsDisplay = true } }
    var color: NSColor
    var duration: TimeInterval = 0.6
    var onComplete: (() -> Void)?

    private var progress: CGFloat = 0 { didSet { needsDisplay = true } }
    private var start: Date?
    private var timer: Timer?

    init(title: String, color: NSColor, width: CGFloat = 200) {
        self.title = title
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        allowedTouchTypes = [.direct]
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
        color.setFill(); path.fill()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSColor.white.withAlphaComponent(0.35).setFill()
        NSRect(x: r.minX, y: r.minY, width: r.width * progress, height: r.height).fill()
        NSGraphicsContext.restoreGraphicsState()

        let label = (progress > 0 && progress < 1 ? "Hold…" : title) as NSString
        let attrs = text("", size: 15, weight: .semibold)
        let s = label.size(withAttributes: attrs)
        label.draw(at: NSPoint(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2), withAttributes: attrs)
    }

    override func touchesBegan(with event: NSEvent) {
        start = Date()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] t in
            guard let self, let start = self.start else { t.invalidate(); return }
            self.progress = min(1, CGFloat(Date().timeIntervalSince(start) / self.duration))
            if self.progress >= 1 {
                t.invalidate()
                self.start = nil
                self.onComplete?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.progress = 0 }
            }
        }
    }

    override func touchesEnded(with event: NSEvent) { cancel() }
    override func touchesCancelled(with event: NSEvent) { cancel() }

    private func cancel() {
        guard start != nil else { return }
        start = nil
        timer?.invalidate()
        progress = 0
    }
}
