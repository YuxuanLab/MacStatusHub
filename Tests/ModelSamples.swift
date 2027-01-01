import AgentSpeedCore
import Foundation
import SQLite3

// Tiny synthetic transcripts, written strictly inside the disposable fixture tree.
func addCLISamples(_ root: URL, config: inout MonitorConfiguration) throws {
    let claude = root.appendingPathComponent("claude/projects")
    let gemini = root.appendingPathComponent("gemini/tmp")
    let files: [(URL, String)] = [
        (
            claude.appendingPathComponent("sample/11111111-1111-4111-8111-111111111111.jsonl"),
            """
            {"type":"user","uuid":"user-1","sessionId":"sample","timestamp":"2026-02-20T09:01:01Z","message":{"role":"user","content":"sample"}}
            {"type":"assistant","uuid":"answer-1","requestId":"sample-req","sessionId":"sample","timestamp":"2026-02-20T09:01:03Z","message":{"id":"sample-msg","role":"assistant","model":"claude-sonnet-4","stop_reason":"end_turn","content":[{"type":"text","text":"sample"}],"usage":{"input_tokens":120,"output_tokens":42,"cache_read_input_tokens":12}}}

            """
        ),
        (
            claude.appendingPathComponent("sample/33333333-3333-4333-8333-333333333333.jsonl"),
            """
            {"type":"user","entrypoint":"claude-desktop","uuid":"user-d","sessionId":"desktop","timestamp":"2026-02-20T09:01:01Z","message":{"role":"user","content":"sample"}}
            {"type":"assistant","entrypoint":"claude-desktop","uuid":"answer-d","requestId":"desktop-req","sessionId":"desktop","timestamp":"2026-02-20T09:01:03Z","message":{"id":"d-msg","role":"assistant","model":"claude-sonnet-4","stop_reason":"end_turn","content":[{"type":"text","text":"sample"}],"usage":{"input_tokens":96,"output_tokens":22,"cache_read_input_tokens":6}}}

            """
        ),
        (
            gemini.appendingPathComponent("sample/chats/session-2026-02-20T09-02-aaaa1111.json"),
            """
            {"sessionId":"aaaa1111-2222-4000-a000-000000000000","projectHash":"sample","startTime":"2026-02-20T09:02:00Z","lastUpdated":"2026-02-20T09:02:04Z","messages":[
             {"id":"u","timestamp":"2026-02-20T09:02:00Z","type":"user","content":"sample"},
             {"id":"a","timestamp":"2026-02-20T09:02:04Z","type":"gemini","model":"gemini-2.5-pro","content":"sample","tokens":{"input":90,"output":32,"thoughts":3,"cached":5,"tool":0,"total":125}}]}
            """
        ),
    ]
    for (file, contents) in files {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
    }
    config.enabledSources.insert(.claudeDesktop)
    config.locations[.claude] = [.path(claude.path)]
    config.locations[.gemini] = [.path(gemini.path)]
}

/// Test-only vendor transport. There is no URL loading session in these calls.
struct SampleQuotaTransport: QuotaHTTPTransport {
    var replaceLogin: URL? = nil
    func send(_ request: QuotaHTTPRequest) async throws(QuotaHTTPError) -> QuotaHTTPResponse {
        guard request.url.scheme == "https", request.url.host == "cloudcode-pa.googleapis.com",
            request.method == .post
        else { throw .disallowedURL }
        let payload: String
        switch request.url.path {
        case "/v1internal:loadCodeAssist":
            payload = #"{"cloudaicompanionProject":"sample-project"}"#
        case "/v1internal:retrieveUserQuota":
            if let replaceLogin {
                guard (try? Data("{}".utf8).write(to: replaceLogin, options: .atomic)) != nil else {
                    throw .transport("could not switch test session")
                }
            }
            payload =
                #"{"buckets":[{"modelId":"gemini-pro","remainingFraction":0.55},{"modelId":"gemini-flash","remainingFraction":0.91},{"modelId":"gemini-pro","remainingFraction":0.42}]}"#
        default: throw .disallowedURL
        }
        return QuotaHTTPResponse(status: 200, body: Data(payload.utf8))
    }
}

