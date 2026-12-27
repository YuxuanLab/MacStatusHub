import AgentSpeedCore
import Foundation

extension SourceKind {
    static let hubList: [SourceKind] = [.codex, .antigravity, .deepseek, .grokBuild, .claudeCode, .gemini]
    static let secondary = Array(hubList.dropFirst(2))
    // The same project directory can contain both Claude Code and desktop-originated
    // coding sessions. Group usage, but never treat a CLI quota as a desktop entitlement.
    static let monitored = Set(hubList + [.claudeDesktop])
    var usageGroup: SourceKind { self == .claudeDesktop ? .claudeCode : self }
    var usageTitle: String { self == .claudeCode ? "Claude" : title }
    var usageHelp: String { self == .claudeCode ? "Claude Code 和桌面端写入本机的编程会话" : title }
    var compactTitle: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .claudeCode: return "Claude"
        default: return title
        }
    }
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .deepseek: return "DeepSeek"
        case .grokBuild: return "Grok Build"
        case .gemini: return "Gemini CLI"
        case .claudeCode: return "Claude Code"
        default: return rawValue
        }
    }
    var symbol: String {
        switch self {
        case .codex: return "terminal"
        case .antigravity: return "sparkles"
        case .deepseek: return "waveform"
        case .grokBuild: return "cube"
        case .claudeCode: return "sun.max.fill"
        case .gemini: return "diamond.fill"
        default: return "cpu"
        }
    }
}
// Keep live and weekly counts on the same roots. A session moved to the
// archive retains its original response keys and uses the shared deduper.
enum HubInputs {
    static var current: MonitorConfiguration { configuration(.current) }
    static func configuration(_ selection: SourceSelection) -> MonitorConfiguration {
        let path = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? ""
        let home =
            path.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            : URL(fileURLWithPath: path, isDirectory: true)
        var config = MonitorConfiguration(enabledSources: selection.monitored)
        config.collectsToolMetrics = false
        config.usageCacheDirectory = UsageCache.directory(selection)
        return selection.allows(.codex) ? includingArchive(config, home: home) : config
    }
    static func includingArchive(_ config: MonitorConfiguration, home: URL) -> MonitorConfiguration {
        var updated = config
        let archive = home.appendingPathComponent("archived_sessions", isDirectory: true)
        let location = DataLocation.path(archive.path)
        if !updated.locations[.codex].contains(location) { updated.locations[.codex].append(location) }
        return updated
    }
}

extension TokenTotals {
    fileprivate mutating func combine(_ next: TokenTotals) {
        func sum(_ left: Int, _ right: Int) -> Int {
            let (result, overflow) = left.addingReportingOverflow(right)
            return overflow ? Int.max / 2 : min(Int.max / 2, max(0, result))
        }
        requests = sum(requests, next.requests)
        input = sum(input, next.input)
        cachedInput = sum(cachedInput, next.cachedInput)
        cacheWriteInput = sum(cacheWriteInput, next.cacheWriteInput)
        output = sum(output, next.output)
        reasoning = sum(reasoning, next.reasoning)
    }
}

