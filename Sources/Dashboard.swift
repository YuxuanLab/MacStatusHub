import AgentSpeedCore
import AppKit
import Darwin

enum Page: String, CaseIterable {
    case home = "状态中心"
    case mac = "这台 Mac"
    case agents = "AI 任务"
    case usage = "今日用量"
    case prefs = "显示偏好"
    case week = "近七天用量"
    case accounts = "账号额度"
    static let width: CGFloat = 456
    static let header: CGFloat = 60
    static let gap: CGFloat = 12
    static let instrumentHeight: CGFloat = 216
    static let belowSystem = instrumentHeight + gap
    static let aiHeader: CGFloat = 44
    static let providerHeight: CGFloat = 127
    static let compactSource: CGFloat = 58
    static let actions: CGFloat = 55
    static func listTop(_ count: Int) -> CGFloat { 354 + CGFloat(max(0, count - 1) / 3) * 22 }
    static func listHeight(_ count: Int) -> CGFloat { aiHeader + CGFloat(count) * compactSource }
    static func aiHeight(_ extra: Int, primary: Int = 2) -> CGFloat {
        aiHeader + providerHeight * CGFloat(primary) + compactSource * CGFloat(extra)
    }
    func height(for count: Int) -> CGFloat {
        switch self {
        case .agents: return Page.listTop(count) + Page.listHeight(count) + 44
        case .usage: return 624 + CGFloat(count - 4) * 46
        case .accounts: return 98 + CGFloat(count) * 110
        case .home: return Page.instrumentHeight + Page.aiHeight(0) + Page.actions
        case .mac: return Page.belowSystem + 153 + Page.gap + 177 + Page.gap + 108 + 56
        case .week: return 754
        case .prefs: return 816
        }
    }
    var height: CGFloat { height(for: SourceKind.hubList.count) }
}

