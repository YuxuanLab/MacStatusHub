import AgentSpeedCore
import Darwin
import Foundation

struct Limit: Equatable {
    let minutes: Int
    let used: Double
    let reset: Date?
    var remaining: Int { 100 - min(100, max(0, Int(used.rounded()))) }
    var label: String {
        (10000...10160).contains(minutes) ? "周" : (290...310).contains(minutes) ? "5 小时" : "\(minutes) 分钟"
    }
    var isWeek: Bool { (10000...10160).contains(minutes) }
    func valid(_ now: Date) -> Bool { reset.map { $0 > now } ?? true }
}
struct Balance: Equatable {
    let stamp: Date
    let limits: [Limit]
    let direct: Bool
    func best(at now: Date) -> Limit? {
        let values = limits.filter {
            $0.valid(now) && (now.timeIntervalSince(stamp) < 86400 || $0.reset != nil)
        }
        return values.first(where: { $0.isWeek }) ?? values.first
    }
    static func from(_ s: QuotaSnapshot) -> Balance? {
        let list = s.windows.compactMap { w -> Limit? in
            guard let minutes = w.minutes, minutes > 0, w.usedPercent.isFinite,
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
        guard let bucket = (buckets?["codex"] ?? result["rateLimits"]) as? [String: Any],
            (bucket["limitId"] as? String ?? "codex") == "codex"
        else { return nil }
        let list = ["primary", "secondary"].compactMap { key -> Limit? in
            guard let slot = bucket[key] as? [String: Any], let used = slot["usedPercent"] as? NSNumber,
                CFGetTypeID(used) != CFBooleanGetTypeID(), used.doubleValue.isFinite,
                (0...100).contains(used.doubleValue),
                let minutes = slot["windowDurationMins"] as? Int, minutes > 0, minutes <= 525600
            else { return nil }
            let reset = (slot["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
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
        "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex",
    ]
    // One explicit action -> one isolated stdio client. No prompts, login, or recurring requests.
    static func run() throws -> Balance {
        guard let file = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw QuotaReadError.notInstalled
        }
        let task = Process()
        let input = Pipe()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: file)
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
                        row["id"] as? Int == id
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
    case codex, geminiWeek, geminiSession, off
    var usesGemini: Bool { self == .geminiWeek || self == .geminiSession }
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .geminiWeek: return "Antigravity · Gemini 周"
        case .geminiSession: return "Antigravity · Gemini 5 小时"
        case .off: return "不显示额度"
        }
    }
    var short: String { usesGemini ? "AG" : "Codex" }
    func chosen(codex: Balance?, gemini: Balance?, now: Date) -> Limit? {
        switch self {
        case .off: return nil
        case .codex: return codex?.best(at: now)
        case .geminiWeek, .geminiSession:
            return gemini?.limits.first {
                $0.valid(now) && (self == .geminiWeek ? $0.isWeek : (290...310).contains($0.minutes))
            }
        }
    }
    func label(_ limit: Limit?, used: Bool) -> String {
        if self == .off { return "" }
        let name =
            short
            + (usesGemini ? (self == .geminiSession ? " 5h" : " 周") : (limit?.isWeek == false ? " 5h" : ""))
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
