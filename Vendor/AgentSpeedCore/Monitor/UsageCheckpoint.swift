import CryptoKit
import Darwin
import Foundation

/// The caller supplies an app-private, versioned cache directory. All cache data
/// are disposable. There are no transcript paths, session IDs or prompts on disk.
public enum UsageDisk {
    public static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let st = FileStat.lstat(url.path), st.isRegularFile, st.size > 32, st.size <= 8 << 20,
            let blob = try? Data(contentsOf: url), blob.count > 32
        else { return nil }
        let payload = blob.dropFirst(32)
        guard SHA256.hash(data: payload).elementsEqual(blob.prefix(32)) else { return nil }
        return try? JSONDecoder().decode(type, from: payload)
    }

    @discardableResult public static func save<T: Encodable>(_ value: T, to url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        guard FileStat.lstat(folder.path)?.isDirectory == true,
            let payload = try? JSONEncoder().encode(value), payload.count < (8 << 20) - 32
        else { return false }
        do {
            var blob = Data(SHA256.hash(data: payload))
            blob.append(payload)
            try blob.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch { return false }
    }
}

/// Ownership across live, restored, and archived files. The current file is
/// never persisted if any of its claims depended on a different file.
final class UsageClaims: @unchecked Sendable {
    // The same serial owner as TranscriptSession and its deduper.
    private var owners: [UInt64: FileID] = [:]
    private var byFile: [FileID: [UInt64]] = [:]
    private var conflicts = Set<FileID>()
    var count: Int { owners.count }

    private static func fingerprint(_ key: String) -> UInt64 {
        SHA256.hash(data: Data(key.utf8)).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
    }

    func owner(_ key: String) -> FileID? { owners[Self.fingerprint(key)] }

    func other(_ key: String, for file: FileID) -> Bool {
        if let id = owner(key), id != file {
            conflicts.insert(file)
            return true
        }
        return false
    }

    func claim(_ key: String, for file: FileID) -> Deduper.Claim {
        let hash = Self.fingerprint(key)
        if let id = owners[hash] {
            if id == file { return .sameFile }
            conflicts.insert(file)
            return .otherFile
        }
        owners[hash] = file
        byFile[file, default: []].append(hash)
        return .new
    }

    func keys(for file: FileID) -> Data? {
        guard !conflicts.contains(file) else { return nil }
        return (byFile[file] ?? []).withUnsafeBytes { Data($0) }
    }

    func restore(_ data: Data, for file: FileID) -> Bool {
        guard data.count % 8 == 0 else { return false }
        let keys = data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 8).map {
                bytes.loadUnaligned(fromByteOffset: $0, as: UInt64.self)
            }
        }
        guard keys.allSatisfy({ owners[$0] == nil }) else { return false }
        for hash in keys { owners[hash] = file }
        byFile[file] = keys
        return true
    }
}

struct UsageDay: Codable {
    let start: Int64
    let source: SourceKind
    var totals = TokenTotals()
    var usage: TokenUsage {
        TokenUsage(
            input: totals.input, cachedInput: totals.cachedInput, cacheWriteInput: totals.cacheWriteInput,
            output: totals.output, reasoning: totals.reasoning)
    }
    var valid: Bool {
        [
            totals.requests, totals.input, totals.cachedInput, totals.cacheWriteInput, totals.output,
            totals.reasoning,
        ]
        .allSatisfy { (0...Int.max / 16).contains($0) } && totals.cachedInput <= totals.input
    }
}

extension TokenTotals {
    mutating func addCached(_ other: Self) {
        requests = requests.saturatingAdd(other.requests)
        input = input.saturatingAdd(other.input)
        cachedInput = cachedInput.saturatingAdd(other.cachedInput)
        cacheWriteInput = cacheWriteInput.saturatingAdd(other.cacheWriteInput)
        output = output.saturatingAdd(other.output)
        reasoning = reasoning.saturatingAdd(other.reasoning)
    }
}

/// Numeric parser position. The header, latest model and quota are re-read by
/// byte offset only when necessary; none of those values enter the cache.
struct CodexPosition: Codable, Sendable {
    var header: Int64?
    var context: Int64?
    var quota: Int64?
    var pendingStart: Int64?
    var firstOutput: Int64?
    var reasoningEnd: Int64?
    var streaming = false
    var modern = false
    var legacy: CodexRawUsage?
    var phase = AgentPhase.idle
    var since: Int64?
    var inFlight: Int64?
    var lastLine: Int64?
}

/// One real, finalized sample for a warm Codex resume. Never feed this
/// reference back into the engine, timeline or usage ledger.
private struct ResumeRate: Codable {
    let ended: Int64
    let rate: Double
    let modelDigest: String?
}

private struct FileSnapshot: Codable {
    static let format = 2
    let version: Int
    let file: String
    let zone: String
    let size: Int64
    let modified: Int64
    let changed: Int64
    let completed: Int64
    let sample: Data
    let when: Int64
    let days: [UsageDay]
    let keys: Data
    let position: CodexPosition?
    let resumeRate: ResumeRate?
    let activeDatabase: Bool?
}

