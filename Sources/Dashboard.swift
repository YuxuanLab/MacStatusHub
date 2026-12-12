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
    var height: CGFloat {
        switch self {
        case .home: return 540
        case .mac: return 554
        case .agents: return 570
        case .usage: return 427
        case .prefs: return 578
        case .services: return 335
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
    private let width: CGFloat = 388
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
        render(.home)
    }
    func back() { render(trail.popLast() ?? .home) }
    func render(_ p: Page) {
        route = p
        let content = view
        bindings.removeAll(keepingCapacity: true)
        for subview in content.subviews { subview.removeFromSuperview() }
        let size = NSSize(width: width, height: p.height)
        content.setFrameSize(size)
        preferredContentSize = size
        heading()
        switch p {
        case .home:
            macSummary()
            if activity.enabled {
                agentList(y: 212, all: false)
                footer(y: 494)
            } else {
                aiSetup()
            }
        case .mac:
            macSummary()
            macDetails()
        case .agents: agentsPage()
        case .usage: usagePage()
        case .prefs: settings()
        case .services: servicePage()
        }
        refresh()
        resized?(p)
    }
    func refresh() { for binding in bindings { binding() } }
    private func bind(_ run: @escaping (Dashboard) -> Void) {
        bindings.append { [weak self] in if let self { run(self) } }
    }
    private func card(_ y: CGFloat, _ h: CGFloat) -> Surface {
        let s = Surface(NSRect(x: 12, y: y, width: width - 24, height: h), Palette.card, 15)
        view.addSubview(s)
        return s
    }
    private func heading() {
        if route == .home {
            view.addSubview(
                IconTile(
                    NSRect(x: 17, y: 12, width: 28, height: 28), symbol: "waveform.path.ecg",
                    color: .systemBlue, solid: true))
        } else {
            view.button(11, 9, 34, 34, "", "chevron.left", Palette.muted, help: "返回") { [weak self] in
                self?.back()
            }
        }
        view.text(53, 10, 164, 32, route.rawValue, 16, .semibold)
        let hint = view.text(210, 10, 124, 32, "", 11.5, .regular, Palette.muted, .right)
        if route == .prefs {
            hint.show("版本 " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Dev"))
            view.button(339, 10, 36, 32, "", "checkmark.circle.fill", Palette.accent, help: "完成") {
                [weak self] in self?.back()
            }
        } else {
            bind { d in
                if d.route == .home {
                    hint.show(d.activity.issue ?? (d.activity.enabled ? "本机实时" : "AI 已暂停"))
                } else {
                    hint.show(Format.time(Date()))
                }
            }
            view.button(340, 10, 34, 32, "", "slider.horizontal.3", Palette.muted, help: "显示偏好") {
                [weak self] in self?.go(.prefs)
            }
        }
    }
    private func aiSetup() {
        let size = NSSize(width: width, height: 421)
        view.setFrameSize(size)
        preferredContentSize = size
        let box = card(212, 150)
        box.addSubview(
            IconTile(
                NSRect(x: 14, y: 14, width: 26, height: 26), symbol: "lock.shield", color: Palette.accent))
        box.text(49, 11, 288, 32, "AI 用量监控未开启", 14, .semibold)
        box.text(14, 48, 340, 22, "开启后会在本机读取 AI 会话文件，计算速度和用量。", 12, .regular, Palette.muted)
        box.text(14, 71, 340, 22, "刷新额度会调用已安装的客户端，可能联网。", 12, .regular, Palette.muted)
        box.rule(103)
        box.button(12, 109, 340, 34, " 设置 AI 监控", "slider.horizontal.3") { [weak self] in self?.go(.prefs) }
        view.button(14, 374, 105, 32, " 本机服务", "server.rack", Palette.muted) { [weak self] in
            self?.go(.services)
        }
        view.text(218, 375, 107, 30, "迷你悬浮窗", 12, .regular, Palette.muted, .right)
        let sw = view.toggle(334, 378, "迷你悬浮窗", Pref.floating.value) { [weak self] v in
            self?.change?(.floating, v)
        }
        bind { _ in
            let st: NSControl.StateValue = Pref.floating.value ? .on : .off
            if sw.state != st { sw.state = st }
        }
    }
    private func footer(y: CGFloat) {
        view.button(15, y + 5, 82, 30, " 本机服务", "server.rack", Palette.muted) { [weak self] in
            self?.go(.services)
        }
        view.button(100, y + 5, 82, 30, " 今日用量", "chart.bar", Palette.muted) { [weak self] in self?.go(.usage)
        }
        view.text(218, y + 5, 107, 30, "迷你悬浮窗", 12, .regular, Palette.muted, .right)
        let sw = view.toggle(334, y + 8, "迷你悬浮窗", Pref.floating.value) { [weak self] v in
            self?.change?(.floating, v)
        }
        bind { _ in
            let st: NSControl.StateValue = Pref.floating.value ? .on : .off
            if sw.state != st { sw.state = st }
        }
    }

    private func macSummary() {
        let s = card(51, 151)
        s.text(14, 6, 174, 24, Computer.hardware, 12.5, .semibold)
        let pressure = s.text(184, 6, 166, 24, "", 12, .medium, Palette.good, .right)
        let fields = [
            ("cpu", "CPU", 14.0), ("thermometer.medium", "CPU 温度", 119.0), ("memorychip", "已用内存", 230.0),
        ]
        var values = [NSTextField]()
        for (i, (symbol, name, x)) in fields.enumerated() {
            if i > 0 { s.addSubview(Surface(NSRect(x: x - 12, y: 38, width: 1, height: 48), Palette.line)) }
            let icon = NSImageView(frame: NSRect(x: x, y: 36, width: 16, height: 17))
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.contentTintColor = Palette.muted
            s.addSubview(icon)
            s.text(x + 19, 33, 88, 23, name, 12, .regular, Palette.muted)
            let space: [CGFloat] = [90, 99, 122]
            values.append(s.text(x, 53, space[i], 33, "—", 21, .semibold, .labelColor, .left, mono: true))
        }
        s.rule(92)
        s.text(14, 96, 80, 25, "整机网速", 12, .regular, Palette.muted)
        let up = s.text(89, 96, 121, 25, "", 12.5, .medium, Palette.good, .right, mono: true)
        let down = s.text(216, 96, 133, 25, "", 12.5, .medium, Palette.accent, .right, mono: true)
        s.text(14, 119, 79, 25, "风扇转速", 12, .regular, Palette.muted)
        let fan = s.text(93, 119, 124, 25, "", 13, .medium, .labelColor, .left, mono: true)
        if route == .home {
            s.text(228, 119, 121, 25, "占用详情   ›", 12, .medium, Palette.accent, .right)
            s.button(0, 0, s.bounds.width, 151, "", nil, Palette.muted, help: "打开系统占用和应用排行") { [weak self] in
                self?.go(.mac)
            }
        } else {
            s.text(213, 119, 136, 25, "仅查看 · 系统调速", 11.5, .regular, Palette.muted, .right)
        }
        bind { d in
            let m = d.sys
            pressure.show("●  内存压力" + m.pressure)
            pressure.textColor =
                m.levels.pressure == 1
                ? Palette.good : (m.levels.pressure == 4 ? NSColor.systemRed : Palette.amber)
            values[0].show(m.busy.map { "\($0)%" } ?? "—")
            values[1].show(m.temperature)
            values[1].toolTip =
                m.cooling.probes > 0 ? "CPU 的 \(m.cooling.probes) 个有效温度测点平均值" : "温度不可用，显示系统热状态"
            let memory = values[2]
            let detail = m.memory == nil ? "" : "  " + m.ramAmount
            if memory.stringValue != m.ramPercent + detail {
                let value = NSMutableAttributedString(
                    string: m.ramPercent,
                    attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 21, weight: .semibold),
                        .foregroundColor: NSColor.labelColor,
                    ])
                value.append(
                    NSAttributedString(
                        string: detail,
                        attributes: [
                            .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium),
                            .foregroundColor: Palette.muted,
                        ]))
                memory.attributedStringValue = value
                memory.setAccessibilityLabel("已用内存")
                memory.setAccessibilityValue(m.ramPercent + detail)
            }
            up.show("↑  " + Format.rate(m.up))
            down.show("↓  " + Format.rate(m.down))
            fan.show(m.fan)
        }
    }

    private func agentList(y: CGFloat, all: Bool) {
        let ai = activity
        let count = all ? 4 : 2
        let rowHeight: CGFloat = all ? 54 : 52
        let start: CGFloat = 36
        let qTop = start + CGFloat(count) * rowHeight
        let box = card(y, qTop + 139)
        let title = box.text(14, 6, 235, 24, all ? "按来源查看" : "AI 任务", 13, .semibold)
        box.button(256, 4, 100, 28, all ? "今日用量  ›" : "全部来源  ›") { [weak self] in
            self?.go(all ? .usage : .agents)
        }
        for i in 0..<count {
            let y = start + CGFloat(i) * rowHeight
            box.rule(y)
            let tile = Surface(NSRect(x: 14, y: y + 12, width: 29, height: 29), .clear, 9)
            box.addSubview(tile)
            let image = NSImageView(frame: tile.bounds.insetBy(dx: 5, dy: 5))
            tile.addSubview(image)
            let name = box.text(52, y + 5, 184, 22, "", 13.5, .semibold)
            let detail = box.text(52, y + 26, 193, 19, "", 11.5, .regular, Palette.muted)
            let speed = box.text(236, y + 7, 113, 36, "", 14, .semibold, .labelColor, .right, mono: true)
            var previous: SourceKind?
            bind { d in
                let data = all ? d.activity.sources : d.activity.headline
                let item =
                    data.indices.contains(i) ? data[i] : SourceLine(kind: SourceKind.hubList[i], note: "读取中")
                if previous != item.kind {
                    previous = item.kind
                    let ink = Palette.color(item.kind)
                    tile.fill = ink.withAlphaComponent(0.12)
                    tile.needsDisplay = true
                    image.image = NSImage(systemSymbolName: item.kind.symbol, accessibilityDescription: nil)
                    image.contentTintColor = ink
                    name.show(item.kind.title)
                }
                let status = item.details
                if detail.stringValue != status {
                    detail.show(status)
                    detail.toolTip = status
                }
                if let rate = item.rate {
                    speed.show(rate + " tok/s")
                    speed.textColor = .labelColor
                } else {
                    speed.show(
                        item.active
                            ? (item.note == "工具执行中" ? "工具中" : "等待")
                            : (item.totals.requests > 0 ? "\(item.totals.requests) 次" : "—"))
                    speed.textColor = item.active ? Palette.amber : Palette.muted
                }
            }
        }
        bind { d in
            let count = d.activity.sources.filter { $0.active }.count
            title.show(all ? "按来源查看" : (count > 2 ? "AI 任务  ·  \(count) 个来源活跃" : "AI 任务"))
        }
        for (i, isGemini) in [false, true].enumerated() {
            let top = qTop + CGFloat(i) * 67
            box.rule(top)
            let source = isGemini ? "Antigravity · Gemini" : "Codex"
            let ink = isGemini ? NSColor.systemPurple : Palette.accent
            box.text(14, top + 3, 151, 26, source, 12.4, .semibold)
            let quota = box.text(165, top + 3, 113, 26, "", 12.5, .semibold, .labelColor, .right, mono: true)
            let marker = box.button(
                284, top + 1, 30, 30, "", "pin", Palette.muted, help: "将 " + source + " 额度显示在菜单栏"
            ) { [weak self] in
                guard let self else { return }
                let option: BarQuota = isGemini ? .geminiWeek : .codex
                self.quotaSelection?(option, self.activity.showUsed)
            }
            let fetch = box.button(
                319, top + 1, 33, 30, "", "arrow.clockwise", ink, help: "通过本机客户端刷新 " + source + " 额度，可能联网"
            ) { [weak ai] in
                if isGemini { ai?.fetchGemini() } else { ai?.refresh() }
            }
            let meter = Meter(NSRect(x: 14, y: top + 31, width: 336, height: 5), Palette.line, 2.5)
            meter.tint = ink
            box.addSubview(meter)
            let reset = box.text(14, top + 38, 177, 24, "", 11.3, .regular, Palette.muted)
            let stamp = box.text(176, top + 38, 174, 24, "", 11.3, .regular, Palette.muted, .right)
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
                        .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
                    marker.contentTintColor = pinned ? ink : Palette.muted
                    marker.toolTip = pinned ? "菜单栏当前显示 " + source : "点按切换菜单栏为 " + source
                    marker.setAccessibilityValue(pinned ? "已固定" : "未固定")
                    wasPinned = pinned
                }
                marker.isEnabled = a.enabled
                if fetch.isEnabled != (a.enabled && !busy) { fetch.isEnabled = a.enabled && !busy }
                if let limit = current {
                    quota.show(
                        (limit.isWeek ? "周额度剩余 " : limit.label + "剩余 ") + String(limit.remaining) + "%")
                    meter.amount = Double(limit.remaining) / 100
                    reset.show(limit.reset.map { Format.time($0, day: true) + " 重置" } ?? "重置时间未知")
                    let tip = balance?.limits.map { w in
                        let time = w.reset.map { Format.time($0, day: true) + " 重置" } ?? ""
                        return w.label + "额度  " + (w.valid(Date()) ? "剩余 \(w.remaining)%  " + time : "待更新")
                    }.joined(separator: "\n")
                    if tip != quota.toolTip {
                        quota.toolTip = tip
                        stamp.toolTip = tip
                    }
                } else {
                    meter.amount = nil
                    quota.show(!a.enabled ? "已暂停" : busy ? "查询中…" : "待更新")
                    reset.show(a.enabled ? (busy ? "正在读取额度" : "暂无有效额度记录") : "在显示偏好中开启 AI 读取")
                    quota.toolTip = nil
                    stamp.toolTip = nil
                }
                let updated =
                    balance.map { Format.time($0.stamp, day: !Calendar.current.isDateInToday($0.stamp)) }
                    ?? ""
                var status = updated.isEmpty ? "点右侧刷新" : "更新于 " + updated
                if let main = current,
                    let extra = balance?.limits.first(where: {
                        $0.minutes != main.minutes && $0.valid(Date())
                    })
                {
                    status = extra.label + "剩余 \(extra.remaining)%  ·  " + updated
                }
                if !a.enabled {
                    status = ""
                } else if busy {
                    status = "查询中…"
                } else if let error {
                    status = error
                }
                stamp.show(status)
                stamp.textColor = error == nil ? Palette.muted : Palette.amber
            }
        }
    }
    private func agentsPage() {
        let box = card(51, 71)
        box.text(14, 5, 152, 23, "当前总输出", 12, .medium, Palette.muted)
        let rate = box.text(14, 27, 182, 34, "", 22, .semibold, .labelColor, .left, mono: true)
        let count = box.text(170, 8, 178, 23, "", 12, .regular, Palette.good, .right)
        let total = box.text(180, 33, 168, 25, "", 12, .regular, Palette.muted, .right)
        bind { d in
            let a = d.activity
            rate.show(a.totalRate > 0 ? a.speedLabel + " tok/s" : a.speedLabel)
            let k = a.sources.filter { $0.active }.count
            count.show(k > 0 ? "●  \(k) 个来源活跃" : "当前无活跃来源")
            total.show("今日 " + Format.count(a.sum.requests) + " 次调用")
        }
        agentList(y: 132, all: true)
        view.text(17, 530, 354, 29, "≈ 为估算速度。未留下用量记录的会话无法计速。", 11.5, .regular, Palette.muted)
    }
    private func usagePage() {
        let box = card(51, 316)
        box.text(14, 11, 186, 21, "今天的输出  ·  本机", 12, .medium, Palette.muted)
        let sum = box.text(14, 34, 228, 35, "", 23, .semibold, .labelColor, .left, mono: true)
        let requests = box.text(230, 35, 118, 30, "", 12.5, .medium, Palette.muted, .right)
        box.rule(78)
        for (i, k) in SourceKind.hubList.enumerated() {
            let y = 85 + CGFloat(i) * 43
            box.text(14, y, 127, 40, k.title, 13, .medium)
            let n = box.text(138, y, 75, 40, "", 12, .regular, Palette.muted, .right, mono: true)
            let o = box.text(213, y, 135, 40, "", 14, .semibold, .labelColor, .right, mono: true)
            if i < 3 { box.rule(y + 41) }
            bind { d in
                let v = d.activity.sources[i].totals
                let line = d.activity.sources[i]
                if !d.activity.enabled || (line.note == "暂无本机记录" && v.requests == 0) {
                    n.show("—")
                    o.show(d.activity.enabled ? "暂无记录" : "已暂停")
                    return
                }
                n.show(Format.count(v.requests) + " 次")
                o.show(Format.count(v.output) + " tok")
            }
        }
        box.rule(262)
        let foot = box.text(14, 269, 336, 35, "", 12, .regular, Palette.muted)
        bind { d in
            let t = d.activity.sum
            sum.show(d.activity.enabled ? Format.count(t.output) + " tok" : "监控已暂停")
            requests.show(Format.count(t.requests) + " 次调用")
            foot.show(
                d.activity.issue ?? "输入 \(Format.count(t.input))   ·   其中缓存 \(Format.count(t.cachedInput))")
        }
        view.text(17, 372, 354, 22, "按本地日期汇总，包含可读取的桌面、CLI 与 API 回执。", 11.5, .regular, Palette.muted)
        view.text(17, 395, 354, 22, "仅读取原始记录，不修改其他软件的历史库。", 11.5, .regular, Palette.muted)
    }
    private func macDetails() {
        let box = card(212, 126)
        box.text(14, 4, 80, 28, "近 1 分钟", 12, .medium)
        box.text(169, 4, 76, 28, "●  CPU", 12, .regular, Palette.accent, .right)
        box.text(251, 4, 97, 28, "●  内存占用", 12, .regular, Palette.good, .right)
        let spark = Spark(NSRect(x: 14, y: 35, width: 335, height: 51), .clear)
        box.addSubview(spark)
        let mem = box.text(14, 91, 337, 27, "", 11.5, .regular, Palette.muted)
        bind { d in
            let s = d.sys
            if s.trend.last?.0 != spark.values.last?.0 { spark.values = s.trend }
            let change = s.swapDelta.flatMap { s.swapAge > 0 ? Format.size($0) : nil } ?? "—"
            mem.show(
                "压缩 \(Format.size(s.levels.compressed))   ·   交换 \(Format.size(s.levels.swapped))   ·   近 \(max(1,s.swapAge)) 秒换出 \(change)"
            )
        }
        let rank = card(348, 149)
        let title = rank.text(14, 5, 206, 28, "", 12.5, .semibold)
        let segment = NSSegmentedControl(
            labels: ["内存", "CPU"], trackingMode: .selectOne, target: self, action: #selector(rankChanged(_:)))
        segment.controlSize = .small
        segment.frame = NSRect(x: 229, y: 5, width: 123, height: 27)
        segment.selectedSegment = sortCPU ? 1 : 0
        segment.setAccessibilityLabel("排行依据")
        rank.addSubview(segment)
        var names = [NSTextField]()
        var readings = [NSTextField]()
        for i in 0..<3 {
            let y = 37 + CGFloat(i) * 35
            rank.rule(y)
            rank.text(14, y + 1, 20, 34, "\(i+1)", 11.5, .medium, Palette.muted)
            names.append(rank.text(34, y + 1, 207, 34, "", 13, .medium))
            readings.append(rank.text(243, y + 1, 105, 34, "", 13, .medium, .labelColor, .right, mono: true))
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
        view.button(15, 506, 136, 32, " 活动监视器", "waveform.path.ecg", Palette.accent) { [weak self] in
            self?.launch("/System/Applications/Utilities/Activity Monitor.app")
        }
        view.button(251, 506, 120, 32, " 系统设置", "gearshape", Palette.accent) { [weak self] in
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
            let box = card(y, 32 + CGFloat(prefs.count) * 36 + 5)
            box.text(14, 4, 314, 26, title, 12, .semibold, Palette.muted)
            for (i, p) in prefs.enumerated() {
                let top = 32 + CGFloat(i) * 36
                if i > 0 { box.rule(top) }
                box.text(14, top, 268, 36, p.title)
                let toggle = box.toggle(313, top + 6, p.title, p.value) { [weak self] v in
                    self?.change?(p, v)
                    self?.refresh()
                }
                if p == .autoAgy || p == .aiBar { bind { d in toggle.isEnabled = d.activity.enabled } }
            }
        }
        group(51, "菜单栏", [.network, .processor, .ram, .aiBar, .compact])
        let panel = card(278, 93)
        panel.text(14, 8, 126, 34, "菜单栏额度")
        let options = NSPopUpButton(frame: NSRect(x: 138, y: 9, width: 215, height: 31), pullsDown: false)
        options.addItems(withTitles: BarQuota.allCases.map(\.title))
        options.target = self
        options.action = #selector(chooseQuota(_:))
        options.setAccessibilityLabel("菜单栏额度")
        panel.addSubview(options)
        panel.rule(46)
        panel.text(14, 51, 132, 34, "菜单栏百分比")
        let percent = NSSegmentedControl(
            labels: ["剩余", "已用"], trackingMode: .selectOne, target: self, action: #selector(choosePercent(_:))
        )
        percent.frame = NSRect(x: 182, y: 54, width: 168, height: 28)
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
        group(381, "独立功能", [.watch, .autoAgy, .floating])
        view.button(12, 532, 118, 32, " 关于与许可", "info.circle", Palette.muted) { [weak self] in
            if let url = Bundle.main.resourceURL?.appendingPathComponent("Notices") {
                self?.closePanel?()
                NSWorkspace.shared.open(url)
            }
        }
        view.button(250, 532, 125, 32, " 退出状态中心", "power", Palette.muted) { NSApp.terminate(nil) }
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
        let bottom = 65 + CGFloat(max(1, jobs.count)) * 42
        let size = NSSize(width: width, height: bottom + 102)
        view.setFrameSize(size)
        preferredContentSize = size
        let box = card(51, bottom - 51)
        if jobs.isEmpty { box.text(14, 6, 330, 42, "点下方「选择服务」，关注当前用户的登录任务", 12.5, .regular, Palette.muted) }
        for (i, job) in jobs.enumerated() {
            let y = 7 + CGFloat(i) * 42
            if i > 0 { box.rule(y) }
            let label = box.text(14, y, 194, 42, job, 12.5, .medium)
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = job
            let value = box.text(211, y, 138, 42, "", 12, .medium, Palette.muted, .right)
            bind { d in
                let s = d.entries[job] ?? (d.loading ? "读取中…" : "未加载或无法读取")
                value.show(s)
                value.textColor =
                    s == "运行中" ? Palette.good : (s.contains("退出码") ? Palette.amber : Palette.muted)
            }
        }
        view.text(17, bottom + 8, 355, 24, "仅显示状态，勾选或取消关注不会启停服务。", 11.5, .regular, Palette.muted)
        view.text(17, bottom + 29, 355, 24, "最多关注 8 项。定时任务未运行可能是正常等待。", 11.5, .regular, Palette.muted)
        let picker = view.button(12, bottom + 55, 106, 32, " 选择服务", "checklist") { [weak self] in
            self?.chooseServices()
        }
        let stamp = view.text(125, bottom + 58, 135, 27, "", 11, .regular, Palette.muted, .center)
        let b = view.button(261, bottom + 55, 112, 32, " 刷新状态", "arrow.clockwise") { [weak self] in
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
