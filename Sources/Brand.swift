import AppKit

enum HubTheme: String, CaseIterable {
    case harbor, signal
    var title: String { self == .harbor ? "蓝湾" : "夜航" }
    var caption: String { self == .harbor ? "圆环仪表" : "实时曲线" }
}

/// The same vector paths are used in Settings, the floating window, and the icon builder.
/// All points are in a flipped, 100 × 100 coordinate space.
@MainActor enum HubMark {
    static func image(_ theme: HubTheme, side: CGFloat, template: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            draw(theme, in: rect, template: template)
            return true
        }
        image.isTemplate = template
        image.accessibilityDescription = theme.title
        return image
    }

    static func draw(_ theme: HubTheme, in rect: NSRect, template: Bool = false) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 100, y: rect.height / 100)
        let tile = NSBezierPath(
            roundedRect: NSRect(x: 1, y: 1, width: 98, height: 98), xRadius: 25, yRadius: 25)
        func rgb(_ n: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat(n >> 16) / 255, green: CGFloat(n >> 8 & 255) / 255,
                blue: CGFloat(n & 255) / 255, alpha: 1)
        }
        if !template {
            let stops: [UInt32] =
                theme == .harbor
                ? [0x5ACCFF, 0x187BFD, 0x124FDA, 0x48AFFF]
                : [0x515A62, 0x20262B, 0x0B1015, 0x1B262C]
            NSGradient(colors: stops.map(rgb))?.draw(in: tile, angle: 64)
            NSColor.white.withAlphaComponent(0.31).setStroke()
            tile.lineWidth = 1.2
            tile.stroke()
        }
        switch theme {
        case .harbor:
            let wave = NSBezierPath()
            wave.lineWidth = template ? 13 : 9.7
            wave.lineCapStyle = .round
            wave.move(to: NSPoint(x: 15, y: 64))
            wave.line(to: NSPoint(x: 26, y: 43))
            wave.curve(
                to: NSPoint(x: 38, y: 43), controlPoint1: NSPoint(x: 29, y: 37),
                controlPoint2: NSPoint(x: 34, y: 37))
            wave.line(to: NSPoint(x: 43, y: 51))
            wave.curve(
                to: NSPoint(x: 55, y: 50), controlPoint1: NSPoint(x: 47, y: 57),
                controlPoint2: NSPoint(x: 52, y: 57))
            wave.line(to: NSPoint(x: 63, y: 35))
            wave.curve(
                to: NSPoint(x: 75, y: 35), controlPoint1: NSPoint(x: 66, y: 29),
                controlPoint2: NSPoint(x: 72, y: 29))
            wave.line(to: NSPoint(x: 79, y: 43))
            (template ? NSColor.black : .white).setStroke()
            wave.stroke()
            (template ? NSColor.black : rgb(0x29E3C1)).setFill()
            NSBezierPath(ovalIn: NSRect(x: 77, y: 55, width: 14, height: 14)).fill()
        case .signal:
            func point(_ angle: CGFloat, _ radius: CGFloat) -> NSPoint {
                NSPoint(x: 50 + cos(angle * .pi / 180) * radius, y: 55 + sin(angle * .pi / 180) * radius)
            }
            let arc = NSBezierPath()
            arc.lineWidth = template ? 11 : 7
            arc.lineCapStyle = .round
            arc.appendArc(
                withCenter: NSPoint(x: 50, y: 55), radius: 38, startAngle: 142, endAngle: 398,
                clockwise: false)
            (template ? NSColor.black : rgb(0x68F4C4)).setStroke()
            arc.stroke()
            if !template && rect.width >= 30 {
                let ticks = NSBezierPath()
                for angle in stride(from: CGFloat(150), through: 390, by: 30) {
                    ticks.move(to: point(angle, 27))
                    ticks.line(to: point(angle, 31))
                }
                NSColor.white.withAlphaComponent(0.78).setStroke()
                ticks.lineWidth = 1.3
                ticks.stroke()
            }
            let needle = NSBezierPath()
            needle.move(to: point(-32, 32))
            needle.line(to: point(58, template ? 6 : 3.5))
            needle.line(to: point(-122, template ? 6 : 3.5))
            needle.close()
            (template ? NSColor.black : rgb(0x95FFDA)).setFill()
            needle.fill()
            (template ? NSColor.black : .white).setFill()
            NSBezierPath(ovalIn: NSRect(x: 44.5, y: 49.5, width: 11, height: 11)).fill()
        }
    }
}
