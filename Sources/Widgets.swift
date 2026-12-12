import AgentSpeedCore
import AppKit

@MainActor enum Palette {
    static let paper = pick(0xFFFFFF, 0x1C2029)
    static let ink = pick(0x182337, 0xEFF3FC)
    static let subtle = NSColor.secondaryLabelColor
    static func pick(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let x = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((x >> 16) & 255) / 255, green: CGFloat((x >> 8) & 255) / 255,
                blue: CGFloat(x & 255) / 255, alpha: 1)
        }
    }
    static let bg = pick(0xF0F3F7, 0x141A24)
    static let card = pick(0xFFFFFF, 0x232A37)
    static let good = pick(0x087654, 0x63DDB1)
    static let muted = pick(0x59677B, 0xB5C1D4)
    static let amber = pick(0xA85D00, 0xFFC568)
    static let line = pick(0xDDE4ED, 0x37424F)
    static let accent = pick(0x1664C9, 0x86BCFF)
    static let violet = pick(0x7042C6, 0xC4ABFF)
    static func color(_ kind: SourceKind) -> NSColor {
        switch kind {
        case .codex: return accent
        case .antigravity: return violet
        case .deepseek: return good
        default: return muted
        }
    }
}
@MainActor class Surface: NSView {
    var fill: NSColor
    var corner: CGFloat
    override var isFlipped: Bool { true }
    init(_ frame: NSRect, _ color: NSColor = .clear, _ radius: CGFloat = 0) {
        fill = color
        corner = radius
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        if corner > 0 {
            NSBezierPath(roundedRect: bounds, xRadius: corner, yRadius: corner).fill()
        } else {
            bounds.fill()
        }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
@MainActor final class IconTile: Surface {
    let symbol: String
    let color: NSColor
    init(_ frame: NSRect, symbol: String, color: NSColor, solid: Bool = false) {
        self.symbol = symbol
        self.color = solid ? .white : color
        super.init(frame, solid ? color : color.withAlphaComponent(0.12), frame.width * 0.31)
        let icon = NSImageView(frame: bounds.insetBy(dx: 4, dy: 4))
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: frame.width * 0.54, weight: .medium))
        icon.contentTintColor = self.color
        icon.imageScaling = .scaleProportionallyDown
        addSubview(icon)
    }
    required init?(coder: NSCoder) { fatalError() }
}
@MainActor final class ActionButton: NSButton {
    private let actionBlock: () -> Void
    private var tracking: NSTrackingArea?
    private var over = false
    let ink: NSColor
    init(
        _ frame: NSRect, _ text: String, _ symbol: String? = nil, _ color: NSColor = Palette.accent,
        help: String? = nil, action: @escaping () -> Void
    ) {
        self.actionBlock = action
        ink = color
        super.init(frame: frame)
        self.title = text
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(
                .init(pointSize: frame.height >= 30 ? 15 : 13, weight: .medium))
            imagePosition = text.isEmpty ? .imageOnly : .imageLeading
            imageHugsTitle = true
        }
        font = .systemFont(ofSize: 14, weight: .medium)
        contentTintColor = color
        toolTip = help
        target = self
        self.action = #selector(runAction)
        setAccessibilityLabel(help ?? text)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func runAction() { actionBlock() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = tracking { removeTrackingArea(old) }
        let a = NSTrackingArea(
            rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self,
            userInfo: nil)
        tracking = a
        addTrackingArea(a)
    }
    override func mouseEntered(with event: NSEvent) {
        over = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        over = false
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        if over || isHighlighted {
            ink.withAlphaComponent(isHighlighted ? 0.15 : 0.075).setFill()
            let radius: CGFloat = bounds.height > 100 ? 17 : 7
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }
}
@MainActor final class SegmentSwitch: NSSwitch {
    let changed: (Bool) -> Void
    init(_ frame: NSRect, title: String, value: Bool, changed: @escaping (Bool) -> Void) {
        self.changed = changed
        super.init(frame: frame)
        controlSize = .small
        state = value ? .on : .off
        target = self
        action = #selector(tapped)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func tapped() { changed(state == .on) }
}
@MainActor final class Meter: Surface {
    var tint = Palette.accent
    var amount: Double? { didSet { if oldValue != amount { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let amount, amount > 0 else { return }
        let rect = NSRect(x: 0, y: 0, width: bounds.width * min(amount, 1), height: bounds.height)
        (amount < 0.1 ? NSColor.systemOrange : tint).setFill()
        NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).fill()
    }
}
@MainActor final class Spark: Surface {
    var values: [(Date, Int, Int)] = [] { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rect = bounds.insetBy(dx: 1, dy: 2)
        for n in 0...2 {
            Palette.line.setFill()
            NSRect(x: rect.minX, y: rect.minY + CGFloat(n) * rect.height / 2, width: rect.width, height: 1)
                .fill()
        }
        guard let end = values.last?.0 else { return }
        for isCPU in [false, true] {
            let path = NSBezierPath()
            path.lineWidth = 1.7
            path.lineJoinStyle = .round
            var prev: Date?
            for (time, busy, memory) in values {
                let x = rect.minX + rect.width * max(0, 1 - CGFloat(end.timeIntervalSince(time) / 60))
                let y = rect.maxY - rect.height * CGFloat(isCPU ? busy : memory) / 100
                let pt = NSPoint(x: x, y: y)
                if let prev, time.timeIntervalSince(prev) < 5 { path.line(to: pt) } else { path.move(to: pt) }
                prev = time
            }
            (isCPU ? Palette.good : Palette.accent).setStroke()
            path.stroke()
        }
    }
}
@MainActor extension NSView {
    @discardableResult func text(
        _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ value: String,
        _ size: CGFloat = 15, _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor,
        _ alignment: NSTextAlignment = .left, mono: Bool = false
    ) -> NSTextField {
        let label = NSTextField(labelWithString: value)
        label.font =
            mono
            ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
            : .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.alignment = alignment
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        // Center the native single-line control, including its baseline and Chinese fallback font.
        // Compensate for NSTextField's two-point inset on the aligned edge.
        let natural = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(
            x: x - 2, y: y + round((height - natural) / 2), width: width + 4, height: natural)
        addSubview(label)
        return label
    }
    func rule(_ y: CGFloat, _ pad: CGFloat = 16) {
        addSubview(Surface(NSRect(x: pad, y: y, width: bounds.width - 2 * pad, height: 0.5), Palette.line))
    }
    @discardableResult func button(
        _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ caption: String,
        _ icon: String? = nil, _ ink: NSColor = Palette.accent, help: String? = nil,
        _ block: @escaping () -> Void
    ) -> ActionButton {
        let b = ActionButton(
            NSRect(x: x, y: y, width: w, height: h), caption, icon, ink, help: help, action: block)
        addSubview(b)
        return b
    }
    @discardableResult func toggle(
        _ x: CGFloat, _ y: CGFloat, _ caption: String, _ enabled: Bool, _ block: @escaping (Bool) -> Void
    ) -> SegmentSwitch {
        let b = SegmentSwitch(
            NSRect(x: x, y: y, width: 36, height: 24), title: caption, value: enabled, changed: block)
        addSubview(b)
        return b
    }
}
@MainActor extension NSTextField {
    func show(_ s: String) { if stringValue != s { stringValue = s } }
}