func verifyAdditionalQuotas(in root: URL) async throws {
    let now = Date()
    let ms = Int64(now.timeIntervalSince1970 * 1000)
    func write(_ s: String, _ relative: String) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: url)
    }
    let cache = """
        {"oauthAccount":{"accountUuid":"demo"},"cachedUsageUtilization":{"accountUuid":"demo","fetchedAtMs":\(ms),"utilization":{"five_hour":{"utilization":9},"seven_day":{"utilization":35}}}}
        """
    try write(cache, ".claude.json")
    let claude = await ProviderReader.cache(.claudeCode, at: now, home: root)
    precondition(claude?.choice(.claudeSession, at: now)?.remaining == 91)
    precondition(claude?.choice(.claudeWeek, at: now)?.remaining == 65)
    try write(
        cache.replacingOccurrences(of: "demo\",\"fetchedAtMs", with: "different\",\"fetchedAtMs"),
        ".claude.json")
    let changed = await ProviderReader.cache(.claudeCode, at: now, home: root, reusing: claude)
    precondition(changed == nil)
    print("PASS Claude cache, account switch and both periods")
    let iso = ISO8601DateFormatter()
    let billing = """
        {"ts":"\(iso.string(from: now))","msg":"billing: fetched credits config","ctx":{"config":{"currentPeriod":{"type":"MONTH","end":"\(iso.string(from: now.addingTimeInterval(3600)))"},"creditUsagePercent":17}}}

        """
    try write(billing, ".grok/logs/unified.jsonl")
    let grok = await ProviderReader.cache(.grokBuild, at: now, home: root)
    precondition(grok?.choice(.grok, at: now)?.remaining == 83)
    precondition(grok?.choice(.grok, at: now)?.label == "月")
    precondition(grok?.available(at: now.addingTimeInterval(3700)).isEmpty == true)
    let reused = await ProviderReader.cache(.grokBuild, at: now, home: root, reusing: grok)
    precondition(grok?.revision != nil && reused == grok)
    try FileManager.default.removeItem(at: root.appendingPathComponent(".grok/logs/unified.jsonl"))
    let removed = await ProviderReader.cache(.grokBuild, at: now, home: root, reusing: grok)
    precondition(removed == nil)
    print("PASS Grok local billing log, reset, file reuse and removal")
    try write(
        "{\"access_token\":\"fixture-only\",\"expiry_date\":\(ms+3_600_000)}", ".gemini/oauth_creds.json")
    let google = try await ProviderReader.google(home: root, transport: SampleQuotaTransport())
    precondition(google.available(at: now).count == 2)
    precondition(google.choice(.geminiCLI, at: now)?.remaining == 42)
    precondition(google.available(at: now.addingTimeInterval(86410)).isEmpty)
    guard let before = google.revision else { fatalError("Expected login metadata") }
    let cliFile = root.appendingPathComponent(".gemini/oauth_creds.json")
    do {
        _ = try await ProviderReader.google(
            home: root, transport: SampleQuotaTransport(replaceLogin: cliFile))
        preconditionFailure("A response from the previous login should be dropped")
    } catch ProviderFailure.loginChanged {}
    let after = ProviderReader.googleRevision(home: root)
    precondition(before != after)
    await MainActor.run {
        let activity = Activity()
        activity.extraReadings[.gemini] = google
        activity.invalidateGoogleIfChanged(previous: before, current: before)
        precondition(activity.extraReadings[.gemini] == google)
        activity.invalidateGoogleIfChanged(previous: before, current: after)
        precondition(activity.extraReadings[.gemini] == nil && activity.extraErrors[.gemini] != nil)
    }
    try FileManager.default.removeItem(at: cliFile)
    do {
        _ = try await ProviderReader.google(home: root, transport: SampleQuotaTransport())
        preconditionFailure("Missing logins cannot produce a result")
    } catch ProviderFailure.missingLogin {}
    print(
        "PASS Gemini CLI buckets, changed login, missing login and stale responses using a synthetic transport"
    )
    let body = Data(
        #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"2.87"},{"currency":"CNY","total_balance":"5.0123"}]}"#
            .utf8)
    let funds = ProviderReading(deepSeek: body, at: now)
    precondition(funds?.funds(at: now).count == 2)
    precondition(BarQuota.deepSeekCNY.extraLabel(funds, at: now, used: true) == "DS ¥5.01")
    precondition(BarQuota.deepSeekUSD.extraLabel(funds, at: now, used: false) == "DS $2.87")
    precondition(ProviderReading(deepSeek: Data(#"{"balance_infos":[]}"#.utf8), at: now) == nil)
    precondition(CurrencyAmount(currency: "CNY", raw: "12abc") == nil)
    precondition(CurrencyAmount(currency: "USD", raw: "0.001")?.short == "<$0.01")
    precondition((try? BalanceTransport.request(for: "bad\nvalue")) == nil)
    let request = try BalanceTransport.request(for: "fixture-only")
    precondition(
        request.url?.absoluteString == "https://api.deepseek.com/user/balance" && request.httpMethod == "GET")
    precondition(request.httpBody == nil && !request.httpShouldHandleCookies)
    precondition(ProviderReading(deepSeek: Data(repeating: 32, count: 65537), at: now) == nil)
    precondition(
        ProviderReading(
            deepSeek: Data(
                #"{"balance_infos":[{"currency":"USD","total_balance":"2.50"},{"currency":"USD","total_balance":"7"}]}"#
                    .utf8), at: now) == nil)
    precondition(
        BarQuota.deepSeekUSD.extraLabel(funds, at: now.addingTimeInterval(86401), used: false) == "DS USD —")
    precondition((try? BalanceTransport.request(for: String(repeating: "a", count: 513))) == nil)
    print("PASS DeepSeek balance parser, monetary units, invalid input and request without sending")
    verifyCodexReset()
    let weekly = Limit(minutes: 10080, used: 6, reset: now.addingTimeInterval(300))
    let short = Limit(minutes: 300, used: 75, reset: now.addingTimeInterval(30))
    let both = Balance(stamp: now, limits: [weekly, short], direct: false)
    let reset = now.addingTimeInterval(7 * 86400)
    func reading(_ used: Double, _ delay: Double, direct: Bool = false, shift: Double = 0) -> Balance {
        Balance(stamp: now.addingTimeInterval(delay),
                limits: [Limit(minutes: 10080, used: used, reset: reset.addingTimeInterval(shift))],
                direct: direct)
    }
    let server = reading(9, 0, direct: true)
    let late = reading(7, 15, shift: 3)
    let check = now.addingTimeInterval(20)
    precondition(!server.acceptsLocal(late, at: check))
    precondition(!server.acceptsLocal(late, at: now.addingTimeInterval(240)))
    precondition(!server.acceptsLocal(reading(9, 18, shift: 1), at: check))
    precondition(!server.acceptsLocal(reading(10, -1), at: check))
    precondition(server.acceptsLocal(reading(10, 19), at: check))
    precondition(server.acceptsLocal(reading(0, 19, shift: 86400), at: check))
    precondition(server.acceptsLocal(reading(8, 121), at: now.addingTimeInterval(122)))
    func due(_ value: Balance?, _ seconds: Double, open: Bool = false, pinned: Bool = true,
             last: Date = .distantPast) -> Bool {
        Balance.codexDue(value, lastAttempt: last, visible: open, pinned: pinned,
                         now: now.addingTimeInterval(seconds))
    }
    precondition(!due(nil, 900, pinned: false) && due(nil, 0))
    precondition(!due(nil, 119, last: now) && due(nil, 120, last: now))
    precondition(!due(server, 899) && due(server, 900))
    precondition(!due(server, 119, open: true) && due(server, 120, open: true, pinned: false))
    precondition(!due(reading(9, 0), 299) && due(reading(9, 0), 300))
    precondition(due(both, 31) && !due(both, 31, last: now))
    precondition(due(server, -90, last: now))
    print("PASS Codex local delay, direct refresh, late quota, independent resets, cooldown and clock rollback")
    precondition(BarQuota.codexSession.chosen(codex: both, gemini: nil, now: now) == short)
    precondition(
        BarQuota.codexSession.chosen(codex: both, gemini: nil, now: now.addingTimeInterval(31)) == nil)
    precondition(BarQuota.codexSession.label(nil, used: false) == "Codex 5h —")
    precondition(
        BarQuota.codex.label(Limit(minutes: 1440, used: 8, reset: nil), used: false) == "Codex 1d 余92%")
    for duration: Any in [true, 1.5, -6, 0, 525601] {
        let slot: [String: Any] = ["usedPercent": 9, "windowDurationMins": duration]
        precondition(Balance.fromRPC(["rateLimits": ["primary": slot]]) == nil)
    }
    for reset: Any in [true, Double.infinity, "not a date", 1_800_000_000_000] {
        let slot: [String: Any] = ["usedPercent": 9, "windowDurationMins": 300, "resetsAt": reset]
        precondition(Balance.fromRPC(["rateLimits": ["primary": slot]]) == nil)
    }
    let missingLength: [String: Any] = [
        "usedPercent": 36, "windowDurationMins": NSNull(), "resetsAt": NSNull(),
    ]
    let fallback = Balance.fromRPC(["rateLimits": ["primary": missingLength]], at: now)!
    precondition(fallback.best(at: now)?.remaining == 64 && fallback.best(at: now)?.minutes == nil)
    precondition(
        fallback.window(weekly: false, at: now) == nil && fallback.window(weekly: true, at: now) == nil)
    let other: [String: Any] = [
        "rateLimitsByLimitId": ["other": ["primary": missingLength]],
        "rateLimits": ["primary": missingLength],
    ]
    precondition(Balance.fromRPC(other, at: now) == nil)
    print("PASS Codex explicit 5h, expiry, non-week periods, nullable durations and malformed metadata")
    try verifyTestClient(at: root)
    try verifyLongCodexRows(in: root.appendingPathComponent("long-rows"))
    try await verifyUsageCache(root.appendingPathComponent("incremental"))
    try verifyOutputIntervals(root.appendingPathComponent("output-intervals"))
    try await verifyDormantThreads(root.appendingPathComponent("resume"))
}

private func verifyCodexReset() {
    // 2027-01-01 16:00 +08 was an ETA. Simulate an earlier read, not a timer-based reset.
    let eta = Date(timeIntervalSince1970: 1_798_790_400)
    let t = eta.addingTimeInterval(-30)
    let five = t.addingTimeInterval(3600)
    let week = t.addingTimeInterval(3 * 86400)
    func rpc(_ hoursUsed: Int, _ weekUsed: Int, at stamp: Date) -> Balance {
        func slot(_ minutes: Int, _ used: Int, _ end: Date) -> [String: Any] {
            ["windowDurationMins": minutes, "usedPercent": used, "resetsAt": end.timeIntervalSince1970]
        }
        let bucket: [String: Any] = [
            "primary": slot(300, hoursUsed, five),
            "secondary": slot(10080, weekUsed, week),
        ]
        return Balance.fromRPC(["rateLimitsByLimitId": ["codex": bucket]], at: stamp)!
    }
    // Local windows deliberately arrive in the opposite order to the RPC.
    func log(_ hoursUsed: Double, _ weekUsed: Double, _ delay: Double,
             fiveShift: Double = 0, weekShift: Double = 0) -> Balance {
        Balance(stamp: t.addingTimeInterval(delay), limits: [
            Limit(minutes: 10080, used: weekUsed, reset: week.addingTimeInterval(weekShift)),
            Limit(minutes: 300, used: hoursUsed, reset: five.addingTimeInterval(fiveShift)),
        ], direct: false)
    }

    let before = rpc(80, 65, at: t.addingTimeInterval(-10))
    let fresh = rpc(0, 0, at: t)
    let check = t.addingTimeInterval(20)
    precondition(fresh.direct && fresh.stamp > before.stamp && fresh.stamp < eta)
    for weekly in [true, false] {
        let window = fresh.window(weekly: weekly, at: check)!
        precondition(window.reset == before.window(weekly: weekly, at: check)?.reset)
        precondition(window.remaining == 100)
    }
    precondition(!Balance.codexDue(fresh, lastAttempt: .distantPast, visible: true, pinned: true, now: eta))
    precondition(!before.acceptsLocal(log(0, 0, 1), at: check))
    precondition(!fresh.acceptsLocal(log(80, 65, -1), at: check))
    precondition(!fresh.acceptsLocal(log(80, 65, 0), at: check))
    let stale = log(80, 65, 15)
    precondition(!fresh.acceptsLocal(stale, at: check))
    precondition(!fresh.acceptsLocal(stale, at: t.addingTimeInterval(240)))
    precondition(!fresh.acceptsLocal(log(80, 0, 119), at: t.addingTimeInterval(119)))
    precondition(fresh.acceptsLocal(log(1, 1, 120), at: t.addingTimeInterval(120)))

    // A genuine rollover may reduce usage, but cannot excuse a stale sibling.
    let live = rpc(80, 65, at: t)
    precondition(live.acceptsLocal(log(81, 66, 10), at: check))
    precondition(!live.acceptsLocal(log(81, 64, 10), at: check))
    precondition(!live.acceptsLocal(log(0, 65, 10, fiveShift: 60), at: check))
    precondition(live.acceptsLocal(log(0, 65, 10, fiveShift: 61), at: check))
    precondition(live.acceptsLocal(log(0, 65, 10, fiveShift: 18000), at: check))
    precondition(live.acceptsLocal(log(80, 0, 10, weekShift: 604800), at: check))
    precondition(live.acceptsLocal(log(0, 0, 10, fiveShift: 18000, weekShift: 604800), at: check))
    precondition(!live.acceptsLocal(log(0, 64, 10, fiveShift: 18000), at: check))
    precondition(!live.acceptsLocal(log(79, 0, 10, weekShift: 604800), at: check))
    precondition(!live.acceptsLocal(log(0, 0, 10, fiveShift: 18000, weekShift: -61), at: check))
    precondition(!live.acceptsLocal(log(81, 66, 10, fiveShift: -61), at: check))
    precondition(!fresh.acceptsLocal(log(0, 65, 10, fiveShift: 18000), at: check))
    let partial = Balance(stamp: stale.stamp, limits: [Limit(minutes: 10080, used: 66, reset: week)], direct: false)
    precondition(!live.acceptsLocal(partial, at: check))

    // The old 5h window expires exactly here. The weekly value is unchanged.
    let expiring = rpc(80, 65, at: five.addingTimeInterval(-10))
    precondition(expiring.window(weekly: false, at: five) == nil)
    precondition(!expiring.acceptsLocal(log(80, 65, 3600), at: five))
    precondition(expiring.acceptsLocal(log(0, 65, 3600, fiveShift: 18000), at: five))
    print("PASS Codex early RPC reset, delayed logs and independent 5h/weekly rollovers")
}

func checkCLITiming(_ config: MonitorConfiguration) {
    let now = ISO8601DateFormatter().date(from: "2026-02-20T09:02:06Z")!
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    let scan = TranscriptScan.today(configuration: config, now: now, calendar: cal)
    verifyWeekBreakdown(config, calendar: cal, now: now)
    var light = config
    light.collectsToolMetrics = false
    let fm = FileManager.default
    let scratch = fm.temporaryDirectory.appendingPathComponent("hub-reuse-" + UUID().uuidString)
    try! fm.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: scratch) }
    var saved = light
    saved.usageCacheDirectory = scratch
    let uncached = WeekSummary.scan(now: now, configuration: light)
    let cold = WeekSummary.scan(now: now, configuration: saved)
    let warm = WeekSummary.scan(now: now, configuration: saved)
    precondition(cold.days == uncached.days && warm.days == cold.days && warm.reusedFiles > 0)
    for kind in SourceKind.hubList {
        precondition(warm.filtered(to: kind).days == uncached.filtered(to: kind).days)
    }
    var alternate = cal
    alternate.timeZone = TimeZone(
        secondsFromGMT: Calendar.current.timeZone.secondsFromGMT(for: now) == 0 ? -18000 : 0)!
    let shifted = WeekSummary.scan(now: now, calendar: alternate, configuration: saved)
    precondition(shifted.days == WeekSummary.scan(now: now, calendar: alternate, configuration: light).days)
    print("PASS all provider fixtures, warm per-source totals and alternate time zone")
    let actual = TranscriptScan.today(configuration: light, now: now, calendar: cal)
    precondition(actual.todayBySource == scan.todayBySource && actual.responses == scan.responses)
    print("PASS same full records and timing with tool scoring disabled")
    for (source, tokens, milliseconds) in [
        (SourceKind.claudeCode, 42, Int64(2000)), (.claudeDesktop, 22, Int64(2000)),
        (.gemini, 35, Int64(4000)),
    ] {
        let rows = scan.responses.filter { $0.source == source }
        guard rows.count == 1, let row = rows.first else { fatalError("Expected one sample: \(source)") }
        precondition(row.usage.output == tokens && row.isMeasured)
        precondition(row.startMs.map { row.endMs - $0 } == milliseconds)
        print("PASS timing", source.rawValue, tokens, milliseconds)
    }
}