/// One checkpoint per discovered file. Replaced files get a new identity.
/// A change at the same length is a rewrite, never an append.
final class UsageCheckpoint {
    private let url: URL
    private let fileKey: String
    private let zone: String
    private let seekable: Bool
    private(set) var days: [UsageDay] = []
    private var pending: [String: ResponseRecord] = [:]
    private var resumeRate: ResumeRate?
    private var sampleModel: String?

    func displayReference(now: Int64, model: String?) -> Double? {
        guard let sample = resumeRate, sample.ended <= now, sample.ended >= now - SpeedEngine.fallbackWindowMs,
              sample.rate.isFinite, sample.rate > 0, sampleModel == nil || model == nil || sampleModel == model else { return nil }
        return sample.rate
    }
    private var failed = false
    private var lastSave: Int64 = 0
    private var dirty = false
    private var previousSample: (Int64, Data)?
    private var beganAt: Int64?
    private var nextDay: Int64?
    private let calendar = Calendar.current
    var invalid: Bool { failed }
    private(set) var verifiedBytes: Int64 = 0

    init(file: TrackedFile, directory: URL) {
        let identity = file.lastStat.identity
        fileKey = UsageDisk.digest(
            "\(file.family.rawValue)|\(identity.device):\(identity.inode)|\(file.path)")
        url = directory.appendingPathComponent(fileKey + ".usage")
        zone = "\(calendar.identifier)|\(calendar.timeZone.identifier)"
        seekable =
            (file.family == .codex || file.family == .deepseekWorker)
            && !TranscriptReader.isCompressedStream(file.path) && !TranscriptReader.isFrameStream(file.path)
    }

