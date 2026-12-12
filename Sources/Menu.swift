import AgentSpeedCore
import AppKit

struct Column: Equatable {
    var top: String
    var bottom: String
    var width: CGFloat
    init(_ top: String, _ bottom: String, _ width: CGFloat) {
        self.top = top
        self.bottom = bottom
        self.width = width
    }
}

@MainActor enum MenuGraphic {
    static func columns(_ m: Computer, _ activity: Activity) -> [Column] {
        if Pref.compact.value { return [] }
        var a = [Column]()
        if Pref.network.value {
            a.append(Column("↓ " + Format.rate(m.down, mini: true), "↑ " + Format.rate(m.up, mini: true), 48))
        }
        if Pref.processor.value {
            a.append(
                Column(
                    "CPU " + (m.busy.map { "\($0)%" } ?? "—"),
                    m.cooling.cpuC.isFinite ? "\(Int(m.cooling.cpuC.rounded()))°C" : m.thermalText, 51))
        }
        if Pref.ram.value { a.append(Column("内存", m.ramPercent, 37)) }
        if activity.enabled {
            let quota = activity.menuQuotaText
            let top = Pref.aiBar.value ? "AI " + activity.compact : ""
            if !top.isEmpty || !quota.isEmpty {
                a.append(Column(top, quota, 77))
            }
        }
        return a
    }
    static func image(_ values: [Column]) -> NSImage? {
        if values.isEmpty {
            return NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "状态中心")
        }
        let w = values.reduce(0) { $0 + $1.width }
        let image = NSImage(size: NSSize(width: w, height: 22), flipped: true) { rect in
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            para.lineBreakMode = .byClipping
            var x: CGFloat = 0
            for col in values {
                if x > 0 {
                    NSColor.black.withAlphaComponent(0.2).setFill()
                    NSRect(x: x, y: 4, width: 0.5, height: 14).fill()
                }
                for (r, text) in [col.top, col.bottom].enumerated() {
                    var s: CGFloat = 9.8
                    var font = NSFont.monospacedDigitSystemFont(
                        ofSize: s, weight: r == 0 ? .semibold : .medium)
                    while (text as NSString).size(withAttributes: [.font: font]).width > col.width - 3
                        && s > 8.0
                    {
                        s -= 0.25
                        font = NSFont.monospacedDigitSystemFont(ofSize: s, weight: .medium)
                    }
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font, .foregroundColor: NSColor.black, .paragraphStyle: para,
                    ]
                    let h = (text as NSString).size(withAttributes: attrs).height
                    let y =
                        (col.top.isEmpty || col.bottom.isEmpty)
                        ? (22 - h) / 2 : CGFloat(r) * 10.5 + (11.5 - h) / 2
                    (text as NSString).draw(
                        in: NSRect(x: x, y: y, width: col.width, height: h + 1), withAttributes: attrs)
                }
                x += col.width
            }
            return true
        }
        // Materialize only once. AppKit creates separate status item replicas on each screen.
        let size = image.size
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(w) * 2, pixelsHigh: 44, bitsPerSample: 8,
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
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        card.addSubview(
            IconTile(
                NSRect(x: 9, y: 13, width: 28, height: 28), symbol: "waveform.path.ecg", color: Palette.accent
            ))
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
