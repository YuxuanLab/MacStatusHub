import AppKit

@main @MainActor enum IconBuilder {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments.last!)
        for side in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let n = side * scale
                let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                    bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                let ctx = NSGraphicsContext.current!.cgContext
                let size = CGFloat(n)
                ctx.translateBy(x: 0, y: size)
                ctx.scaleBy(x: 1, y: -1)
                let inset = size * 0.082
                HubMark.draw(
                    .harbor, in: NSRect(x: 0, y: 0, width: size, height: size).insetBy(dx: inset, dy: inset))
                NSGraphicsContext.restoreGraphicsState()
                let suffix = scale == 2 ? "@2x" : ""
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: root.appendingPathComponent("icon_\(side)x\(side)\(suffix).png"))
            }
        }
    }
}
