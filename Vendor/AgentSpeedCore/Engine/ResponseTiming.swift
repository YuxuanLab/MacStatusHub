import Foundation

/// Interval rules of METRICS 3.3.
enum ResponseTiming {
    static let maxIntervalMs: Int64 = 15 * 60_000
    static let minDurationMs: Int64 = 500

    /// The widened start (`startMs'`) of a valid interval, or nil when the interval does not count as speed.
    static func effectiveStart(startMs: Int64?, endMs: Int64) -> Int64? {
        guard let startMs, endMs >= startMs else { return nil }
        // A saturated start (METRICS 3.6) can be farther than Int64 spans from the end.
        let (span, overflow) = endMs.subtractingReportingOverflow(startMs)
        guard !overflow, span <= maxIntervalMs else { return nil }
        return min(startMs, endMs - minDurationMs)
    }

    /// Length of the intersection of `[a0, a1]` and `[b0, b1]` in milliseconds.
    @inline(__always)
    static func overlap(_ a0: Int64, _ a1: Int64, _ b0: Int64, _ b1: Int64) -> Int64 {
        max(0, min(a1, b1) - max(a0, b0))
    }

    /// Floor division for bucket indices.
    @inline(__always)
    static func second(of ms: Int64) -> Int64 {
        ms >= 0 ? ms / 1000 : -((-ms + 999) / 1000)
    }
}

/// Non-reasoning output for the menu only. No changes to daily/weekly
/// ledgers, request duration, charging, or the original response record.
public struct LiveOutputSample: Sendable {
    public let startMs: Int64
    public let tokens: Int
    public let segmented: Bool
    public let estimated: Bool
    public let durationMs: Int64
    public var rate: Double { Double(tokens) * 1000 / Double(durationMs) }
}

extension ResponseRecord {
    public var liveOutputSample: LiveOutputSample? {
        guard isFinal, let sent = startMs, endMs >= sent else { return nil }
        let split = source == .antigravity || source == .codex
        let count = split ? max(0, usage.output - min(usage.output, max(0, usage.reasoning))) : usage.output
        let tokens = responseTokens.flatMap { $0 > 0 && $0 <= usage.output ? $0 : nil } ?? count
        guard tokens > 0 else { return nil }
        // Buffered Codex records can all land at the same instant. A few
        // milliseconds between completed items are not a reliable token clock.
        let boundary = displayStartMs.flatMap { t -> Int64? in
            guard split, t >= sent, t < endMs, endMs.subtractingReportingOverflow(t).overflow == false else { return nil }
            if source == .codex && endMs - t < ResponseTiming.minDurationMs { return nil }
            return t
        }
        let origin = boundary ?? sent
        guard let start = ResponseTiming.effectiveStart(startMs: origin, endMs: endMs) else { return nil }
        return LiveOutputSample(startMs: start, tokens: tokens, segmented: boundary != nil,
            estimated: split && (source == .codex || boundary == nil || start != origin), durationMs: endMs - start)
    }
}

/// A response with a valid interval, ready for speed math.
struct TimedResponse: Sendable {
    let record: ResponseRecord
    let startMs: Int64
    var endMs: Int64 { record.endMs }
    var durationMs: Int64 { record.endMs - startMs }
    let liveSample: LiveOutputSample?
    var output: Double { Double(liveSample?.tokens ?? record.usage.output) }
    var total: Double { Double(record.usage.total) }
    /// Reasoning tokens, never more than the output (METRICS 6.9).
    var reasoning: Double { liveSample == nil ? Double(min(record.usage.reasoning, record.usage.output)) : 0 }

    init?(_ record: ResponseRecord, forLiveDisplay: Bool = false) {
        self.record = record
        if forLiveDisplay && record.isFinal && (record.source == .codex || record.source == .antigravity) {
            guard let sample = record.liveOutputSample else { return nil }
            liveSample = sample
            startMs = sample.startMs
        } else {
            guard let start = ResponseTiming.effectiveStart(startMs: record.startMs, endMs: record.endMs) else { return nil }
            liveSample = nil
            startMs = start
        }
    }

    /// Spreads output and total tokens uniformly over one-second buckets in `firstSecond...lastSecond`.
    func distribute(firstSecond: Int64, lastSecond: Int64, _ body: (_ second: Int64, _ output: Double, _ total: Double) -> Void) {
        let from = max(firstSecond, ResponseTiming.second(of: startMs))
        let to = min(lastSecond, ResponseTiming.second(of: endMs))
        guard from <= to else { return }
        let duration = Double(durationMs)
        var second = from
        while second <= to {
            let overlap = ResponseTiming.overlap(second * 1000, (second + 1) * 1000, startMs, endMs)
            if overlap > 0 {
                let share = Double(overlap) / duration
                body(second, output * share, total * share)
            }
            second += 1
        }
    }
}
