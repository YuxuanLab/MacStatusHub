import AgentSpeedCore
import AppKit

// Each row keeps its label anchored on the left and its reading on the right.
// A change in the number of digits must not move the next metric.
struct Column: Equatable {
    enum Role { case network, cpu, memory, ai }
    let role: Role
    let top: String
    let bottom: String
    let width: CGFloat
    init(_ role: Role, _ top: String, _ bottom: String, _ width: CGFloat) {
        self.role = role
        self.top = top
        self.bottom = bottom
        self.width = width
    }
    func parts(_ index: Int) -> (label: String, reading: String) {
        let text = index == 0 ? top : bottom
        if text.isEmpty || role == .memory { return ("", text) }
        if role == .network { return ("", String(text.dropFirst(2))) }
        if role == .cpu { return ("", index == 0 ? String(text.dropFirst(4)) : text) }
        if index == 0 { return ("", String(text.dropFirst(3))) }
        // Quota names may contain the period, e.g. "AG 5h" or "AG 周".
        let cut = text.lastIndex(of: " ")
        guard let cut else { return ("", text) }
        return (String(text[..<cut]), String(text[text.index(after: cut)...]))
    }
}

@MainActor enum MenuGraphic {
    static let height: CGFloat = 22
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
    static let captionFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    static func columns(_ m: Computer, _ activity: Activity) -> [Column] {
        if Pref.compact.value { return [] }
        var a = [Column]()
        if Pref.network.value {
            a.append(
                Column(
                    .network, "↑ " + Format.rate(m.up, mini: true), "↓ " + Format.rate(m.down, mini: true), 53
                ))
        }
        if Pref.processor.value {
            a.append(
                Column(
                    .cpu, "CPU " + (m.busy.map { "\($0)%" } ?? "—"),
                    m.cooling.cpuC.isFinite ? "\(Int(m.cooling.cpuC.rounded()))°C" : m.thermalText, 64))
        }
        if Pref.ram.value { a.append(Column(.memory, "内存", m.ramPercent, 60)) }
        if activity.enabled {
            let quota = activity.menuQuotaText
            let top = Pref.aiBar.value ? "AI " + activity.compact : ""
            if !top.isEmpty || !quota.isEmpty {
                a.append(
                    Column(
                        .ai, top, quota,
                        (activity.quotaChoice == .codexSession
                            || (activity.quotaChoice == .codex && activity.menuLimit?.isWeek == false)
                            || quota.hasPrefix("Claude") || quota.hasPrefix("DS "))
                            ? 132 : 109))
            }
        }
        return a
    }