@MainActor final class Dashboard: NSViewController {
    let activity: Activity
    var weekReader = WeekReader()
    var releases = ReleaseReader()
    var sys = Computer()
    var sidebarSelection: Page { route == .week ? .usage : route }
    var openDetails: ((Page) -> Void)?
    var returnToHub: (() -> Void)?
    var route: Page = .home
    var resized: ((Page) -> Void)?
    var change: ((Pref, Bool) -> Void)?
    var changeSources: ((SourceSelection) -> Void)?
    var closePanel: (() -> Void)?
    var quotaSelection: ((BarQuota, Bool) -> Void)?
    private var bindings = [() -> Void]()
    private var trail = [Page]()
    private var sortCPU = false
    private var weekSource: SourceKind?
    private var weekMetric = WeekSummary.Metric.total
    private var weekExact = false
    private var weekDay: Date?
    private let width = Page.width
    private let gutter: CGFloat = 14
    private let pad: CGFloat = 16
    private var cardWidth: CGFloat { width - 2 * gutter }
    private var right: CGFloat { cardWidth - pad }
    private var homeShowsAI = false
    private var renderedSelection = SourceSelection.all
    private var extraSources = [SourceKind]()
    private var liveExtras: [SourceKind] {
        let selected = activity.selection
        let anchors = selected.primary.count
        let fixed = selected.secondary.prefix(max(0, 2 - anchors))
        let active = activity.sources.lazy.filter(\.active).map(\.kind)
        let extras = selected.secondary.filter { fixed.contains($0) || active.contains($0) }
        return Array(extras.prefix(4 - anchors))
    }
    private var overviewHeight: CGFloat {
        Page.aiHeight(extraSources.count, primary: activity.selection.primary.count)
    }
    init(_ activity: Activity) {
        self.activity = activity
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        view = Surface(NSRect(x: 0, y: 0, width: width, height: route.height), Palette.bg, 0)
    }
    func go(_ p: Page) {
        if let openDetails, p != .home {
            openDetails(p)
            return
        }
        if p != route { trail.append(route) }
        render(p)
    }
    func navigate(to page: Page) {
        trail.removeAll()
        render(page)
    }
    func home() {
        trail.removeAll()
        // The dashboard is already retained while the panel is hidden.
        // Reuse those controls on the common close/reopen path.
        if route == .home && !bindings.isEmpty { refresh() } else { render(.home) }
    }
    func back() {
        if let previous = trail.popLast() {
            render(previous)
        } else if let returnToHub {
            returnToHub()
        } else {
            render(.home)
        }
    }
    func render(_ p: Page) {
        route = p
        let content = view
        bindings.removeAll(keepingCapacity: true)
        for child in content.subviews { child.removeFromSuperview() }
        renderedSelection = activity.selection
        extraSources = p == .home ? liveExtras : renderedSelection.secondary
        if let source = weekSource, !renderedSelection.allows(source) { weekSource = nil }
        if p == .home { homeShowsAI = activity.enabled }
        let height =
            p == .home
            ? Page.instrumentHeight + (homeShowsAI ? overviewHeight : 162) + Page.actions
            : p.height(for: renderedSelection.groups.count)
        let size = NSSize(width: width, height: height)
        (view as? Surface)?.fill = (p == .home || p == .usage || p == .week) ? Palette.paper : Palette.bg
        view.needsDisplay = true
        content.setFrameSize(size)
        preferredContentSize = size
        if p != .home && p != .mac && p != .usage && p != .week { heading() }
        switch p {
        case .home:
            instruments()
            if homeShowsAI { agentList(y: Page.instrumentHeight, all: false) } else { aiSetup() }
            footer(y: height - Page.actions)
        case .mac:
            instruments()
            macDetails()
        case .agents: agentsPage()
        case .accounts: accountsPage()
        case .usage: usagePage()
        case .week: weekPage()
        case .prefs: settings()
        }
        refresh()
        resized?(p)
    }
    func refresh() {
        if renderedSelection != activity.selection {
            render(route)
            return
        }
        if route == .week {
            if let day = weekDay, day != Calendar.current.startOfDay(for: Date()) {
                weekReader.reset()
                render(.week)
                return
            }
            // Sleep cancels the worker but can leave a detail window on this page.
            if activity.enabled && !weekReader.reading
                && (weekReader.due || (weekReader.summary == nil && !weekReader.failed))
            {
                weekReader.load(selection: activity.selection) { [weak self] in self?.refresh() }
            }
        }
        if route == .home && (homeShowsAI != activity.enabled || extraSources != liveExtras) {
            render(.home)
            return
        }
        for update in bindings { update() }
    }
    func bind(_ run: @escaping (Dashboard) -> Void) {
        bindings.append { [weak self] in if let self { run(self) } }
    }
    private func card(_ y: CGFloat, _ h: CGFloat) -> Surface {
        let s = Surface(NSRect(x: gutter, y: y, width: cardWidth, height: h), Palette.card, 17)
        view.addSubview(s)
        return s
    }
    private func heading() {
        view.button(14, 11, 38, 38, "", "chevron.left", Palette.muted, help: "返回") { [weak self] in
            self?.back()
        }
        view.text(62, 10, 168, 40, route.rawValue, 19, .semibold)
        let hint = view.text(232, 10, 160, 40, "", 14, .medium, Palette.muted, .right)
        if route == .prefs {
            let version =
                Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.19"
            bind { d in hint.show(d.releases.newer ? "公开版有更新" : BuildProfile.name + " " + version) }
            view.button(402, 11, 38, 38, "", "checkmark.circle.fill", Palette.accent, help: "完成") {
                [weak self] in self?.back()
            }
        } else {
            var displayedMinute: Int?
            bind { _ in
                let now = Date()
                let minute = Int(now.timeIntervalSince1970 / 60)
                if displayedMinute != minute {
                    displayedMinute = minute
                    hint.show(Format.time(now))
                }
            }
            view.button(402, 11, 38, 38, "", "slider.horizontal.3", Palette.muted, help: "显示偏好") {
                [weak self] in self?.go(.prefs)
            }
        }
    }
    private func aiSetup() {
        let box = Surface(NSRect(x: 0, y: Page.instrumentHeight, width: width, height: 162), Palette.paper)
        view.addSubview(box)
        box.symbolView("lock.shield", at: NSPoint(x: 33, y: 31), size: 19, color: Palette.accent)
        box.text(54, 15, 350, 32, "AI 用量监控未开启", 16, .semibold, Palette.ink)
        box.text(22, 52, 412, 24, "开启后会在本机读取 AI 会话文件，计算速度和用量。", 14, .regular, Palette.muted)
        box.text(22, 77, 412, 24, "刷新额度会调用已安装的客户端，可能联网。", 14, .regular, Palette.muted)
        box.button(22, 111, 412, 37, " 设置 AI 监控", "slider.horizontal.3") { [weak self] in self?.go(.prefs) }
    }
    private func footer(y: CGFloat) {
        view.rule(y, 20)
        if homeShowsAI {
            view.button(12, y + 9, 106, 36, " 今日用量", "chart.bar", Palette.muted) { [weak self] in
                self?.go(.usage)
            }
        }
        view.text(255, y + 9, 123, 36, "迷你悬浮窗", 14, .medium, Palette.muted, .right)
        let sw = view.toggle(394, y + 15, "迷你悬浮窗", Pref.floating.value) { [weak self] v in
            self?.change?(.floating, v)
        }
        bind { _ in
            let st: NSControl.StateValue = Pref.floating.value ? .on : .off
            if sw.state != st { sw.state = st }
        }
    }

    var hasNewRelease: Bool { releases.newer }

