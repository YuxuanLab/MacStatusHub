import AgentSpeedCore
import Foundation

/// Compare local files without retaining a path, account ID or authentication value.
struct QuotaFileRevision: Equatable, Sendable {
    let modified: Date
    let size: UInt64
    let fileNumber: UInt64
    init?(_ url: URL) {
        let target = url.resolvingSymlinksInPath()
        guard let info = try? FileManager.default.attributesOfItem(atPath: target.path),
            info[.type] as? FileAttributeType == .typeRegular,
            let date = info[.modificationDate] as? Date,
            let bytes = info[.size] as? NSNumber, let number = info[.systemFileNumber] as? NSNumber
        else { return nil }
        modified = date
        size = bytes.uint64Value
        fileNumber = number.uint64Value
    }
}

/// Additional sources do not share credentials, clocks, units or reset periods.
struct ProviderReading: Sendable, Equatable {
    struct Bucket: Equatable, Sendable {
        let label: String
        let remaining: Int
        let reset: Date?
    }
    let stamp: Date
    let revision: QuotaFileRevision?
    let buckets: [Bucket]
    let amounts: [CurrencyAmount]

    init?(snapshot: QuotaSnapshot, at now: Date, revision: QuotaFileRevision? = nil) {
        let date = Date(timeIntervalSince1970: Double(snapshot.observedMs) / 1000)
        guard (-60..<86400).contains(now.timeIntervalSince(date)) else { return nil }
        var values: [Bucket] = []
        for w in snapshot.windows {
            guard w.usedPercent.isFinite, (0...100).contains(w.usedPercent) else { continue }
            let label: String
            switch (snapshot.source, w.kind) {
            case (.claudeCode, .fiveHour): label = "5 小时"
            case (.claudeCode, .sevenDay), (.grokBuild, .sevenDay): label = "周"
            case (.grokBuild, .month): label = "月"
            case (.gemini, .other):
                guard let model = w.name, !model.isEmpty else { continue }
                label = String(model.prefix(28))
            default: continue
            }
            let reset = w.resetsAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            guard reset.map({ $0 > now }) ?? true else { continue }
            values.append(Bucket(label: label, remaining: 100 - Int(w.usedPercent.rounded()), reset: reset))
        }
        guard !values.isEmpty else { return nil }
        stamp = date
        self.revision = revision
        buckets = values
        amounts = []
    }

    init?(deepSeek data: Data, at date: Date) {
        struct Response: Decodable {
            struct Info: Decodable {
                let currency: String
                let totalBalance: String
            }
            let balanceInfos: [Info]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard data.count <= 65536, let response = try? decoder.decode(Response.self, from: data),
            !response.balanceInfos.isEmpty
        else { return nil }
        var result: [CurrencyAmount] = []
        for info in response.balanceInfos {
            guard let amount = CurrencyAmount(currency: info.currency, raw: info.totalBalance),
                !result.contains(where: { $0.currency == amount.currency })
            else { return nil }
            result.append(amount)
        }
        stamp = date
        revision = nil
        buckets = []
        amounts = result.sorted { $0.currency < $1.currency }
    }

    func available(at now: Date) -> [Bucket] {
        guard (-60..<86400).contains(now.timeIntervalSince(stamp)) else { return [] }
        return buckets.filter { $0.reset.map { $0 > now } ?? true }
    }
    func funds(at now: Date) -> [CurrencyAmount] {
        (-60..<86400).contains(now.timeIntervalSince(stamp)) ? amounts : []
    }
    func choice(_ pick: BarQuota, at now: Date) -> Bucket? {
        let valid = available(at: now)
        switch pick {
        case .claudeWeek: return valid.first { $0.label == "周" }
        case .claudeSession: return valid.first { $0.label == "5 小时" }
        case .grok: return valid.first
        case .geminiCLI: return valid.min { $0.remaining < $1.remaining }
        default: return nil
        }
    }
}

struct CurrencyAmount: Sendable, Equatable {
    let currency: String
    let value: Decimal
    init?(currency: String, raw: String) {
        guard ["CNY", "USD"].contains(currency), raw.utf8.count <= 28,
            raw.range(of: #"^-?[0-9]{1,12}(\.[0-9]{1,12})?$"#, options: .regularExpression) != nil,
            let decimal = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        self.currency = currency
        value = decimal
    }
    var text: String { (currency == "CNY" ? "¥" : "$") + NSDecimalNumber(decimal: value).stringValue }
    var short: String {
        if abs(value) > 999999 { return currency + "…" }
        if value > 0 && value < 0.01 { return currency == "CNY" ? "<¥0.01" : "<$0.01" }
        if value < 0 && value > -0.01 { return currency == "CNY" ? ">-¥0.01" : ">-$0.01" }
        return (currency == "CNY" ? "¥" : "$")
            + String(format: "%.2f", NSDecimalNumber(decimal: value).doubleValue)
    }
}

enum ProviderFailure: Error {
    case missingLogin, loginChanged, rejected, invalid, unavailable
}

/// Local reads run off the UI thread. Credential and browser routes are never in a local round.
enum ProviderReader {
    private static func folder(_ key: String, home: URL?, defaultSubdirectory: String = "") -> URL {
        if home == nil, let path = ProcessInfo.processInfo.environment[key], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = home ?? FileManager.default.homeDirectoryForCurrentUser
        return defaultSubdirectory.isEmpty ? base : base.appendingPathComponent(defaultSubdirectory)
    }

