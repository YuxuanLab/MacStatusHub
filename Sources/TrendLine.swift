import AppKit

/// Draw only the available observation window. Never join points across sleep,
/// a paused source, or a collection gap. No display link or extra sampler.
@MainActor final class TrendLine: Surface {
    typealias Sample = (date: Date, value: Double?)
    private var series = [Sample]()
    private var peak: Double = 100
    private var end: Date?
    private let tint: NSColor
    var shaded: Bool { didSet { if shaded != oldValue { needsDisplay = true } } }

    init(_ frame: NSRect, tint: NSColor, shaded: Bool = true) {
        self.tint = tint
        self.shaded = shaded
        super.init(frame)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ samples: [Sample], through date: Date?, peak: Double = 100) {
        guard
            date != end || self.peak != peak || series.count != samples.count
                || series.last?.value != samples.last?.value
        else { return }
        end = date
        self.peak = max(1, peak)
        series = samples
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let end else { return }
        let rect = bounds.insetBy(dx: 3, dy: 3)
        var stroke = NSBezierPath()
        var first: NSPoint?
        var previous: Date?
        func finish() {
            guard let start = first else { return }
            let last = stroke.currentPoint
            if start.x != last.x {
                if shaded, let area = stroke.copy() as? NSBezierPath {
                    area.line(to: NSPoint(x: last.x, y: rect.maxY))
                    area.line(to: NSPoint(x: start.x, y: rect.maxY))
                    area.close()
                    let gradient = NSGradient(
                        starting: tint.withAlphaComponent(0.24),
                        ending: tint.withAlphaComponent(0.005))
                    NSGraphicsContext.saveGraphicsState()
                    area.addClip()
                    gradient?.draw(
                        from: NSPoint(x: 0, y: rect.minY), to: NSPoint(x: 0, y: rect.maxY), options: [])
                    NSGraphicsContext.restoreGraphicsState()
                }
                tint.setStroke()
                stroke.lineWidth = 1.8
                stroke.lineJoinStyle = .round
                stroke.lineCapStyle = .round
                stroke.stroke()
            }
            if start.x == last.x || rect.maxX - last.x < 1 {
                tint.setFill()
                NSBezierPath(ovalIn: NSRect(x: last.x - 2.4, y: last.y - 2.4, width: 4.8, height: 4.8)).fill()
            }
            first = nil
            stroke = NSBezierPath()
        }
        for (date, value) in series {
            let age = end.timeIntervalSince(date)
            guard (0...60).contains(age), let value, value.isFinite, value >= 0 else {
                finish()
                continue
            }
            if let previous, date.timeIntervalSince(previous) > 5 { finish() }
            let point = NSPoint(
                x: rect.maxX - rect.width * age / 60,
                y: rect.maxY - rect.height * min(1, value / peak))
            if first == nil {
                stroke.move(to: point)
                first = point
            } else {
                stroke.line(to: point)
            }
            previous = date
        }
        finish()
    }
}

@MainActor final class SystemTrends {
    private let cpu = TrendLine(NSRect(x: 19, y: 95, width: 190, height: 40), tint: Palette.cpu)
    private let ram = TrendLine(NSRect(x: 231, y: 95, width: 206, height: 40), tint: Palette.ram)
    private var last: Date?
    init(in header: Surface) {
        header.addSubview(cpu)
        header.addSubview(ram)
        header.addSubview(Surface(NSRect(x: 219, y: 60, width: 0.5, height: 70), Palette.line))
    }
    func show(_ data: Computer) {
        let date = data.trend.last?.0
        guard last != date else { return }
        last = date
        cpu.update(data.trend.map { ($0.0, Double($0.1)) }, through: date)
        ram.update(data.trend.map { ($0.0, Double($0.2)) }, through: date)
    }
}
