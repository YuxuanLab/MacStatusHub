import AppKit

/// The chart and table share WeekSummary, including today's live replacement.
@MainActor final class WeekChart: Surface {
    private var values = [Int?]()
    init(days: [WeekSummary.Day]) {
        super.init(NSRect(x: 22, y: 224, width: 412, height: 130))
        for (i, day) in days.enumerated() {
            let title =
                i == days.count - 1
                ? "今天"
                : String(
                    format: "%02d/%02d", Calendar.current.component(.month, from: day.start),
                    Calendar.current.component(.day, from: day.start))
            text(
                2 + CGFloat(i) * 59, 105, 54, 24, title, 12, .medium,
                i == days.count - 1 ? Palette.accent : Palette.muted, .center, mono: true)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    func update(_ data: [Int?]) {
        guard values != data else { return }
        values = data
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Palette.line.setFill()
        for y: CGFloat in [4, 37, 70, 103] {
            NSRect(x: 0, y: y, width: bounds.width, height: 0.5).fill()
        }
        let peak = max(1, values.compactMap { $0 }.max() ?? 0)
        for (i, number) in values.enumerated() {
            let x = 9 + CGFloat(i) * 59
            guard let number else {
                Palette.muted.setFill()
                NSRect(x: x + 15, y: 96, width: 10, height: 1).fill()
                continue
            }
            guard number > 0 else { continue }
            let h = max(1, 99 * CGFloat(number) / CGFloat(peak))
            let rect = NSRect(x: x, y: 103 - h, width: 40, height: h)
            let shape = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            let alpha: CGFloat = i == values.count - 1 ? 1 : 0.56
            NSGradient(
                starting: Palette.accent.withAlphaComponent(alpha),
                ending: Palette.accent.withAlphaComponent(alpha * 0.56))?.draw(in: shape, angle: 90)
        }
    }
}
