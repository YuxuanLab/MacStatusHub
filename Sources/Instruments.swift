import AgentSpeedCore
import AppKit

@MainActor enum DialInk {
    static let top = Palette.pick(0x19364B, 0x193448)
    static let base = Palette.pick(0x141D32, 0x121B2C)
    static let ice = Palette.pick(0xC7D5E5, 0xC7D5E5)
    static let teal = Palette.pick(0x5CE4C6, 0x5CE4C6)
    static let periwinkle = Palette.pick(0x96B8FF, 0x96B8FF)
    static let critical = Palette.pick(0xFF958F, 0xFF958F)
    static let attention = Palette.pick(0xFFC474, 0xFFC474)
    static let line = NSColor.white.withAlphaComponent(0.16)
}

/// A single, stationary background. The two small instruments invalidate independently.
@MainActor final class InstrumentPanel: Surface {
    override func draw(_ dirtyRect: NSRect) {
        let rect = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height + corner)
        let shape = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()
        NSGradient(starting: DialInk.top, ending: DialInk.base)?.draw(in: shape, angle: 22)
        NSGraphicsContext.restoreGraphicsState()
    }
}

@MainActor final class UtilizationDial: NSView {
    override var isFlipped: Bool { true }
    private let tint: NSColor
    private var percent: Int?
    init(x: CGFloat, y: CGFloat, size: CGFloat, symbol: String, tint: NSColor) {
        self.tint = tint
        super.init(frame: NSRect(x: x, y: y, width: size, height: size))
        symbolView(symbol, at: NSPoint(x: size / 2, y: size / 2), size: 25, color: tint)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    func show(_ value: Int?) {
        guard value != percent else { return }
        percent = value
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = bounds.width / 2 - 3
        let track = NSBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3))
        track.lineWidth = 5.5
        NSColor.white.withAlphaComponent(0.135).setStroke()
        track.stroke()
        guard let value = percent, value > 0 else { return }
        let arc = NSBezierPath()
        arc.lineCapStyle = .round
        arc.lineWidth = track.lineWidth
        arc.appendArc(
            withCenter: center, radius: radius, startAngle: -90,
            endAngle: -90 + 3.60 * CGFloat(min(value, 100)), clockwise: false)
        tint.setStroke()
        if value >= 100 { track.stroke() } else { arc.stroke() }
    }
}

/// Source marks are drawn in points, so no additional images, fonts, or network calls are needed.
@MainActor final class SourceMark: Surface {
    private let kind: SourceKind
    init(_ kind: SourceKind, x: CGFloat, y: CGFloat) {
        self.kind = kind
        super.init(NSRect(x: x, y: y, width: 38, height: 38), .clear, 11)
        if kind != .antigravity && kind != .codex {
            let ink = Palette.color(kind)
            fill = ink.withAlphaComponent(0.11)
            symbolView(kind.symbol, at: NSPoint(x: 19, y: 19), size: 19, color: ink)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11)
        switch kind {
        case .codex:
            NSGradient(starting: Palette.pick(0x2189ED, 0x267EE0), ending: Palette.pick(0x1756CD, 0x214FC1))?
                .draw(in: shape, angle: 67)
            let prompt = NSBezierPath()
            prompt.lineWidth = 2.6
            prompt.lineCapStyle = .round
            prompt.lineJoinStyle = .round
            prompt.move(to: NSPoint(x: 10.5, y: 12.5))
            prompt.line(to: NSPoint(x: 17, y: 19))
            prompt.line(to: NSPoint(x: 10.5, y: 25.5))
            prompt.move(to: NSPoint(x: 19.5, y: 25.5))
            prompt.line(to: NSPoint(x: 28, y: 25.5))
            NSColor.white.setStroke()
            prompt.stroke()
        case .antigravity:
            NSGradient(starting: Palette.pick(0x9E76FA, 0x9977FC), ending: Palette.pick(0x6243CF, 0x694FD9))?
                .draw(in: shape, angle: 68)
            func glint(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: x, y: y - r))
                for (dx, dy) in [(1.0, 0.0), (0, 1), (-1, 0), (0, -1)] {
                    let p = path.currentPoint
                    let q = NSPoint(x: x + r * dx, y: y + r * dy)
                    path.curve(
                        to: q, controlPoint1: NSPoint(x: x + (p.x - x) * 0.32, y: y + (p.y - y) * 0.32),
                        controlPoint2: NSPoint(x: x + (q.x - x) * 0.32, y: y + (q.y - y) * 0.32))
                }
                path.close()
                NSColor.white.setFill()
                path.fill()
            }
            glint(17.2, 20.6, 12.7)
            glint(27.3, 10.3, 5.0)
        default: super.draw(dirtyRect)
        }
    }
}

@MainActor extension NSView {
    @discardableResult
    func symbolView(_ name: String, at center: NSPoint, size: CGFloat, color: NSColor) -> NSImageView {
        let side = ceil(size * 0.8) * 2
        let image = NSImageView(
            frame: NSRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side))
        image.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        image.contentTintColor = color
        image.imageScaling = .scaleProportionallyDown
        image.setAccessibilityElement(false)
        addSubview(image)
        return image
    }
}