struct SourceLine: Equatable {
    let kind: SourceKind
    var model: String?
    var active = false
    var rate: String?
    var reference: Double?
    var note = "空闲"
    var totals = TokenTotals()
    var last: Date?
    var details: String { [model, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
}

@MainActor final class Activity {
    let store = SpeedStore()
    let dayGuard = DayGuard()
    private(set) var selection: SourceSelection
    var config: MonitorConfiguration { HubInputs.configuration(selection) }
    private(set) lazy var monitor = LiveMonitor(store: store, configuration: config)
    var rateHistory = RateHistory()
    var onUpdate: (() -> Void)?
    var sources: [SourceLine]

    init(selection: SourceSelection = .current) {
        self.selection = selection
        sources = selection.groups.map { SourceLine(kind: $0) }
    }

    /// A single restart after Apply. No reads start when the master switch is off.
    func setSources(_ next: SourceSelection) {
        guard next != selection, !next.groups.isEmpty else { return }
        let resume = monitor.isRunning
        let saved = (balance, loginStamp, geminiBalance, agyAttempt, extraReadings)
        stop()
        selection = next
        monitor = LiveMonitor(store: store, configuration: config)
        if next.allows(.codex) { (balance, loginStamp) = (saved.0, saved.1) }
        if next.allows(.antigravity) { (geminiBalance, agyAttempt) = (saved.2, saved.3) }
        extraReadings = saved.4.filter { next.allows($0.key) }
        sources = next.groups.map { SourceLine(kind: $0, note: "监控已暂停") }
        headline = Array(sources.prefix(2))
        if resume { start() }
    }
    var headline: [SourceLine] = []
    var sum = TokenTotals()
    var snapshotDate = Date.distantPast
    var totalRate: Double = 0
    // Historical hints are display-only. Never add them to live traffic,
    // pass them to the trend chart, or enable the faster sampling timer.
    var referenceRate: Double? {
        guard enabled, started, totalRate == 0 else { return nil }
        let sum = sources.reduce(0.0) { $0 + ($1.reference ?? 0) }
        return sum.isFinite && sum > 0 ? sum : nil
    }
    var estimated = false
    var started = false
    var issue: String?
    var balance: Balance?
    var geminiBalance: Balance?
    var agyBusy = false
    var agyError: String?
    #if CHECKS && !PERSONAL
        var quotaChoice = BarQuota.codex
        var showUsed = false
    #else
        var quotaChoice =
            BarQuota(rawValue: UserDefaults.standard.string(forKey: "quotaChoice") ?? "") ?? .codex
        var showUsed = UserDefaults.standard.bool(forKey: "quotaShowUsed")
    #endif
    private var agyAttempt = Date.distantPast
    private var generation = 0
    private var lastAGUsage: Int?
    private var agyHasActivity = false
    private lazy var agy = AgyUsageReport(
        home: FileManager.default.homeDirectoryForCurrentUser, variables: QueryEnvironment.values())
    var menuLimit: Limit? { quotaChoice.chosen(codex: balance, gemini: geminiBalance, now: Date()) }
    var extraReadings = [SourceKind: ProviderReading]()
    private(set) var extraErrors = [SourceKind: String]()
    private var pending = [SourceKind: Task<Void, Never>]()
    private var silentReads = Set<SourceKind>()
    private var attempts = [SourceKind: Date]()
    private var lastGoogleCheck = Date.distantPast
    private var googleCheck: Task<Void, Never>?
    var menuQuotaText: String {
        guard selection.allowsQuota(quotaChoice) else { return "" }
        if let source = quotaChoice.source, source != .codex && source != .antigravity {
            return quotaChoice.extraLabel(extraReadings[source], at: Date(), used: showUsed)
        }
        return quotaChoice.label(menuLimit, used: showUsed)
    }
    func checking(_ source: SourceKind) -> Bool { pending[source] != nil && !silentReads.contains(source) }
    func canRefresh(_ source: SourceKind, at now: Date) -> Bool {
        guard enabled, selection.allows(source) else { return false }
        switch source {
        case .codex: return !refreshing && (now >= lockout || lockout.timeIntervalSince(now) > 4)
        case .antigravity: return !agyBusy && !(0..<8).contains(now.timeIntervalSince(agyAttempt))
        default: return !checking(source)
        }
    }
    func refreshVisibleCaches(accountsOpen: Bool) {
        #if !CHECKS
            guard enabled else { return }
            let now = Date()
            for kind in [SourceKind.claudeCode, .grokBuild]
            where selection.allows(kind) && (accountsOpen || quotaChoice.source == kind) {
                let elapsed = now.timeIntervalSince(attempts[kind] ?? .distantPast)
                if elapsed < 0 || elapsed >= 60 { requestReading(kind, automatic: true) }
            }
            // Check metadata only after a user-initiated reading, never the credential contents.
            if accountsOpen || quotaChoice == .geminiCLI, let revision = extraReadings[.gemini]?.revision,
                !checking(.gemini), googleCheck == nil, abs(now.timeIntervalSince(lastGoogleCheck)) >= 5
            {
                lastGoogleCheck = now
                googleCheck = Task { [weak self] in
                    let current = await ProviderReader.currentGoogleRevision()
                    guard !Task.isCancelled, let self else { return }
                    self.googleCheck = nil
                    self.invalidateGoogleIfChanged(previous: revision, current: current)
                }
            }
        #endif
    }
    func invalidateGoogleIfChanged(previous: QuotaFileRevision, current: QuotaFileRevision?) {
        guard previous != current, extraReadings[.gemini]?.revision == previous, !checking(.gemini) else {
            return
        }
        extraReadings[.gemini] = nil
        extraErrors[.gemini] = "登录文件已变化，请重新查询"
        onUpdate?()
    }
    func requestReading(
        _ source: SourceKind, confirmed: Bool = false, key: String? = nil, automatic: Bool = false
    ) {
        guard enabled, pending[source] == nil, selection.secondary.contains(source) else { return }
        if (source == .gemini || source == .deepseek) && !confirmed { return }
        if source == .deepseek && key?.isEmpty != false {
            extraErrors[source] = "请输入本次查询的 API Key"
            onUpdate?()
            return
        }
        attempts[source] = Date()
        extraErrors[source] = nil
        let epoch = generation
        if automatic { silentReads.insert(source) }
        let previous = automatic ? extraReadings[source] : nil
        pending[source] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            var snapshot: ProviderReading?
            var message: String?
            do {
                switch source {
                case .gemini: snapshot = try await ProviderReader.google()
                case .deepseek:
                    guard let key else { return }
                    snapshot = try await BalanceTransport.deepSeek(key: key)
                default: snapshot = await ProviderReader.cache(source, at: Date(), reusing: previous)
                }
            } catch ProviderFailure.missingLogin {
                message = "未找到 Gemini CLI 登录，请先登录"
            } catch ProviderFailure.loginChanged {
                message = "登录文件已变化，请重新查询"
            } catch ProviderFailure.rejected { message = "密钥未通过验证" } catch ProviderFailure.invalid {
                message = "请检查密钥或接口返回格式"
            } catch { message = source == .gemini ? "未取得额度，请检查 Gemini CLI 登录或网络" : "余额查询失败，请检查网络" }
            guard let self, !Task.isCancelled, epoch == self.generation, self.enabled else { return }
            self.pending[source] = nil
            self.silentReads.remove(source)
            if automatic && self.extraReadings[source] == snapshot && message == nil { return }
            if source == .gemini { self.lastGoogleCheck = Date() }
            self.extraReadings[source] = snapshot
            self.extraErrors[source] = message
            self.onUpdate?()
        }
        if !automatic { onUpdate?() }
    }
    var geminiWeek: Limit? { BarQuota.geminiWeek.chosen(codex: nil, gemini: geminiBalance, now: Date()) }
    var geminiFive: Limit? { BarQuota.geminiSession.chosen(codex: nil, gemini: geminiBalance, now: Date()) }
    func select(_ pick: BarQuota, used: Bool) {
        quotaChoice = pick
        showUsed = used
        UserDefaults.standard.set(pick.rawValue, forKey: "quotaChoice")
        UserDefaults.standard.set(used, forKey: "quotaShowUsed")
        if pick.usesGemini { updateGeminiIfDue(visible: true) }
        onUpdate?()
    }
    func updateGeminiIfDue(visible: Bool) {
        guard enabled, selection.allows(.antigravity), Pref.autoAgy.value, !agyBusy else { return }
        let now = Date()
        let since = now.timeIntervalSince(agyAttempt)
        guard since > 120 || since < 0 else { return }
        let age = geminiBalance.map { now.timeIntervalSince($0.stamp) } ?? .infinity
        let visibleOrPinned = visible || quotaChoice.usesGemini
        if (visibleOrPinned && (age > 900 || geminiWeek == nil && geminiFive == nil))
            || (agyHasActivity && since > 300)
        {
            fetchGemini()
        }
    }
    func fetchGemini() {
        guard canRefresh(.antigravity, at: Date()) else { return }
        let generation = self.generation
        agyBusy = true
        agyAttempt = Date()
        agyError = nil
        onUpdate?()
        let reporter = agy
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let available = reporter.available()
            let response = available ? reporter.report() : nil
            let reading = response.flatMap {
                Balance.gemini($0.windows, at: Date(timeIntervalSince1970: Double($0.observedMs) / 1000))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.agyBusy = false
                guard generation == self.generation, self.enabled else { return }
                if let reading {
                    self.geminiBalance = reading
                    self.agyError = nil
                    self.agyHasActivity = false
                } else {
                    self.agyError = available ? "未取得额度，请检查登录" : "未找到 agy"
                }
                self.onUpdate?()
            }
        }
    }
    var refreshing = false
    var refreshError: String?
    private var token: UUID?
    private var loginStamp: QuotaFileRevision?
    private var lastCheck = Date.distantPast
    private var lockout = Date.distantPast
    private var codexAttempt = Date.distantPast
    private var authFile: URL { QuotaSignIn.codexFile }
    #if CHECKS
        var previewEnabled = false
        var enabled: Bool { previewEnabled || monitor.isRunning }
    #else
        var enabled: Bool { monitor.isRunning }
    #endif
    var limit: Limit? { balance?.best(at: Date()) }
    var speedLabel: String {
        guard enabled else { return "已停用" }
        if !started { return "读取中" }
        if totalRate > 0 { return (estimated ? "≈" : "") + Format.speed(totalRate) }
        if let referenceRate { return "参考 " + Format.speed(referenceRate) }
        if sources.contains(where: { $0.active }) { return "等待中" }
        return "空闲"
    }
    var compact: String {
        totalRate > 0 || referenceRate != nil ? speedLabel + " t/s" : speedLabel
    }
    func start() {
        if token == nil {
            token = store.addLiveListener { [weak self] s in self?.update(s) }
        }
        guard !monitor.isRunning, !selection.groups.isEmpty else { return }
        let settings = config
        monitor.update(configuration: settings)
        dayGuard.begin(selection, directory: settings.usageCacheDirectory)
        started = false
        lastCheck = .distantPast
        sources = selection.groups.map { SourceLine(kind: $0, note: "读取中") }
        headline = Array(sources.prefix(2))
        monitor.start()
    }
    func stop() {
        dayGuard.reset()
        rateHistory = RateHistory()
        monitor.stop()
        if let token {
            store.removeLiveListener(token)
            self.token = nil
        }
        store.publishLive(.empty)
        totalRate = 0
        started = false
        estimated = false
        sources = selection.groups.map { SourceLine(kind: $0, note: "监控已暂停") }
        headline = Array(sources.prefix(2))
        issue = nil
        snapshotDate = .distantPast
        sum = TokenTotals()
        balance = nil
        generation += 1
        for task in pending.values { task.cancel() }
        pending.removeAll()
        silentReads.removeAll()
        attempts.removeAll()
        googleCheck?.cancel()
        googleCheck = nil
        lastGoogleCheck = .distantPast
        extraReadings.removeAll()
        extraErrors.removeAll()
        loginStamp = nil
        refreshError = nil
        agyError = nil
        geminiBalance = nil
        agyAttempt = .distantPast
        lastAGUsage = nil
        agyHasActivity = false
    }
    // Compare only file metadata; credentials never need to enter the UI process.
    private func authStamp() -> QuotaFileRevision? { QuotaFileRevision(authFile) }
    static func readingIssue(_ warnings: [MonitorWarning]) -> String? {
        var pending = false
        for alert in warnings {
            switch alert {
            case .partialHistory, .unsupportedFormat: return "今日记录不完整"
            case .unreadableFiles(let n), .malformedLines(let n):
                if n > 0 { return "今日记录不完整" }
            case .unfinalizedUsage(let n):
                if n > 0 { pending = true }
            }
        }
        return pending ? "部分输出尚未结算" : nil
    }

