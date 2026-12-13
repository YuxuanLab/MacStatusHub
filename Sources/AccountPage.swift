import AgentSpeedCore
import AppKit

/// Repaint only changed quota rows. Time still invalidates an unchanged reading at
/// its reset boundary, at the cache deadline and when the date label changes.
@MainActor struct QuotaRefreshGate {
    private struct State: Equatable {
        let enabled: Bool
        let selection: BarQuota
        let balance: Balance?
        let extra: ProviderReading?
        let busy: Bool
        let canRefresh: Bool
        let error: String?
    }
    private var previous: State?
    private var evaluated = Date.distantPast
    private var deadline = Date.distantPast
    mutating func needsDisplay(_ kind: SourceKind, _ activity: Activity, at now: Date) -> Bool {
        let codex = kind == .codex
        let ag = kind == .antigravity
        let current = State(
            enabled: activity.enabled, selection: activity.quotaChoice,
            balance: codex ? activity.balance : ag ? activity.geminiBalance : nil,
            extra: activity.extraReadings[kind],
            busy: codex ? activity.refreshing : ag ? activity.agyBusy : activity.checking(kind),
            canRefresh: activity.canRefresh(kind, at: now),
            error: codex ? activity.refreshError : ag ? activity.agyError : activity.extraErrors[kind])
        guard previous != current || now >= deadline || now < evaluated else { return false }
        previous = current
        evaluated = now
        // A minute bounds label staleness on a time-zone change without a new timer.
        var next = now.addingTimeInterval(60)
        func bound(_ date: Date?) {
            if let date, date > now, date < next { next = date }
        }
        if let stamp = current.balance?.stamp ?? current.extra?.stamp {
            bound(stamp.addingTimeInterval(86400))
            bound(stamp.addingTimeInterval(-60))
            bound(Calendar.current.dateInterval(of: .day, for: now)?.end)
        }
        for item in current.balance?.limits ?? [] { bound(item.reset) }
        for item in current.extra?.buckets ?? [] { bound(item.reset) }
        deadline = next
        return true
    }
}

private struct AccountSummary {
    var main = "—"
    var detail = ""
    var note = ""
    var tip: String?
    var choice: BarQuota = .off
    var busy = false
    var warning: String?
}

@MainActor extension Dashboard {
    private func account(_ kind: SourceKind, at now: Date) -> AccountSummary {
        let a = activity
        var row = AccountSummary()
        guard a.enabled else {
            row.detail = "监控已暂停"
            row.note = "可在显示偏好中开启"
            return row
        }
        func updated(_ stamp: Date) -> String {
            "更新于 " + Format.time(stamp, day: !Calendar.current.isDateInToday(stamp))
        }
        func reset(_ date: Date?) -> String {
            date.map { Format.time($0, day: true) + " 重置" } ?? "重置时间未知"
        }
        if kind == .codex || kind == .antigravity {
            let codex = kind == .codex
            let balance = codex ? a.balance : a.geminiBalance
            row.choice =
                codex ? a.quotaChoice.codexCard(balance, at: now) : a.quotaChoice.geminiCard(balance, at: now)
            row.busy = codex ? a.refreshing : a.agyBusy
            row.warning = codex ? a.refreshError : a.agyError
            if let main = row.choice.chosen(codex: a.balance, gemini: a.geminiBalance, now: now), let balance
            {
                row.main = main.label + "剩余 \(main.remaining)%"
                let more = balance.limits.first { $0.minutes != main.minutes && balance.current($0, at: now) }
                row.detail =
                    more.map { "\($0.label)剩余 \($0.remaining)%  ·  " + reset($0.reset) }
                    ?? updated(balance.stamp)
                row.note = main.label + "额度 · " + reset(main.reset)
                row.tip = updated(balance.stamp)
            } else {
                row.detail = "暂无有效额度记录"
                row.note = "可手动刷新"
            }
            return row
        }
        row.busy = a.checking(kind)
        row.warning = a.extraErrors[kind]
        let data = a.extraReadings[kind]
        switch kind {
        case .claudeCode:
            let first: BarQuota = a.quotaChoice == .claudeWeek ? .claudeWeek : .claudeSession
            let second: BarQuota = first == .claudeWeek ? .claudeSession : .claudeWeek
            row.choice =
                data?.choice(first, at: now) == nil && data?.choice(second, at: now) != nil ? second : first
            row.detail = "未找到有效的本地额度缓存"
            row.note = "仅读取 Claude Code 本地缓存"
        case .grokBuild:
            row.choice = .grok
            row.detail = "暂无有效账期记录"
            row.note = "仅读取 Grok Build 本地日志"
        case .gemini:
            row.choice = .geminiCLI
            row.detail = "各模型组中最低的剩余额度"
            row.note = "使用 Gemini CLI 的 Google 登录"
        case .deepseek:
            let amounts = data?.funds(at: now) ?? []
            let preferred = a.quotaChoice.currency ?? "CNY"
            let amount = amounts.first { $0.currency == preferred } ?? amounts.first
            row.choice = (amount?.currency ?? preferred) == "USD" ? .deepSeekUSD : .deepSeekCNY
            row.main = amount?.short ?? "—"
            let other = amounts.first { $0.currency != amount?.currency }
            row.detail =
                other.map { "其他余额  " + $0.short }
                ?? (amounts.isEmpty ? "API 余额 · 按币种显示" : "可用余额 · " + (amount?.currency ?? ""))
            row.note = amounts.isEmpty ? "单次查询，不保存密钥" : (data.map { updated($0.stamp) } ?? "")
            row.tip =
                amounts.isEmpty ? nil : amounts.map { $0.currency + "  " + $0.text }.joined(separator: "\n")
            return row
        default: return row
        }
        if let data, let main = data.choice(row.choice, at: now) {
            row.main = main.label + "剩余 \(main.remaining)%"
            let list = data.available(at: now)
            let others = list.filter { $0 != main }
            row.detail =
                others.isEmpty
                ? updated(data.stamp)
                : others.map { "\($0.label)剩余 \($0.remaining)%" }.joined(separator: "  ·  ")
            row.note = main.label + "额度 · " + reset(main.reset)
            row.tip =
                ([updated(data.stamp)]
                + list.map {
                    "\($0.label)剩余 \($0.remaining)%   " + reset($0.reset)
                }).joined(separator: "\n")
        }
        return row
    }

