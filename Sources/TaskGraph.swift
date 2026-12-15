import AgentSpeedCore
import AppKit

@MainActor extension Dashboard {
    func agentsPage() {
        let graph = TaskGraph(groups: activity.selection.groups)
        view.addSubview(graph)
        bind { d in graph.update(d.activity) }
        agentList(y: Page.listTop(activity.selection.groups.count), all: true)
        view.text(
            22, view.bounds.height - 37, 412, 29, "≈ 表示估算。近期参考速度不计入实时曲线。", 13.5, .regular, Palette.muted)
    }
}

@MainActor final class TaskGraph: Surface {
    private var plots = [SourceKind: TrendLine]()
    private var legend = [SourceKind: NSTextField]()
    private var labels = [NSTextField]()
    private var lastPoint: RateHistory.Point?
    private var lastSecond = -1
    private var rateTitle: NSTextField!
    private var rate: NSTextField!
    private var total: NSTextField!
    private var empty: NSTextField!
    init(groups: [SourceKind]) {
        super.init(
            NSRect(
                x: 14, y: Page.header, width: Page.width - 28,
                height: Page.listTop(groups.count) - Page.header - 12),
            Palette.card, 17)
        rateTitle = text(16, 10, 210, 24, "总输出速度", 14, .medium, Palette.muted)
        rate = text(16, 34, 232, 40, "", 28, .semibold, Palette.ink, .left, mono: true)
        text(256, 10, 156, 24, "近 1 分钟", 14, .medium, Palette.muted, .right)
        total = text(243, 39, 169, 30, "", 13.5, .medium, Palette.muted, .right)
        for i in 0...4 {
            let y = 87 + CGFloat(i) * 31
            labels.append(text(4, y - 11, 41, 22, "", 11.5, .medium, Palette.muted, .right, mono: true))
            addSubview(Surface(NSRect(x: 53, y: y, width: 357, height: 0.5), Palette.line))
        }
        text(49, 215, 105, 22, "60 秒前", 12, .medium, Palette.muted)
        text(159, 215, 144, 22, "30 秒前", 12, .medium, Palette.muted, .center)
        text(337, 215, 74, 22, "现在", 12, .medium, Palette.muted, .right)
        for (index, kind) in groups.enumerated() {
            let tint = Palette.color(kind)
            let line = TrendLine(NSRect(x: 50, y: 84, width: 363, height: 130), tint: tint)
            plots[kind] = line
            addSubview(line)
            let x = 16 + CGFloat(index % 3) * 134
            let y = 240 + CGFloat(index / 3) * 23
            legend[kind] = text(x, y, 130, 23, "●  " + kind.compactTitle, 13, .semibold, tint)
        }
        empty = text(53, 116, 356, 35, "", 14, .medium, Palette.muted, .center)
    }
    required init?(coder: NSCoder) { fatalError() }
    func update(_ activity: Activity) {
        if let reference = activity.referenceRate {
            rateTitle.show("近期参考速度")
            rate.show(Format.speed(reference) + " tok/s")
        } else {
            rateTitle.show("总输出速度")
            rate.show(activity.totalRate > 0 ? activity.speedLabel + " tok/s" : activity.speedLabel)
        }
        total.show(
            activity.started && activity.enabled ? "今日 " + Format.count(activity.sum.requests) + " 次调用" : "")
        let time = Date()
        let history = activity.rateHistory.points
        let second = Int(time.timeIntervalSinceReferenceDate)
        guard lastSecond != second || history.last != lastPoint else { return }
        let end = max(time, history.last?.date ?? time)
        lastPoint = history.last
        lastSecond = second
        let points = history.filter { end.timeIntervalSince($0.date) <= 60 }
        let maxRate = points.lazy.compactMap { $0.rates.values.max() }.max() ?? 0
        let step = max(1, pow(10.0, floor(log10(max(1, maxRate / 4)))))
        let peak = max(4, ceil(maxRate / (4 * step)) * 4 * step)
        for (i, label) in labels.enumerated() {
            let n = peak * Double(4 - i) / 4
            label.show(maxRate > 0 ? (n < 1_000 ? String(format: "%.0f", n) : Format.speed(n)) : "")
        }
        let active = Set(points.flatMap { $0.rates.keys })
        for (kind, line) in plots {
            line.shaded = active.count <= 2
            let values: [TrendLine.Sample] = points.map { ($0.date, $0.rates[kind]) }
            let present = active.contains(kind)
            line.isHidden = !present
            legend[kind]?.textColor = present ? Palette.color(kind) : Palette.muted
            if present { line.update(values, through: end, peak: peak) }
        }
        empty.show(!activity.enabled ? "AI 监控已暂停" : (maxRate > 0 ? "" : "等待本机输出速度记录"))
    }
}
