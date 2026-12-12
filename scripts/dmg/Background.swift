import AppKit

// Finder places the two actual icons at the positions defined in layout.json.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let width = 600
let height = 360
let ink = NSColor(srgbRed: 0.075, green: 0.14, blue: 0.23, alpha: 1)
let secondary = NSColor(srgbRed: 0.28, green: 0.35, blue: 0.45, alpha: 1)
let blue = NSColor(srgbRed: 0.04, green: 0.43, blue: 0.88, alpha: 1)

for scale in [1, 2] {
    let context = CGContext(
        data: nil, width: width * scale, height: height * scale, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

    let canvas = NSRect(x: 0, y: 0, width: width, height: height)
    let gradient = NSGradient(colors: [
        NSColor(srgbRed: 0.91, green: 0.95, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.966, green: 0.98, blue: 1, alpha: 1),
        .white,
    ])!
    gradient.draw(in: canvas, angle: 90)

    func text(_ title: String, top: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        let style: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
        ]
        let extent = (title as NSString).size(withAttributes: style)
        precondition(extent.width < canvas.width - 40)
        (title as NSString).draw(
            at: NSPoint(
                x: (canvas.midX - extent.width / 2).rounded(), y: canvas.height - top - extent.height),
            withAttributes: style)
    }

    text("安装状态中心", top: 27, size: 23, weight: .semibold, color: ink)
    text("将左侧的应用拖到右侧的「应用程序」文件夹", top: 67, size: 14, weight: .regular, color: secondary)

    // The pulse matches the app icon and points toward the Applications shortcut.
    let path = NSBezierPath()
    path.lineWidth = 3.5
    path.lineJoinStyle = .round
    path.lineCapStyle = .round
    path.move(to: NSPoint(x: 237, y: 188))
    for (x, y) in [(267, 188), (277, 207), (289, 168), (300, 199), (308, 188), (363, 188)] {
        path.line(to: NSPoint(x: x, y: y))
    }
    path.move(to: NSPoint(x: 352, y: 199))
    path.line(to: NSPoint(x: 363, y: 188))
    path.line(to: NSPoint(x: 352, y: 177))
    blue.setStroke()
    path.stroke()

    secondary.withAlphaComponent(0.16).setFill()
    NSRect(x: 54, y: 82, width: 492, height: 1).fill()
    text("打开后，点屏幕顶部的菜单栏数字查看状态", top: 298, size: 13, weight: .medium, color: secondary)
    NSGraphicsContext.restoreGraphicsState()

    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    bitmap.size = canvas.size
    let name = scale == 1 ? "install.png" : "install@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}
