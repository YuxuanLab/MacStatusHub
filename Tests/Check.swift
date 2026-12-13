import AgentSpeedCore
import Foundation

@main @MainActor struct Check {
    static var count = 0
    static func expect(_ ok: Bool, _ label: String) {
        if !ok {
            print("FAIL", label)
            exit(1)
        }
        count += 1
        print("PASS", label)
    }
    static func main() async throws {
        try runSyncChecks()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "quota-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await verifyAdditionalQuotas(in: root)
    }
    static func runSyncChecks() throws {
        var history = RateHistory()
        let startOfTrend = Date(timeIntervalSinceReferenceDate: 10_000)
        history.record(at: startOfTrend, rates: [.codex: .infinity, .deepseek: -1])
        expect(history.points.isEmpty, "No invalid speed samples")
        for i in 0...120 {
            history.record(at: startOfTrend.addingTimeInterval(Double(i)), rates: [.codex: 40])
        }
        expect(
            history.points.count == 61 && history.points.first?.date == startOfTrend.addingTimeInterval(60),
            "Rate history bounded to the most recent minute")
        history.record(at: startOfTrend.addingTimeInterval(120.5), rates: [.antigravity: 32])
        expect(
            history.points.count == 60 && history.points.last?.rates == [.antigravity: 32],
            "Latest reading wins for a given second")
        history.record(at: startOfTrend.addingTimeInterval(121), rates: [:])
        history.record(at: startOfTrend.addingTimeInterval(122), rates: [:])
        expect(
            history.points.last?.date == startOfTrend.addingTimeInterval(121)
                && history.points.last?.rates.isEmpty == true, "One gap for a pause")
        history.record(at: startOfTrend, rates: [.grokBuild: 2])
        expect(history.points.count == 1, "Clock rollback clears the trend")
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let sandbox = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"].map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
        }
        expect(home == sandbox, "Tests have a disposable home")
        let fake = Date(timeIntervalSince1970: 1_800_000_000)
        let week: [String: Any] = ["usedPercent": 3, "windowDurationMins": 10080, "resetsAt": 1_800_000_180]
        let hour: [String: Any] = ["usedPercent": 17, "windowDurationMins": 300, "resetsAt": 1_800_000_360]
        let payload: [String: Any] = ["limitId": "codex", "primary": hour, "secondary": week]
        let result = Balance.fromRPC(["rateLimitsByLimitId": ["codex": payload]], at: fake)!
        expect(result.best(at: fake)?.remaining == 97, "Valid weekly quota preferred")
        expect(result.best(at: fake.addingTimeInterval(199))?.remaining == 83, "Elapsed weekly quota removed")
        expect(result.best(at: fake.addingTimeInterval(400)) == nil, "Never invent free allowance on expiry")
        expect(
            Balance.fromRPC(["rateLimits": ["limitId": "someOtherProvider", "primary": week]]) == nil,
            "Other accounts ignored")
        for val: Any in [true, -1.0, 101.0, "99", NSNull()] {
            var broken = week
            broken["usedPercent"] = val
            expect(
                Balance.fromRPC(["rateLimits": ["primary": broken]]) == nil, "Invalid percent \(val) rejected"
            )
        }
        let geminiData = [
            QuotaWindow(kind: .sevenDay, name: "Claude/GPT", usedPercent: 1, resetsAtMs: nil),
            QuotaWindow(kind: .sevenDay, name: "Gemini", usedPercent: 42.03, resetsAtMs: 1_800_000_180_000),
            QuotaWindow(kind: .fiveHour, name: "Gemini", usedPercent: 0, resetsAtMs: 1_800_000_100_000),
        ]
        let ag = Balance.gemini(geminiData, at: fake)
        let weekly = BarQuota.geminiWeek.chosen(codex: result, gemini: ag, now: fake)
        let session = BarQuota.geminiSession.chosen(codex: result, gemini: ag, now: fake)
        expect(weekly?.remaining == 58, "Gemini week kept separate from third-party quota")
        expect(session?.remaining == 100, "Gemini session counted independently")
        expect(BarQuota.geminiWeek.label(weekly, used: false) == "AG 周 余58%", "Remaining label")
        expect(BarQuota.geminiWeek.label(weekly, used: true) == "AG 周 用42%", "Used label")
        expect(
            BarQuota.geminiSession.chosen(codex: result, gemini: ag, now: fake.addingTimeInterval(101))
                == nil, "Expired Gemini session is not a week")
        expect(
            BarQuota.codex.chosen(codex: result, gemini: ag, now: fake)?.remaining == 97,
            "Selected Codex unchanged")
        expect(BarQuota.off.chosen(codex: result, gemini: ag, now: fake) == nil, "Hide bar quota only")
        expect(
            BarQuota.geminiWeek.chosen(codex: result, gemini: nil, now: fake) == nil,
            "Never fall back to a different account")
        expect(Balance.gemini([geminiData[0]], at: fake) == nil, "No third-party data substituted")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        expect(
            !Pref.watch.defaultValue && !Pref.autoAgy.defaultValue,
            "Local AI and automatic network refresh both start disabled")
        let env = QueryEnvironment.values([
            "PATH": "/tmp/test", "UNRELATED_SETTING": "ignore", "HOME": "/tmp/demo",
        ])
        expect(
            env["UNRELATED_SETTING"] == nil && env["PATH"]?.contains("/tmp/test") == false
                && env["HOME"] == "/tmp/demo", "Quota child receives a restricted environment")
        var m = Computer()
        expect(m.ramPercent == "—" && m.ramAmount == "—", "No invented memory when unavailable")
        m.memory = SystemUsageMath.memory(used: 11_059_540_787, total: 17_179_869_184)
        expect(m.ramPercent == "64%" && m.ramAmount == "10.3 GB", "Same sample for percentage and amount")
        m.memory = SystemUsageMath.memory(used: 17_179_869_184, total: 17_179_869_184)
        expect(m.ramPercent == "100%" && m.ramAmount == "16.0 GB", "Full memory")
        expect(m.fan == "暂无读数", "Missing RPM is not zero")
        m.cooling.rpm = 0
        m.cooling.fanCount = 1
        expect(m.fan == "0 RPM", "Valid stopped fan")
        m.cooling.rpm = 1987.8
        expect(m.fan == "1988 RPM", "Round actual speed")
        var l = Links()
        let a = LinkBytes(rx: 100, tx: 400, idx: 1)
        let b = LinkBytes(rx: 300, tx: 1200, idx: 1)
        expect(l.diff(10, [a]).0 == nil, "Network warm-up")
        let (down, up) = l.diff(12, [b])
        expect(down == 100 && up == 400, "Per-interface deltas")
        expect(l.diff(14, [a]).0 == nil, "Counter reset")
        expect(l.diff(56, [b]).0 == nil, "Resume without a network spike")
        expect(
            l.diff(58, [LinkBytes(rx: 10000, tx: 2000, idx: 2)]).0 == nil,
            "New interface starts with no inherited traffic")
        expect(Format.rate(1024) == "1.0 KB/s", "Readable rates")
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("hub-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: URL(fileURLWithPath: "Tests/Fixtures", isDirectory: true), to: temp)
        func folder(_ s: String) -> URL { temp.appendingPathComponent(s, isDirectory: true) }
        var config = MonitorConfiguration(
            enabledSources: Set(SourceKind.hubList), codexRoot: folder("codex/sessions"),
            dshRoot: folder("dsh/sessions"), antigravityRoot: folder("antigravity/antigravity/conversations"),
            grokBuildRoot: folder("grok/sessions"))
        config.locations[.antigravity] = ["antigravity", "antigravity-cli", "antigravity-ide"].map {
            .path(folder("antigravity/" + $0 + "/conversations").path)
        }
        try addCLISamples(temp, config: &config)
        let zone = TimeZone(secondsFromGMT: 0)!
        let path = temp.appendingPathComponent("copy.sqlite").path
        let first = try HistoryScan.run(configuration: config, timeZone: zone, storePath: path)
        let second = try HistoryScan.run(configuration: config, timeZone: zone, storePath: path)
        for k in SourceKind.hubList {
            let a = first.days.filter { $0.source == k }
            let b = second.days.filter { $0.source == k }
            let calls = a.reduce(0) { $0 + $1.totals.requests }
            let tokens = a.reduce(0) { $0 + $1.totals.output }
            print(k.rawValue, calls, tokens)
            expect(
                calls > 0 && tokens > 0 && a.map(\.totals) == b.map(\.totals),
                "\(k.rawValue) replay is idempotent")
            if k == .claudeCode { expect(calls == 1 && tokens == 42, "Claude Code usage") }
            if k == .gemini { expect(calls == 1 && tokens == 35, "Gemini CLI usage with thoughts") }
            if k == .grokBuild { expect(calls == 4 && tokens == 1300, "Grok parent counters counted once") }
            if k == .deepseek { expect(calls == 3 && tokens == 940, "DSH zstd parser") }
            if k == .antigravity { expect(calls == 24 && tokens == 4157, "Antigravity three stores") }
        }
        checkCLITiming(config)
        let manual = folder("new")
        try fm.createDirectory(at: manual, withIntermediateDirectories: true)
        let journal = manual.appendingPathComponent("rollout-repeat.jsonl")
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // The formatter rounds to milliseconds; keep the fixture strictly before the cutoff.
        let baseTime = Date()
        let time = f.string(
            from: max(Calendar.current.startOfDay(for: baseTime), baseTime.addingTimeInterval(-1)))
        let line1 = #"{"timestamp":"\#(time)","type":"turn_context","payload":{"model":"old"}}"#
        let line2 =
            #"{"timestamp":"\#(time)","type":"token_usage_record","payload":{"response_id":"one","model":"new","usage":{"input_tokens":10,"output_tokens":17}}}"#
        let line3 =
            #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":13,"window_minutes":10080}}}}"#
        try Data(([line1, line2, line2, line3].joined(separator: "\n") + "\n").utf8).write(to: journal)
        let custom = MonitorConfiguration(enabledSources: [.codex], codexRoot: manual)
        let scanned = TranscriptScan.today(configuration: custom)
        expect(scanned.responses.count == 1 && scanned.today.output == 17, "Duplicate Codex event suppressed")
        expect(scanned.responses.first?.model == "new", "Response model takes priority")
        expect(
            scanned.codexQuota.flatMap { Balance.from($0) }?.best(at: Date())?.remaining == 87,
            "Local quota extracted")
        let store = SpeedStore()
        let live = LiveMonitor(store: store, configuration: custom)
        live.start()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let append = line2.replacingOccurrences(of: "one", with: "two") + "\n"
        let fh = try FileHandle(forWritingTo: journal)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data(append.utf8))
        try fh.close()
        RunLoop.main.run(until: Date().addingTimeInterval(2.2))
        expect(store.snapshot.today.output == 34, "Live appended receipt updates total")
        live.stop()

