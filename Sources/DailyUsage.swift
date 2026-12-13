import AgentSpeedCore
import AppKit

/// These are display values only. Keep the original totals, including cached input.
struct InputBreakdown: Equatable {
    let reused: Int
    let rest: Int
    let fraction: Double?
    init?(input: Int, cached: Int) {
        guard input >= 0, cached >= 0, cached <= input else { return nil }
        reused = cached
        rest = input - cached
        fraction = input > 0 ? Double(cached) / Double(input) : nil
    }
}

enum UsageNumber {
    static func tokens(_ n: Int, exact: Bool) -> String {
        guard n >= 0 else { return "—" }
        guard !exact && n >= 10_000 else { return Format.count(n) }
        let yi = n >= 99_999_950
        // Use integer hundredths so that ties always round up, including 10,250 → 1.03 万.
        let step = yi ? 1_000_000 : 100
        let scaled = n / step + (n % step >= step / 2 ? 1 : 0)
        let fraction = scaled % 100
        var digits = String(scaled / 100)
        if fraction > 0 {
            digits += "." + (fraction < 10 ? "0" : "") + String(fraction)
            if fraction % 10 == 0 { digits.removeLast() }
        }
        return digits + (yi ? " 亿" : " 万")
    }

    static func percent(_ fraction: Double?) -> String {
        guard let fraction else { return "—" }
        if fraction <= 0 { return "0%" }
        if fraction >= 1 { return "100%" }
        if fraction < 0.0001 { return "<0.01%" }
        if fraction > 0.9999 { return ">99.99%" }
        return String(format: "%.2f%%", fraction * 100)
    }
}

