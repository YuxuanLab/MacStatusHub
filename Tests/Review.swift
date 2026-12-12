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
        let firstHeight = dashboard.preferredContentSize.height
        precondition(!Pref.watch.defaultValue && !Pref.autoAgy.defaultValue && LocalServices.selected.isEmpty)

        let sample = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600 + 41 * 60)
        let later = sample.addingTimeInterval(3 * 86400)
        activity.previewEnabled = true
        activity.started = true
        dashboard.home()
        precondition(dashboard.preferredContentSize.height > firstHeight)
        activity.previewEnabled = false
        dashboard.home()
        precondition(dashboard.preferredContentSize.height == firstHeight)
        activity.previewEnabled = true
        dashboard.home()
        activity.totalRate = 78
        activity.sources[0] = SourceLine(
            kind: .codex, model: "GPT", active: true, rate: "46", note: "生成中",
            totals: TokenTotals(requests: 15, input: 42000, cachedInput: 12800, output: 6800))
        activity.sources[1] = SourceLine(
            kind: .antigravity, model: "Gemini", active: true, rate: "32", note: "生成中",
            totals: TokenTotals(requests: 9, input: 21000, cachedInput: 6500, output: 3450))
        activity.sources[2] = SourceLine(kind: .deepseek, note: "暂无本机记录")
        activity.sources[3] = SourceLine(kind: .grokBuild, note: "暂无本机记录")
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
        dashboard.render(.usage)
        capture("usage")
        verifyUsage(capture)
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
            precondition(
                fields.contains { $0.stringValue == "上传" } && fields.contains { $0.stringValue == "下载" })
            let upload = fields.first { $0.stringValue == "350 KB/s" }!
            let download = fields.first { $0.stringValue == "2.3 MB/s" }!
            precondition(upload.frame.maxX <= download.frame.minX)
        }
        print("Upload first: menu, overview and Mac detail passed.")
        let image = MenuGraphic.image(columns)!
        precondition(image.isTemplate && image.size.height == 22)
        let retina = NSSize(width: image.size.width * 2, height: image.size.height * 2)
        print("Menu width", image.size.width)
        let menu = NSImage(size: retina, flipped: false) { rect in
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
        for page in Page.allCases {
            dashboard.render(page)
            let short = fitPanel(in: NSRect(x: 0, y: 0, width: 1024, height: 540))
            panel.setContentSize(short)
            view.layoutSubtreeIfNeeded()
            precondition(short.height <= 530 && view.bounds.height == dashboard.preferredContentSize.height)
            precondition(view.enclosingScrollView?.hasVerticalScroller == (short.height < view.bounds.height))
            _ = view.scrollToVisible(NSRect(x: 0, y: view.bounds.maxY - 10, width: 20, height: 10))
            precondition(view.visibleRect.maxY >= view.bounds.maxY - 1)
            panel.setContentSize(fitPanel(in: NSRect(x: 0, y: 0, width: 1440, height: 795)))
            precondition(view.visibleRect.minY == 0 && view.visibleRect.height == view.bounds.height)
            capture("dark-" + String(describing: page))
        }
        let original = activity.sources
        for n in 0...2 {
            if n > 0 { activity.sources[n + 1].active = true }
            dashboard.home()
            precondition(
                dashboard.preferredContentSize.height == Page.home.height + CGFloat(n) * Page.compactSource)
            precondition(view.subviews.flatMap { $0.subviews }.filter { $0 is Meter }.count == 2)
        }
        activity.sources = original
        dashboard.home()
        let first = view.subviews.first!
        dashboard.home()
        precondition(first === view.subviews.first)
        precondition(!activity.monitor.isRunning && !activity.refreshing && !activity.agyBusy)
        print("UI passed: synthetic data, AI off/on, 6 pages, dark mode, RAM, menu and fan placement.")
        NSApp.terminate(nil)
    }

    private func verifyUsage(_ capture: (String) -> Void) {
        let box = dashboard.view
        let page = box.subviews.compactMap { $0 as? DailyUsageView }.first!
        let controls = page.subviews.flatMap { $0.subviews }
        let full = controls.compactMap { $0 as? SegmentSwitch }.first!
        let fields = controls.compactMap { $0 as? NSTextField }
        @MainActor func has(_ s: String) -> Bool { fields.contains { $0.stringValue == s } }
        @MainActor func setMode(_ on: Bool) {
            full.state = on ? .on : .off
            full.changed(on)
            precondition(page.exact == on)
        }
        precondition(has("7.33 万") && has("输入 6.3 万   ＋   输出 1.03 万"))
        setMode(true)
        capture("usage-exact")
        precondition(has(Format.count(activity.sum.total)))
        precondition(has(Format.count(activity.sum.input) + " Token"))
        precondition(has(Format.count(activity.sum.input - activity.sum.cachedInput) + " Token"))
        setMode(false)
        let old = (activity.sum, activity.sources, activity.started, activity.issue)
        activity.started = true
        activity.issue = nil
        activity.sources = SourceKind.hubList.map { SourceLine(kind: $0, note: "暂无本机记录") }
        let demo = TokenTotals(requests: 1234, input: 450_000_000, cachedInput: 443_250_000, output: 888810)
        activity.sources[0] = SourceLine(kind: .codex, note: "已完成", totals: demo)
        activity.sum = demo
        dashboard.refresh()
        precondition(has("4.51 亿") && has("88.88 万") && has("1,234") && has("4.5 亿 Token") && has("675 万 Token"))
        precondition(has("98.50%") && has("1.50%") && has("暂无记录"))
        setMode(true)
        precondition(
            has("888,810") && has("450,000,000 Token") && has("443,250,000 Token") && has("6,750,000 Token"))
        precondition(activity.sum == demo && activity.sources[0].totals == demo)
        capture("usage-test-exact")
        activity.sum = .zero
        activity.sources[0] = SourceLine(kind: .codex)
        dashboard.refresh()
        precondition(has("今天还没有读到模型用量记录。") && !has("0%") && !has("100%"))
        activity.started = false
        dashboard.refresh()
        precondition(has("读取中") && !has("0 Token"))
        activity.started = true
        activity.issue = "今日记录不完整"
        activity.sum = TokenTotals(requests: 1, input: 10, cachedInput: 11, output: 5)
        dashboard.refresh()
        precondition(has("缓存数据异常，暂时无法拆分输入。") && has("今日记录不完整，这里只统计已读到的部分。"))
        page.refresh(UsageSnapshot(Activity()))
        precondition(has("已暂停") && !has("0 Token"))
        precondition(InputBreakdown(input: 0, cached: 0)?.fraction == nil)
        precondition(InputBreakdown(input: 50, cached: 50)?.rest == 0)
        precondition(InputBreakdown(input: 100, cached: 35)?.rest == 65)
        precondition(InputBreakdown(input: 20, cached: 25) == nil)
        precondition(
            UsageNumber.tokens(9999, exact: false) == "9,999"
                && UsageNumber.tokens(10000, exact: false) == "1 万")
        precondition(
            UsageNumber.tokens(99_999_999, exact: false) == "1 亿"
                && UsageNumber.tokens(100_000_000, exact: true) == "100,000,000")
        precondition(UsageNumber.tokens(10_249, exact: false) == "1.02 万")
        precondition(UsageNumber.tokens(10_250, exact: false) == "1.03 万")
        precondition(UsageNumber.tokens(99_999_949, exact: false) == "9999.99 万")
        precondition(UsageNumber.tokens(99_999_950, exact: false) == "1 亿")
        precondition(UsageNumber.tokens(100_500_000, exact: false) == "1.01 亿")
        precondition(UsageNumber.tokens(110_000_000, exact: false) == "1.1 亿")
        precondition(UsageNumber.percent(0) == "0%" && UsageNumber.percent(1) == "100%")
        (activity.sum, activity.sources, activity.started, activity.issue) = old

        print("Usage totals, cache, exact toggle, zero, partial, invalid, loading and paused states passed.")
    }
}
