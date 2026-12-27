import AgentSpeedCore
import AppKit

// Render only synthetic data, never live processes, transcripts or CLI output.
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
        dashboard.openDetails = nil  // Drive legacy routes in place separately from the standalone window.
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
        precondition(!Pref.watch.defaultValue && !Pref.autoAgy.defaultValue)

        let sample = min(
            Date(), Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600 + 41 * 60))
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
        hw.trend = (0...60).map { i in
            let cpu = 23 + Int(sin(Double(i) * 0.43) * 12) + ((i * 3571) % 13) + (i % 21 == 6 ? 23 : 0)
            return (sample.addingTimeInterval(Double(i - 60)), i == 60 ? 23 : cpu, 49 + i / 20)
        }
        dashboard.sys = hw
        let now = Date()
        for i in 0...60 {
            let codex = 46 + (i % 15) + 6 * (i % 4)
            let gemini = 32 + Int(sin(Double(i) * 0.6) * 9)
            activity.rateHistory.record(
                at: now.addingTimeInterval(Double(i - 60)),
                rates: [
                    .codex: i == 60 ? 46 : Double(codex), .antigravity: i == 60 ? 32 : Double(gemini),
                ])
        }
        activity.snapshotDate = now
        do {
            let saved = (activity.totalRate, activity.sources, activity.headline)
            defer {
                (activity.totalRate, activity.sources, activity.headline) = saved
                dashboard.home()
            }
            activity.totalRate = 0
            for i in 0...1 {
                let value = i == 0 ? 40.0 : 138.5
                activity.sources[i].reference = value
                activity.sources[i].rate = Format.speed(value)
                activity.sources[i].model = i == 0 ? "GPT-6.3 Astra" : "gemini-4-neon"
                activity.sources[i].note = "等待 · 近期参考"
            }
            activity.headline = Array(activity.sources.prefix(2))
            dashboard.home()
            capture("pending-reference")
            dashboard.render(.agents)
            capture("pending-graph")
            for level in [138.5, 999.0, 1001.0, 12345.0] {
                activity.sources[1].reference = level
                let col = MenuGraphic.columns(hw, activity).first { $0.role == .ai }!
                precondition(col.top.contains("参考"))
                for part in MenuGraphic.runs(col, 0) {
                    precondition(part.x >= 19 && part.x + part.width <= col.width)
                }
            }
            print("PASS pending rates and status text fit menu bar")
        }
        verifyStateFixes()
        verifySourceSelections { name, v in
            v.layoutSubtreeIfNeeded()
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
            try! self.previewPNG(rep).write(to: dir.appendingPathComponent(name + ".png"))
        }
        verifySixSources(capture)
        verifyThemes { name, bitmap in
            try! self.previewPNG(bitmap).write(to: dir.appendingPathComponent(name + ".png"))
        }
        panel.appearance = NSAppearance(named: .aqua)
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
            precondition(
                view.visibleRect.minY == 0 && view.visibleRect.height == min(785, view.bounds.height))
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
        print("UI passed: synthetic data, AI off/on, 7 pages, dark mode, RAM, menu and fan placement.")
        verifyReleasedWindows()
    }

    /// AppKit can retain newly laid-out views until the current event has finished.
    /// Test after returning to the real run loop, never inside the render call.
    private func verifyReleasedWindows() {
        let probes = Page.allCases.map { route -> ReleasedWindow in
            let page = Dashboard(Activity())
            let window = DetailWindow(page: page, screen: NSScreen.main)
            let probe = ReleasedWindow()
            probe.window = window
            probe.page = page
            probe.data = page.activity
            window.open(route)
            window.close()
            return probe
        }
        let end = ProcessInfo.processInfo.systemUptime + 2
        @MainActor func checkRelease() {
            if probes.allSatisfy({ $0.isReleased }) {
                print("PASS all seven closed detail windows, controllers and data stores released")
                NSApp.terminate(nil)
                return
            }
            precondition(
                ProcessInfo.processInfo.systemUptime < end, "Closed detail controllers still retained")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { checkRelease() }
        }
        DispatchQueue.main.async { checkRelease() }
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
        precondition(
            has("4.51 亿") && has("88.88 万") && has("1,234") && has("4.5 亿 Token") && has("675 万 Token"))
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

@MainActor extension HubApp {
    private func verifySourceSelections(_ capture: (String, NSView) -> Void) {
        let original = SourceSelection.all
        let picker = SourcePicker(original, quota: .codexSession)
        let switches = picker.subviews.compactMap { $0 as? SegmentSwitch }
        precondition(switches.count == 6)
        var applicable = true
        picker.changed = { applicable = $0 }
        for control in switches {
            control.state = .off
            control.changed(false)
        }
        precondition(!applicable && picker.selection.groups.isEmpty && original.groups.count == 6)
        for i in [0, 1, 4] {
            switches[i].state = .on
            switches[i].changed(true)
        }
        precondition(picker.selection == SourceSelection([.codex, .antigravity, .claudeCode]) && applicable)
        let card = Surface(
            NSRect(x: 0, y: 0, width: 374, height: picker.frame.height + 18), Palette.paper, 18)
        card.appearance = NSAppearance(named: .aqua)
        card.addSubview(picker)
        picker.setFrameOrigin(NSPoint(x: 18, y: 9))
        capture("source-picker", card)

        let a = Activity()
        a.previewEnabled = true
        a.quotaChoice = .codexSession
        let d = Dashboard(a)
        d.sys = dashboard.sys
        let n = SourceKind.hubList.count
        for mask in 1..<(1 << n) {
            autoreleasepool {
                let sources = SourceKind.hubList.enumerated().compactMap { index, kind in
                    mask & (1 << index) != 0 ? kind : nil
                }
                let selected = SourceSelection(Set(sources))
                let count = sources.count
                a.setSources(selected)
                d.weekReader.reset()
                precondition(!a.monitor.isRunning && a.config.enabledSources == selected.monitored)
                precondition(a.selection == selected && a.sources.map(\.kind) == sources)
                precondition(
                    a.quotaChoice == .codexSession && a.menuQuotaText.isEmpty == !sources.contains(.codex))
                precondition(selected.allows(.claudeDesktop) == sources.contains(.claudeCode))
                a.started = true
                a.sources = sources.map { SourceLine(kind: $0, note: "空闲") }
                d.home()
                let mainCount = selected.primary.count
                let fixed = min(2 - mainCount, selected.secondary.count)
                precondition(
                    d.view.frame.height == Page.instrumentHeight + Page.aiHeight(fixed, primary: mainCount)
                        + Page.actions)
                a.totalRate = Double(count * 12)
                a.sources = sources.map { SourceLine(kind: $0, active: true, rate: "12", note: "生成中") }
                a.rateHistory.record(
                    at: Date(), rates: Dictionary(uniqueKeysWithValues: sources.map { ($0, 12.0) }))
                a.headline = Array(a.sources.prefix(2))
                d.refresh()
                precondition(d.view.frame.height <= 685)
                for page in [Page.accounts, .agents, .usage, .week, .prefs] {
                    d.navigate(to: page)
                    let view = d.view
                    let children = view.subviews + view.subviews.flatMap(\.subviews)
                    precondition(view.frame.height == page.height(for: count))
                    precondition(view.subviews.allSatisfy { $0.frame.maxY <= view.bounds.height + 1 })
                    if page == .accounts {
                        let pins = children.filter {
                            $0.identifier?.rawValue.hasPrefix("account.pin.") == true
                        }
                        precondition(pins.count == count)
                    }
                    if page == .agents { precondition(children.filter { $0 is TrendLine }.count == count) }
                    if page == .week {
                        let choice = children.compactMap { $0 as? NSPopUpButton }.first!
                        precondition(choice.numberOfItems == count + 1)
                    }
                    if page == .prefs {
                        let options = children.compactMap { $0 as? NSPopUpButton }.first!
                        let ag = children.compactMap { $0 as? SegmentSwitch }.first {
                            $0.identifier?.rawValue == "pref.autoAgy"
                        }!
                        let codex = children.compactMap { $0 as? SegmentSwitch }.first {
                            $0.identifier?.rawValue == "pref.autoCodex"
                        }!
                        precondition(!Pref.autoCodex.defaultValue && codex.isEnabled == selected.allows(.codex))
                        precondition(ag.isEnabled == selected.allows(.antigravity))
                        for (i, pick) in BarQuota.allCases.enumerated() {
                            precondition(options.item(at: i)?.isEnabled == selected.allowsQuota(pick))
                        }
                    }
                    if mask == 4 && (page == .usage || page == .agents || page == .accounts) {
                        capture("single-" + String(describing: page), view)
                    }
                }
            }
        }
        a.setSources(SourceSelection([.gemini]))
        a.requestReading(.deepseek, confirmed: true, key: "")
        a.requestReading(.claudeCode)
        a.requestReading(.grokBuild)
        precondition(!a.checking(.deepseek) && a.extraErrors[.deepseek] == nil)
        precondition(!a.checking(.claudeCode) && !a.checking(.grokBuild))
        precondition(!a.canRefresh(.antigravity, at: Date()) && !a.canRefresh(.codex, at: Date()))
        print(
            "PASS all 63 nonempty selections: monitor, pins, home, agents, quota cards, usage, week, settings"
        )
    }
}

@MainActor private final class ReleasedWindow {
    weak var window: DetailWindow?
    weak var page: Dashboard?
    weak var data: Activity?
    var isReleased: Bool { window == nil && page == nil && data == nil }
}
