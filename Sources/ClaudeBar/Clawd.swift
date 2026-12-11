import AppKit

/// Pixel-art Clawd with a hat per model, drawn straight into the current graphics context.
enum Clawd {
    enum Mood { case idle, working, needsYou, done, error }

    static let columns = 13
    static let rows = 11          // 3 hat rows + 8 body rows

    private static let body = [
        "..XXXXXXXXX..",
        "..XEXXXXXEX..",
        "..XEXXXXXEX..",
        "XXXXXXXXXXXXX",
        "XXXXXXXXXXXXX",
        "..XXXXXXXXX..",
    ]
    private static let legsA = ["..X.X...X.X..", "..X.X...X.X.."]
    private static let legsB = ["...X.X.X.X...", "...X.X.X.X..."]

    // Hats: Y gold, R red, B navy, b blue, G green, P purple, S star
    private static let hats: [String: [String]] = [
        "opus":   ["...Y..Y..Y...", "...YYYRYYY...", "...YYYYYYY..."],
        "sonnet": ["......B......", "...BBBBBBB...", "..BbbbbbbbB.."],
        "haiku":  ["....GG.GG....", ".....GGG.....", "......G......"],
        "fable":  ["......P......", ".....PSP.....", "..PPPPPPPPP.."],
    ]

    private static let colors: [Character: NSColor] = [
        "X": Palette.claude,
        "E": NSColor(white: 0.05, alpha: 1),
        "Y": NSColor(srgbRed: 0.98, green: 0.80, blue: 0.20, alpha: 1),
        "R": NSColor(srgbRed: 0.90, green: 0.20, blue: 0.25, alpha: 1),
        "B": NSColor(srgbRed: 0.20, green: 0.24, blue: 0.45, alpha: 1),
        "b": NSColor(srgbRed: 0.30, green: 0.36, blue: 0.62, alpha: 1),
        "G": NSColor(srgbRed: 0.35, green: 0.80, blue: 0.35, alpha: 1),
        "P": NSColor(srgbRed: 0.50, green: 0.32, blue: 0.80, alpha: 1),
        "S": NSColor(srgbRed: 1.00, green: 0.90, blue: 0.35, alpha: 1),
    ]

    /// Draws Clawd with its bottom-left corner at `origin`. `frame` drives the animation.
    static func draw(at origin: NSPoint, pixel: CGFloat, outfit: String?, mood: Mood, frame: Int) {
        var grid: [String] = (outfit.flatMap { hats[$0] } ?? [String](repeating: String(repeating: ".", count: columns), count: 3))
        var b = body
        // Blink every ~4 s when idle; squint while waiting for you.
        let blink = (mood == .idle && frame % 32 == 0) || mood == .error
        if blink { b[1] = b[1].replacingOccurrences(of: "E", with: "X") }
        if mood == .done {          // arms up
            b[3] = "X.XXXXXXXXX.X"
            b[4] = "..XXXXXXXXX.."
            b[2] = "X.XEXXXXXEX.X"
        }
        grid += b
        grid += (mood == .working && frame % 2 == 1) ? legsB : legsA

        let bob: CGFloat = mood == .working && frame % 4 < 2 ? pixel : 0
        // Crisp pixels: no antialiasing, origin snapped to whole device pixels.
        let ctx = NSGraphicsContext.current
        let oldAA = ctx?.shouldAntialias ?? true
        ctx?.shouldAntialias = false
        defer { ctx?.shouldAntialias = oldAA }
        let origin = NSPoint(x: (origin.x * 2).rounded() / 2, y: (origin.y * 2).rounded() / 2)
        for (r, line) in grid.enumerated() {
            for (c, ch) in line.enumerated() {
                guard let color = colors[ch] else { continue }
                color.setFill()
                let y = origin.y + CGFloat(rows - 1 - r) * pixel + bob
                NSRect(x: origin.x + CGFloat(c) * pixel, y: y, width: pixel, height: pixel).fill()
            }
        }

        if mood == .needsYou, frame % 8 < 6 {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .heavy), .foregroundColor: Palette.gold]
            ("?" as NSString).draw(at: NSPoint(x: origin.x + CGFloat(columns) * pixel - 1, y: origin.y + CGFloat(rows) * pixel - 12), withAttributes: attrs)
        }
    }

    static func size(pixel: CGFloat) -> NSSize {
        NSSize(width: CGFloat(columns) * pixel, height: CGFloat(rows) * pixel)
    }
}

/// Short-lived confetti burst for "Done!".
struct Confetti {
    struct Bit { var x, y, vx, vy: CGFloat; let color: NSColor }
    private(set) var bits: [Bit] = []
    private var until = Date.distantPast

    var active: Bool { Date() < until }

    mutating func burst(around center: NSPoint) {
        let palette = [Palette.claude, Palette.gold, Palette.green, NSColor.systemPink, NSColor.systemTeal, NSColor.white]
        bits = (0..<28).map { _ in
            Bit(x: center.x, y: center.y,
                vx: .random(in: -2.4...2.4), vy: .random(in: 0.5...3.2),
                color: palette.randomElement()!)
        }
        until = Date().addingTimeInterval(2.5)
    }

    mutating func step() {
        guard active else { bits = []; return }
        for i in bits.indices {
            bits[i].x += bits[i].vx
            bits[i].y += bits[i].vy
            bits[i].vy -= 0.35
            if bits[i].y < 0 { bits[i].y = 0; bits[i].vy = abs(bits[i].vy) * 0.4 }
        }
    }

    func draw() {
        for b in bits {
            b.color.setFill()
            NSRect(x: b.x, y: b.y, width: 2.5, height: 2.5).fill()
        }
    }
}
