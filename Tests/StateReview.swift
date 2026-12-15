import AgentSpeedCore
import AppKit

@MainActor extension HubApp {
    func verifyStateFixes() {
        verifyDeepSeekInput()
        verifyPendingRates()
        verifyWeekRecovery()
        let fixture = Dashboard(activity)
        let oldChoice = activity.quotaChoice
        let oldBalance = activity.geminiBalance
        let now = Date()
        let session = Limit(minutes: 300, used: 8, reset: now.addingTimeInterval(3600))
        let weekly = Limit(minutes: 10080, used: 38, reset: now.addingTimeInterval(86400))
        let both = Balance(stamp: now, limits: [weekly, session], direct: false)
        let five = Balance(stamp: now, limits: [session], direct: false)
        precondition(BarQuota.geminiSession.geminiCard(both, at: now) == .geminiSession)
        precondition(BarQuota.codex.geminiCard(five, at: now) == .geminiSession)
        precondition(BarQuota.geminiWeek.chosen(codex: nil, gemini: five, now: now) == nil)
        let stale = Balance(
            stamp: now.addingTimeInterval(-90000),
            limits: [Limit(minutes: 300, used: 8, reset: nil)], direct: false)
        precondition(BarQuota.geminiSession.chosen(codex: nil, gemini: stale, now: now) == nil)
        var pinned: BarQuota?
        fixture.quotaSelection = { option, _ in pinned = option }
        activity.geminiBalance = both
        activity.quotaChoice = .geminiSession
        fixture.home()
        let views = fixture.view.subviews.flatMap(\.subviews)
        let pin = views.compactMap { $0 as? ActionButton }.first {
            $0.identifier?.rawValue == "pin.antigravity"
        }!
        precondition(
            views.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("5 小时剩余 92%") })
        pin.performClick(nil)
        precondition(pinned == .geminiSession)
        activity.geminiBalance = five
        activity.quotaChoice = .codex
        pinned = nil
        fixture.refresh()
        pin.performClick(nil)
        precondition(pinned == .geminiSession)
        let originalCodex = activity.balance
        activity.balance = both
        activity.quotaChoice = .codexSession
        pinned = nil
        fixture.refresh()
        let codexPin = views.compactMap { $0 as? ActionButton }.first {
            $0.identifier?.rawValue == "pin.codex"
        }!
        codexPin.performClick(nil)
        precondition(pinned == .codexSession)
        var gate = QuotaRefreshGate()
        activity.balance = Balance(
            stamp: now, limits: [Limit(minutes: 300, used: 14, reset: now.addingTimeInterval(2))],
            direct: true)
        precondition(gate.needsDisplay(.codex, activity, at: now))
        precondition(!gate.needsDisplay(.codex, activity, at: now))
        precondition(gate.needsDisplay(.codex, activity, at: now.addingTimeInterval(3)))
        precondition(gate.needsDisplay(.codex, activity, at: now.addingTimeInterval(-1)))
        activity.balance = originalCodex
        activity.geminiBalance = oldBalance
        activity.quotaChoice = oldChoice
        print("PASS Codex 5h pin, unchanged rows, reset boundaries and clock rollback")

        fixture.go(.prefs)
        let toggle = fixture.view.subviews.flatMap(\.subviews).compactMap { $0 as? SegmentSwitch }.first {
            $0.identifier?.rawValue == "pref.floating"
        }!
        let expected: NSControl.StateValue = Pref.floating.value ? .on : .off
        toggle.state = expected == .off ? .on : .off
        fixture.refresh()
        precondition(toggle.state == expected)
        fixture.go(.week)
        precondition(fixture.weekReader.summary?.days.count == 7)
        fixture.weekReader.reset()
        precondition(fixture.weekReader.summary == nil)
        fixture.refresh()
        precondition(fixture.weekReader.summary?.days.count == 7)
        print(
            "PASS Gemini pin 5h/weekly, single valid window, stale data, float preference and open-week recovery."
        )
    }
}

