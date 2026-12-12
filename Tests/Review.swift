import AgentSpeedCore
import AppKit

// Render only synthetic data, never live processes, transcripts, services or CLI output.
@MainActor extension HubApp {
    /// Render to a standard space and export only pixels, palette and standard color chunks.
    /// Never embed the screen's ICC profile, EXIF, text or local creation timestamps.
    private func previewPNG(_ bitmap: NSBitmapImageRep) -> Data {
        let source = bitmap.cgImage!
        let context = CGContext(
            data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
        let data = rep.representation(using: .png, properties: [:])!
        let permitted: Set<String> = ["IHDR", "IDAT", "IEND", "PLTE", "tRNS", "sRGB", "gAMA", "cHRM"]
        var result = Data(data.prefix(8))
        var offset = 8
        while offset + 12 <= data.count {
            let length = data[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) }
            let end = offset + 12 + length
            precondition(end <= data.count)
            let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            if permitted.contains(type) { result.append(data[offset..<end]) }
            offset = end
        }
        precondition(offset == data.count && NSBitmapImageRep(data: result) != nil)
        return result
    }

    func startReview() {
        let dir = URL(fileURLWithPath: CommandLine.arguments.last!, isDirectory: true)
        let view = dashboard.view
        panel.appearance = NSAppearance(named: .aqua)

        @MainActor func capture(_ name: String) {
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try! previewPNG(rep).write(
                to: dir.appendingPathComponent(name + ".png"))
        }

        var hw = Computer()
        hw.busy = 23
        hw.cooling = FansAndThermals(cpuC: 48.2, probes: 6, fanCount: 1, rpm: 1240)
        hw.memory = SystemUsageMath.memory(used: 13_529_146_982, total: 25_769_803_776)
        hw.levels = MemoryDetails(compressed: 850 * 1024 * 1024, swapped: 0, swapOut: 0, pressure: 1)
        hw.down = 2_430_000
        hw.up = 358400
        hw.rankReady = true
        hw.ranks = [
            RankValue(name: "Browser", footprint: 2_415_919_104, percent: 4),
            RankValue(name: "Editor", footprint: 872_415_232, percent: 28),
            RankValue(name: "Preview", footprint: 375_390_208, percent: 1),
        ]
        dashboard.sys = hw
        dashboard.home()
        precondition(!activity.monitor.isRunning && !activity.enabled)
        precondition(MenuGraphic.columns(hw, activity).count == 3)
        capture("first-start")

        let sample = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600 + 41 * 60)
        let later = sample.addingTimeInterval(3 * 86400)
        activity.previewEnabled = true
        activity.started = true
        activity.totalRate = 78
        activity.sources[0] = SourceLine(
            kind: .codex, model: "GPT", active: true, rate: "46", note: "生成中",
            totals: TokenTotals(requests: 15, input: 42000, cachedInput: 12800, output: 6800))
        activity.sources[1] = SourceLine(
            kind: .antigravity, model: "Gemini", active: true, rate: "32", note: "生成中",
            totals: TokenTotals(requests: 9, input: 21000, cachedInput: 6500, output: 3450))
        activity.headline = Array(activity.sources.prefix(2))
        activity.sum = TokenTotals(requests: 24, input: 63000, cachedInput: 19300, output: 10250)
        activity.balance = Balance(
            stamp: sample,
            limits: [
                Limit(minutes: 10080, used: 24, reset: later),
                Limit(minutes: 300, used: 8, reset: sample.addingTimeInterval(86400 + 3600)),
            ], direct: false)
        activity.geminiBalance = Balance(
            stamp: sample,
            limits: [
                Limit(minutes: 10080, used: 38, reset: later.addingTimeInterval(86400)),
                Limit(minutes: 300, used: 15, reset: sample.addingTimeInterval(86400 + 7200)),
            ], direct: true)
        for page in Page.allCases {
            dashboard.render(page)
            capture(page == .home ? "overview" : String(describing: page))
        }
        dashboard.home()
        panel.appearance = NSAppearance(named: .darkAqua)
        dashboard.home()
        capture("overview-dark")
        precondition(!activity.monitor.isRunning && !activity.refreshing && !activity.agyBusy)
        let columns = MenuGraphic.columns(hw, activity)
        precondition(columns.count == 4 && columns.last?.bottom == "Codex 余76%")
        // Different directions and magnitudes catch a label-only or counter-only swap.
        precondition(columns.first?.top == "↑ 350K" && columns.first?.bottom == "↓ 2.3M")
        for page in [Page.home, Page.mac] {
            dashboard.render(page)
            let fields = view.subviews.flatMap { $0.subviews }.compactMap { $0 as? NSTextField }
            let upload = fields.first { $0.stringValue == "↑  350 KB/s" }!
            let download = fields.first { $0.stringValue == "↓  2.3 MB/s" }!
            precondition(upload.frame.maxX <= download.frame.minX)
        }
        print("Upload first: menu, overview and Mac detail passed.")
        let image = MenuGraphic.image(columns)!
        let menu = NSImage(size: image.size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        let rep = NSBitmapImageRep(data: menu.tiffRepresentation!)!
        try! previewPNG(rep).write(
            to: dir.appendingPathComponent("menu.png"))

        for (bytes, percent, amount) in [
            (UInt64(11_059_540_787), "64%", "10.3 GB"), (17_179_869_184, "100%", "16.0 GB"),
        ] {
            hw.memory = SystemUsageMath.memory(used: bytes, total: 16 * 1024 * 1024 * 1024)
            let cols = MenuGraphic.columns(hw, activity)
            precondition(cols.contains { $0.top == "内存" && $0.bottom == percent })
            precondition(!cols.contains { ($0.top + $0.bottom).localizedCaseInsensitiveContains("rpm") })
            for page in [Page.home, Page.mac] {
                dashboard.sys = hw
                dashboard.render(page)
                let fields = view.subviews.flatMap { $0.subviews }.compactMap { $0 as? NSTextField }
                let label = fields.first { $0.stringValue == percent + "  " + amount }!
                precondition(label.attributedStringValue.size().width <= label.frame.width - 2)
            }
        }
        print("UI passed: synthetic data, AI off/on, 6 pages, dark mode, RAM, menu and fan placement.")
        NSApp.terminate(nil)
    }
}