    func agentList(y: CGFloat, all: Bool) {
        let box = Surface(
            NSRect(
                x: 0, y: y, width: width,
                height: all ? Page.listHeight(activity.selection.groups.count) : overviewHeight),
            Palette.paper)
        view.addSubview(box)
        box.text(22, 6, 108, 36, all ? "按来源查看" : "AI 任务", 17, .semibold, Palette.ink)
        let hint = box.text(132, 6, 184, 36, "", 13, .regular, Palette.muted)
        box.button(width - 108, 7, 101, 34, all ? "今日用量  ›" : "全部来源  ›", nil, Palette.accent) { [weak self] in
            self?.go(all ? .usage : .agents)
        }
        bind { d in
            let a = d.activity
            let count = a.sources.filter { $0.active }.count
            hint.show(a.issue ?? (a.enabled ? (count > 1 ? "\(count) 个来源活跃" : "") : "已暂停"))
        }
        var top = Page.aiHeader
        for kind in activity.selection.primary + extraSources {
            if top > Page.aiHeader { box.rule(top, 22) }
            let quota = !all && (kind == .codex || kind == .antigravity)
            sourceHeader(kind, in: box, top: top, all: all)
            if quota { balanceLine(kind, in: box, top: top) }
            top += quota ? Page.providerHeight : Page.compactSource
        }
    }

