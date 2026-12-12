import AgentSpeedCore
import Foundation

extension SourceKind {
    static var hubList: [SourceKind] { [.codex, .antigravity, .deepseek, .grokBuild] }
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .deepseek: return "DeepSeek"
        case .grokBuild: return "Grok Build"
        default: return rawValue
        }
    }
    var symbol: String {
        switch self {
        case .codex: return "terminal"
        case .antigravity: return "sparkles"
        case .deepseek: return "waveform"
        case .grokBuild: return "cube"
        default: return "cpu"
        }
    }
}
struct SourceLine {
    let kind: SourceKind
    var model: String?
    var active = false
    var rate: String?
    var note = "空闲"
    var totals = TokenTotals()
    var last: Date?
    var details: String { [model, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
}

@MainActor final class Activity {
    let store = SpeedStore()
    let config = MonitorConfiguration(enabledSources: Set(SourceKind.hubList))
    lazy var monitor = LiveMonitor(store: store, configuration: config)
    var onUpdate: (() -> Void)?
    var sources = SourceKind.hubList.map { SourceLine(kind: $0) }
    var headline: [SourceLine] = []
    var sum = TokenTotals()
    var totalRate: Double = 0
    var estimated = false
    var started = false
    var issue: String?
    var balance: Balance?
    var geminiBalance: Balance?
    var agyBusy = false
    var agyError: String?
    #if CHECKS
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
    var menuQuotaText: String { quotaChoice.label(menuLimit, used: showUsed) }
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
        guard enabled, Pref.autoAgy.value, !agyBusy else { return }
        let now = Date()
        let since = now.timeIntervalSince(agyAttempt)
        guard since > 120 else { return }
        let age = geminiBalance.map { now.timeIntervalSince($0.stamp) } ?? .infinity
        let visibleOrPinned = visible || quotaChoice.usesGemini
        if (visibleOrPinned && (age > 900 || geminiWeek == nil && geminiFive == nil))
            || (agyHasActivity && since > 300)
        {
            fetchGemini()
        }
    }
    func fetchGemini() {
        guard enabled, !agyBusy, Date().timeIntervalSince(agyAttempt) > 8 else { return }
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
    private var loginStamp: Date?
    private var lastCheck = Date.distantPast
    private var lockout = Date.distantPast
    private var authFile: URL { QuotaSignIn.codexFile }
    #if CHECKS
        var previewEnabled = false
        var enabled: Bool { previewEnabled }
    #else
        var enabled: Bool { monitor.isRunning }
    #endif
    var limit: Limit? { balance?.best(at: Date()) }
    var speedLabel: String {
        guard enabled else { return "已停用" }
        if !started { return "读取中" }
        if totalRate > 0 { return (estimated ? "≈" : "") + Format.speed(totalRate) }
        if sources.contains(where: { $0.active }) { return "等待中" }
        return "空闲"
    }
    var compact: String {
        totalRate > 0 ? speedLabel + " t/s" : speedLabel
    }
    func start() {
        if token == nil {
            token = store.addLiveListener { [weak self] s in self?.update(s) }
        }
        guard !monitor.isRunning else { return }
        started = false
        lastCheck = .distantPast
        monitor.start()
    }
    func stop() {
        monitor.stop()
        totalRate = 0
        started = false
        estimated = false
        sources = SourceKind.hubList.map { SourceLine(kind: $0, note: "监控已暂停") }
        headline = Array(sources.prefix(2))
        issue = nil
        sum = TokenTotals()
        balance = nil
        generation += 1
        loginStamp = nil
        refreshError = nil
        agyError = nil
        geminiBalance = nil
        agyAttempt = .distantPast
        lastAGUsage = nil
        agyHasActivity = false
    }
    // Compare only file metadata; credentials never need to enter the UI process.
    private func authStamp() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: authFile.path))?[.modificationDate] as? Date
    }
    func update(_ snap: SpeedSnapshot) {
        guard enabled else { return }
        if case .starting = snap.state { return }
        started = true
        let now = Date()
        if now.timeIntervalSince(lastCheck) > 5 {
            let stamp = authStamp()
            if stamp != loginStamp {
                balance = nil
                refreshError = nil
                loginStamp = stamp
            }
            lastCheck = now
        }
        if let q = snap.codexQuota, let new = Balance.from(q), let loginStamp,
            new.stamp >= loginStamp, new.stamp <= now.addingTimeInterval(60),
            new.stamp > (balance?.stamp ?? Date.distantPast)
        {
            balance = new
        }
        totalRate = snap.live.output
        estimated = snap.liveEstimatedShare > 0
        sum = snap.today
        issue = snap.warnings.contains(.partialHistory) ? "今日记录不完整" : nil
        sources = SourceKind.hubList.map { kind in
            var line = SourceLine(kind: kind)
            guard let s = snap.sources.first(where: { $0.kind == kind }) else { return line }
            line.totals = s.today
            let all = snap.agents.filter { $0.source == kind }
            let active = all.filter { $0.phase != .idle }
            let leader = (active.isEmpty ? all : active).max { a, b in
                a.live.output == b.live.output
                    ? a.lastActivity < b.lastActivity : a.live.output < b.live.output
            }
            let timed = snap.lastResponse.flatMap { $0.source == kind ? $0 : nil }
            line.model = (leader?.model ?? timed?.model)?.replacingOccurrences(of: "gpt-", with: "GPT-")
                .replacingOccurrences(of: "-astra", with: " Astra")
            if kind == .deepseek && line.model == nil && s.today.requests > 0 { line.model = "DSH / API" }
            line.last = all.compactMap { $0.lastResponseEnd }.max() ?? timed?.endedAt
            let live = s.live.output
            line.active = !active.isEmpty || live > 0
            if live > 0 { line.rate = (s.liveEstimated.output > 0 ? "≈" : "") + Format.speed(live) }
            if s.activeAgents > 0 {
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
            if snap.warnings.contains(.unsupportedFormat(kind)) { line.note = "记录格式已变化" }
            return line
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
    func refresh() {
        guard !refreshing, enabled, Date() > lockout else { return }
        lockout = Date().addingTimeInterval(4)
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
                        if reading.stamp > (self.balance?.stamp ?? .distantPast) { self.balance = reading }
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
