import AgentSpeedCore
import Darwin
import Foundation

struct Limit: Equatable {
    let minutes: Int?
    let used: Double
    let reset: Date?
    var remaining: Int { 100 - min(100, max(0, Int(used.rounded()))) }
    var label: String {
        guard let minutes else { return "周期未知 · " }
        if isWeek { return "周" }
        if isSession { return "5 小时" }
        if minutes.isMultiple(of: 1440) { return "\(minutes / 1440) 天" }
        if minutes.isMultiple(of: 60) { return "\(minutes / 60) 小时" }
        return "\(minutes) 分钟"
    }
    var isSession: Bool { minutes.map { (290...310).contains($0) } ?? false }
    var menuPeriod: String {
        guard let minutes else { return " ?" }
        if isWeek { return "" }
        if isSession { return " 5h" }
        if minutes.isMultiple(of: 1440) { return " \(minutes/1440)d" }
        if minutes.isMultiple(of: 60) { return " \(minutes/60)h" }
        return " \(minutes)m"
    }
    var isWeek: Bool { minutes.map { (10000...10160).contains($0) } ?? false }
    func valid(_ now: Date) -> Bool { reset.map { $0 > now } ?? true }
}
struct Balance: Equatable {
    let stamp: Date
    let limits: [Limit]
    let direct: Bool
    func current(_ window: Limit, at now: Date) -> Bool {
        let age = now.timeIntervalSince(stamp)
        return age >= -60 && window.valid(now) && (age < 86400 || window.reset != nil)
    }
    func window(weekly: Bool, at now: Date) -> Limit? {
        limits.first { current($0, at: now) && (weekly ? $0.isWeek : $0.isSession) }
    }
    func best(at now: Date) -> Limit? {
        let values = limits.filter { current($0, at: now) }
        return values.first(where: { $0.isWeek }) ?? values.first(where: { $0.isSession })
            ?? values.first(where: { $0.minutes != nil }) ?? values.first
    }
    // A log line can be written after a live read while still carrying
    // pre-read usage. Keep the server result briefly for that same window.
    func acceptsLocal(_ next: Balance, at now: Date) -> Bool {
        if stamp > now.addingTimeInterval(60) { return true }
        guard next.stamp > stamp else { return false }
        // The monitor republishes its latest line every second. Use its original
        // time so that the same rejected line cannot reappear after two minutes.
        guard direct, next.stamp.timeIntervalSince(stamp) < 120 else { return true }
        // An expired 5h slot can be replaced while the weekly reading stays flat.
        let active = limits.filter { current($0, at: now) }
        let candidates = next.limits.filter { next.current($0, at: now) }
        var advanced = candidates.count > active.count
        for old in active {
            guard let incoming = candidates.first(where: { $0.minutes == old.minutes }) else { return false }
            if let a = old.reset, let b = incoming.reset {
                let shift = b.timeIntervalSince(a)
                if shift < -60 { return false }
                if shift > 60 {
                    advanced = true
                    continue
                }
            }
            if incoming.used < old.used { return false }
            if incoming.used > old.used {
                // A full reset can leave resetsAt unchanged. A late pre-reset
                // value would look like new usage until the log catches up.
                if old.used == 0 { return false }
                advanced = true
            }
        }
        // Retain the live timestamp across repeated, identical log entries.
        return advanced
    }
    static func codexDue(_ reading: Balance?, lastAttempt: Date, visible: Bool, pinned: Bool, now: Date) -> Bool {
        guard visible || pinned else { return false }
        let since = now.timeIntervalSince(lastAttempt)
        guard since < 0 || since >= 120 else { return false }
        guard let reading, reading.best(at: now) != nil else { return true }
        if reading.limits.contains(where: { !$0.valid(now) }) { return true }
        // If the client has just confirmed a quiet account, back off while the panel is closed.
        let interval: TimeInterval = visible ? 120 : (reading.direct ? 900 : 300)
        return now.timeIntervalSince(reading.stamp) >= interval
    }
    static func from(_ s: QuotaSnapshot) -> Balance? {
        let list = s.windows.compactMap { w -> Limit? in
            guard let minutes = w.minutes, (1...525600).contains(minutes), w.usedPercent.isFinite,
                (0...100).contains(w.usedPercent)
            else { return nil }
            return Limit(
                minutes: minutes, used: w.usedPercent,
                reset: w.resetsAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000) })
        }
        if list.isEmpty { return nil }
        return Balance(
            stamp: Date(timeIntervalSince1970: Double(s.observedMs) / 1000), limits: list, direct: false)
    }
    static func fromRPC(_ result: [String: Any], at stamp: Date = Date()) -> Balance? {
        let buckets = result["rateLimitsByLimitId"] as? [String: Any]
        // Legacy responses have a single unnamed bucket. When other named
        // buckets exist, do not silently attribute an unrelated one to Codex.
        let named = buckets?["codex"] as? [String: Any]
        guard let bucket = named ?? result["rateLimits"] as? [String: Any] else { return nil }
        if let raw = bucket["limitId"], !(raw is NSNull) {
            guard raw as? String == "codex" else { return nil }
        } else if named == nil && buckets?.isEmpty == false {
            return nil
        }
        let list = ["primary", "secondary"].compactMap { key -> Limit? in
            guard let slot = bucket[key] as? [String: Any], let used = slot["usedPercent"] as? NSNumber,
                CFGetTypeID(used) != CFBooleanGetTypeID(), used.doubleValue.isFinite,
                (0...100).contains(used.doubleValue)
            else { return nil }
            // The CLI permits null durations. Preserve the reading without
            // guessing that it belongs to a five-hour or weekly allowance.
            var minutes: Int?
            if let raw = slot["windowDurationMins"], !(raw is NSNull) {
                guard let duration = raw as? NSNumber, CFGetTypeID(duration) != CFBooleanGetTypeID(),
                    let length = duration as? Int, (1...525600).contains(length)
                else { return nil }
                minutes = length
            }
            var reset: Date?
            if let raw = slot["resetsAt"], !(raw is NSNull) {
                guard let epoch = raw as? NSNumber, CFGetTypeID(epoch) != CFBooleanGetTypeID(),
                    epoch.doubleValue.isFinite, (0...4_102_444_800).contains(epoch.doubleValue)
                else { return nil }
                reset = Date(timeIntervalSince1970: epoch.doubleValue)
            }
            return Limit(minutes: minutes, used: used.doubleValue, reset: reset)
        }
        if list.isEmpty { return nil }
        return Balance(stamp: stamp, limits: list, direct: true)
    }
}