    func sourceHeader(_ kind: SourceKind, in box: Surface, top: CGFloat, all: Bool) {
        let gemini = kind == .antigravity
        box.addSubview(SourceMark(kind, x: 22, y: top + 11))
        let title = gemini ? "Antigravity · Gemini" : kind.usageTitle
        box.text(72, top + 7, 194, 24, title, 16, .semibold, Palette.ink).toolTip = kind.usageHelp
        let detail = box.text(72, top + 30, 218, 23, "", 13.5, .regular, Palette.muted)
        let speed = box.text(
            294, top + 5, width - 316, 47, "", 18, .semibold, Palette.ink, .right, mono: true)
        let dot = Surface(NSRect(x: 51, y: top + 40, width: 12, height: 12), Palette.paper, 6)
        let led = Surface(NSRect(x: 2, y: 2, width: 8, height: 8), Palette.good, 4)
        dot.addSubview(led)
        box.addSubview(dot)
        var previous: SourceLine?
        bind { d in
            let a = d.activity
            let live = all ? nil : a.headline.first(where: { $0.kind == kind })
            let item =
                live ?? a.sources.first(where: { $0.kind == kind }) ?? SourceLine(kind: kind, note: "读取中")
            guard item != previous else { return }
            previous = item
            dot.isHidden = !item.active
            let light = item.rate == nil || item.reference != nil ? Palette.amber : Palette.good
            speed.toolTip =
                item.reference != nil
                ? "近期参考速度，未计入实时速度或曲线。"
                : (item.rate == nil ? nil : "最近 3 秒的输出均速，≈ 表示估算。")
            if light != led.fill {
                led.fill = light
                led.needsDisplay = true
            }
            let duplicate =
                item.model?.lowercased() == kind.title.lowercased()
                || (gemini && item.model?.lowercased() == "gemini")
            let status = duplicate ? item.note : item.details
            if detail.toolTip != status {
                detail.toolTip = status
                // The current task state must remain visible even with very long model names.
                let font = detail.font!
                let available = detail.frame.width - 4
                if (status as NSString).size(withAttributes: [.font: font]).width <= available {
                    detail.show(status)
                } else if let raw = item.model {
                    var model = String(raw.prefix(48))
                    let tail = "… · " + item.note
                    while !model.isEmpty
                        && ((model + tail) as NSString).size(withAttributes: [.font: font]).width > available
                    {
                        model.removeLast()
                    }
                    detail.show(model.isEmpty ? item.note : model + tail)
                } else {
                    detail.show(item.note)
                }
            }
            if let rate = item.rate {
                if speed.stringValue != rate + " tok/s"
                    || speed.textColor != (item.reference == nil ? Palette.ink : Palette.muted)
                {
                    speed.textColor = item.reference == nil ? Palette.ink : Palette.muted
                    let text = NSMutableAttributedString(
                        string: rate,
                        attributes: [
                            .font: NSFont.monospacedDigitSystemFont(ofSize: 18, weight: .semibold),
                            .foregroundColor: item.reference == nil ? Palette.ink : Palette.muted,
                        ])
                    text.append(
                        NSAttributedString(
                            string: " tok/s",
                            attributes: [
                                .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                                .foregroundColor: Palette.muted,
                            ]))
                    let alignment = NSMutableParagraphStyle()
                    alignment.alignment = .right
                    text.addAttribute(
                        .paragraphStyle, value: alignment, range: NSRange(location: 0, length: text.length))
                    speed.attributedStringValue = text
                }
            } else {
                let output =
                    item.active
                    ? (item.note.hasSuffix("工具执行中") ? "工具中" : "等待")
                    : (item.totals.requests > 0 ? "今日 \(Format.count(item.totals.requests)) 次" : "—")
                if speed.stringValue != output {
                    speed.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
                    speed.alignment = .right
                    speed.textColor = item.active ? Palette.amber : Palette.muted
                    speed.show(output)
                }
            }
        }
    }
    func balanceLine(_ kind: SourceKind, in box: Surface, top: CGFloat) {
        let ai = activity
        let isGemini = kind == .antigravity
        let source = isGemini ? "Antigravity · Gemini" : "Codex"
        let ink = Palette.color(kind)
        let quota = box.text(22, top + 61, 133, 28, "", 14, .medium, Palette.ink, .left, mono: true)
        let marker = box.button(
            365, top + 58, 34, 34, "", "pin", Palette.muted, help: "将 " + source + " 额度显示在菜单栏"
        ) { [weak self] in
            guard let self else { return }
            let option: BarQuota =
                isGemini
                ? self.activity.quotaChoice.geminiCard(self.activity.geminiBalance, at: Date())
                : self.activity.quotaChoice.codexCard(self.activity.balance, at: Date())
            self.quotaSelection?(option, self.activity.showUsed)
        }
        marker.identifier = NSUserInterfaceItemIdentifier(isGemini ? "pin.antigravity" : "pin.codex")
        let fetch = box.button(
            407, top + 58, 34, 34, "", "arrow.clockwise", Palette.muted, help: "刷新 " + source + " 额度"
        ) { [weak ai] in
            if isGemini { ai?.fetchGemini() } else { ai?.refresh() }
        }
        let meter = Meter(NSRect(x: 159, y: top + 72, width: 195, height: 6), Palette.line, 3)
        meter.tint = ink
        box.addSubview(meter)
        let reset = box.text(22, top + 91, 178, 24, "", 13, .regular, Palette.muted)
        let stamp = box.text(204, top + 91, width - 226, 24, "", 13, .regular, Palette.muted, .right)
        var wasPinned: Bool?
        var gate = QuotaRefreshGate()
        bind { d in
            let a = d.activity
            let now = Date()
            guard gate.needsDisplay(kind, a, at: now) else { return }
            let selection =
                isGemini
                ? a.quotaChoice.geminiCard(a.geminiBalance, at: now)
                : a.quotaChoice.codexCard(a.balance, at: now)
            let current = selection.chosen(codex: a.balance, gemini: a.geminiBalance, now: now)
            let balance = isGemini ? a.geminiBalance : a.balance
            let error = isGemini ? a.agyError : a.refreshError
            let busy = isGemini ? a.agyBusy : a.refreshing
            let pinned = a.quotaChoice == selection
            marker.isEnabled = a.enabled
            if pinned != wasPinned {
                marker.image = NSImage(
                    systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
                marker.contentTintColor = pinned ? ink : Palette.muted
                marker.toolTip = pinned ? "菜单栏当前显示 " + source : "点按切换菜单栏为 " + source
                marker.setAccessibilityValue(pinned ? "已固定" : "未固定")
                wasPinned = pinned
            }
            fetch.isEnabled = a.canRefresh(kind, at: now)
            if let limit = current {
                quota.show((limit.isWeek ? "周额度剩余 " : limit.label + "剩余 ") + String(limit.remaining) + "%")
                meter.amount = Double(limit.remaining) / 100
                reset.show(limit.reset.map { Format.time($0, day: true) + " 重置" } ?? "重置时间未知")
                let tip = balance?.limits.map { w in
                    let time = w.reset.map { Format.time($0, day: true) + " 重置" } ?? ""
                    return w.label + "额度  "
                        + (balance?.current(w, at: now) == true ? "剩余 \(w.remaining)%  " + time : "待更新")
                }.joined(separator: "\n")
                if tip != quota.toolTip { quota.toolTip = tip }
            } else {
                meter.amount = nil
                quota.show(!a.enabled ? "已暂停" : busy ? "查询中…" : "待更新")
                reset.show(a.enabled ? (busy ? "正在读取额度" : "暂无有效额度记录") : "在偏好中开启 AI 监控")
                quota.toolTip = nil
            }
            let updated =
                balance.map { Format.time($0.stamp, day: !Calendar.current.isDateInToday($0.stamp)) } ?? ""
            var status = updated.isEmpty ? "点右侧刷新" : "更新于 " + updated
            if let main = current, let balance,
                let extra = balance.limits.first(where: {
                    $0.minutes != main.minutes && balance.current($0, at: now)
                })
            {
                let when = Calendar.current.isDateInToday(balance.stamp) ? updated : "上次记录"
                status = extra.label + "剩余 \(extra.remaining)%  ·  " + when
            }
            if !a.enabled {
                status = ""
            } else if busy {
                status = "查询中…"
            } else if let error {
                status = error
            }
            stamp.show(status)
            let tip = balance.map {
                (quota.toolTip.map { $0 + "\n" } ?? "") + "更新于 " + Format.time($0.stamp, day: true)
            }
            if tip != stamp.toolTip { stamp.toolTip = tip }
            stamp.textColor = error == nil ? Palette.muted : Palette.amber
        }
    }
    private func usagePage() {
        let usage = DailyUsageView(
            frame: view.bounds, groups: activity.selection.groups, initiallyExact: weekExact,
            exactChanged: { [weak self] in self?.weekExact = $0 },
            back: { [weak self] in self?.back() },
            preferences: { [weak self] in self?.go(.prefs) })
        view.addSubview(usage)
        view.button(148, 8, 96, 38, " 近 7 天", "chart.bar", Palette.good, help: "查看近七天用量") { [weak self] in
            self?.weekMetric = .total
            self?.weekExact = usage.exact
            self?.go(.week)
        }
        bind { d in usage.refresh(UsageSnapshot(d.activity)) }
    }
    private func macDetails() {
        let box = card(Page.belowSystem, 153)
        box.text(pad, 6, 120, 32, "近 1 分钟", 15, .semibold)
        box.text(191, 6, 92, 32, "●  CPU", 14, .medium, Palette.cpu, .right)
        box.text(289, 6, right - 289, 32, "●  内存占用", 14, .medium, Palette.ram, .right)
        let spark = Spark(NSRect(x: pad, y: 43, width: right - pad, height: 63), .clear)
        box.addSubview(spark)
        let mem = box.text(pad, 111, right - pad, 32, "", 13.5, .regular, Palette.muted)
        bind { d in
            let s = d.sys
            if s.trend.last?.0 != spark.values.last?.0 { spark.values = s.trend }
            let change = s.swapDelta.flatMap { s.swapAge > 0 ? Format.size($0) : nil } ?? "—"
            mem.show(
                "压缩 \(Format.size(s.levels.compressed))   ·   交换 \(Format.size(s.levels.swapped))   ·   近 \(max(1,s.swapAge)) 秒换出 \(change)"
            )
        }
        let rank = card(Page.belowSystem + 153 + Page.gap, 177)
        let title = rank.text(pad, 5, 222, 34, "", 15, .semibold)
        let segment = NSSegmentedControl(
            labels: ["内存", "CPU"], trackingMode: .selectOne, target: self, action: #selector(rankChanged(_:)))
        segment.frame = NSRect(x: 265, y: 7, width: 148, height: 30)
        segment.selectedSegment = sortCPU ? 1 : 0
        segment.setAccessibilityLabel("排行依据")
        rank.addSubview(segment)
        var names = [NSTextField]()
        var readings = [NSTextField]()
        for i in 0..<3 {
            let y = 44 + CGFloat(i) * 42
            rank.rule(y)
            rank.text(pad, y, 24, 42, "\(i+1)", 14, .medium, Palette.muted)
            names.append(rank.text(42, y, 241, 42, "", 15, .medium))
            readings.append(
                rank.text(289, y, right - 289, 42, "", 15, .semibold, .labelColor, .right, mono: true))
        }
        bind { d in
            title.show(d.sortCPU ? "应用排行  ·  单核 100%" : "应用排行  ·  物理内存")
            let list = d.sys.ranks.sorted {
                d.sortCPU ? $0.percent > $1.percent : $0.footprint > $1.footprint
            }
            for i in 0..<3 {
                guard list.indices.contains(i), !d.sortCPU || d.sys.rankReady else {
                    names[i].show(i == 0 ? "正在采样…" : "")
                    readings[i].show("")
                    continue
                }
                names[i].show(list[i].name)
                names[i].toolTip = list[i].name
                readings[i].show(
                    d.sortCPU ? String(format: "%.1f%%", list[i].percent) : Format.size(list[i].footprint))
            }
        }
        let report = card(Page.mac.height - 164, 108)
        report.text(pad, 7, 140, 28, "占用分析", 15, .semibold)
        report.text(162, 7, right - 162, 28, "仅在此页采样 · 不结束进程", 13, .medium, Palette.muted, .right)
        let cpu = report.text(pad, 36, right - pad, 30, "", 14, .medium)
        let ram = report.text(pad, 66, right - pad, 30, "", 14, .medium)
        bind { d in
            let snapshot = d.sys.report
            cpu.textColor = snapshot.cpu == nil ? Palette.muted : Palette.amber
            ram.textColor = snapshot.memory == nil ? Palette.muted : Palette.amber
            if d.sys.ranks.isEmpty {
                cpu.show("CPU    正在等待进程数据…")
                ram.show("内存    正在等待进程数据…")
                return
            }
            cpu.show("CPU    " + (snapshot.cpu ?? (snapshot.ready ? "未发现连续高占用" : "正在比较连续 3 次读数…")))
            ram.show(
                "内存    "
                    + (snapshot.memory
                        ?? (snapshot.memoryReady ? "近 30 秒内未发现增长 ≥ 256 MB" : "正在观察增长，至少需要 12 秒…")))
        }
        view.button(14, Page.mac.height - 47, 126, 36, " 活动监视器", "waveform.path.ecg", Palette.accent) {
            [weak self] in self?.launch("/System/Applications/Utilities/Activity Monitor.app")
        }
        view.button(336, Page.mac.height - 47, 106, 36, " 系统设置", "gearshape", Palette.accent) { [weak self] in
            self?.launch("/System/Applications/System Settings.app")
        }
    }
    @objc private func rankChanged(_ sender: NSSegmentedControl) {
        sortCPU = sender.selectedSegment == 1
        refresh()
    }
    private func launch(_ path: String) {
        closePanel?()
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
    private func settings() {
        view.addSubview(AppearanceCard(y: Page.header))
        func group(_ y: CGFloat, _ title: String, _ prefs: [Pref]) {
            let row: CGFloat = prefs.contains(.watch) ? 28 : 34
            let box = card(y, 32 + CGFloat(prefs.count) * row)
            box.text(pad, 2, 168, 28, title, 14, .semibold, Palette.muted)
            if prefs.contains(.watch) {
                let count = activity.selection.groups.count
                let sources = box.button(
                    236, 1, 182, 30, " 选择 AI 来源  \(count)/\(SourceKind.hubList.count)  ›",
                    "line.3.horizontal.decrease", Palette.accent, help: "选择 AI 来源"
                ) {
                    [weak self] in self?.editSources()
                }
                sources.identifier = NSUserInterfaceItemIdentifier("pref.sources")
            }
            for (i, p) in prefs.enumerated() {
                let top = 29 + CGFloat(i) * row
                if i > 0 { box.rule(top) }
                box.text(pad, top, 324, row, p.title)
                let toggle = box.toggle(371, top + (row - 24) / 2, p.title, p.value) { [weak self] v in self?.change?(p, v)
                }
                toggle.identifier = NSUserInterfaceItemIdentifier("pref." + p.rawValue)
                if p == .autoAgy || p == .autoCodex || p == .aiBar {
                    bind { d in
                        toggle.isEnabled =
                            d.activity.enabled && (p != .autoCodex || d.activity.selection.allows(.codex))
                            && (p != .autoAgy || d.activity.selection.allows(.antigravity))
                    }
                }
                if p == .floating {
                    bind { _ in
                        let state: NSControl.StateValue = Pref.floating.value ? .on : .off
                        if toggle.state != state { toggle.state = state }
                    }
                }
            }
        }
        group(
            Page.header + AppearanceCard.height + 10, "菜单栏", [.network, .processor, .ram, .aiBar, .compact])
        let panel = card(406, 102)
        panel.text(pad, 4, 138, 44, "菜单栏额度")
        let options = NSPopUpButton(frame: NSRect(x: 163, y: 10, width: 252, height: 32), pullsDown: false)
        options.font = NSFont.systemFont(ofSize: 14)
        options.autoenablesItems = false
        for (i, pick) in BarQuota.allCases.enumerated() {
            let available = activity.selection.allowsQuota(pick)
            options.addItem(withTitle: pick.title + (available ? "" : "（未监控）"))
            options.item(at: i)?.isEnabled = available
        }
        options.target = self
        options.action = #selector(chooseQuota(_:))
        options.setAccessibilityLabel("菜单栏额度")
        panel.addSubview(options)
        panel.rule(51)
        panel.text(pad, 54, 142, 44, "菜单栏百分比")
        let percent = NSSegmentedControl(
            labels: ["剩余", "已用"], trackingMode: .selectOne, target: self, action: #selector(choosePercent(_:))
        )
        percent.frame = NSRect(x: 164, y: 61, width: 250, height: 30)
        percent.setAccessibilityLabel("菜单栏额度百分比")
        panel.addSubview(percent)
        bind { d in
            let a = d.activity
            let index = BarQuota.allCases.firstIndex(of: a.quotaChoice) ?? 0
            if options.indexOfSelectedItem != index { options.selectItem(at: index) }
            let selected = a.showUsed ? 1 : 0
            if percent.selectedSegment != selected { percent.selectedSegment = selected }
            percent.isEnabled =
                a.selection.allowsQuota(a.quotaChoice) && a.quotaChoice != .off
                && a.quotaChoice.currency == nil
        }
        group(518, "独立功能", [.watch, .autoCodex, .autoAgy, .floating, .memoryAlert, .autoCheck])
        let update = card(730, 42)
        let status = update.text(pad, 0, 250, 42, "", 13, .medium, Palette.muted)
        let button = update.button(278, 3, 136, 36, " 检查更新", "arrow.clockwise", Palette.accent) {
            [weak self] in
            guard let self else { return }
            if self.releases.newer {
                self.closePanel?()
                NSWorkspace.shared.open(ReleaseReader.link)
            } else {
                self.releases.check(manual: true)
                self.refresh()
            }
        }
        button.toolTip = "仅查询 GitHub 公开版本，有新版本时可前往发布页"
        bind { d in
            status.show(d.releases.status)
            status.textColor = d.releases.newer ? Palette.good : Palette.muted
            let label = d.releases.newer ? " 前往发布页" : " 检查更新"
            if button.title != label { button.title = label }
            button.isEnabled = !d.releases.busy
        }
        view.button(14, 775, 125, 36, " 关于与许可", "info.circle", Palette.muted) { [weak self] in
            if let url = Bundle.main.resourceURL?.appendingPathComponent("Notices") {
                self?.closePanel?()
                NSWorkspace.shared.open(url)
            }
        }
        view.button(300, 775, 142, 36, " 退出状态中心", "power", Palette.muted) { NSApp.terminate(nil) }
    }
    @objc private func chooseQuota(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem
        guard BarQuota.allCases.indices.contains(i), activity.selection.allowsQuota(BarQuota.allCases[i])
        else { return }
        quotaSelection?(BarQuota.allCases[i], activity.showUsed)
    }
    @objc private func choosePercent(_ sender: NSSegmentedControl) {
        quotaSelection?(activity.quotaChoice, sender.selectedSegment == 1)
    }
}

extension Dashboard {
    private struct WeekDisplay: Equatable {
        let revision: UInt64
        let reading, failed, enabled, partial, protected, exact: Bool
        let source: SourceKind?
        let metric: WeekSummary.Metric
        let live: TokenTotals?
    }
    @objc private func selectWeekSource(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem - 1
        let list = activity.selection.groups
        weekSource = list.indices.contains(index) ? list[index] : nil
        refresh()
    }
    @objc private func selectMetric(_ control: NSSegmentedControl) {
        weekMetric = WeekSummary.Metric(rawValue: control.selectedSegment) ?? .total
        refresh()
    }
    private func weekPage() {
        let header = InstrumentPanel(NSRect(x: 0, y: 0, width: width, height: 166), .clear, 21)
        view.addSubview(header)
        header.button(12, 8, 40, 38, "", "chevron.left", Palette.ink, help: "返回今日用量") { [weak self] in
            self?.back()
        }
        header.text(56, 8, 146, 38, "近七天用量", 18, .semibold, Palette.ink)
        let sources = NSPopUpButton(frame: NSRect(x: 208, y: 11, width: 178, height: 32), pullsDown: false)
        sources.font = .systemFont(ofSize: 14)
        sources.identifier = NSUserInterfaceItemIdentifier("week.source")
        sources.setAccessibilityLabel("按来源查看近七天用量")
        sources.addItems(withTitles: ["全部来源"] + activity.selection.groups.map(\.usageTitle))
        sources.selectItem(
            at: weekSource.flatMap { activity.selection.groups.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        sources.target = self
        sources.action = #selector(selectWeekSource(_:))
        header.addSubview(sources)
        let reload = header.button(398, 8, 40, 38, "", "arrow.clockwise", Palette.ink, help: "重新统计本机记录") {
            [weak self] in
            guard let self, self.activity.enabled else { return }
            self.weekReader.load(force: true, selection: self.activity.selection) { [weak self] in
                self?.refresh()
            }
            self.refresh()
        }
        header.text(22, 56, 216, 23, "总用量（Token）", 14, .medium, Palette.good)
        header.text(266, 56, 165, 23, "模型请求（次）", 14, .medium, Palette.accent)
        let amount = header.text(21, 78, 232, 42, "—", 29, .semibold, Palette.ink, .left, mono: true)
        let count = header.text(265, 78, 166, 42, "—", 29, .semibold, Palette.ink, .left, mono: true)
        let formula = header.text(22, 126, 412, 26, "", 13.5, .regular, Palette.muted)
        let select = NSSegmentedControl(
            labels: WeekSummary.Metric.allCases.map(\.label), trackingMode: .selectOne, target: self,
            action: #selector(selectMetric(_:)))
        select.frame = NSRect(x: 18, y: 181, width: 275, height: 32)
        select.setAccessibilityLabel("每日统计口径")
        select.selectedSegment = weekMetric.rawValue
        view.addSubview(select)
        view.text(300, 180, 77, 34, "完整数字", 13, .medium, Palette.muted, .right)
        view.toggle(395, 185, "显示完整数字", weekExact) { [weak self] on in
            self?.weekExact = on
            self?.refresh()
        }
        view.text(22, 360, 90, 28, "日期", 13, .medium, Palette.muted)
        let heading = view.text(112, 360, 180, 28, "", 13, .medium, Palette.muted, .right)
        view.text(306, 360, 128, 28, "请求次数", 13, .medium, Palette.muted, .right)
        let calendar = Calendar.current
        let empty = WeekSummary(now: Date(), calendar: calendar)
        let chart = WeekChart(days: empty.days)
        view.addSubview(chart)
        var rows = [(NSTextField, NSTextField)]()
        for i in 0..<7 {
            let y = 394 + CGFloat(i) * 40
            let date = empty.days[i].start
            let label =
                i == 6
                ? "今天"
                : String(
                    format: "%02d/%02d", calendar.component(.month, from: date),
                    calendar.component(.day, from: date))
            let color = i == 6 ? Palette.accent : Palette.ink
            view.rule(y, 22)
            view.text(22, y, 90, 40, label, 15, .medium, color, .left, mono: true)
            let value = view.text(112, y, 180, 40, "—", 15, .semibold, color, .right, mono: true)
            let req = view.text(306, y, 128, 40, "—", 15, .medium, color, .right, mono: true)
            rows.append((value, req))
        }
        view.rule(674, 22)
        let tip = view.text(22, 681, 270, 28, "", 13, .medium, Palette.ink)
        let scope = view.text(294, 681, 140, 28, "", 12.5, .medium, Palette.muted, .right)
        let hint = view.text(22, 709, 412, 30, "", 13, .regular, Palette.muted)
        if let summary = weekReader.summary, !summary.coversWeek(ending: Date(), calendar: calendar) {
            weekReader.reset()
        }
        weekDay = empty.days.last?.start
        if activity.enabled {
            weekReader.load(revalidate: true, selection: activity.selection) { [weak self] in self?.refresh()
            }
        }
        var painted: WeekDisplay?
        bind { d in
            let week = d.weekReader
            let enabled = d.activity.enabled
            var live: TokenTotals?
            if enabled && d.activity.started
                && (d.activity.issue == nil
                    || (d.activity.issue == DayGuard.notice && week.summary?.partial == true
                        && week.summary?.fallback == false))
                && week.summary?.acceptsLive(d.activity.snapshotDate) == true
            {
                if let kind = d.weekSource {
                    live = d.activity.sources.first { $0.kind == kind }?.totals
                } else {
                    live = d.activity.sum
                }
            }
            let next = WeekDisplay(
                revision: week.revision, reading: week.reading, failed: week.failed,
                enabled: enabled, partial: d.activity.issue != nil,
                protected: d.activity.issue == DayGuard.notice, exact: d.weekExact,
                source: d.weekSource, metric: d.weekMetric, live: live)
            guard next != painted else { return }
            painted = next
            reload.isEnabled = enabled && !week.reading
            sources.isEnabled = enabled
            var snapshot = (enabled ? week.summary?.filtered(to: d.weekSource) : nil) ?? empty
            if let live { snapshot.replaceToday(live, stamp: d.activity.snapshotDate) }
            let metric = d.weekMetric
            let exact = d.weekExact
            let sum = snapshot.sum
            let show = enabled && sum.hasRecords && week.summary != nil
            chart.update(snapshot.days.map { $0.hasRecords ? $0.value(metric) : nil })
            let observed = snapshot.days.filter(\.hasRecords).count
            let partial = enabled && (snapshot.partial || d.activity.issue != nil)
            amount.font = .monospacedDigitSystemFont(
                ofSize: exact && sum.total >= 10_000_000_000 ? 20 : 29, weight: .semibold)
            amount.show(show ? UsageNumber.tokens(sum.total, exact: exact) : "—")
            amount.toolTip = show ? Format.count(sum.total) : nil
            count.show(show ? Format.count(sum.requests) : "—")
            if !enabled {
                scope.show("已暂停")
            } else if week.reading {
                scope.show(week.summary == nil ? "正在本机统计…" : "正在核对变更…")
            } else if week.failed {
                scope.show(week.summary == nil ? "读取失败，请重试" : "暂用上次统计")
            } else {
                scope.show(observed > 0 ? "含今天 · \(observed) 天有记录" : "没有记录")
            }
            formula.show(
                show
                    ? "输入 \(UsageNumber.tokens(sum.input,exact:exact))   ＋   输出 \(UsageNumber.tokens(sum.output,exact:exact))"
                    : !enabled
                        ? "AI 监控已暂停，可在显示偏好中恢复。"
                        : week.reading ? "正在读取近七天的本机记录…" : week.failed ? "暂时无法汇总这七天的用量。" : "近七天没有可用的用量记录。")
            heading.show(metric.label + "（Token）")
            if metric == .total {
                tip.show("总量 ＝ 输入 ＋ 输出，缓存已计入输入")
            } else {
                tip.show(
                    show
                        ? "七天\(metric.label)合计   \(UsageNumber.tokens(sum.value(metric),exact:exact)) Token"
                        : "按本机自然日统计。")
            }
            hint.show(
                partial
                    ? (snapshot.fallback || next.protected ? "部分记录不完整，暂用上次完整统计。" : "部分记录不完整，仅汇总可读取的数据。")
                    : week.failed ? "点击右上角刷新按钮可重新统计。" : "按本机日期统计。“—” 表示未读到记录。")
            hint.textColor = partial ? Palette.amber : Palette.muted
            for (i, day) in snapshot.days.enumerated() {
                let (field, req) = rows[i]
                let n = day.value(metric)
                field.show(day.hasRecords ? UsageNumber.tokens(n, exact: exact) : "—")
                field.toolTip = day.hasRecords ? Format.count(n) : nil
                req.show(day.hasRecords ? Format.count(day.requests) : "—")
            }
        }
    }
}