    struct Run {
        let text: String
        let font: NSFont
        let x: CGFloat
        let width: CGFloat
    }
    static func runs(_ col: Column, _ index: Int) -> [Run] {
        let (key, value) = col.parts(index)
        if value.isEmpty { return [] }
        let isCaption =
            (col.role == .memory && index == 0) || (col.role == .ai && index == 0 && !value.hasSuffix("t/s"))
        let font = isCaption ? captionFont : numberFont
        func length(_ s: String, _ f: NSFont) -> CGFloat {
            (s as NSString).size(withAttributes: [.font: f]).width
        }
        let valueWidth = length(value, font)
        if col.role == .ai && index == 1 {
            let left = length(key, captionFont)
            let amount = length(value, numberFont)
            let x = floor(col.width - 24 - left - 3 - amount) / 2 + 23
            return [
                Run(text: key, font: captionFont, x: x, width: left),
                Run(text: value, font: numberFont, x: ceil(2 * (x + left + 3)) / 2, width: amount),
            ]
        }
        let origin: CGFloat
        switch col.role {
        case .network: origin = 11.5 + (col.width - 14 - valueWidth) / 2
        case .cpu: origin = 24 + (col.width - 27 - valueWidth) / 2
        case .memory: origin = 20 + (col.width - 23 - valueWidth) / 2
        case .ai: origin = 23 + (col.width - 24 - valueWidth) / 2
        }
        return [Run(text: value, font: font, x: floor(origin * 2) / 2, width: valueWidth)]
    }
    private static let chip = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
    private static func mark(_ col: Column, at x: CGFloat) {
        NSColor.black.setStroke()
        switch col.role {
        case .network:
            for direction: CGFloat in [-1, 1] {
                let mid = 11 + 5.5 * direction
                let tip = mid + 3.6 * direction
                let arrow = NSBezierPath()
                arrow.lineWidth = 1.45
                arrow.lineJoinStyle = .round
                arrow.lineCapStyle = .round
                arrow.move(to: NSPoint(x: x + 5, y: mid - 3.6 * direction))
                arrow.line(to: NSPoint(x: x + 5, y: tip))
                arrow.move(to: NSPoint(x: x + 2.3, y: tip - 2.75 * direction))
                arrow.line(to: NSPoint(x: x + 5, y: tip))
                arrow.line(to: NSPoint(x: x + 7.7, y: tip - 2.75 * direction))
                arrow.stroke()
            }
        case .cpu:
            chip?.draw(
                in: NSRect(x: x + 4, y: 2, width: 18, height: 18), from: .zero,
                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .memory:
            let center = NSPoint(x: x + 11, y: 11)
            let track = NSBezierPath(ovalIn: NSRect(x: x + 4, y: 4, width: 14, height: 14))
            track.lineWidth = 2.6
            NSColor.black.withAlphaComponent(0.24).setStroke()
            track.stroke()
            if let n = Int(col.bottom.dropLast()), n > 0 {
                let arc = NSBezierPath()
                arc.lineWidth = 2.6
                arc.lineCapStyle = .round
                arc.appendArc(
                    withCenter: center, radius: 7, startAngle: -90, endAngle: -90 + 3.6 * CGFloat(n),
                    clockwise: false)
                NSColor.black.setStroke()
                if n >= 100 { track.stroke() } else { arc.stroke() }
            }
        case .ai:
            let signal = NSBezierPath()
            signal.lineWidth = 1.8
            signal.lineCapStyle = .round
            for (i, h) in [3.0, 9, 15, 6.5, 11, 3].enumerated() {
                let dx = x + 5 + CGFloat(i) * 3
                signal.move(to: NSPoint(x: dx, y: 11 - h / 2))
                signal.line(to: NSPoint(x: dx, y: 11 + h / 2))
            }
            signal.stroke()
        }
    }

    static func image(_ values: [Column]) -> NSImage? {
        if values.isEmpty {
            return HubMark.image(Palette.theme, side: 20, template: true)
        }
        let w = values.reduce(0) { $0 + $1.width }
        let image = NSImage(size: NSSize(width: w, height: height), flipped: true) { _ in
            var x: CGFloat = 0
            for col in values {
                mark(col, at: x)
                for row in 0...1 {
                    let single = col.top.isEmpty || col.bottom.isEmpty
                    let baseline: CGFloat = single ? 16 : (row == 0 ? 10.5 : 21.5)
                    let parts = runs(col, row)
                    for (i, run) in parts.enumerated() {
                        // Keep unusually large readings within the column without shrinking the type.
                        let start = i == 1 ? max(run.x, parts[0].x + parts[0].width + 1.5) : run.x
                        let y = baseline - ceil(run.font.ascender)
                        let attrs: [NSAttributedString.Key: Any] = [
                            .font: run.font, .foregroundColor: NSColor.black,
                        ]
                        if start + run.width <= col.width {
                            (run.text as NSString).draw(
                                at: NSPoint(x: x + start, y: y), withAttributes: attrs)
                        } else {
                            (run.text as NSString).draw(
                                in: NSRect(x: x + start, y: y, width: col.width - start - 2, height: 16),
                                withAttributes: attrs)
                        }
                    }
                }
                x += col.width
            }
            return true
        }
        // Materialize only once. AppKit creates separate status item replicas on each screen.
        let size = image.size
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(w) * 2, pixelsHigh: Int(height) * 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else {
            image.isTemplate = true
            return image
        }
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            image.isTemplate = true
            return image
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let bitmap = NSImage(size: size)
        bitmap.addRepresentation(rep)
        bitmap.isTemplate = true
        return bitmap
    }
}

@MainActor final class HubPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var dismissed: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { dismissed?() }
    init(size: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        title = "状态中心"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .popUpMenu
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary, .ignoresCycle]
    }
}
@MainActor final class MiniWindow: NSPanel {
    let upper: NSTextField
    let lower: NSTextField
    init(open: @escaping () -> Void, hide: @escaping () -> Void) {
        let card = Surface(NSRect(x: 0, y: 0, width: 166, height: 55), Palette.card, 17)
        upper = card.text(44, 6, 93, 22, "", 14, .semibold, .labelColor, .left, mono: true)
        lower = card.text(44, 26, 116, 20, "", 11, .medium, Palette.muted, .left, mono: true)
        super.init(
            contentRect: card.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        contentView = card
        appearance = AppearanceSettings.shared.mode.appearance
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let mark = NSImageView(frame: NSRect(x: 9, y: 13, width: 28, height: 28))
        mark.image = HubMark.image(Palette.theme, side: 28)
        card.addSubview(mark)
        card.button(7, 9, 32, 36, "", nil, Palette.accent, help: "打开状态中心", open)
        card.button(135, 3, 25, 23, "", "xmark", Palette.muted, help: "隐藏悬浮窗", hide)
        card.toolTip = "拖动移动，点左侧图标打开总览"
        setFrameAutosaveName("HubMiniFrame")
        if !setFrameUsingName("HubMiniFrame")
            || !NSScreen.screens.contains(where: { $0.visibleFrame.contains(frame) })
        {
            if let f = NSScreen.main?.visibleFrame {
                setFrameOrigin(NSPoint(x: f.maxX - 184, y: f.maxY - 95))
            }
        }
    }
    func update(_ s: Computer, _ a: Activity) {
        upper.show("AI  " + a.compact)
        lower.show(
            (s.cooling.cpuC.isFinite ? "\(Int(s.cooling.cpuC.rounded()))°" : s.thermalText) + "  ·  " + s.fan)
    }
}