    func update(_ snap: SpeedSnapshot) {
        guard enabled else { return }
        if case .starting = snap.state { return }
        started = true
        let now = Date()
        if selection.allows(.codex) && abs(now.timeIntervalSince(lastCheck)) > 5 {
            let stamp = authStamp()
            if stamp != loginStamp {
                balance = nil
                refreshError = nil
                loginStamp = stamp
                codexAttempt = .distantPast
            }
            lastCheck = now
        }
        if selection.allows(.codex), let q = snap.codexQuota, let new = Balance.from(q), let loginStamp,
            new.stamp >= loginStamp.modified, new.stamp <= now.addingTimeInterval(60),
            new.best(at: now) != nil, balance?.acceptsLocal(new, at: now) ?? true
        {
            balance = new
            refreshError = nil
        }
        totalRate = snap.live.output
        estimated = snap.liveEstimatedShare > 0
        snapshotDate = snap.timestamp
        sum = snap.today
        issue = snap.state == .noSources ? "找不到已选来源的本机记录" : Self.readingIssue(snap.warnings)
        let agents = Dictionary(grouping: snap.agents, by: { $0.source.usageGroup })
        let desktop = snap.sources.first { $0.kind == .claudeDesktop && $0.enabled }
        var observed: [SourceKind: Double] = [:]
        sources = selection.groups.map { kind in
            var line = SourceLine(kind: kind)
            var status = snap.sources.first(where: { $0.kind == kind })
            if kind == .claudeCode, let desktop {
                if var combined = status {
                    combined.today.combine(desktop.today)
                    combined.live.output += desktop.live.output
                    combined.liveEstimated.output += desktop.liveEstimated.output
                    combined.activeAgents += desktop.activeAgents
                    combined.available = combined.available || desktop.available
                    status = combined
                } else {
                    status = desktop
                }
            }
            guard let s = status else { return line }
            line.totals = s.today
            let all = agents[kind] ?? []
            let active = all.filter { $0.phase != .idle }
            let leader = (active.isEmpty ? all : active).max { a, b in
                a.live.output == b.live.output
                    ? a.lastActivity < b.lastActivity : a.live.output < b.live.output
            }
            let timed = snap.lastResponse.flatMap { $0.source.usageGroup == kind ? $0 : nil }
            line.model = (leader?.model ?? timed?.model)?.replacingOccurrences(of: "gpt-", with: "GPT-")
                .replacingOccurrences(of: "-astra", with: " Astra")
            if kind == .deepseek && line.model == nil && s.today.requests > 0 { line.model = "DSH / API" }
            line.last = all.compactMap { $0.lastResponseEnd }.max() ?? timed?.endedAt
            let live = s.live.output
            line.active = !active.isEmpty || live > 0
            if live > 0 && live.isFinite {
                observed[kind] = live
                line.rate = (s.liveEstimated.output > 0 ? "≈" : "") + Format.speed(live)
            }
            let waiting =
                (kind == .codex || kind == .antigravity) && s.activeAgents > 0
                && !active.contains { $0.phase == .generating && $0.inFlightSince != nil }
            if waiting {
                line.note = "等待输出"
            } else if s.activeAgents > 0 {
                line.note = live > 0 ? (s.activeAgents > 1 ? "\(s.activeAgents) 路生成" : "生成中") : "等待用量"
            } else if active.contains(where: { $0.phase == .tools }) {
                line.note = "工具执行中"
            } else if live > 0 {
                line.note = "刚刚完成"
            } else if !s.available && s.today.requests == 0 {
                line.note = "暂无本机记录"
            } else if let last = line.last, Calendar.current.isDateInToday(last) {
                line.note = Format.time(last) + " 完成"
            } else if s.today.requests > 0 {
                line.note = "已完成"
            }
            if kind == .codex || kind == .antigravity, live == 0, s.enabled, s.available,
                !snap.warnings.contains(.unsupportedFormat(kind))
            {
                let reference = active.reduce(0.0) { sum, agent in
                    let age = snap.timestamp.timeIntervalSince(agent.lastActivity)
                    guard age >= 0, age <= 300, let value = agent.recentSpeed,
                        value.isFinite, value > 0
                    else { return sum }
                    return sum + value
                }
                if reference > 0, reference.isFinite {
                    line.reference = reference
                    line.rate = Format.speed(reference)
                    line.note = (s.activeAgents > 0 ? "等待" : "工具中") + " · 近期参考"
                } else if s.activeAgents > 0 {
                    line.note = "等待用量"
                }
            }
            if kind == .claudeCode {
                let origin = leader?.source ?? timed?.source
                if origin == .claudeDesktop {
                    line.note = "桌面端 · " + line.note
                } else if origin == .claudeCode {
                    line.note = "Code · " + line.note
                }
            }
            if snap.warnings.contains(.unsupportedFormat(kind)) { line.note = "记录格式已变化" }
            return line
        }
        dayGuard.protect(&sum, lines: &sources, issue: &issue, at: snapshotDate)
        if totalRate > 0 || !rateHistory.points.isEmpty {
            rateHistory.record(at: snap.timestamp, rates: observed)
        }
        // Stable order for the two main sources; less frequent ones take an empty slot when busy.
        let sorted = sources.enumerated().sorted { a, b in
            if a.element.active != b.element.active { return a.element.active }
            return a.offset < b.offset
        }
        headline = sorted.prefix(2).map(\.element)
        if let recent = sources.first(where: { $0.kind == .antigravity })?.totals.requests {
            if let previous = lastAGUsage, recent > previous { agyHasActivity = true }
            lastAGUsage = recent
        }
        onUpdate?()
    }
    func updateCodexIfDue(visible: Bool) {
        guard started, Pref.autoCodex.value, loginStamp != nil,
            canRefresh(.codex, at: Date()),
            Balance.codexDue(balance, lastAttempt: codexAttempt, visible: visible,
                             pinned: quotaChoice.source == .codex, now: Date())
        else { return }
        refresh()
    }
    func refresh() {
        let now = Date()
        guard canRefresh(.codex, at: now) else { return }
        codexAttempt = now
        lockout = now.addingTimeInterval(4)
        refreshError = nil
        refreshing = true
        onUpdate?()
        let initial = authStamp()
        let generation = self.generation
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let value = Result { try QuotaQuery.run() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshing = false
                guard self.enabled, self.generation == generation else { return }
                let current = self.authStamp()
                if initial != current {
                    self.balance = nil
                    self.refreshError = "登录有变化，请重试"
                } else {
                    switch value {
                    case .success(let reading):
                        self.loginStamp = current
                        if reading.best(at: Date()) == nil {
                            self.refreshError = "未取得有效额度"
                        } else if reading.stamp >= (self.balance?.stamp ?? .distantPast) {
                            self.balance = reading
                            self.refreshError = nil
                        }
                    case .failure(QuotaReadError.notInstalled): self.refreshError = "找不到 Codex"
                    case .failure(QuotaReadError.timeout): self.refreshError = "查询超时"
                    case .failure: self.refreshError = "刷新失败，检查登录和网络"
                    }
                }
                self.onUpdate?()
            }
        }
    }
}
