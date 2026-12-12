import AgentSpeedCore
import AppKit
import Darwin

enum Page: String, CaseIterable {
    case home = "状态中心"
    case mac = "这台 Mac"
    case agents = "AI 任务"
    case usage = "今日用量"
    case prefs = "显示偏好"
    case services = "本机服务"
    static let width: CGFloat = 456
    static let header: CGFloat = 60
    static let gap: CGFloat = 12
    static let instrumentHeight: CGFloat = 216
    static let belowSystem = instrumentHeight + gap
    static let aiHeader: CGFloat = 44
    static let providerHeight: CGFloat = 127
    static let compactSource: CGFloat = 58
    static let actions: CGFloat = 55
    static func aiHeight(_ extra: Int) -> CGFloat {
        aiHeader + providerHeight * 2 + compactSource * CGFloat(extra)
    }
    var height: CGFloat {
        switch self {
        case .home: return Page.instrumentHeight + Page.aiHeight(0) + Page.actions
        case .mac: return Page.belowSystem + 153 + Page.gap + 177 + 56
        case .agents: return 156 + Page.aiHeight(2) + 48
        case .usage: return 624
        case .prefs: return 678
        case .services: return 386
        }
    }
}

@MainActor final class Dashboard: NSViewController {
    let activity: Activity
    var sys = Computer()
    var route: Page = .home
    var resized: ((Page) -> Void)?
    var change: ((Pref, Bool) -> Void)?
    var closePanel: (() -> Void)?
    var quotaSelection: ((BarQuota, Bool) -> Void)?
    private var bindings = [() -> Void]()
    private var trail = [Page]()
    private var sortCPU = false
    private let width = Page.width
    private let gutter: CGFloat = 14
    private let pad: CGFloat = 16
    private var cardWidth: CGFloat { width - 2 * gutter }
    private var right: CGFloat { cardWidth - pad }
    private var homeShowsAI = false
    private var extraSources = [SourceKind]()
    private var liveExtras: [SourceKind] {
        activity.sources.filter { $0.active && ($0.kind == .deepseek || $0.kind == .grokBuild) }.map(\.kind)
    }
    private var entries = [String: String]()
    private var loading = false
    var lastService: Date?
    init(_ activity: Activity) {
        self.activity = activity
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        view = Surface(NSRect(x: 0, y: 0, width: width, height: route.height), Palette.bg, 0)
    }
    func go(_ p: Page) {
        if p != route { trail.append(route) }
        render(p)
    }
    func home() {
        trail.removeAll()
        // The dashboard is already retained while the panel is hidden.
        // Reuse those controls on the common close/reopen path.
        if route == .home && !bindings.isEmpty { refresh() } else { render(.home) }
    }
    func back() { render(trail.popLast() ?? .home) }
    func render(_ p: Page) {
        route = p
        let content = view
        bindings.removeAll(keepingCapacity: true)
        for subview in content.subviews { subview.removeFromSuperview() }
        extraSources = p == .home ? liveExtras : [.deepseek, .grokBuild]
        if p == .home { homeShowsAI = activity.enabled }
        let height: CGFloat
        if p == .home {
            let contentHeight = homeShowsAI ? Page.aiHeight(extraSources.count) : 162
            height = Page.instrumentHeight + contentHeight + Page.actions
        } else {
            height = p.height
        }
        let size = NSSize(width: width, height: height)
        (view as? Surface)?.fill = (p == .home || p == .usage) ? Palette.paper : Palette.bg
        view.needsDisplay = true
        content.setFrameSize(size)
        preferredContentSize = size
        if p != .home && p != .mac && p != .usage { heading() }
        switch p {
        case .home:
            instruments()
            if homeShowsAI { agentList(y: Page.instrumentHeight, all: false) } else { aiSetup() }
            footer(y: height - Page.actions)
        case .mac:
            instruments()
            macDetails()
        case .agents: agentsPage()
        case .usage: usagePage()
        case .prefs: settings()
        case .services: servicePage()
        }
        refresh()
        resized?(p)
    }
    func refresh() {
        if route == .home && (homeShowsAI != activity.enabled || extraSources != liveExtras) {
            render(.home)
            return
        }
        for binding in bindings { binding() }
    }
    private func bind(_ run: @escaping (Dashboard) -> Void) {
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
                Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Dev"
            hint.show("版本 " + version)
            view.button(402, 11, 38, 38, "", "checkmark.circle.fill", Palette.accent, help: "完成") {
                [weak self] in self?.back()
            }
        } else {
            bind { _ in hint.show(Format.time(Date())) }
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
        view.button(10, y + 9, 106, 36, " 本机服务", "server.rack", Palette.muted) { [weak self] in
            self?.go(.services)
        }
        if homeShowsAI {
            view.button(122, y + 9, 106, 36, " 今日用量", "chart.bar", Palette.muted) { [weak self] in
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

    private func instruments() {
        let header = InstrumentPanel(
            NSRect(x: 0, y: 0, width: width, height: Page.instrumentHeight), .clear, 21)
        view.addSubview(header)
        let white = NSColor.white
        let subtle = DialInk.ice
        if route == .mac {
            header.button(12, 8, 42, 40, "", "chevron.left", white, help: "返回") { [weak self] in self?.back()
            }
        } else {
            header.symbolView("laptopcomputer", at: NSPoint(x: 34, y: 28), size: 18, color: white)
        }
        let hardware = Computer.hardware.replacingOccurrences(of: "   ·   ", with: "  ·  ")
        let machine = header.text(54, 11, 195, 34, hardware, 15, .semibold, white)
        if route == .home {
            let end = min(258, 62 + ceil(machine.intrinsicContentSize.width))
            header.symbolView("chevron.right", at: NSPoint(x: end, y: 28), size: 11, color: subtle)
        }
        machine.toolTip = Computer.hardware
        let dot = Surface(NSRect(x: 277, y: 24, width: 8, height: 8), DialInk.teal, 4)
        header.addSubview(dot)
        let pressure = header.text(292, 11, 104, 34, "", 13.5, .medium, subtle)
        let cpuRing = UtilizationDial(x: 23, y: 62, size: 64, symbol: "cpu", tint: DialInk.teal)
        let ramRing = UtilizationDial(x: 214, y: 62, size: 64, symbol: "memorychip", tint: DialInk.periwinkle)
        header.addSubview(cpuRing)
        header.addSubview(ramRing)
        header.text(101, 61, 111, 24, "CPU 占用", 14, .medium, subtle)
        header.text(292, 61, 144, 24, "已用内存", 14, .medium, subtle)
        let cpu = header.text(100, 86, 114, 38, "—", 29, .semibold, white, .left, mono: true)
        let ram = header.text(291, 86, 146, 38, "—", 29, .semibold, white, .left, mono: true)
        ram.setAccessibilityLabel("已用内存")
        let divider = Surface(NSRect(x: 22, y: 144, width: width - 44, height: 0.5), DialInk.line)
        header.addSubview(divider)
        let spec: [(String, String, CGFloat, CGFloat, NSColor)] = [
            ("thermometer.medium", "温度", 22, 94, subtle),
            ("fan", "风扇", 126, 96, subtle),
            ("arrow.up", "上传", 231, 100, DialInk.teal),
            ("arrow.down", "下载", 336, 100, DialInk.periwinkle),
        ]
        var labels = [NSTextField]()
        var values = [NSTextField]()
        for (symbol, title, x, w, color) in spec {
            header.symbolView(symbol, at: NSPoint(x: x + 8, y: 164), size: 13, color: color)
            labels.append(header.text(x + 21, 153, w - 21, 22, title, 13, .medium, subtle))
            values.append(header.text(x, 175, w, 27, "—", 16, .semibold, white, .left, mono: true))
        }
        // The two attributed runs share a baseline. Only the numeric part is emphasized.
        func value(_ field: NSTextField, _ number: String, _ unit: String, _ size: CGFloat) {
            guard field.stringValue != number + unit else { return }
            let s = NSMutableAttributedString(
                string: number,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
                    .foregroundColor: white,
                ])
            if !unit.isEmpty {
                s.append(
                    NSAttributedString(
                        string: unit,
                        attributes: [
                            .font: NSFont.monospacedDigitSystemFont(
                                ofSize: size > 20 ? 14 : 13, weight: .medium), .foregroundColor: subtle,
                        ]))
            }
            field.attributedStringValue = s
        }
        bind { d in
            let m = d.sys
            let color: NSColor
            switch m.levels.pressure {
            case 1: color = DialInk.teal
            case 2: color = DialInk.attention
            case 4: color = DialInk.critical
            default: color = subtle
            }
            if dot.fill != color {
                dot.fill = color
                dot.needsDisplay = true
            }
            pressure.show("内存压力" + m.pressure)
            cpuRing.show(m.busy)
            ramRing.show(m.memory.map { Int($0.percent) })
            cpu.show(m.busy.map { "\($0)%" } ?? "—")
            let ramSize: CGFloat = (m.memory?.percent == 100 && m.ramAmount.count > 7) ? 26 : 29
            value(ram, m.ramPercent, m.memory == nil ? "" : "  " + m.ramAmount, ramSize)
            let thermal = m.cooling.cpuC.isFinite
            labels[0].show(thermal ? "温度" : "热状态")
            value(
                values[0], thermal ? String(format: "%.1f", m.cooling.cpuC) : m.thermalText,
                thermal ? " °C" : "", 16)
            for (field, reading) in zip(values.dropFirst(), [m.fan, Format.rate(m.up), Format.rate(m.down)]) {
                let parts = reading.split(separator: " ", maxSplits: 1)
                value(field, String(parts[0]), parts.count > 1 ? " " + parts[1] : "", 16)
            }
        }
        if route == .home {
            header.button(0, 0, width, Page.instrumentHeight, "", nil, white, help: "打开系统占用和应用排行") {
                [weak self] in self?.go(.mac)
            }
        } else {
            values[0].toolTip = "可用 CPU 温度测点的平均值，读取失败时显示系统热状态"
            values[1].toolTip = "仅读取转速，风扇由 macOS 自动调节"
        }
        header.button(398, 9, 40, 38, "", "slider.horizontal.3", white, help: "显示偏好") { [weak self] in
            self?.go(.prefs)
        }
    }

    private func agentList(y: CGFloat, all: Bool) {
        let box = Surface(
            NSRect(x: 0, y: y, width: width, height: Page.aiHeight(extraSources.count)), Palette.paper)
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
        for kind in [SourceKind.codex, .antigravity] + extraSources {
            if top > Page.aiHeader { box.rule(top, 22) }
            let quota = kind == .codex || kind == .antigravity
            sourceHeader(kind, in: box, top: top, all: all)
            if quota { balanceLine(kind, in: box, top: top) }
            top += quota ? Page.providerHeight : Page.compactSource
        }
    }

    private func sourceHeader(_ kind: SourceKind, in box: Surface, top: CGFloat, all: Bool) {
        let gemini = kind == .antigravity
        box.addSubview(SourceMark(kind, x: 22, y: top + 11))
        let title = gemini ? "Antigravity · Gemini" : kind.title
        box.text(72, top + 7, 194, 24, title, 16, .semibold, Palette.ink)
        let detail = box.text(72, top + 30, 218, 23, "", 13.5, .regular, Palette.muted)
        let speed = box.text(
            294, top + 5, width - 316, 47, "", 18, .semibold, Palette.ink, .right, mono: true)
        let dot = Surface(NSRect(x: 51, y: top + 40, width: 12, height: 12), Palette.paper, 6)
        let led = Surface(NSRect(x: 2, y: 2, width: 8, height: 8), Palette.good, 4)
        dot.addSubview(led)
        box.addSubview(dot)
        bind { d in
            let a = d.activity
            let live = all ? nil : a.headline.first(where: { $0.kind == kind })
            let item =
                live ?? a.sources.first(where: { $0.kind == kind }) ?? SourceLine(kind: kind, note: "读取中")
            dot.isHidden = !item.active
            let light = item.rate == nil ? Palette.amber : Palette.good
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
                if speed.stringValue != rate + " tok/s" {
                    let text = NSMutableAttributedString(
                        string: rate,
                        attributes: [
                            .font: NSFont.monospacedDigitSystemFont(ofSize: 18, weight: .semibold),
                            .foregroundColor: Palette.ink,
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
                    ? (item.note == "工具执行中" ? "工具中" : "等待")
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
    private func balanceLine(_ kind: SourceKind, in box: Surface, top: CGFloat) {
        let ai = activity
        let isGemini = kind == .antigravity
        let source = isGemini ? "Antigravity · Gemini" : "Codex"
        let ink = Palette.color(kind)
        let quota = box.text(22, top + 61, 133, 28, "", 14, .medium, Palette.ink, .left, mono: true)
        let marker = box.button(
            365, top + 58, 34, 34, "", "pin", Palette.muted, help: "将 " + source + " 额度显示在菜单栏"
        ) { [weak self] in
            guard let self else { return }
            let option: BarQuota = isGemini ? .geminiWeek : .codex
            self.quotaSelection?(option, self.activity.showUsed)
        }
        let fetch = box.button(
            407, top + 58, 34, 34, "", "arrow.clockwise", Palette.muted,
            help: "通过本机客户端刷新 " + source + " 额度，可能联网"
        ) { [weak ai] in
            if isGemini { ai?.fetchGemini() } else { ai?.refresh() }
        }
        let meter = Meter(NSRect(x: 159, y: top + 72, width: 195, height: 6), Palette.line, 3)
        meter.tint = ink
        box.addSubview(meter)
        let reset = box.text(22, top + 91, 178, 24, "", 13, .regular, Palette.muted)
        let stamp = box.text(204, top + 91, width - 226, 24, "", 13, .regular, Palette.muted, .right)
        var wasPinned: Bool?
        bind { d in
            let a = d.activity
            let current = isGemini ? (a.geminiWeek ?? a.geminiFive) : a.limit
            let balance = isGemini ? a.geminiBalance : a.balance
            let error = isGemini ? a.agyError : a.refreshError
            let busy = isGemini ? a.agyBusy : a.refreshing
            let pinned = isGemini ? a.quotaChoice.usesGemini : a.quotaChoice == .codex
            if pinned != wasPinned {
                marker.image = NSImage(
                    systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
                marker.contentTintColor = pinned ? ink : Palette.muted
                marker.toolTip = pinned ? "菜单栏当前显示 " + source : "点按切换菜单栏为 " + source
                marker.setAccessibilityValue(pinned ? "已固定" : "未固定")
                wasPinned = pinned
            }
            marker.isEnabled = a.enabled
            if fetch.isEnabled != (a.enabled && !busy) { fetch.isEnabled = a.enabled && !busy }
            if let limit = current {
                quota.show((limit.isWeek ? "周额度剩余 " : limit.label + "剩余 ") + String(limit.remaining) + "%")
                meter.amount = Double(limit.remaining) / 100
                reset.show(limit.reset.map { Format.time($0, day: true) + " 重置" } ?? "重置时间未知")
                let tip = balance?.limits.map { w in
                    let time = w.reset.map { Format.time($0, day: true) + " 重置" } ?? ""
                    return w.label + "额度  " + (w.valid(Date()) ? "剩余 \(w.remaining)%  " + time : "待更新")
                }.joined(separator: "\n")
                if tip != quota.toolTip { quota.toolTip = tip }
            } else {
                meter.amount = nil
                quota.show(!a.enabled ? "已暂停" : busy ? "查询中…" : "待更新")
                reset.show(a.enabled ? (busy ? "正在读取额度" : "暂无有效额度记录") : "在显示偏好中开启 AI 读取")
                quota.toolTip = nil
            }
            let updated =
                balance.map { Format.time($0.stamp, day: !Calendar.current.isDateInToday($0.stamp)) } ?? ""
            var status = updated.isEmpty ? "点右侧刷新" : "更新于 " + updated
            if let main = current, let balance,
                let extra = balance.limits.first(where: { $0.minutes != main.minutes && $0.valid(Date()) })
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
    private func agentsPage() {
        let box = card(Page.header, 84)
        box.text(pad, 10, 180, 28, "当前总输出", 14, .medium, Palette.muted)
        let rate = box.text(pad, 39, 220, 38, "", 25, .semibold, .labelColor, .left, mono: true)
        let count = box.text(236, 10, right - 236, 28, "", 14, .regular, Palette.good, .right)
        let total = box.text(236, 44, right - 236, 28, "", 14, .regular, Palette.muted, .right)
        bind { d in
            let a = d.activity
            rate.show(a.totalRate > 0 ? a.speedLabel + " tok/s" : a.speedLabel)
            let k = a.sources.filter { $0.active }.count
            count.show(k > 0 ? "●  \(k) 个来源活跃" : "当前无活跃来源")
            total.show("今日 " + Format.count(a.sum.requests) + " 次调用")
        }
        agentList(y: 156, all: true)
        view.text(
            22, Page.agents.height - 40, width - 44, 30, "≈ 表示估算速度。没有用量记录的会话无法计速。", 13.5, .regular,
            Palette.muted)
    }
    private func usagePage() {
        let usage = DailyUsageView(
            frame: view.bounds,
            back: { [weak self] in self?.back() },
            preferences: { [weak self] in self?.go(.prefs) })
        view.addSubview(usage)
        bind { d in usage.refresh(UsageSnapshot(d.activity)) }
    }
    private func macDetails() {
        let box = card(Page.belowSystem, 153)
        box.text(pad, 6, 120, 32, "近 1 分钟", 15, .semibold)
        box.text(191, 6, 92, 32, "●  CPU", 14, .medium, Palette.good, .right)
        box.text(289, 6, right - 289, 32, "●  内存占用", 14, .medium, Palette.accent, .right)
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
        func group(_ y: CGFloat, _ title: String, _ prefs: [Pref]) {
            let box = card(y, 38 + CGFloat(prefs.count) * 44 + 6)
            box.text(pad, 5, right - pad, 32, title, 14, .semibold, Palette.muted)
            for (i, p) in prefs.enumerated() {
                let top = 38 + CGFloat(i) * 44
                if i > 0 { box.rule(top) }
                box.text(pad, top, 312, 44, p.title)
                let toggle = box.toggle(371, top + 10, p.title, p.value) { [weak self] v in
                    self?.change?(p, v)
                    self?.refresh()
                }
                if p == .autoAgy || p == .aiBar { bind { d in toggle.isEnabled = d.activity.enabled } }
            }
        }
        group(Page.header, "菜单栏", [.network, .processor, .ram, .aiBar, .compact])
        let panel = card(336, 102)
        panel.text(pad, 4, 138, 44, "菜单栏额度")
        let options = NSPopUpButton(frame: NSRect(x: 163, y: 10, width: 252, height: 32), pullsDown: false)
        options.font = NSFont.systemFont(ofSize: 14)
        options.addItems(withTitles: BarQuota.allCases.map(\.title))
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
            percent.isEnabled = a.quotaChoice != .off
        }
        group(450, "独立功能", [.watch, .autoAgy, .floating])
        view.button(14, 634, 125, 36, " 关于与许可", "info.circle", Palette.muted) { [weak self] in
            if let url = Bundle.main.resourceURL?.appendingPathComponent("Notices") {
                self?.closePanel?()
                NSWorkspace.shared.open(url)
            }
        }
        view.button(300, 634, 142, 36, " 退出状态中心", "power", Palette.muted) { NSApp.terminate(nil) }
    }
    @objc private func chooseQuota(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem
        guard BarQuota.allCases.indices.contains(i) else { return }
        quotaSelection?(BarQuota.allCases[i], activity.showUsed)
    }
    @objc private func choosePercent(_ sender: NSSegmentedControl) {
        quotaSelection?(activity.quotaChoice, sender.selectedSegment == 1)
    }
    private func servicePage() {
        let labels = LocalServices.selected
        let jobs = LocalServices.installedJobs(entries, labels: labels)
        let bottom = 76 + CGFloat(max(1, jobs.count)) * 50
        let size = NSSize(width: width, height: bottom + 116)
        view.setFrameSize(size)
        preferredContentSize = size
        let box = card(Page.header, bottom - Page.header)
        if jobs.isEmpty {
            box.text(pad, 8, right - pad, 50, "点下方「选择服务」，关注当前用户的登录任务", 14, .regular, Palette.muted)
        }
        for (i, job) in jobs.enumerated() {
            let y = 8 + CGFloat(i) * 50
            if i > 0 { box.rule(y) }
            let label = box.text(pad, y, 222, 50, job, 14, .medium)
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = job
            let value = box.text(244, y, right - 244, 50, "", 14, .medium, Palette.muted, .right)
            bind { d in
                let s = d.entries[job] ?? (d.loading ? "读取中…" : "未加载或无法读取")
                value.show(s)
                value.textColor =
                    s == "运行中" ? Palette.good : (s.contains("退出码") ? Palette.amber : Palette.muted)
            }
        }
        view.text(22, bottom + 10, width - 44, 26, "仅显示状态，勾选或取消关注不会启停服务。", 13.5, .regular, Palette.muted)
        view.text(22, bottom + 35, width - 44, 26, "最多关注 8 项。定时任务未运行可能是正常等待。", 13.5, .regular, Palette.muted)
        let picker = view.button(14, bottom + 69, 115, 36, " 选择服务", "checklist") { [weak self] in
            self?.chooseServices()
        }
        let stamp = view.text(134, bottom + 69, 188, 36, "", 14, .regular, Palette.muted, .center)
        let b = view.button(327, bottom + 69, 115, 36, " 刷新状态", "arrow.clockwise") { [weak self] in
            self?.readServices()
        }
        bind { d in
            stamp.show(d.lastService.map { "更新于 " + Format.time($0) } ?? "")
            b.isEnabled = !d.loading && !labels.isEmpty
            picker.isEnabled = !d.loading
        }
        if Date().timeIntervalSince(lastService ?? .distantPast) > 8 { readServices() }
    }
    private func chooseServices() {
        let selected = LocalServices.selected
        let labels = Set(LocalServices.choices()).union(selected).sorted()
        let menu = NSMenu()
        menu.autoenablesItems = false
        if labels.isEmpty {
            let hint = menu.addItem(withTitle: "没有找到当前用户的登录任务", action: nil, keyEquivalent: "")
            hint.isEnabled = false
        }
        for id in labels {
            let item = menu.addItem(withTitle: id, action: #selector(toggleService(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = selected.contains(id) ? .on : .off
            item.isEnabled = selected.contains(id) || selected.count < LocalServices.limit
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 12, y: view.bounds.height - 16), in: view)
    }
    @objc private func toggleService(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let labels = LocalServices.selected
        LocalServices.selected = labels.contains(id) ? labels.filter { $0 != id } : labels + [id]
        entries = [:]
        lastService = nil
        render(.services)
    }
    private func readServices() {
        let labels = LocalServices.selected
        guard !labels.isEmpty else { return }
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let rows = LocalServices.states(for: labels)
            DispatchQueue.main.async { [weak self] in
                self?.entries = rows
                self?.lastService = Date()
                self?.loading = false
                if self?.route == .services { self?.render(.services) }
            }
        }
    }
}
