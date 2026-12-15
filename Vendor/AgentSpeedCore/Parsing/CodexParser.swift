import Foundation

/// Per-file Codex state machine (METRICS 4.2).
struct CodexParser: Sendable {
    static let copiedHistoryToleranceMs: Int64 = 2000
    static let defaultAgentPath = "/root"

    let agentId: String
    let fileID: FileID
    private(set) var state = AgentState(source: .codex)

    private var myAgentPath = CodexParser.defaultAgentPath
    private var pendingStartMs: Int64?
    private var streaming = false
    private var location: Int64?
    private var headerOffset: Int64?
    private var contextOffset: Int64?
    private var quotaOffset: Int64?

    var position: CodexPosition {
        CodexPosition(header: headerOffset, context: contextOffset, quota: quotaOffset, pendingStart: pendingStartMs,
                      firstOutput: firstOutputMs, reasoningEnd: reasoningEndMs, streaming: streaming, modern: sawModernUsage,
                      legacy: previousLegacyTotals, phase: state.phase, since: state.phaseSinceMs,
                      inFlight: state.inFlightStartMs, lastLine: state.lastLineMs)
    }

    mutating func consumeAt(_ offset: Int64, bytes: UnsafeRawBufferPointer, deduper: inout Deduper, emit: (ResponseUpsert) -> Void) {
        location = offset >= 0 ? offset : nil
        consume(CodexLineExtractor.extract(bytes), deduper: &deduper, emit: emit)
        location = nil
    }

    mutating func restore(_ saved: CodexPosition, read: (Int64) -> CodexLine?) -> Bool {
        var empty = Deduper(capacity: 1)
        if let index = saved.header {
            guard let line = read(index), case .sessionMeta = line.kind else { return false }
            consume(.line(line), deduper: &empty) { _ in }
            headerOffset = index
        }
        if let index = saved.context {
            guard let line = read(index), case .turnContext = line.kind else { return false }
            consume(.line(line), deduper: &empty) { _ in }
            contextOffset = index
        }
        if let index = saved.quota {
            guard let line = read(index), let limits = line.rateLimits, let stamp = line.timestampMs else { return false }
            noteQuota(limits, at: stamp)
            quotaOffset = index
        }
        pendingStartMs = saved.pendingStart
        firstOutputMs = saved.firstOutput
        reasoningEndMs = saved.reasoningEnd
        streaming = saved.streaming
        sawModernUsage = saved.modern
        previousLegacyTotals = saved.legacy
        state.phase = saved.phase
        state.phaseSinceMs = saved.since
        state.inFlightStartMs = saved.streaming ? (saved.reasoningEnd ?? saved.firstOutput) : nil
        state.lastLineMs = saved.lastLine
        return true
    }
    /// The output line that started the streaming response (METRICS 4.2).
    private var firstOutputMs: Int64?
    private var reasoningEndMs: Int64?
    private var sawModernUsage = false
    private var previousLegacyTotals: CodexRawUsage?
    /// `model_provider` of the first `session_meta` (METRICS 3.2).
    private var provider: String?
    /// Lines of a paginated sub-agent below this ordinal copy its parent's records (METRICS 3.5).
    private var subagentStartOrdinal: Int64?
    /// The account's limits from the newest token count of this file that had a window (QUOTAS 3).
    private(set) var quota: QuotaSnapshot?
    /// Every token count with a window and a reset since the last take, for the quota estimate (QUOTAS 10.4); nil
    /// while nobody collects them.
    private var quotaLines: [QuotaCodexLine]?

    init(agentId: String, fileID: FileID) {
        self.agentId = agentId
        self.fileID = fileID
    }

    mutating func noteMalformedLine() {
        state.malformedLines += 1
    }

    mutating func takeToolCompletions() -> [ToolCompletion] {
        state.actions.takeCompletions()
    }

    mutating func setSeeding(_ seeding: Bool) {
        state.actions.marksSeeded = seeding
    }

    mutating func keepCompletionsOnly() {
        state.actions.storesActions = false
    }

    mutating func collectQuotaLines() {
        if quotaLines == nil { quotaLines = [] }
    }

    mutating func takeQuotaLines() -> [QuotaCodexLine] {
        guard let lines = quotaLines, !lines.isEmpty else { return [] }
        quotaLines = []
        return lines
    }

    mutating func consume(
        _ extraction: LineExtraction<CodexLine>,
        tools: [ToolEvent] = [],
        deduper: inout Deduper,
        emit: (ResponseUpsert) -> Void
    ) {
        switch extraction {
        case .blank:
            return
        case .malformed:
            state.malformedLines += 1
            return
        case .line(let line):
            consume(line, tools: tools, deduper: &deduper, emit: emit)
        }
    }