/// Compare the low-memory worker with the production full replay, including request multiplicity.
private func verifyWeekBreakdown(_ config: MonitorConfiguration, calendar: Calendar, now: Date) {
    let week = WeekSummary.scan(now: now, calendar: calendar, configuration: config)
    var control = WeekSummary(now: now, calendar: calendar)
    let report = TranscriptScan.today(
        configuration: config, now: control.days[0].start, calendar: calendar,
        perfNowMs: Int64(now.timeIntervalSince1970 * 1000))
    for r in report.responses {
        control.add(
            at: Date(timeIntervalSince1970: Double(r.endMs) / 1000), now: now, input: r.usage.input,
            cachedInput: r.usage.cachedInput, output: r.usage.output, requests: r.requestCount,
            source: r.source)
    }
    precondition(week.days == control.days && week.coversWeek(ending: now, calendar: calendar))
    for source in SourceKind.hubList {
        precondition(week.filtered(to: source).days == control.filtered(to: source).days)
    }
    precondition(week.filtered(to: .claudeCode).sum.output == 64)
    precondition(week.filtered(to: .gemini).sum.output == 35)
    let name = "SelectionCheck." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    precondition(SourceSelection.saved(in: defaults) == .all)
    let only = SourceSelection([.gemini])
    only.save(to: defaults)
    precondition(SourceSelection.saved(in: defaults) == only)
    precondition(SourceSelection.worker(only.workerArgument) == only)
    precondition(SourceSelection.worker("codex,unknown") == nil && SourceSelection.worker("") == nil)
    var isolated = config
    isolated.enabledSources = only.monitored
    let limited = WeekSummary.scan(now: now, calendar: calendar, configuration: isolated)
    precondition(limited.days == week.filtered(to: .gemini).days)
    precondition(limited.filtered(to: .claudeCode).sum.total == 0)
    precondition(
        TranscriptScan.today(configuration: isolated, now: now, calendar: calendar).responses.allSatisfy {
            $0.source == .gemini
        })
    print(
        "PASS opt-in source scope persists, rejected unknown args, live and weekly exclude disabled records")
    var stale = week
    stale.replaceToday(.zero, stamp: now.addingTimeInterval(-1), calendar: calendar)
    precondition(stale.days == week.days)
    var pack = WeekSummary(now: now, calendar: calendar)
    for i in 0..<7 {
        let day = pack.days[i].start
        for (j, kind) in SourceKind.hubList.enumerated() {
            pack.add(
                at: day, now: now, input: 800_000_000 + j, cachedInput: 60_000_000 + i, output: 1000 + i + j,
                requests: 5 + i, source: kind)
        }
    }
    let bytes = try! JSONEncoder().encode(pack)
    let decoded = try! JSONDecoder().decode(WeekSummary.self, from: bytes)
    precondition(decoded.days == pack.days && bytes.count < 16_384)
    precondition(!decoded.coversWeek(ending: now.addingTimeInterval(86400), calendar: calendar))
    for i in 0..<7 {
        var all = WeekSummary.Day(start: decoded.days[i].start)
        for source in SourceKind.hubList {
            let day = decoded.filtered(to: source).days[i]
            precondition(
                all.add(
                    input: day.input, cachedInput: day.cachedInput, output: day.output, requests: day.requests
                ))
        }
        precondition(all == decoded.days[i])
    }
    precondition(WeekSummary(now: now).filtered(to: .grokBuild).days.allSatisfy { !$0.hasRecords })
    print("PASS seven days × six sources: full replay, late snapshots, counts and IPC round-trip")
}