    static func cutoff(now: Int64) -> Int64 {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date(timeIntervalSince1970: Double(now) / 1000))
        return Clock.milliseconds(cal.date(byAdding: .day, value: -6, to: today) ?? today)
    }

    func invalidate() { failed = true }

    /// Metadata proves an unchanged snapshot. On growth check blocks of the
    /// prefix including the previous boundary to catch truncation/replacement.
    private func sample(path: String, length: Int64, identity: FileIdentity) -> Data? {
        guard length >= 0 else { return nil }
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        guard let st = FileStat.fstat(fd), st.isRegularFile, st.identity == identity, st.size >= length else {
            return nil
        }
        var digest = SHA256()
        let block = min(4096, Int(length))
        var bytes = Data(count: block)
        let positions = Set([0, max(0, length / 2 - Int64(block) / 2), length - Int64(block)]).sorted()
        if block > 0 {
            for position in positions {
                guard
                    bytes.withUnsafeMutableBytes({ Darwin.pread(fd, $0.baseAddress, block, position) })
                        == block
                else { return nil }
                verifiedBytes += Int64(block)
                digest.update(data: bytes)
            }
        }
        return Data(digest.finalize())
    }

    private func contextLine(_ offset: Int64, file: TrackedFile, end: Int64) -> CodexLine? {
        guard offset >= 0, offset < end else { return nil }
        let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        guard let st = FileStat.fstat(fd), st.isRegularFile, st.identity == file.lastStat.identity else {
            return nil
        }
        var buffer = Data(count: 4096)
        var line = Data()
        while offset + Int64(line.count) < end && line.count < 32 << 20 {
            let at = offset + Int64(line.count)
            let n = buffer.withUnsafeMutableBytes {
                Darwin.pread(fd, $0.baseAddress, min(4096, Int(end - at)), at)
            }
            guard n > 0 else { return nil }
            verifiedBytes += Int64(n)
            if let stop = buffer.prefix(n).firstIndex(of: 10) {
                line.append(buffer.prefix(stop))
                guard case .line(let value) = line.withUnsafeBytes({ CodexLineExtractor.extract($0) }) else {
                    return nil
                }
                return value
            }
            line.append(buffer.prefix(n))
        }
        return nil
    }

    /// Returns the byte position of the last complete line, or nil for a cold read.
    func restore(file: TrackedFile, claims: UsageClaims, now: Int64, live: Bool) -> Int64? {
        let stat = file.lastStat
        guard let saved = UsageDisk.load(FileSnapshot.self, from: url),
            saved.version == FileSnapshot.format, saved.file == fileKey, saved.zone == zone,
            saved.when <= now, saved.when >= Self.cutoff(now: now),
            saved.size >= 0, saved.size <= stat.size, saved.completed >= 0, saved.completed <= saved.size,
            saved.days.allSatisfy({ $0.valid && file.family.sources.contains($0.source) }),
            (saved.size == stat.size && saved.modified == stat.modifiedNs && saved.changed == stat.changedNs)
                || (seekable && saved.size < stat.size && saved.modified <= stat.modifiedNs)
        else { return nil }
        // A whole-file checkpoint only has counters. For a recently open
        // Antigravity step we need its phase and timing references as well.
        if live, file.family == .antigravity, saved.activeDatabase != false,
           stat.modifiedMs >= now - SpeedEngine.staleMs { return nil }
        if seekable && saved.size != stat.size {
            guard sample(path: file.path, length: saved.completed, identity: stat.identity) == saved.sample
            else { return nil }
        }
        var parser = file.parser
        if file.family == .codex && seekable {
            guard let position = saved.position else { return nil }
            if live || saved.completed < stat.size {
                guard
                    parser.restoreCodex(
                        position, read: { self.contextLine($0, file: file, end: saved.completed) })
                else { return nil }
            }
        }
        guard claims.restore(saved.keys, for: file.fileID) else { return nil }
        file.parser = parser
        if seekable, file.family == .codex, let sample = saved.resumeRate,
           sample.ended >= now - SpeedEngine.fallbackWindowMs, sample.ended <= now {
            // An unchanged weekly read skips parser reconstruction.
            if !live && saved.completed == stat.size {
                resumeRate = sample
            } else if sample.modelDigest == nil || parser.state.model == nil || sample.modelDigest == parser.state.model.map(UsageDisk.digest) {
                resumeRate = sample
                sampleModel = parser.state.model
            }
        }
        let cutoff = Self.cutoff(now: now)
        days = saved.days.filter { $0.start >= cutoff }
        lastSave = saved.when
        previousSample = (saved.completed, saved.sample)
        if seekable {
            file.reader = TranscriptReader(path: file.path, start: .end(saved.completed))
        } else {
            file.restoredWholeFile = true
        }
        return saved.completed
    }

    func record(_ row: ResponseRecord, now: Int64) {
        guard !failed else { return }
        if row.endMs > now {
            failed = true
            return
        }
        if seekable {
            if row.source == .codex, row.endMs >= now - SpeedEngine.fallbackWindowMs,
               row.endMs >= (resumeRate?.ended ?? .min), let sample = row.liveOutputSample {
                sampleModel = row.model
                resumeRate = ResumeRate(ended: row.endMs, rate: sample.rate,
                                        modelDigest: row.model.map(UsageDisk.digest))
            }
            accumulate(row)
        } else {
            pending[row.key] = row
        }
    }

    private func accumulate(_ row: ResponseRecord) {
        guard row.isFinal else {
            failed = true
            return
        }
        if let first = beganAt, let end = nextDay, row.endMs >= first && row.endMs < end {
            // Most receipts fall into the same day as the previous one.
        } else {
            let d = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(row.endMs) / 1000))
            beganAt = Clock.milliseconds(d)
            nextDay = calendar.date(byAdding: .day, value: 1, to: d).map(Clock.milliseconds)
        }
        guard let day = beganAt else { return }
        let idx = days.lastIndex { $0.start == day && $0.source == row.source } ?? days.count
        if idx == days.count { days.append(UsageDay(start: day, source: row.source)) }
        let u = row.usage
        days[idx].totals.addCached(
            TokenTotals(
                requests: row.requestCount, input: u.input, cachedInput: u.cachedInput,
                cacheWriteInput: u.cacheWriteInput, output: u.output, reasoning: u.reasoning))
        dirty = true
    }

    func prefixChanged(_ file: TrackedFile) -> Bool {
        guard seekable, let (length, stamp) = previousSample else { return false }
        return sample(path: file.path, length: length, identity: file.lastStat.identity) != stamp
    }

    /// Never checkpoint an incomplete read or a database changed during the read.
    func finish(file: TrackedFile, result: FileTailer.ReadResult, claims: UsageClaims, now: Int64, live: Bool)
    {
        guard !failed, !file.restoredWholeFile else { return }
        guard !result.failed, !result.oversized, !result.didReset, !file.parser.isUnsupported,
            !file.parser.hasPartialHistory, file.state.malformedLines == 0
        else {
            failed = true
            return
        }
        if !seekable {
            guard !live else {
                pending.removeAll()
                return
            }
            for row in pending.values { accumulate(row) }
            pending.removeAll()
        }
        guard !failed, !live || (dirty && now - lastSave >= 10_000) else { return }
        guard let keys = claims.keys(for: file.fileID), let stat = file.family.stat(file.path),
            stat == file.lastStat
        else { return }
        let offset = file.reader.completeOffset ?? stat.size
        var digest = Data()
        if seekable {
            guard offset >= 0, offset <= stat.size,
                let hash = sample(path: file.path, length: offset, identity: stat.identity)
            else { return }
            digest = hash
        }
        let cutoff = Self.cutoff(now: now)
        days.removeAll { $0.start < cutoff }
        guard days.count <= 14, days.allSatisfy(\.valid) else { return }
        let saved = FileSnapshot(
            version: FileSnapshot.format, file: fileKey, zone: zone, size: stat.size,
            modified: stat.modifiedNs, changed: stat.changedNs,
            completed: offset, sample: digest, when: now, days: days, keys: keys,
            position: seekable ? file.parser.codexPosition : nil,
            resumeRate: resumeRate,
            activeDatabase: file.family == .antigravity ? file.state.phase != .idle : nil)
        if UsageDisk.save(saved, to: url) {
            lastSave = now
            previousSample = (offset, digest)
            dirty = false
        }
    }
}