    private mutating func consume(_ line: CodexLine, tools: [ToolEvent], deduper: inout Deduper, emit: (ResponseUpsert) -> Void) {
        guard let timestamp = line.timestampMs else { return }
        if case .sessionMeta(let meta) = line.kind {
            // Only the first session_meta applies; sub-agent files copy their parent's right after their own.
            guard state.thread == nil else { return }
            state.noteLine(at: timestamp)
            headerOffset = location
            state.thread = SessionThread(id: meta.id, parentId: meta.parentThreadId, createdMs: timestamp)
            if let cwd = meta.cwd { state.setProject(fromWorkingDirectory: cwd) }
            myAgentPath = meta.agentPath ?? Self.defaultAgentPath
            state.isSubagent = meta.isSubagent
            provider = meta.modelProvider
            subagentStartOrdinal = meta.subagentStartOrdinal
            return
        }
        if let created = state.thread?.createdMs, timestamp < created - Self.copiedHistoryToleranceMs {
            return
        }
        if let start = subagentStartOrdinal, let ordinal = line.ordinal, ordinal < start {
            return
        }
        state.noteLine(at: timestamp)
        if let limits = line.rateLimits { noteQuota(limits, at: timestamp) }
        // After the line, with the model of the current turn (METRICS 6.10).
        defer { state.actions.record(tools, at: timestamp, model: state.model) }
        var requestModes = ExecutionModes.empty
        switch line.modeUpdate {
        case .none: break
        case .turn(let facts):
            state.modes = ExecutionModes(state.modes.facts.filter { $0.scope != .turn } + facts.facts)
        case .session(let settings):
            var facts = state.modes.facts
            for setting in settings {
                facts.removeAll {
                    $0.kind == setting.kind && $0.evidence == .selected && $0.scope == .session && $0.provider == setting.provider
                }
                if let fact = setting.fact { facts.append(fact) }
            }
            state.modes = ExecutionModes(facts)
        case .request(let facts):
            requestModes = facts
        }

        switch line.kind {
        case .sessionMeta:
            return

        case .turnContext(let model, let cwd):
            if let model { state.model = model; contextOffset = location }
            if let cwd { state.setProject(fromWorkingDirectory: cwd) }

        case .input:
            markInput(at: timestamp)

        case .agentMessage(let recipient):
            // A mailbox input marks a possible request start; an orchestrator may receive it while blocked.
            if recipient == myAgentPath, !streaming { pendingStartMs = timestamp }

        case .reasoningCompleted, .output:
            // Codex writes completed items, not deltas. Only the first reasoning
            // item's end can bound the start of subsequent non-reasoning output.
            if !streaming {
                firstOutputMs = timestamp
                if case .reasoningCompleted = line.kind { reasoningEndMs = timestamp }
            }
            streaming = true
            state.setPhase(.generating, at: timestamp, inFlightStartMs: reasoningEndMs ?? firstOutputMs)

        case .modernUsage(let responseId, let threadId, let model, let usage):
            sawModernUsage = true
            let key = responseId ?? "codex:\(threadId ?? state.thread?.id ?? agentId):\(timestamp)"
            guard deduper.claim(key, for: fileID) == .new else { return }
            // The compaction receipt can precede the new turn_context. Its model applies only to this request.
            complete(key: key, usage: usage.normalized, modes: state.modes.merging(requestModes),
                     responseModel: model, at: timestamp, emit: emit)

        case .legacyUsage(let threadId, let info):
            if sawModernUsage {
                // A response that ended without a usage record (seen when an orchestrator starts waiting).
                if streaming { finishWithoutUsage(at: timestamp) }
                return
            }
            guard let info, let total = info.total else { return }
            let tokens: CodexRawUsage
            if let previous = previousLegacyTotals {
                let (delta, hasNegative) = total.delta(since: previous)
                if delta.total == 0 { return }
                tokens = hasNegative ? (info.last ?? .zero) : delta
            } else {
                tokens = info.last ?? total
            }
            previousLegacyTotals = total
            let key = "codex-legacy:\(threadId ?? state.thread?.id ?? agentId):\(total.total)"
            guard deduper.claim(key, for: fileID) == .new else { return }
            complete(key: key, usage: tokens.normalized, modes: state.modes, at: timestamp, emit: emit)

        case .turnEnded:
            state.setPhase(.idle, at: timestamp)
            pendingStartMs = nil
            reasoningEndMs = nil
            streaming = false

        case .other:
            break
        }
    }

    /// Whatever the usage rules do with the line; a token count without a usable window replaces nothing.
    private mutating func noteQuota(_ limits: CodexRateLimits, at timestamp: Int64) {
        let windows = limits.windows(timestampMs: timestamp)
        if quotaLines != nil {
            let line = QuotaCodexLine(file: agentId, ts: timestamp, windows: windows, plan: limits.planType)
            if !line.windows.isEmpty { quotaLines?.append(line) }
        }
        guard !windows.isEmpty, timestamp > quota?.observedMs ?? .min else { return }
        quotaOffset = location
        quota = QuotaSnapshot(source: .codex, observedMs: timestamp, windows: windows)
    }

    private mutating func markInput(at timestamp: Int64) {
        guard !streaming else { return }
        pendingStartMs = timestamp
        reasoningEndMs = nil
        state.setPhase(.generating, at: timestamp)
    }

    private mutating func finishWithoutUsage(at timestamp: Int64) {
        pendingStartMs = timestamp
        streaming = false
        reasoningEndMs = nil
        state.setPhase(.tools, at: timestamp)
    }

    /// `modes`: a snapshot of the context, plus the response's own request facts.
    private mutating func complete(key: String, usage: TokenUsage, modes: ExecutionModes,
                                   responseModel: String? = nil, at timestamp: Int64,
                                   emit: (ResponseUpsert) -> Void) {
        var record = ResponseRecord(
            key: key,
            source: .codex,
            agentId: agentId,
            model: responseModel ?? state.model,
            startMs: pendingStartMs,
            endMs: timestamp,
            usage: usage,
            provider: provider,
            modes: modes,
            firstMs: streaming ? firstOutputMs : nil
        )
        record.displayStartMs = reasoningEndMs
        finishWithoutUsage(at: timestamp)
        emit(ResponseUpsert(record: record, isCompletion: true))
    }
}
