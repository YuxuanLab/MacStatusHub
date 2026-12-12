import Foundation

/// The API worker appends one receipt after each completed call. Older rows contain
/// a local completion time and counts, with no measured interval.
enum DeepSeekWorkerLine {
    static let fileName = "worker-usage.jsonl"

    private struct Receipt: Decodable {
        var ts: String
        var provider: String
        var model: String
        var input_tokens: Int64?
        var output_tokens: Int64?
        var end_ms: Int64?
        var duration_ms: Int64?
    }

    static func extract(_ bytes: UnsafeRawBufferPointer, offset: Int64) -> LineExtraction<DshLine> {
        guard let row = try? JSONDecoder().decode(Receipt.self, from: Data(bytes)),
              row.provider == "deepseek", !row.model.isEmpty,
              let input = row.input_tokens, input >= 0,
              let output = row.output_tokens, output >= 0,
              let end = row.end_ms ?? completionTime(row.ts), end > 0 else { return .blank }

        let id = "deepseek-api:\(row.ts):\(offset):\(input):\(output)"
        let usage = TokenUsage(input: TokenCount.clamp(input), output: TokenCount.clamp(output))
        let message = DshAssistantMessage(id: id, model: row.model, provider: row.provider, usage: usage)
        var records: [DshRecord] = []
        if let duration = row.duration_ms, duration > 0, duration < end {
            records.append(.event(timeMs: end - duration, kind: .stepStart))
        }
        records.append(.event(timeMs: end, kind: .assistantMessage(message)))
        return .line(DshLine(records: records))
    }

    private static func completionTime(_ stamp: String) -> Int64? {
        if let absolute = Timestamp.parse(stamp) { return absolute }
        guard stamp.utf8.count == 19 else { return nil }
        let local = stamp.replacingOccurrences(of: "T", with: " ") + ",000"
        return Array(local.utf8).withUnsafeBufferPointer { WallClock($0)?.unixMs(in: .current) }
    }
}
