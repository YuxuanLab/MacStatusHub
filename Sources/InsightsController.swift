import AgentSpeedCore
import AppKit

@MainActor final class WeekReader {
    private(set) var revision: UInt64 = 0
    var summary: WeekSummary? { didSet { revision &+= 1 } }
    private var worker: Process?
    private var verified: WeekSummary?
    private var nextCheck = Date.distantPast
    var due: Bool {
        #if CHECKS
            return false
        #else
            return !reading && (Date() >= nextCheck || nextCheck.timeIntervalSinceNow > 61)
        #endif
    }

    func accept(_ result: WeekSummary, selection: SourceSelection, directory: URL?, now: Date = Date()) {
        guard result.coversWeek(ending: now), result.consistent(for: selection) else {
            failed = true
            nextCheck = now.addingTimeInterval(15)
            return
        }
        failed = false
        var snapshot = result
        if result.partial {
            snapshot.preserve(verified)
        } else {
            let changed =
                verified?.days != result.days
                || selection.groups.contains {
                    verified?.filtered(to: $0).days != result.filtered(to: $0).days
                }
            verified = result
            if let directory, changed {
                UsageDisk.save(result, to: directory.appendingPathComponent("verified.bin"))
            }
        }
        summary = snapshot
        nextCheck = now.addingTimeInterval(result.partial && !result.pendingOnly ? 15 : 60)
    }

    private(set) var failed = false
    var reading: Bool { worker != nil }
    func reset() {
        let old = worker
        worker = nil
        if old?.isRunning == true { old?.terminate() }
        summary = nil
        verified = nil
        nextCheck = .distantPast
        failed = false
    }
    func load(
        force: Bool = false, revalidate: Bool = false, selection: SourceSelection = .current,
        onFinish: @escaping @MainActor () -> Void
    ) {
        if reading { return }
        let now = Date()
        if let summary, !summary.coversWeek(ending: now) { self.summary = nil }
        #if CHECKS
            guard
                force || summary == nil
                    || (revalidate && ProcessInfo.processInfo.environment["REVIEW_LOCAL_WEEK"] == "1")
            else { return }
        #else
            guard force || revalidate || summary == nil || due else { return }
        #endif
        nextCheck = now.addingTimeInterval(15)
        failed = false
        #if CHECKS
            if ProcessInfo.processInfo.environment["REVIEW_LOCAL_WEEK"] == "1" {
                accept(
                    WeekSummary.scan(now: now, configuration: HubInputs.configuration(selection)),
                    selection: selection, directory: nil, now: now)
                return
            }
            var example = WeekSummary(now: now)
            for (i, n) in [3542, 241, 0, 1098, 4562, 3247, 5].enumerated() {
                for (kind, count) in [(SourceKind.codex, n - n / 3), (.antigravity, n / 3)]
                where count > 0 && selection.allows(kind) {
                    example.add(
                        at: example.days[i].start, now: now, input: count * 178_110,
                        cachedInput: count * 144_099, output: count * 92, requests: count, source: kind)
                }
            }
            summary = example
        #else
            let directory = UsageCache.directory(selection)
            if verified == nil, let directory,
                let previous = UsageDisk.load(
                    WeekSummary.self, from: directory.appendingPathComponent("verified.bin")),
                !previous.partial, previous.consistent(for: selection),
                let last = previous.days.last?.start, last <= now,
                let oldest = Calendar.current.date(
                    byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: now)), last >= oldest
            {
                verified = previous
                if previous.coversWeek(ending: now) { summary = previous }
            }
            // The short-lived worker returns only seven days of counters. Decoded sessions never live in the menu process.
            let proc = Process()
            proc.executableURL = Bundle.main.executableURL
            proc.arguments = [force ? "--rebuild-week" : "--usage-week", selection.workerArgument]
            proc.qualityOfService = .utility
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            proc.terminationHandler = { [weak self] finished in
                let payload = pipe.fileHandleForReading.readDataToEndOfFile()
                let result = try? JSONDecoder().decode(WeekSummary.self, from: payload)
                Task { @MainActor in
                    guard let self, self.worker === finished else { return }
                    self.worker = nil
                    if finished.terminationStatus == 0, let result, result.coversWeek(ending: Date()) {
                        self.accept(result, selection: selection, directory: directory)
                    } else {
                        self.failed = true
                    }
                    onFinish()
                }
            }
            do {
                worker = proc
                try proc.run()
                DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self, weak proc] in
                    if let proc, self?.worker === proc, proc.isRunning { proc.terminate() }
                }
            } catch {
                worker = nil
                failed = true
            }
        #endif
    }
}