@MainActor extension HubApp {
    /// Exercise every row and menu choice using a scratch controller. No external queries.
    func verifySixSources(_ capture: (String) -> Void) {
        let a = activity
        let saved = (
            a.sources, a.headline, a.sum, a.totalRate, a.quotaChoice, a.extraReadings, a.rateHistory,
            a.started, a.issue, a.showUsed, a.estimated
        )
        defer {
            (
                a.sources, a.headline, a.sum, a.totalRate, a.quotaChoice, a.extraReadings, a.rateHistory,
                a.started, a.issue, a.showUsed, a.estimated
            ) = saved
            dashboard.home()
        }
        a.started = true
        a.estimated = false
        a.issue = nil
        let now = Date()
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let hour = ms + 7_200_000
        let week = ms + 345_600_000
        func sample(_ kind: SourceKind, _ windows: [QuotaWindow]) -> ProviderReading {
            ProviderReading(snapshot: QuotaSnapshot(source: kind, observedMs: ms, windows: windows), at: now)!
        }
        a.extraReadings[.claudeCode] = sample(
            .claudeCode,
            [
                .init(kind: .fiveHour, usedPercent: 22, resetsAtMs: hour),
                .init(kind: .sevenDay, usedPercent: 41, resetsAtMs: week),
            ])
        a.extraReadings[.grokBuild] = sample(
            .grokBuild, [.init(kind: .month, usedPercent: 19, resetsAtMs: week)])
        a.extraReadings[.gemini] = sample(
            .gemini,
            [
                .init(kind: .other, name: "Pro", usedPercent: 63, resetsAtMs: hour),
                .init(kind: .other, name: "Flash", usedPercent: 16, resetsAtMs: hour),
                .init(kind: .other, name: "Flash Lite", usedPercent: 25, resetsAtMs: hour),
            ])
        a.extraReadings[.deepseek] = ProviderReading(
            deepSeek: Data(
                #"{"balance_infos":[{"currency":"CNY","total_balance":"126.80"},{"currency":"USD","total_balance":"5.25"}]}"#
                    .utf8), at: now)
        a.sources = SourceKind.hubList.enumerated().map { i, kind in
            var line = SourceLine(kind: kind, active: true, rate: String(18 + 7 * i), note: "生成中")
            line.totals = TokenTotals(requests: 10, input: 123000, cachedInput: 45000, output: 5000)
            return line
        }
        a.headline = Array(a.sources.prefix(2))
        a.sum = TokenTotals(requests: 60, input: 738000, cachedInput: 270000, output: 30000)
        a.totalRate = 213
        a.rateHistory = RateHistory()
        for t in 0...60 {
            var levels: [SourceKind: Double] = [:]
            for (i, kind) in SourceKind.hubList.enumerated() {
                levels[kind] = Double(18 + 7 * i) + (t == 60 ? 0 : 4 * sin(Double(t + i * 5) / 3))
            }
            a.rateHistory.record(at: now.addingTimeInterval(Double(t - 60)), rates: levels)
        }
        for option in BarQuota.allCases {
            a.quotaChoice = option
            let cols = MenuGraphic.columns(dashboard.sys, a).filter { $0.role == .ai }
            precondition(cols.count == 1 && cols[0].bottom == a.menuQuotaText)
            for run in MenuGraphic.runs(cols[0], 1) {
                precondition(run.x >= 20 && run.x + run.width <= cols[0].width)
            }
        }
        a.quotaChoice = .claudeSession
        a.showUsed = false
        precondition(a.menuQuotaText.contains("78%"))
        dashboard.home()
        precondition(dashboard.preferredContentSize.height == Page.home.height + 2 * Page.compactSource)
        for page in [Page.home, .agents, .usage, .accounts] {
            dashboard.render(page)
            let nodes = dashboard.view.subviews + dashboard.view.subviews.flatMap(\.subviews)
            if page == .accounts {
                let buttons = nodes.compactMap { $0 as? ActionButton }
                precondition(
                    buttons.filter { $0.identifier?.rawValue.hasPrefix("account.pin.") == true }.count == 6)
                let fields = nodes.compactMap { ($0 as? NSTextField)?.stringValue }
                precondition(fields.contains("¥126.80") && fields.contains(where: { $0.contains("37%") }))
            }
            if page == .agents {
                let plots = nodes.compactMap { $0 as? TrendLine }
                precondition(plots.count == 6 && plots.allSatisfy { !$0.shaded })
            }
            capture("six-" + String(describing: page))
        }
        verifyWeekSelector(capture)
        let stopped = Activity()
        #if !PERSONAL
            stopped.previewEnabled = true
            var live = SpeedSnapshot.empty
            live.timestamp = Date()
            live.state = .running
            live.live = Rate(output: 37)
            live.today = TokenTotals(requests: 2, input: 654, cachedInput: 25, output: 112)
            live.sources = [
                SourceStatus(
                    kind: .claudeCode, enabled: true, rootPath: "", available: true, sessionCount: 1,
                    live: Rate(output: 15),
                    today: TokenTotals(requests: 1, input: 500, cachedInput: 20, output: 80), activeAgents: 1),
                SourceStatus(
                    kind: .claudeDesktop, enabled: true, rootPath: "", available: true, sessionCount: 1,
                    live: Rate(output: 22),
                    today: TokenTotals(requests: 1, input: 154, cachedInput: 5, output: 32), activeAgents: 1),
            ]
            stopped.store.publishLive(live)
            stopped.update(live)
            let merged = stopped.sources.first { $0.kind == .claudeCode }
            precondition(merged?.totals == live.today && merged?.rate == "37" && merged?.note == "2 路生成")
            precondition(stopped.rateHistory.points.last?.rates == [.claudeCode: 37])
            precondition(Activity.readingIssue([.malformedLines(1)]) != nil)
            precondition(Activity.readingIssue([.unreadableFiles(2)]) != nil)
            precondition(Activity.readingIssue([.unfinalizedUsage(1)]) != nil)
            precondition(Activity.readingIssue([.malformedLines(0)]) == nil)
            print("PASS Claude Desktop + Code usage, rate and graph aligned, partial records signaled")
            stopped.requestReading(.gemini)
            stopped.requestReading(.deepseek, key: "fixture")
            precondition(!stopped.checking(.gemini) && !stopped.checking(.deepseek))
            stopped.requestReading(.deepseek, confirmed: true, key: "")
            precondition(!stopped.checking(.deepseek) && stopped.extraErrors[.deepseek] != nil)
        #endif
        stopped.extraReadings = a.extraReadings
        stopped.rateHistory = a.rateHistory
        stopped.stop()
        precondition(stopped.extraReadings.isEmpty && stopped.rateHistory.points.isEmpty)
        precondition(stopped.store.liveSnapshot == .empty && stopped.store.snapshot == .empty)
        print(
            "PASS six providers, separate AG/CLI, pin sizes, account rows, chart, pause and compact overview")
    }
}

