import AgentSpeedCore
import Foundation

/// Each bundle and source selection has its own directory. It can be
/// discarded wholesale; a missing or corrupt entry always triggers a scan.
enum UsageCache {
    static var root: URL? {
        #if CHECKS
            return nil
        #else
            guard let id = Bundle.main.bundleIdentifier,
                let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            else { return nil }
            return caches.appendingPathComponent(id, isDirectory: true)
                .appendingPathComponent("DailyUsage-v1", isDirectory: true)
        #endif
    }

    static func directory(_ selection: SourceSelection) -> URL? {
        guard let root, Pref.watch.value, selection == .current, !selection.groups.isEmpty else { return nil }
        let env = ProcessInfo.processInfo.environment
        let locations = ["CODEX_HOME", "DSH_HOME", "CLAUDE_CONFIG_DIR", "GROK_HOME", "GEMINI_CLI_HOME"].map {
            env[$0] ?? ""
        }
        let scope = ([selection.workerArgument] + locations).joined(separator: "\u{0}")
        let dir = root.appendingPathComponent(UsageDisk.digest(scope), isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return dir
        } catch { return nil }
    }

    static func clear() {
        guard let root else { return }
        // This directory is exclusively ours. Never touch any model's raw files.
        try? FileManager.default.removeItem(at: root)
    }

    static func expireOldFiles(_ dir: URL, now: Date = Date()) {
        let calendar = Calendar.current
        guard let cutoff = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) else {
            return
        }
        let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
        for file in files ?? [] where file.pathExtension == "usage" {
            guard
                let date = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate,
                date < cutoff
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}

struct VerifiedDay: Codable, Equatable, Sendable {
    let day: Date
    let total: TokenTotals
    let sources: [String: TokenTotals]

    func valid(on date: Date, selection: SourceSelection) -> Bool {
        guard day == Calendar.current.startOfDay(for: date), sources.count == selection.groups.count else {
            return false
        }
        var sum = TokenTotals()
        for kind in selection.groups {
            guard let n = sources[kind.rawValue], n.input >= n.cachedInput,
                [n.input, n.output, n.cachedInput, n.requests, n.cacheWriteInput, n.reasoning].allSatisfy({
                    (0...Int.max / 16).contains($0)
                })
            else { return false }
            sum.input += n.input
            sum.output += n.output
            sum.cachedInput += n.cachedInput
            sum.requests += n.requests
            sum.cacheWriteInput += n.cacheWriteInput
            sum.reasoning += n.reasoning
        }
        return sum == total
    }
}

/// The latest *complete* snapshot is a fallback, not a running sum or a
/// high-water mark. A verified deletion can legitimately reduce the totals.
@MainActor final class DayGuard {
    nonisolated static let notice = "今日记录不完整，暂用上次完整统计。"
    private var last: VerifiedDay?
    private var saved: VerifiedDay?
    private var nextSave = Date.distantPast
    private var url: URL?
    private var selection = SourceSelection.all

    func begin(_ selection: SourceSelection, directory: URL?, now: Date = Date()) {
        self.selection = selection
        url = directory?.appendingPathComponent("today.bin")
        let disk = url.flatMap { UsageDisk.load(VerifiedDay.self, from: $0) }
        last = disk?.valid(on: now, selection: selection) == true ? disk : nil
        if let directory {
            DispatchQueue.global(qos: .utility).async { UsageCache.expireOldFiles(directory, now: now) }
        }
        saved = last
        nextSave = .distantPast
    }

    func reset() {
        flush()
        last = nil
        saved = nil
        url = nil
    }

    func flush() {
        if let last, last != saved, let url, UsageDisk.save(last, to: url) { saved = last }
    }

    func protect(_ total: inout TokenTotals, lines: inout [SourceLine], issue: inout String?, at date: Date) {
        let start = Calendar.current.startOfDay(for: date)
        if last?.day != start { last = nil }
        if issue != nil {
            // A partial stream may still be growing. Don't freeze the counter
            // indefinitely on clients which only finalise some requests.
            if issue == "部分输出尚未结算", let last, total.input >= last.total.input,
                total.output >= last.total.output, total.requests >= last.total.requests
            {
                return
            }
            if let last {
                total = last.total
                for i in lines.indices {
                    lines[i].totals = last.sources[lines[i].kind.rawValue] ?? .zero
                }
                issue = Self.notice
            }
            return
        }
        let incoming = VerifiedDay(
            day: start, total: total,
            sources: Dictionary(uniqueKeysWithValues: lines.map { ($0.kind.rawValue, $0.totals) }))
        guard incoming != last || incoming != saved, incoming.valid(on: date, selection: selection) else {
            return
        }
        last = incoming
        if nextSave <= date || nextSave.timeIntervalSince(date) > 30 {
            nextSave = date.addingTimeInterval(30)
            flush()
        }
    }
}