@MainActor final class ReleaseReader {
    static let current =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.15"
    static let link = URL(string: "https://github.com/YuxuanLab/MacStatusHub/releases/latest")!
    private var task: Task<Void, Never>?
    private var generation = 0
    private var nextCheck = Date.distantPast
    private(set) var status = "尚未检查公开版本"
    private(set) var newer = false
    var busy: Bool { task != nil }
    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        newer = false
        nextCheck = .distantPast
        status = "自动检查已关闭"
    }
    func check(manual: Bool = false) {
        guard !busy, manual || (Pref.autoCheck.value && nextCheck <= Date()) else { return }
        let defaults = UserDefaults.standard
        let now = Date()
        if !manual, let last = defaults.object(forKey: "releaseChecked") as? Date, last <= now,
            now.timeIntervalSince(last) < 86400
        {
            nextCheck = last.addingTimeInterval(86400)
            if let tag = defaults.string(forKey: "lastPublicVersion"), let release = PublicRelease(tag: tag) {
                present(release)
            } else {
                status = "上次检查未成功，可手动重试"
            }
            return
        }
        #if !CHECKS
            nextCheck = now.addingTimeInterval(86400)
            defaults.set(now, forKey: "releaseChecked")
            defaults.removeObject(forKey: "lastPublicVersion")
            let token = generation
            status = "正在查询公开版本…"
            task = Task { [weak self] in
                let config = URLSessionConfiguration.ephemeral
                config.httpCookieStorage = nil
                config.urlCredentialStorage = nil
                config.timeoutIntervalForResource = 15
                config.urlCache = nil
                let session = URLSession(configuration: config)
                defer { session.invalidateAndCancel() }
                // The public "latest" link redirects to the stable tag. HEAD requests avoid
                // both the anonymous API quota and downloading the release page.
                var request = URLRequest(url: Self.link, timeoutInterval: 10)
                request.httpMethod = "HEAD"
                request.setValue("MacStatusHub", forHTTPHeaderField: "User-Agent")
                let response = try? await session.data(for: request)
                guard let self, self.generation == token else { return }
                self.task = nil
                guard let (_, raw) = response, let http = raw as? HTTPURLResponse, http.statusCode == 200,
                    let destination = raw.url, let info = PublicRelease(destination: destination),
                    info.newer(than: Self.current) != nil
                else {
                    self.status = "未能检查，请稍后再试"
                    return
                }
                defaults.set(info.tag, forKey: "lastPublicVersion")
                self.present(info)
            }
        #endif
    }
    private func present(_ info: PublicRelease) {
        guard let result = info.newer(than: Self.current) else { return }
        newer = result
        status = result ? "公开版已有更新  \(info.tag)" : "公开版 \(info.tag) · 本机无需更新"
    }
}

@MainActor enum WarningBadge {
    static func add(to base: NSImage) -> NSImage {
        let width = base.size.width
        let image = NSImage(size: NSSize(width: width + 21, height: base.size.height))
        image.lockFocus()
        base.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
        NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "内存压力偏高")?
            .draw(in: NSRect(x: width + 4, y: (base.size.height - 16) / 2, width: 16, height: 16))
        image.unlockFocus()
        image.isTemplate = true
        return image
    }
}