/// Pass only what the installed clients need, never the parent shell's entire environment.
enum QueryEnvironment {
    static func values(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String:
        String]
    {
        let allowed: Set<String> = [
            "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL",
            "CODEX_HOME", "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY",
            "https_proxy", "http_proxy", "all_proxy", "no_proxy",
        ]
        var output = environment.filter { allowed.contains($0.key) }
        output["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        return output
    }
}

enum QuotaReadError: Error { case notInstalled, unavailable, timeout }
enum QuotaQuery {
    private static let candidates = [
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
        "/Applications/Codex.app/Contents/Resources/codex",
        "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
    ]
    // Each read uses one short-lived stdio client without sending a prompt.
    static func run() throws -> Balance {
        guard let file = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw QuotaReadError.notInstalled
        }
        return try read(from: URL(fileURLWithPath: file))
    }
    static func read(from client: URL) throws -> Balance {
        let task = Process()
        let input = Pipe()
        let output = Pipe()
        task.executableURL = client
        task.arguments = ["app-server", "--stdio"]
        task.environment = QueryEnvironment.values()
        task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in exited.signal() }
        try task.run()
        defer {
            try? input.fileHandleForWriting.close()
            if exited.wait(timeout: .now() + 2) == .timedOut, task.isRunning {
                task.terminate()
                if exited.wait(timeout: .now() + 2) == .timedOut, task.isRunning {
                    Darwin.kill(task.processIdentifier, SIGKILL)
                }
            }
            try? output.fileHandleForReading.close()
        }
        var pending = Data()
        let fd = output.fileHandleForReading.fileDescriptor
        let until = ProcessInfo.processInfo.systemUptime + 18
        func send(_ json: [String: Any]) throws {
            var payload = try JSONSerialization.data(withJSONObject: json)
            payload.append(10)
            try input.fileHandleForWriting.write(contentsOf: payload)
        }
        func receive(_ id: Int) throws -> [String: Any] {
            while ProcessInfo.processInfo.systemUptime < until {
                if let end = pending.firstIndex(of: 10) {
                    let line = Data(pending[..<end])
                    pending.removeSubrange(...end)
                    guard let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                        let number = row["id"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                        (number as? Int) == id
                    else { continue }
                    guard let result = row["result"] as? [String: Any] else {
                        throw QuotaReadError.unavailable
                    }
                    return result
                }
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let rc = Darwin.poll(&descriptor, 1, 400)
                if rc == 0 || (rc < 0 && errno == EINTR) { continue }
                guard rc > 0 else { throw QuotaReadError.unavailable }
                var buf = [UInt8](repeating: 0, count: 16384)
                let got = Darwin.read(fd, &buf, 16384)
                guard got > 0, pending.count + got < 1_048_576 else { throw QuotaReadError.unavailable }
                pending.append(contentsOf: buf.prefix(got))
            }
            throw QuotaReadError.timeout
        }
        try send([
            "id": 1, "method": "initialize",
            "params": [
                "clientInfo": ["name": "mac_status_hub", "title": "Mac Status Hub", "version": "0.1"]
            ],
        ])
        _ = try receive(1)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "account/rateLimits/read", "params": [String: String]()])
        guard let value = Balance.fromRPC(try receive(2)) else { throw QuotaReadError.unavailable }
        return value
    }
}