/// A cache hit is reuse, not a warning. Draw the two parts on a single common scale.
@MainActor final class InputBar: Surface {
    var reused: Double? { didSet { if oldValue != reused { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let reused else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: corner, yRadius: corner).addClip()
        Palette.accent.setFill()
        bounds.fill()
        Palette.reuse.setFill()
        NSRect(x: 0, y: 0, width: bounds.width * reused, height: bounds.height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

@MainActor struct UsageSnapshot: Equatable {
    struct Row: Equatable {
        let totals: TokenTotals
        let unavailable: Bool
    }
    let total: TokenTotals
    let rows: [Row]
    let enabled: Bool
    let ready: Bool
    let issue: String?

    init(_ activity: Activity) {
        enabled = activity.enabled
        ready = activity.started
        issue = activity.issue
        total = activity.sum
        rows = activity.selection.groups.map { key in
            guard let line = activity.sources.first(where: { $0.kind == key }) else {
                return Row(totals: .zero, unavailable: true)
            }
            return Row(totals: line.totals, unavailable: line.note == "暂无本机记录" && line.totals == .zero)
        }
    }
}

@MainActor final class DailyUsageView: Surface {
    private struct RowLabels {
        let requests: NSTextField
        let input: NSTextField
        let output: NSTextField
    }
    private let rounding: NSTextField
    private let total: NSTextField
    private let requests: NSTextField
    private let caption: NSTextField
    private let input: NSTextField
    private let bar: InputBar
    private let reused: NSTextField
    private let remaining: NSTextField
    private let hitRate: NSTextField
    private let otherRate: NSTextField
    private let explanation: NSTextField
    private var rowLabels = [RowLabels]()
    private var last: UsageSnapshot?
    private(set) var exact = false

    init(
        frame: NSRect, groups: [SourceKind], initiallyExact: Bool, exactChanged: @escaping (Bool) -> Void,
        back: @escaping () -> Void, preferences: @escaping () -> Void
    ) {
        exact = initiallyExact
        let header = InstrumentPanel(NSRect(x: 0, y: 0, width: frame.width, height: 166), .clear, 21)
        let body = Surface(NSRect(x: 0, y: 166, width: frame.width, height: frame.height - 166), .clear)
        header.button(12, 8, 40, 38, "", "chevron.left", Palette.ink, help: "返回", back)
        header.text(56, 8, 150, 38, "今日用量", 18, .semibold, Palette.ink)
        header.text(212, 8, 173, 38, "本机 · 00:00 至今", 13.5, .medium, Palette.muted, .right)
        header.button(398, 8, 40, 38, "", "slider.horizontal.3", Palette.ink, help: "显示偏好", preferences)
        header.text(22, 56, 215, 23, "总用量（Token）", 14, .medium, Palette.good).toolTip =
            "总用量等于输入加输出。缓存复用已包含在输入中，推理已包含在输出中。"
        header.text(266, 56, 165, 23, "模型请求（次）", 14, .medium, Palette.accent)
        total = header.text(21, 78, 232, 42, "—", 29, .semibold, Palette.ink, .left, mono: true)
        requests = header.text(265, 78, 166, 42, "—", 29, .semibold, Palette.ink, .left, mono: true)
        caption = header.text(22, 126, 412, 26, "", 13.5, .regular, Palette.muted)
        body.text(22, 8, 93, 34, "各应用明细", 16, .semibold, Palette.ink)
        rounding = body.text(117, 8, 152, 34, "简写已四舍五入", 13, .regular, Palette.muted)
        body.text(279, 8, 88, 34, "完整数字", 13.5, .medium, Palette.muted, .right)
        body.text(22, 46, 117, 24, "来源", 13, .medium, Palette.muted)
        body.text(143, 46, 65, 24, "请求次数", 13, .medium, Palette.muted, .right)
        body.text(217, 46, 100, 24, "输入 Token", 13, .medium, Palette.muted, .right)
        body.text(326, 46, 108, 24, "输出 Token", 13, .medium, Palette.muted, .right)
        for (i, kind) in groups.enumerated() {
            let y = 74 + CGFloat(i) * 46
            let mark = SourceMark(kind, x: 22, y: y + 8)
            let nativeBounds = mark.bounds
            mark.frame = NSRect(x: 22, y: y + 8, width: 30, height: 30)
            mark.bounds = nativeBounds
            body.addSubview(mark)
            body.text(62, y, 86, 46, kind.compactTitle, 14, .medium, Palette.ink).toolTip = kind.usageHelp
            rowLabels.append(
                RowLabels(
                    requests: body.text(151, y, 57, 46, "", 14, .medium, Palette.muted, .right, mono: true),
                    input: body.text(214, y, 103, 46, "", 14, .medium, Palette.ink, .right, mono: true),
                    output: body.text(324, y, 110, 46, "", 14, .semibold, Palette.ink, .right, mono: true)))
        }
        let offset = CGFloat(groups.count - 4) * 46
        body.rule(offset + 268, 22)
        body.text(22, offset + 279, 150, 32, "输入构成", 16, .semibold, Palette.ink)
        input = body.text(173, offset + 279, 261, 32, "", 15, .semibold, Palette.ink, .right, mono: true)
        bar = InputBar(NSRect(x: 22, y: offset + 319, width: 412, height: 8), Palette.line, 4)
        body.addSubview(bar)
        for (i, title) in ["缓存复用", "其余输入"].enumerated() {
            let y = offset + 335 + CGFloat(i) * 27
            body.addSubview(
                Surface(
                    NSRect(x: 22, y: y + 9, width: 9, height: 9), i == 0 ? Palette.reuse : Palette.accent, 4.5
                )
            )
            body.text(40, y, 82, 27, title, 14, .medium, Palette.ink)
        }
        hitRate = body.text(125, offset + 335, 83, 27, "", 14, .medium, Palette.reuse, .right, mono: true)
        otherRate = body.text(125, offset + 362, 83, 27, "", 14, .medium, Palette.accent, .right, mono: true)
        reused = body.text(226, offset + 335, 208, 27, "", 14, .medium, Palette.ink, .right, mono: true)
        remaining = body.text(226, offset + 362, 208, 27, "", 14, .medium, Palette.ink, .right, mono: true)
        explanation = body.text(22, offset + 397, 412, 23, "", 13.5, .regular, Palette.muted)
        body.text(22, offset + 420, 412, 23, "缓存已含在输入里。总量按原数相加后再取整。", 13.5, .regular, Palette.muted)
        super.init(frame, .clear)
        addSubview(header)
        addSubview(body)
        body.toggle(394, 13, "显示完整 Token 数字", exact) { [weak self] enabled in
            self?.setExact(enabled)
            exactChanged(enabled)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setExact(_ flag: Bool) {
        exact = flag
        if let last { paint(last) }
    }

    func refresh(_ snapshot: UsageSnapshot) {
        guard last != snapshot else { return }
        last = snapshot
        paint(snapshot)
    }

    private func paint(_ data: UsageSnapshot) {
        let show = data.enabled && data.ready
        let totals = data.total
        rounding.isHidden = exact || !show || max(totals.input, totals.output) < 10_000
        let split = show ? InputBreakdown(input: totals.input, cached: totals.cachedInput) : nil
        let status = !data.enabled ? "已暂停" : !data.ready ? "读取中" : ""
        func count(_ field: NSTextField, _ n: Int?, suffix: String = "") {
            guard let n, n >= 0 else {
                field.show("—")
                field.toolTip = nil
                return
            }
            let full = Format.count(n) + suffix
            let shown = UsageNumber.tokens(n, exact: exact) + suffix
            field.show(shown)
            field.toolTip = full == shown ? nil : full
        }
        count(total, show ? totals.total : nil)
        total.font = .monospacedDigitSystemFont(
            ofSize: exact && totals.total >= 10_000_000_000 ? 20 : 29, weight: .semibold)
        requests.show(show ? Format.count(totals.requests) : "—")
        caption.textColor = data.issue == nil ? Palette.muted : Palette.amber
        if !data.enabled {
            caption.show("AI 监控已暂停，可在显示偏好中恢复。")
        } else if !data.ready {
            caption.show("正在读取今天的本机记录…")
        } else if let issue = data.issue {
            caption.show(issue == DayGuard.notice ? issue : issue + "，这里只统计已读到的部分。")
        } else if totals == .zero {
            caption.show("今天还没有读到模型用量记录。")
        } else {
            let inText = UsageNumber.tokens(totals.input, exact: exact)
            let outText = UsageNumber.tokens(totals.output, exact: exact)
            caption.show("输入 \(inText)   ＋   输出 \(outText)")
        }
        for (row, labels) in zip(data.rows, rowLabels) {
            let available = show && !row.unavailable
            labels.requests.show(available ? Format.count(row.totals.requests) : "—")
            count(labels.input, available ? row.totals.input : nil)
            count(labels.output, available ? row.totals.output : nil)
            if !available { labels.output.show(show ? "暂无记录" : status) }
        }
        count(input, show ? totals.input : nil, suffix: " Token")
        bar.reused = split?.fraction
        hitRate.show(UsageNumber.percent(split?.fraction))
        otherRate.show(UsageNumber.percent(split?.fraction.map { 1 - $0 }))
        count(reused, split?.reused, suffix: " Token")
        count(remaining, split?.rest, suffix: " Token")
        explanation.show(show && split == nil ? "缓存数据异常，暂时无法拆分输入。" : "每次请求都可能重新读取对话历史、文件和工具结果。")
    }
}