@MainActor extension HubApp {
    private func verifyWeekSelector(_ capture: (String) -> Void) {
        let old = (activity.snapshotDate, dashboard.weekReader.summary)
        defer { (activity.snapshotDate, dashboard.weekReader.summary) = old }
        let now = Date()
        activity.snapshotDate = now
        var sample = WeekSummary(now: now)
        for i in 0..<6 {
            for (j, kind) in SourceKind.hubList.enumerated() {
                let scale = (i + 2) * (j + 1)
                sample.add(
                    at: sample.days[i].start, now: now, input: scale * 75_000, cachedInput: scale * 49_000,
                    output: scale * 500, requests: scale, source: kind)
            }
        }
        dashboard.weekReader.summary = sample
        dashboard.render(.week)
        let revision = dashboard.weekReader.revision
        let controls = dashboard.view.subviews + dashboard.view.subviews.flatMap(\.subviews)
        let picker = controls.compactMap { $0 as? NSPopUpButton }.first {
            $0.identifier?.rawValue == "week.source"
        }!
        let fields = controls.compactMap { $0 as? NSTextField }
        let exact = controls.compactMap { $0 as? SegmentSwitch }.first!
        precondition(picker.numberOfItems == SourceKind.hubList.count + 1 && picker.indexOfSelectedItem == 0)
        exact.state = .on
        exact.changed(true)
        for index in 0...SourceKind.hubList.count {
            picker.selectItem(at: index)
            picker.sendAction(picker.action, to: picker.target)
            let kind: SourceKind? = index == 0 ? nil : SourceKind.hubList[index - 1]
            let value = sample.filtered(to: kind).sum.total
            let today = index == 0 ? activity.sum.total : activity.sources[index - 1].totals.total
            precondition(fields.contains { $0.stringValue == Format.count(value + today) })
            precondition(fields.contains { $0.stringValue == Format.count(today) })
            precondition(revision == dashboard.weekReader.revision && !dashboard.weekReader.reading)
            if kind == .claudeCode { capture("week-claude") }
        }
        picker.selectItem(at: 0)
        picker.sendAction(picker.action, to: picker.target)
        exact.state = .off
        exact.changed(false)
        print("PASS weekly source picker × 6, total and live rows agree without a rescan.")
    }
}