/// Exercise the full stdio handshake without running a real account or contacting a server.
private func verifyTestClient(at root: URL) throws {
    let client = root.appendingPathComponent("demo-cli")
    let content = #"""
        #!/bin/sh
        set -eu
        [ "$1" = app-server ] && [ "$2" = --stdio ] || exit 1
        IFS= read -r init
        case "$init" in *initialize*) ;; *) exit 2 ;; esac
        printf '%s\n' '{"method":"event","params":{}}' '{"id":true,"error":{}}' '{"id":1,"result":{}}'
        IFS= read -r ready
        IFS= read -r request
        case "$ready" in *initialized*) ;; *) exit 3 ;; esac
        case "$request" in *account*rateLimits*read*) ;; *) exit 4 ;; esac
        printf '%s' '{"id":2,"result":{"rateLimitsByLimitId":{"codex":{"primary":'
        printf '%s\n' '{"usedPercent":24,"windowDurationMins":300,"resetsAt":null},"secondary":{"usedPercent":13,"windowDurationMins":10080}}}}}'
        """#
    try Data(content.utf8).write(to: client)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: client.path)
    let v = try QuotaQuery.read(from: client)
    precondition(v.direct && v.window(weekly: true, at: Date())?.remaining == 87)
    precondition(v.window(weekly: false, at: Date())?.remaining == 76)
    print("PASS local mock Codex executable, stdio handshake, notifications, split response and both windows")
}

/// Exercise a real usage event after a long string, including a quoted escape
/// crossing the 256 KiB read boundary. Keep both replay paths on the same clock.
private func verifyLongCodexRows(in folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    let stamp = "2026-02-20T09:10:00.000Z"
    let now = ISO8601DateFormatter().date(from: "2026-02-20T10:00:00Z")!
    let config = MonitorConfiguration(enabledSources: [.codex], codexRoot: folder)
    let file = folder.appendingPathComponent("rollout-large.jsonl")
    let prefix = #"{"timestamp":"\#(stamp)","type":"token_usage_record","payload":{"text":"#
    let start = prefix + "\""
    let padding = String(repeating: "A", count: (256 << 10) - start.utf8.count - 1)
    let long = String(repeating: "Z", count: 540_000)
    let tail =
        #""model":"demo","response_id":"first","usage":{"input_tokens":120,"cached_input_tokens":20,"output_tokens":17}}}"#
    let row = start + padding + "\\\"" + long + "你好" + "\\\\\"," + tail
    let small = start + "ok\"," + tail.replacingOccurrences(of: "first", with: "second")
    func run(_ s: String) throws -> WeekSummary {
        try Data(s.utf8).write(to: file)
        return WeekSummary.scan(now: now, calendar: cal, configuration: config)
    }
    let valid = try run(row + "\n" + row + "\n" + small + "\n")
    let full = TranscriptScan.today(configuration: config, now: now, calendar: cal)
    precondition(!valid.partial && full.malformedLines == 0)
    precondition(valid.sum.requests == 2 && valid.sum.input == 240 && valid.sum.output == 34)
    precondition(valid.sum.input == full.today.input && valid.sum.cachedInput == full.today.cachedInput)
    precondition(valid.sum.output == full.today.output && valid.sum.requests == full.today.requests)
    precondition(valid.filtered(to: .codex).days == valid.days)
    let bad = try run(start + long + "\\q\"," + tail + "\n" + small + "\n")
    precondition(bad.partial && bad.sum.requests == 1 && bad.sum.output == 17)
    let unfinished = try run(small + "\n" + row)
    precondition(unfinished.sum.requests == 1 && unfinished.sum.input == 120)
    print(
        "PASS streamed Codex usage: long row, split escape, UTF-8, deduplication, invalid and unfinished rows"
    )
}

/// Isolated transcripts exercise restart and append behaviour, never the user's home.
@MainActor func verifyUsageCache(_ root: URL) async throws {
    let fm = FileManager.default
    let sessions = root.appendingPathComponent("journal/sessions")
    let archive = root.appendingPathComponent("journal/archived_sessions")
    let cache = root.appendingPathComponent("counters")
    for folder in [sessions, archive, cache] {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let file = sessions.appendingPathComponent("rollout-fixture.jsonl")
    let copy = archive.appendingPathComponent("rollout-copy.jsonl")
    let cal = Calendar.current
    let start = cal.startOfDay(for: Date())
    let yesterday = start.addingTimeInterval(-60)
    let now = Date()
    let today = max(start, now.addingTimeInterval(-2))
    let format = ISO8601DateFormatter()
    format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func receipt(_ id: String, _ end: Date, _ amount: Int) -> String {
        let stamp = format.string(from: end)
        return
            #"{"timestamp":"\#(stamp)","type":"token_usage_record","payload":{"response_id":"\#(id)","model":"do-not-persist","usage":{"input_tokens":\#(amount-1),"cached_input_tokens":1,"output_tokens":1}}}"#
            + "\n"
    }
    func append(_ line: String, to dest: URL) throws {
        let fd = try FileHandle(forWritingTo: dest)
        defer { try? fd.close() }
        try fd.seekToEnd()
        try fd.write(contentsOf: Data(line.utf8))
    }
    let prior = receipt("prior", yesterday, 100)
    let live = receipt("private-response-marker", today, 80)
    let late = receipt("late", yesterday, 25)
    let extra = receipt("next", today, 50)
    let stamp = format.string(from: yesterday.addingTimeInterval(-5))
    let header =
        #"{"timestamp":"\#(stamp)","type":"session_meta","payload":{"id":"sensitive-id","cwd":"/redacted/private-work"}}"#
        + "\n"
    let model = #"{"timestamp":"\#(stamp)","type":"turn_context","payload":{"model":"model-secret"}}"# + "\n"
    let quota =
        #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":13,"window_minutes":10080}}}}"#
        + "\n"
    let pad = #"{"payload":{"note":"private-prompt-marker \#(String(repeating:"A", count:300_000))"}}"# + "\n"
    try Data((header + model + quota + prior + pad + live).utf8).write(to: file)
    var config = HubInputs.includingArchive(
        MonitorConfiguration(enabledSources: [.codex], codexRoot: sessions),
        home: sessions.deletingLastPathComponent())
    config.collectsToolMetrics = false
    config.usageCacheDirectory = cache
    func scan(_ date: Date = now, force: Bool = false) -> WeekSummary {
        var settings = config
        settings.rebuildUsageCache = force
        return WeekSummary.scan(now: date, configuration: settings)
    }
    let first = scan()
    precondition(
        !first.partial && first.days[5].total == 100 && first.days[6].total == 80 && first.inputBytes > 300000
    )
    let second = scan()
    precondition(second.days == first.days && second.inputBytes == 0 && second.reusedFiles == 1)
    let files = try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
    precondition(files.count == 1)
    let blob = try Data(contentsOf: files[0])
    for forbidden in [
        "private-response-marker", "do-not-persist", "sensitive-id", "private-prompt-marker", "private-work",
        "model-secret", "rollout-fixture", "rate_limits", root.path,
    ] {
        precondition(blob.range(of: Data(forbidden.utf8)) == nil)
    }
    let attrs = try fm.attributesOfItem(atPath: files[0].path)
    precondition((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    try append(late + live, to: file)
    let patched = scan()
    precondition(patched.days[5].total == 125 && patched.days[6].total == 80 && patched.resumedFiles == 1)
    precondition(
        patched.inputBytes == Int64((late + live).utf8.count) && patched.days == scan(force: true).days)
    try append(String(extra.dropLast()), to: file)
    precondition(scan().sum.total == 205)
    try append("\n", to: file)
    precondition(scan().sum.total == 255)
    try fm.copyItem(at: file, to: copy)
    precondition(scan().sum.total == 255 && scan().sum.total == 255)
    try fm.removeItem(at: file)
    precondition(scan().sum.total == 255)
    try fm.moveItem(at: copy, to: file)
    precondition(scan().sum.total == 255)
    print("PASS cache cold/warm, private progress, late write, split line, duplicate, archive and ownership")
    for memo in try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
        try Data("corrupt".utf8).write(to: memo)
    }
    let repaired = scan()
    precondition(repaired.sum.total == 255 && repaired.inputBytes > 300000)
    try Data((prior + live).utf8).write(to: file)
    precondition(scan().sum.total == 180)
    try Data((prior + receipt("rewritten", today, 40)).utf8).write(to: file, options: .atomic)
    precondition(scan().sum.total == 140)
    try append("{broken\n", to: file)
    var broken = scan()
    precondition(broken.partial)
    broken.preserve(first)
    precondition(
        broken.fallback && broken.days == first.days && broken.filtered(to: .codex).days == first.days)
    try Data((prior + live).utf8).write(to: file)
    let clean = scan()
    precondition(clean.days == first.days && !clean.partial)
    let nextStart = cal.date(byAdding: .day, value: 1, to: start)!
    let tomorrow = nextStart.addingTimeInterval(60)
    try append(receipt("future", tomorrow, 40), to: file)
    let newer = scan()
    var pending = clean
    pending.partial = true
    pending.pendingOnly = true
    pending.add(at: today, now: now, input: 1, output: 2, requests: 1, source: .codex)
    pending.preserve(first)
    precondition(!pending.fallback && pending.days[6].total == 83)
    var reduced = WeekSummary(now: now)
    reduced.partial = true
    reduced.pendingOnly = true
    reduced.preserve(first)
    precondition(reduced.fallback && reduced.days == first.days)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: archive.path)
    let denied = scan()
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: archive.path)
    if getuid() != 0 { precondition(denied.partial && !scan().partial) }
    print("PASS incomplete source isolated, pending growth and permission recovery")
    precondition(newer.days == first.days)
    let daily = TranscriptScan.today(configuration: config, now: now)
    precondition(daily.today.total == 80)
    let rolled = scan(tomorrow.addingTimeInterval(2))
    precondition(rolled.days[5].total == 80 && rolled.days[6].total == 40)
    print(
        "PASS corrupt index recovery, truncate, replacement, incomplete fallback, future timestamps and midnight"
    )

    try Data((header + quota + model + prior + pad + live).utf8).write(to: file, options: .atomic)
    precondition(scan().sum.total == 180)
    let store = SpeedStore()
    let monitor = LiveMonitor(store: store, configuration: config)
    func waitFor(_ n: Int) async throws {
        let limit = Date().addingTimeInterval(5)
        while store.snapshot.today.total != n && Date() < limit {
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        precondition(store.snapshot.today.total == n, "Expected \(n), received \(store.snapshot.today.total)")
    }
    monitor.start()
    defer { monitor.stop() }
    try await waitFor(80)
    precondition(store.snapshot.codexQuota != nil, "local quota should survive checkpoint")
    try append(extra + live, to: file)
    try await waitFor(130)
    try Data(receipt("smaller", today, 25).utf8).write(to: file, options: .atomic)
    try await waitFor(25)
    monitor.stop()
    print("PASS warm live startup, quota, append dedupe and downward correction")

    let protect = DayGuard()
    let only = SourceSelection([.codex])
    let cleanCount = TokenTotals(requests: 1, input: 79, cachedInput: 1, output: 1)
    var count = cleanCount
    var lines = [SourceLine(kind: .codex, totals: count)]
    var issue: String?
    protect.begin(only, directory: cache, now: now)
    protect.protect(&count, lines: &lines, issue: &issue, at: now)
    protect.reset()
    protect.begin(only, directory: cache, now: now)
    let low = TokenTotals(requests: 1, input: 9, output: 1)
    issue = "incomplete"
    count = low
    lines[0].totals = low
    protect.protect(&count, lines: &lines, issue: &issue, at: now)
    precondition(count == cleanCount && lines[0].totals == cleanCount)
    issue = nil
    count = low
    lines[0].totals = low
    protect.protect(&count, lines: &lines, issue: &issue, at: now)
    precondition(count == low)
    count = .zero
    issue = "bad"
    protect.protect(&count, lines: &lines, issue: &issue, at: tomorrow)
    precondition(count == .zero)
    print("PASS saved day 80 protected from partial 10, genuine correction to 10, no cross-day carry")
}

/// Keep the writers open throughout the test. A client can continue a month-old
/// conversation without closing its file or delivering a prompt FSEvents change.
@MainActor func verifyDormantThreads(_ root: URL) async throws {
    let fm = FileManager.default
    let folder = root.appendingPathComponent("sessions")
    let memo = root.appendingPathComponent("cache")
    for path in [folder, memo] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
    let stamp = ISO8601DateFormatter()
    stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let earlier = Date().addingTimeInterval(-3 * 86400)
    func receipt(_ n: Int, _ at: Date) -> String {
        #"{"timestamp":"\#(stamp.string(from:at))","type":"token_usage_record","payload":{"response_id":"sample-\#(n)","model":"test","usage":{"input_tokens":5,"output_tokens":100}}}"#
            + "\n"
    }
    func input(_ at: Date) -> String {
        #"{"timestamp":"\#(stamp.string(from:at))","type":"event_msg","payload":{"type":"task_started"}}"#
            + "\n"
    }
    var handles = [FileHandle]()
    defer { for handle in handles { try? handle.close() } }
    for i in 0..<99 {
        let file = folder.appendingPathComponent(String(format: "rollout-%03d.jsonl", i))
        try Data(receipt(i, earlier).utf8).write(to: file)
        try fm.setAttributes([.modificationDate: earlier], ofItemAtPath: file.path)
        if i == 0 || i == 98 {
            let writer = try FileHandle(forWritingTo: file)
            try writer.seekToEnd()
            handles.append(writer)
        }
    }
    var config = MonitorConfiguration(enabledSources: [.codex], codexRoot: folder)
    config.collectsToolMetrics = false
    config.usageCacheDirectory = memo
    let store = SpeedStore()
    let monitor = LiveMonitor(store: store, configuration: config)
    monitor.start()
    defer { monitor.stop() }
    let ready = Date().addingTimeInterval(4)
    while Date() < ready {
        if case .running = store.snapshot.state { break }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    guard case .running = store.snapshot.state else { fatalError("startup timeout") }
    precondition(store.snapshot.today.requests == 0)
    let began = Date()
    let t = began.addingTimeInterval(-0.1)
    for (i, writer) in handles.enumerated() {
        let data = input(t.addingTimeInterval(-1)) + receipt(200 + i, t) + input(t)
        try writer.write(contentsOf: Data(data.utf8))
    }
    while Date().timeIntervalSince(began) < 5
        && (store.snapshot.today.requests != 2 || store.snapshot.live.output < 1)
    {
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    let elapsed = Date().timeIntervalSince(began)
    let s = store.snapshot
    print(
        "Resume latency", String(format: "%.2f", elapsed), "seconds, requests", s.today.requests, "output",
        s.today.output, "speed", s.live.output)
    precondition(s.today.requests == 2 && s.today.output == 200 && s.live.output > 0 && s.warnings.isEmpty)
    precondition(s.sources.first(where: { $0.kind == .codex })?.live.output == s.live.output)
    let files = try fm.contentsOfDirectory(at: memo, includingPropertiesForKeys: nil)
    precondition(files.filter { $0.pathExtension == "usage" }.count == 2)
    print("PASS two held writers resume across 99 dormant sessions, no unrelated history replay")
}

private func verifyOutputIntervals(_ root: URL) throws {
    let fm = FileManager.default
    let codex = root.appendingPathComponent("sessions")
    let ag = root.appendingPathComponent("antigravity/conversations")
    for url in [codex, ag] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
    let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func line(_ offset: Double, _ kind: String, _ payload: String) -> String {
        let ts = f.string(from: now.addingTimeInterval(offset))
        return #"{"timestamp":"\#(ts)","type":"\#(kind)","payload":\#(payload)}"# + "\n"
    }
    let input = #"{"type":"task_started"}"#
    let reasoning = #"{"type":"reasoning"}"#
    let reply = #"{"type":"message","role":"assistant"}"#
    func usage(_ id: Int) -> String {
        #"{"response_id":"sample-\#(id)","usage":{"output_tokens":120,"reasoning_output_tokens":20}}"#
    }
    let session = codex.appendingPathComponent("rollout-speed.jsonl")
    var rows = line(-100, "event_msg", input) + line(-43, "response_item", reasoning)
    rows += line(-40.002, "response_item", reply) + line(-40, "token_usage_record", usage(1))
    // A completed message appearing just before the receipt is not a first-token event.
    rows +=
        line(-30, "event_msg", input) + line(-20.003, "response_item", reply)
        + line(-20, "token_usage_record", usage(2))
    rows +=
        line(-12, "event_msg", input) + line(-2.004, "response_item", reasoning)
        + line(-2, "token_usage_record", usage(3))
    try Data(rows.utf8).write(to: session)

    // Synthetic Antigravity protobuf messages. 309 s wait, 2 s output, then 1 s tool cleanup.
    func varint(_ n: Int) -> [UInt8] {
        n < 128 ? [UInt8(n)] : [UInt8(128 + (n & 127))] + varint(n >> 7)
    }
    func blob(_ key: Int, _ values: [UInt8]) -> [UInt8] {
        varint(key * 8 + 2) + varint(values.count) + values
    }
    func time(_ key: Int, _ offset: Int) -> [UInt8] {
        blob(key, [8] + varint(Int(now.timeIntervalSince1970) + offset))
    }
    let database = ag.appendingPathComponent("5e2d1c0b-9a8f-4e7d-8c6b-5a4f3e2d1c0b.db")
    var connection: OpaquePointer?
    let opened = sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
    defer { sqlite3_close(connection) }
    precondition(opened == SQLITE_OK)
    func run(_ sql: String) {
        let rc = sqlite3_exec(connection, sql, nil, nil, nil)
        precondition(rc == SQLITE_OK)
    }
    run("CREATE TABLE steps(idx INTEGER,step_type INTEGER,status INTEGER,metadata BLOB)")
    for (i, visible) in [-3, 1, -330].enumerated() {
        var meta = time(1, -312) + time(6, visible) + time(7, -1) + time(8, 0)
        meta += blob(9, [24] + varint(416) + [72] + varint(139) + [80] + varint(277))
        let hex = meta.map { String(format: "%02x", $0) }.joined()
        run("INSERT INTO steps VALUES(\(i),15,3,X'\(hex)')")
    }
    var config = MonitorConfiguration(
        enabledSources: [.codex, .antigravity], codexRoot: codex, antigravityRoot: ag)
    config.collectsToolMetrics = false
    let report = TranscriptScan.today(configuration: config, now: now)
    let c = report.responses.filter { $0.source == .codex }
    let a = report.responses.filter { $0.source == .antigravity }
    precondition(c.count == 3 && a.count == 3 && report.malformedLines == 0)
    let samples = c.compactMap(\.liveOutputSample)
    precondition(samples.count == 3 && samples.allSatisfy { $0.tokens == 100 && $0.estimated })
    precondition(samples[0].segmented && samples[0].rate == 100.0 / 3)
    precondition(samples.dropFirst().allSatisfy { !$0.segmented && $0.rate == 10 })
    let agSamples = a.compactMap(\.liveOutputSample)
    precondition(agSamples.count == 3 && agSamples.filter(\.segmented).count == 1)
    precondition(agSamples.contains { !$0.estimated && $0.tokens == 277 && $0.rate == 138.5 })
    precondition(agSamples.filter(\.estimated).allSatisfy { $0.durationMs == 311000 })
    let week = WeekSummary.scan(now: now, configuration: config)
    precondition(report.today.output == 3 * (416 + 120) && report.today.reasoning == 3 * (139 + 20))
    precondition(week.days.last?.output == report.today.output && week.days.last?.requests == 6)
    print(
        "PASS output intervals, reasoning exclusion, tool cleanup, invalid boundaries, receipts and daily/weekly accounting"
    )
}