enum BarQuota: String, CaseIterable {
    case codex, codexSession, geminiWeek, geminiSession, claudeSession, claudeWeek, grok, geminiCLI,
        deepSeekCNY,
        deepSeekUSD, off
    var source: SourceKind? {
        switch self {
        case .codex, .codexSession: return .codex
        case .geminiSession, .geminiWeek: return .antigravity
        case .claudeWeek, .claudeSession: return .claudeCode
        case .grok: return .grokBuild
        case .geminiCLI: return .gemini
        case .deepSeekCNY, .deepSeekUSD: return .deepseek
        case .off: return nil
        }
    }
    var currency: String? { self == .deepSeekCNY ? "CNY" : self == .deepSeekUSD ? "USD" : nil }
    func extraLabel(_ reading: ProviderReading?, at now: Date, used: Bool) -> String {
        if let currency {
            let value = reading?.funds(at: now).first { $0.currency == currency }
            return "DS " + (value?.short ?? (currency + " —"))
        }
        let item = reading?.choice(self, at: now)
        let prefix: String
        switch self {
        case .claudeSession: prefix = "Claude 5h"
        case .claudeWeek: prefix = "Claude 周"
        case .grok: prefix = "Grok" + (item.map { " " + $0.label } ?? "")
        case .geminiCLI: prefix = "GCLI"
        default: return ""
        }
        guard let item else { return prefix + " —" }
        return prefix + (used ? " 用" : " 余") + String(used ? 100 - item.remaining : item.remaining) + "%"
    }
    var usesGemini: Bool { self == .geminiWeek || self == .geminiSession }
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .codexSession: return "Codex · 5 小时"
        case .geminiWeek: return "Antigravity · Gemini 周"
        case .geminiSession: return "Antigravity · Gemini 5 小时"
        case .claudeWeek: return "Claude Code · 周"
        case .claudeSession: return "Claude Code · 5 小时"
        case .grok: return "Grok Build · 账期"
        case .geminiCLI: return "Gemini CLI · 最低剩余组"
        case .deepSeekCNY: return "DeepSeek API · 人民币"
        case .deepSeekUSD: return "DeepSeek API · 美元"
        case .off: return "不显示额度"
        }
    }
    var short: String { usesGemini ? "AG" : "Codex" }
    func chosen(codex: Balance?, gemini: Balance?, now: Date) -> Limit? {
        switch self {
        case .off, .claudeSession, .claudeWeek, .grok, .geminiCLI, .deepSeekCNY, .deepSeekUSD: return nil
        case .codex: return codex?.best(at: now)
        case .codexSession: return codex?.window(weekly: false, at: now)
        case .geminiWeek, .geminiSession:
            return gemini?.window(weekly: self == .geminiWeek, at: now)
        }
    }
    // An explicit menu selection never substitutes a different period.
    // The card pins the period on display, preserving a valid manual choice.
    func codexCard(_ balance: Balance?, at now: Date) -> BarQuota {
        if self == .codexSession
            && (balance?.window(weekly: false, at: now) != nil || balance?.best(at: now) == nil)
        {
            return .codexSession
        }
        return .codex
    }
    func geminiCard(_ balance: Balance?, at now: Date) -> BarQuota {
        if usesGemini, chosen(codex: nil, gemini: balance, now: now) != nil { return self }
        if balance?.window(weekly: true, at: now) != nil { return .geminiWeek }
        if balance?.window(weekly: false, at: now) != nil { return .geminiSession }
        return usesGemini ? self : .geminiWeek
    }
    func label(_ limit: Limit?, used: Bool) -> String {
        if self == .off { return "" }
        let period =
            usesGemini
            ? (self == .geminiSession ? " 5h" : " 周")
            : self == .codexSession ? " 5h" : limit?.menuPeriod ?? ""
        let name = short + period
        guard let limit else { return name + " —" }
        return name + (used ? " 用" : " 余") + String(used ? 100 - limit.remaining : limit.remaining) + "%"
    }
}

extension Balance {
    static func gemini(_ windows: [QuotaWindow], at now: Date) -> Balance? {
        // A single account may also report third-party buckets. Do not mix them into Gemini.
        let selected = windows.filter { $0.name?.lowercased() == "gemini" }
        let pool = selected.isEmpty ? windows.filter { $0.name == "Gemini Argon" } : selected
        var items = [Limit]()
        for window in pool {
            guard window.kind == .fiveHour || window.kind == .sevenDay,
                window.usedPercent.isFinite, (0...100).contains(window.usedPercent)
            else { continue }
            let n = window.kind == .fiveHour ? 300 : 10080
            let reset = window.resetsAtMs.flatMap {
                $0 > 0 ? Date(timeIntervalSince1970: Double($0) / 1000) : nil
            }
            guard reset.map({ $0 > now }) ?? true, !items.contains(where: { $0.minutes == n }) else {
                continue
            }
            items.append(Limit(minutes: n, used: window.usedPercent, reset: reset))
        }
        return items.isEmpty ? nil : Balance(stamp: now, limits: items, direct: true)
    }
}