@MainActor extension HubApp {
    /// Synthetic input only. Never read or overwrite the user's pasteboard.
    func verifyDeepSeekInput() {
        let alert = NSAlert()
        alert.messageText = "查询 DeepSeek API 余额"
        alert.informativeText = "仅向 api.deepseek.com 查询余额，不保存密钥。"
        let confirm = alert.addButton(withTitle: "仅查询一次")
        alert.addButton(withTitle: "取消")
        var reads = 0
        var fake: String?
        let input = DeepSeekKeyInput(confirm: confirm) {
            reads += 1
            return fake
        }
        let field = input.field
        alert.accessoryView = input
        alert.window.initialFirstResponder = field
        alert.layout()
        let window = alert.window
        precondition(!field.frame.intersects(input.pasteButton.frame))
        precondition(input.bounds.contains(field.frame) && input.bounds.contains(input.pasteButton.frame))
        precondition(window.makeFirstResponder(field))
        guard let editor = field.currentEditor() as? NSTextView else { preconditionFailure("No key editor") }
        func send(_ letter: String, _ code: UInt16) -> Bool {
            let key = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: letter,
                charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code)!
            return window.performKeyEquivalent(with: key)
        }
        precondition(reads == 0 && !confirm.isEnabled)
        fake = "  test-A\n"
        precondition(send("v", 9), "sheet failed to route Command-V")
        precondition(editor.string == "test-A" && confirm.isEnabled && reads == 1, "paste and trim")
        precondition(send("a", 0) && editor.selectedRange().length == 6, "Command-A")
        fake = "test-B"
        precondition(send("v", 9) && editor.string == "test-B" && reads == 2)
        editor.setSelectedRange(NSRange(location: 5, length: 1))
        fake = "C"
        precondition(send("v", 9) && editor.string == "test-C" && reads == 3)
        fake = " test-D\r\n"
        input.pasteButton.performClick(nil)
        precondition(
            editor.string == "test-D" && confirm.isEnabled && reads == 4, "paste button replaces key")
        for invalid: String? in [nil, "", "  ", "a\nb", "a b", String(repeating: "x", count: 513)] {
            fake = invalid
            precondition(send("v", 9))
            precondition(!confirm.isEnabled && editor.string == "test-D")
        }
        precondition(
            input.finish(confirmed: true) == nil && editor.string.isEmpty && field.stringValue.isEmpty)
        fake = "test-cancel"
        input.pasteButton.performClick(nil)
        precondition(
            input.finish(confirmed: false) == nil && field.stringValue.isEmpty && editor.string.isEmpty)
        let before = reads
        editor.insertText("test-typed", replacementRange: NSRange(location: 0, length: 0))
        precondition(confirm.isEnabled && input.finish(confirmed: true) == "test-typed" && reads == before)
        precondition(field.stringValue.isEmpty && editor.string.isEmpty)
        fake = " test-once\n"
        precondition(send("v", 9) && input.finish(confirmed: true) == "test-once")
        precondition(!confirm.isEnabled && field.stringValue.isEmpty && editor.string.isEmpty)
        window.makeFirstResponder(nil)
        let idleReads = reads
        precondition(!send("v", 9) && reads == idleReads, "Inactive field must not catch paste")
        input.pasteButton.performClick(nil)
        precondition(input.finish(confirmed: true) == "test-once" && reads == idleReads + 1)
        window.makeFirstResponder(nil)
        print(
            "PASS DeepSeek secure input: paste button, Command-V/A, selection, trim, invalid, cancel, clear and confirm"
        )
    }
}

