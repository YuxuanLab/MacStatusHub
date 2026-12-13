import AgentSpeedCore
import Foundation

struct WeekSummary: Codable, Sendable {
    struct Day: Codable, Sendable, Equatable {
        let start: Date
        var input = 0
        var cachedInput = 0
        var output = 0
        var requests = 0
        var total: Int { input + output }
        var hasRecords: Bool { requests > 0 || total > 0 }
        // Cache reads are a subset of input. Reasoning is already included in output.
        mutating func add(input: Int, cachedInput: Int, output: Int, requests: Int) -> Bool {
            let limit = Int.max / 16
            guard input >= 0, output >= 0, requests >= 0,
                input <= limit - self.input, output <= limit - self.output,
                requests <= limit - self.requests
            else { return false }
            self.input += input
            self.output += output
            self.requests += requests
            guard (0...input).contains(cachedInput) else { return false }
            self.cachedInput += cachedInput
            return true
        }
        func value(_ metric: Metric) -> Int {
            switch metric {
            case .total: return total
            case .input: return input
            case .output: return output
            case .cache: return cachedInput
            }
        }
    }
    enum Metric: Int, CaseIterable {
        case total, input, output, cache
        var label: String { ["总量", "输入", "输出", "缓存复用"][rawValue] }
    }
    var sum: Day {
        days.reduce(into: Day(start: days[0].start)) { result, day in
            result.input += day.input
            result.cachedInput += day.cachedInput
            result.output += day.output
            result.requests += day.requests
        }
    }
    mutating func replaceToday(_ live: TokenTotals, stamp: Date, calendar: Calendar = .current) {
        guard days.count == 7, acceptsLive(stamp, calendar: calendar) else { return }
        var latest = Day(start: days[6].start)
        if !latest.add(
            input: live.input, cachedInput: live.cachedInput, output: live.output, requests: live.requests)
        {
            partial = true
            if !latest.hasRecords { return }
        }
        days[6] = latest
    }
    var days: [Day]
    var partial = false
    var pendingOnly = false
    var fallback = false
    var inputBytes: Int64 = 0
    var checkedBytes: Int64 = 0
    var readFiles = 0
    var reusedFiles = 0
    var resumedFiles = 0
    private var zone = TimeZone.current.identifier

    func consistent(for selection: SourceSelection) -> Bool {
        guard days.count == 7, bySource.count <= selection.groups.count, zone == TimeZone.current.identifier,
            bySource.allSatisfy({ key, rows in
                rows.count == 7 && selection.groups.contains(where: { $0.rawValue == key })
                    && rows.map(\.start) == days.map(\.start)
            })
        else { return false }
        for (i, day) in days.enumerated() {
            var combined = Day(start: day.start)
            for rows in bySource.values {
                let row = rows[i]
                guard
                    combined.add(
                        input: row.input, cachedInput: row.cachedInput, output: row.output,
                        requests: row.requests)
                else { return false }
            }
            if combined != day { return false }
        }
        return true
    }

    // Keep the last verified day values on overlapping dates. Never move a
    // previous day's total into today's slot when crossing local midnight.
    mutating func preserve(_ previous: WeekSummary?) {
        guard partial, let previous, !previous.partial, previous.zone == zone else { return }
        for (i, day) in days.enumerated() {
            guard let old = previous.days.firstIndex(where: { $0.start == day.start }) else { continue }
            // Some Claude clients leave the last message open. Keep showing new counts
            // unless a source would drop. Do not commit those provisional values.
            if pendingOnly
                && previous.bySource.allSatisfy({ key, rows in
                    let next = bySource[key]?[i] ?? Day(start: day.start)
                    return next.input >= rows[old].input && next.output >= rows[old].output
                        && next.requests >= rows[old].requests && next.cachedInput >= rows[old].cachedInput
                })
            {
                continue
            }
            days[i] = previous.days[old]
            for key in Set(previous.bySource.keys).union(bySource.keys) {
                if bySource[key] == nil { bySource[key] = days.map { Day(start: $0.start) } }
                bySource[key]?[i] = previous.bySource[key]?[old] ?? Day(start: day.start)
            }
            fallback = true
        }
    }
    private var bySource: [String: [Day]] = [:]
    // The child returns at most 7 days × 6 sources of numbers. No paths, IDs or conversation text.
    private(set) var scannedAt: Date?

    func filtered(to source: SourceKind?) -> WeekSummary {
        guard let source else { return self }
        var copy = self
        copy.days = bySource[source.usageGroup.rawValue] ?? days.map { Day(start: $0.start) }
        copy.bySource = [:]
        return copy
    }

    func acceptsLive(_ stamp: Date, calendar: Calendar = .current) -> Bool {
        guard stamp >= (scannedAt ?? .distantPast), let last = days.last else { return false }
        return calendar.startOfDay(for: stamp) == last.start
    }

