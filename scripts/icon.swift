import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.last!)
for side in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = side * scale
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
        let body = NSBezierPath(
            roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 198, yRadius: 198)
        let gradient = NSGradient(
            starting: NSColor(srgbRed: 0.04, green: 0.66, blue: 1, alpha: 1),
            ending: NSColor(srgbRed: 0.06, green: 0.28, blue: 0.84, alpha: 1))!
        gradient.draw(in: body, angle: -68)
        NSColor.white.withAlphaComponent(0.3).setStroke()
        body.lineWidth = 6
        body.stroke()
        let pulse = NSBezierPath()
        pulse.lineJoinStyle = .round
        pulse.lineCapStyle = .round
        pulse.lineWidth = side < 32 ? 66 : 54
        pulse.move(to: NSPoint(x: 225, y: 485))
        for (x, y) in [(346, 485), (438, 730), (559, 295), (650, 538), (706, 485), (795, 485)] {
            pulse.line(to: NSPoint(x: x, y: y))
        }
        NSColor.white.setStroke()
        pulse.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using: .png, properties: [:])!.write(
            to: root.appendingPathComponent("icon_\(side)x\(side)\(suffix).png"))
    }
}