@MainActor extension HubApp {
    func verifyWeekRecovery() {
        let now = Date()
        let pick = SourceSelection([.codex])
        let reader = WeekReader()
        var good = WeekSummary(now: now)
        good.add(at: good.days[5].start, now: now, output: 100, requests: 1, source: .codex)
        good.add(at: now, now: now, output: 80, requests: 1, source: .codex)
        reader.accept(good, selection: pick, directory: nil, now: now)
        var damaged = WeekSummary(now: now)
        damaged.add(at: now, now: now, output: 10, requests: 1, source: .codex)
        damaged.partial = true
        reader.accept(damaged, selection: pick, directory: nil, now: now)
        precondition(reader.summary?.days.last?.total == 80 && reader.summary?.fallback == true)
        var correction = good
        correction.add(at: good.days[5].start, now: now, output: 25, requests: 1, source: .codex)
        reader.accept(correction, selection: pick, directory: nil, now: now)
        precondition(reader.summary?.days[5].total == 125 && reader.summary?.fallback == false)
        let next = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        var partialNext = WeekSummary(now: next)
        partialNext.partial = true
        reader.accept(partialNext, selection: pick, directory: nil, now: next)
        precondition(reader.summary?.days[5].total == 80 && reader.summary?.days[6].total == 0)
        reader.reset()
        reader.accept(damaged, selection: pick, directory: nil, now: now)
        precondition(reader.summary?.fallback == false && reader.summary?.days[6].total == 10)
        print("PASS verified week, late history, partial recovery, midnight and scope reset")
    }
}

@MainActor extension HubApp {
    private func verifyPendingRates() {
        let a = Activity(selection: SourceSelection([.codex, .antigravity]))
        a.previewEnabled = true
        let now = Date()
        var s = SpeedSnapshot.empty
        s.timestamp = now
        s.state = .running
        for (kind, value) in [(SourceKind.codex, 40.0), (.antigravity, 138.5)] {
            s.agents.append(
                AgentStatus(
                    id: kind.rawValue, source: kind, project: "test", model: "test-model", phase: .generating,
                    isSubagent: false, live: .zero, recentSpeed: value, lastActivity: now))
            s.sources.append(
                SourceStatus(
                    kind: kind, enabled: true, rootPath: "", available: true, sessionCount: 1, live: .zero,
                    today: TokenTotals(requests: 1, input: 5, output: 10), activeAgents: 1))
        }
        a.update(s)
        precondition(a.referenceRate == 178.5 && a.compact.hasPrefix("参考 ") && a.compact.hasSuffix(" t/s"))
        precondition(a.sources.allSatisfy { $0.reference != nil && $0.rate != nil && $0.note.contains("参考") })
        precondition(a.rateHistory.points.isEmpty && a.totalRate == 0)
        let dashboard = Dashboard(a)
        dashboard.home()
        dashboard.render(.agents)
        precondition(
            dashboard.view.subviews.flatMap(\.subviews).compactMap { ($0 as? NSTextField)?.stringValue }
                .contains("近期参考速度"))
        s.live = Rate(output: 40)
        s.sources[0].live = s.live
        s.agents[0].live = s.live
        s.agents[0].inFlightSince = now
        a.update(s)
        dashboard.refresh()
        precondition(a.referenceRate == nil && a.compact == "40 t/s" && a.sources[1].reference == 138.5)
        precondition(a.rateHistory.points.last?.rates == [.codex: 40])
        s.live = .zero
        s.sources[0].live = .zero
        s.agents[0].live = .zero
        s.agents[0].phase = .tools
        s.sources[0].activeAgents = 0
        s.agents[1].phase = .idle
        s.sources[1].activeAgents = 0
        s.timestamp = now.addingTimeInterval(5)
        a.update(s)
        precondition(
            a.referenceRate == 40 && a.sources[0].note.contains("工具") && a.sources[1].reference == nil)
        s.agents[0].recentSpeed = nil
        a.update(s)
        precondition(a.referenceRate == nil && a.sources[0].rate == nil)
        s.agents[0].recentSpeed = 40
        s.timestamp = now.addingTimeInterval(301)
        a.update(s)
        precondition(a.referenceRate == nil && !a.compact.contains("参考"))
        s.agents[0].phase = .idle
        a.update(s)
        precondition(a.compact == "空闲")
        a.stop()
        print(
            "PASS waiting pair, mixed live/reference, tool execution, graph exclusion, no sample, expiry and idle"
        )
    }
}