    static func googleRevision(home: URL? = nil) -> QuotaFileRevision? {
        QuotaFileRevision(
            folder("GEMINI_CLI_HOME", home: home).appendingPathComponent(".gemini/oauth_creds.json"))
    }

    static func currentGoogleRevision() async -> QuotaFileRevision? { googleRevision() }

    static func cache(
        _ source: SourceKind, at now: Date, home: URL? = nil,
        reusing previous: ProviderReading? = nil
    ) async -> ProviderReading? {
        let file: URL
        switch source {
        case .claudeCode: file = home?.appendingPathComponent(".claude.json") ?? QuotaSignIn.claudeFile
        case .grokBuild:
            file = folder("GROK_HOME", home: home, defaultSubdirectory: ".grok").appendingPathComponent(
                "logs/unified.jsonl")
        default: return nil
        }
        guard let revision = QuotaFileRevision(file) else { return nil }
        if let previous, previous.revision == revision {
            return previous.available(at: now).isEmpty ? nil : previous
        }
        guard !Task.isCancelled else { return nil }
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        switch source {
        case .claudeCode:
            var reader = ClaudeCodeUsageCache(file: file)
            reader.refresh(nowMs: ms)
            guard revision == QuotaFileRevision(file) else { return nil }
            return reader.snapshot.flatMap { ProviderReading(snapshot: $0, at: now, revision: revision) }
        case .grokBuild:
            let vars =
                home == nil ? ProcessInfo.processInfo.environment.filter { $0.key == "GROK_HOME" } : [:]
            let env = QuotaVendorEnvironment(
                home: home ?? FileManager.default.homeDirectoryForCurrentUser,
                variables: vars, userAgent: "MacStatusHub", zcodeKey: { nil })
            let local = QuotaVendorService(environment: env)
            let result = await local.refresh(
                .init(
                    nowMs: ms, networkEnabled: false, routes: [.grokBuild],
                    running: [], dashboardOpen: true, readsLocalNow: true))
            // A rolling log may be appended to while we read it. Do not associate an
            // observation with a replaced or truncated log.
            guard let current = QuotaFileRevision(file), current.fileNumber == revision.fileNumber,
                current.size >= revision.size
            else { return nil }
            return result.snapshot(source).flatMap {
                ProviderReading(snapshot: $0, at: now, revision: revision)
            }
        default: return nil
        }
    }

    /// Invoked only by the Google button. Do not read or refresh the CLI login in the background.
    static func google(home: URL? = nil, transport: any QuotaHTTPTransport = QuotaURLSessionTransport())
        async throws -> ProviderReading
    {
        guard let revision = googleRevision(home: home) else { throw ProviderFailure.missingLogin }
        try Task.checkCancellation()
        let now = Date()
        let vars =
            home == nil ? ProcessInfo.processInfo.environment.filter { $0.key == "GEMINI_CLI_HOME" } : [:]
        let env = QuotaVendorEnvironment(
            home: home ?? FileManager.default.homeDirectoryForCurrentUser,
            variables: vars, transport: transport, userAgent: "MacStatusHub", zcodeKey: { nil })
        let service = QuotaVendorService(environment: env)
        let result = await service.refresh(
            .init(
                nowMs: Int64(now.timeIntervalSince1970 * 1000),
                networkEnabled: true, routes: [.gemini], running: [], dashboardOpen: true))
        try Task.checkCancellation()
        guard googleRevision(home: home) == revision else { throw ProviderFailure.loginChanged }
        guard let snapshot = result.snapshot(.gemini),
            let data = ProviderReading(snapshot: snapshot, at: Date(), revision: revision)
        else { throw ProviderFailure.unavailable }
        return data
    }
}

/// A one-shot balance request. The app never saves a key or reads shell profiles.
final class BalanceTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
    static func acceptsKey(_ key: String) -> Bool {
        (1...512).contains(key.utf8.count) && key.utf8.allSatisfy { (33...126).contains($0) }
    }
    static func request(for key: String) throws -> URLRequest {
        guard acceptsKey(key) else { throw ProviderFailure.invalid }
        var request = URLRequest(
            url: URL(string: "https://api.deepseek.com/user/balance")!, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
    static func deepSeek(key: String) async throws -> ProviderReading {
        try Task.checkCancellation()
        let request = try request(for: key)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(
            configuration: configuration, delegate: BalanceTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw ProviderFailure.invalid
        }
        if http.statusCode == 401 || http.statusCode == 403 { throw ProviderFailure.rejected }
        guard http.statusCode == 200 else { throw ProviderFailure.unavailable }
        var data = Data()
        for try await byte in stream {
            guard data.count < 65536 else { throw ProviderFailure.invalid }
            data.append(byte)
        }
        guard let parsed = ProviderReading(deepSeek: data, at: Date()) else { throw ProviderFailure.invalid }
        return parsed
    }
}