    func coversWeek(ending now: Date, calendar: Calendar = .current) -> Bool {
        let expected = WeekSummary(now: now, calendar: calendar).days.map(\.start)
        return days.map(\.start) == expected && bySource.values.allSatisfy { $0.map(\.start) == expected }
    }
    init(now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        days = (-6...0).map { Day(start: calendar.date(byAdding: .day, value: $0, to: today)!) }
    }
    mutating func add(
        at: Date, now: Date, input: Int = 0, cachedInput: Int = 0, output: Int,
        requests: Int, source: SourceKind? = nil
    ) {
        guard at <= now, let i = days.lastIndex(where: { $0.start <= at }) else { return }
        let previous = days[i]
        if !days[i].add(input: input, cachedInput: cachedInput, output: output, requests: requests) {
            partial = true
            if days[i] == previous { return }
        }
        guard let source else { return }
        let key = source.usageGroup.rawValue
        if bySource[key] == nil { bySource[key] = days.map { Day(start: $0.start) } }
        if bySource[key]?[i].add(input: input, cachedInput: cachedInput, output: output, requests: requests)
            != true
        {
            partial = true
        }
    }

    static func scan(
        now: Date = Date(), calendar: Calendar = .current,
        configuration: MonitorConfiguration = HubInputs.current
    ) -> WeekSummary {
        var week = WeekSummary(now: now, calendar: calendar)
        week.scannedAt = now
        let start = week.days[0].start
        var settings = configuration
        // File counters use local day boundaries. Explicit alternate calendars need raw timestamps.
        if calendar.identifier != Calendar.current.identifier
            || calendar.timeZone != Calendar.current.timeZone
        {
            settings.usageCacheDirectory = nil
        }
        let scan = TranscriptScan.scanUsage(configuration: settings, since: start, through: now) {
            source, end, tokens, requests in
            week.add(
                at: Date(timeIntervalSince1970: Double(end) / 1000), now: now,
                input: tokens.input, cachedInput: tokens.cachedInput, output: tokens.output,
                requests: requests, source: source)
        }
        week.pendingOnly = scan.pendingUsage && !week.partial && !scan.partialHistory
        week.partial = week.partial || scan.partialHistory || scan.pendingUsage
        week.inputBytes = scan.bytesRead
        week.checkedBytes = scan.verificationBytes
        week.readFiles = scan.filesRead
        week.reusedFiles = scan.reusedFiles
        week.resumedFiles = scan.resumedFiles
        return week
    }
}

struct PressureAlert {
    private var since: TimeInterval?
    private var last: TimeInterval?
    private(set) var active = false
    mutating func update(_ level: Int32, at t: TimeInterval) {
        if let last, t - last > 12 || t < last { since = nil }
        last = t
        if level != 2 && level != 4 { since = nil } else if since == nil { since = t }
        active = since.map { t - $0 >= 10 } ?? false
    }
}

struct ProcessWatch {
    struct Observation {
        var high = 0
        var memory: [(TimeInterval, UInt64)] = []
    }
    struct Report {
        var cpu: String?
        var memory: String?
        var ready = false
        var memoryReady = false
    }
    private var seen = [String: Observation]()
    private var samples = 0
    private var firstSample: TimeInterval?
    private var last: TimeInterval?
    mutating func sample(_ rows: [RankValue], at t: TimeInterval, hasCPU: Bool) -> Report {
        if let last, t - last > 7 || t <= last {
            seen = [:]
            samples = 0
            firstSample = nil
        }
        last = t
        if firstSample == nil { firstSample = t }
        samples += 1
        var next = [String: Observation]()
        var report = Report(ready: samples >= 4, memoryReady: t - (firstSample ?? t) >= 12)
        var peakCPU = 0.0
        var peakGrowth: UInt64 = 0
        for row in rows {
            var item = seen[row.name] ?? Observation()
            item.high = hasCPU && row.percent >= 90 ? item.high + 1 : 0
            if item.high >= 3 && row.percent > peakCPU {
                peakCPU = row.percent
                report.cpu = "\(row.name.prefix(16)) · 连续 3 次 ≥ 90%（单核）"
            }
            item.memory.removeAll { t - $0.0 > 30 }
            item.memory.append((t, row.footprint))
            if let first = item.memory.first, t - first.0 >= 12, row.footprint > first.1 {
                let delta = row.footprint - first.1
                if delta >= 256 * 1024 * 1024 && delta > peakGrowth {
                    peakGrowth = delta
                    report.memory = "\(row.name.prefix(16)) · \(Int(t - first.0)) 秒增加 \(Format.size(delta))"
                }
            }
            next[row.name] = item
        }
        seen = next
        return report
    }
}

struct PublicRelease {
    let tag: String
    init?(tag: String) {
        guard Self.version(tag) != nil else { return nil }
        self.tag = tag
    }
    init?(destination: URL) {
        let prefix = "https://github.com/YuxuanLab/MacStatusHub/releases/tag/"
        guard destination.absoluteString.hasPrefix(prefix) else { return nil }
        self.init(tag: String(destination.absoluteString.dropFirst(prefix.count)))
    }
    static func version(_ tag: String) -> [Int]? {
        let s = tag.hasPrefix("v") ? tag.dropFirst() : tag[...]
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
            parts.allSatisfy({ !$0.isEmpty && $0.count <= 8 && $0.utf8.allSatisfy { (48...57).contains($0) } }
            )
        else { return nil }
        return parts.compactMap { Int($0) }
    }
    func newer(than current: String) -> Bool? {
        guard let a = Self.version(current), let b = Self.version(tag) else { return nil }
        return a.lexicographicallyPrecedes(b)
    }
}