        // A real start, stop and source change in the disposable home. No account queries.
        let newDir = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        try fm.createDirectory(at: newDir, withIntermediateDirectories: true)
        try Data(([line1, line2, line2].joined(separator: "\n") + "\n").utf8).write(
            to: newDir.appendingPathComponent("rollout-verify.jsonl"))
        let isolated = Activity(selection: SourceSelection([.codex]))
        isolated.start()
        func waitForSample() -> Bool {
            let end = Date().addingTimeInterval(4)
            while !isolated.started && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            }
            return isolated.started
        }
        expect(waitForSample() && isolated.sum.output == 17, "Selected Codex is visible after startup")
        isolated.setSources(SourceSelection([.gemini]))
        expect(
            waitForSample() && isolated.sum.output == 0 && isolated.sources.map(\.kind) == [.gemini],
            "Changing scope removes previous totals and pending publications")
        expect(
            isolated.monitor.configuration.enabledSources == [.gemini] && isolated.balance == nil,
            "Disabled Codex not monitored")
        isolated.setSources(SourceSelection([.codex]))
        expect(waitForSample() && isolated.sum.output == 17, "Re-enabled source seeded exactly once")
        isolated.stop()
        isolated.setSources(SourceSelection([.claudeCode]))
        expect(
            !isolated.enabled && !isolated.started && isolated.sum == .zero
                && isolated.store.snapshot == .empty,
            "Changing sources while paused keeps the monitor off")
        print("CHECKS", count)
    }
}