    func accountsPage() {
        view.text(22, 56, 274, 30, "菜单栏只显示一个账号的额度", 14, .medium, Palette.muted)
        view.button(303, 52, 138, 38, " 选择周期  ›", "slider.horizontal.3") { [weak self] in self?.go(.prefs) }
        let order: [SourceKind] = [.codex, .antigravity, .claudeCode, .grokBuild, .gemini, .deepseek]
        for (i, kind) in order.filter(activity.selection.allows).enumerated() {
            let box = Surface(
                NSRect(x: 14, y: 92 + 110 * CGFloat(i), width: 428, height: 102), Palette.card, 15)
            view.addSubview(box)
            box.addSubview(SourceMark(kind, x: 14, y: 12))
            let name = kind == .antigravity ? "Antigravity" : kind == .deepseek ? "DeepSeek API" : kind.title
            box.text(64, 7, 147, 26, name, 16, .semibold, Palette.ink)
            let value = box.text(212, 6, 156, 28, "—", 15, .semibold, Palette.ink, .right, mono: true)
            let pin = box.button(378, 5, 37, 34, "", "pin", Palette.muted, help: "固定 " + name + " 额度") {
                [weak self] in
                guard let self, self.activity.enabled else { return }
                let choice = self.account(kind, at: Date()).choice
                self.quotaSelection?(choice, self.activity.showUsed)
            }
            pin.identifier = NSUserInterfaceItemIdentifier("account.pin." + kind.rawValue)
            let detail = box.text(64, 32, 347, 24, "", 13.5, .medium, Palette.muted)
            box.rule(60)
            let stamp = box.text(15, 65, 294, 30, "", 13, .medium, Palette.muted)
            let caption = kind == .gemini ? "查询额度" : kind == .deepseek ? "查询余额" : "刷新"
            let button = box.button(
                310, 64, 104, 34, " " + caption, "arrow.clockwise", Palette.accent,
                help: name + " " + caption
            ) { [weak self] in self?.refreshAccount(kind) }
            var selected: Bool?
            var gate = QuotaRefreshGate()
            bind { d in
                let now = Date()
                guard gate.needsDisplay(kind, d.activity, at: now) else { return }
                let row = d.account(kind, at: now)
                let isPinned = d.activity.quotaChoice == row.choice && row.choice != .off
                if selected != isPinned {
                    selected = isPinned
                    pin.image = NSImage(
                        systemSymbolName: isPinned ? "pin.fill" : "pin", accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
                    pin.contentTintColor = isPinned ? Palette.accent : Palette.muted
                    pin.setAccessibilityValue(isPinned ? "已固定" : "未固定")
                }
                pin.isEnabled = d.activity.enabled
                value.show(row.main)
                detail.show(row.detail)
                if detail.toolTip != row.tip {
                    detail.toolTip = row.tip
                    value.toolTip = row.tip
                }
                stamp.show(row.busy ? "查询中…" : row.warning ?? row.note)
                stamp.textColor = row.warning == nil ? Palette.muted : Palette.amber
                button.isEnabled = d.activity.canRefresh(kind, at: now)
            }
        }
        activity.refreshVisibleCaches(accountsOpen: true)
    }

    private func refreshAccount(_ kind: SourceKind) {
        guard activity.enabled else { return }
        switch kind {
        case .codex: activity.refresh()
        case .antigravity: activity.fetchGemini()
        case .grokBuild, .claudeCode: activity.requestReading(kind)
        case .gemini, .deepseek:
            guard let window = view.window, window.attachedSheet == nil else { return }
            let deep = kind == .deepseek
            let dialog = NSAlert()
            dialog.messageText = deep ? "查询 DeepSeek API 余额" : "查询 Gemini CLI 额度"
            dialog.informativeText =
                deep
                ? "仅向 api.deepseek.com 查询余额，不保存密钥。"
                : "使用 Gemini CLI 已登录的账号，向 Google 查询各模型组的剩余额度。不会读取浏览器或自动续期。"
            let confirm = dialog.addButton(withTitle: "仅查询一次")
            dialog.addButton(withTitle: "取消")
            let input = deep ? DeepSeekKeyInput(confirm: confirm) : nil
            if let input {
                dialog.accessoryView = input
                dialog.window.initialFirstResponder = input.field
            }
            dialog.beginSheetModal(for: window) { [weak self] result in
                let confirmed = result == .alertFirstButtonReturn
                let key = input?.finish(confirmed: confirmed)
                guard confirmed, !deep || key != nil, let self, self.activity.enabled else { return }
                self.activity.requestReading(kind, confirmed: true, key: key)
            }
        default: break
        }
    }
}
