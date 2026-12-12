import Foundation
import os

/// One bundled relay executable with its digest (REMOTE 3.1).
public struct RemoteRelayExecutable: Equatable, Sendable {
    public var url: URL
    public var arch: RemoteArch
    /// Lowercase hex SHA-256 of the file.
    public var sha256: String
    public var size: Int64
    /// The name it is installed under on a host (REMOTE 4.2).
    public var installedName: String
}

/// Finds the relay executables: `Contents/Resources/relay/agent-speed-relay-linux-<arch>`, or the folder named by
/// `AGENT_SPEED_RELAY_DIR` for development builds. Digests are computed from the files (streamed) and cached by path,
/// size and modification date.
///
/// `@unchecked Sendable`: the cache is locked.
public final class RemoteRelayBundle: @unchecked Sendable {
    public static let overrideVariable = "AGENT_SPEED_RELAY_DIR"
    static let logger = Logger(subsystem: "io.github.zoefix.agentspeed", category: "remote")

    public let directory: URL?
    /// The app version (`CFBundleShortVersionString`; `0.0.0` for an unbundled build, as the update checker reads it).
    public let version: String

    private struct Stamp: Equatable, Sendable {
        var size: Int64
        var modified: Date
    }

    private let cache = OSAllocatedUnfairLock<[RemoteArch: (Stamp, RemoteRelayExecutable)]>(initialState: [:])
    private let extractionLock = NSLock()
    private var extracted: [RemoteArch: (Stamp, URL)] = [:]
    private let extractionDirectory: URL

    public init(directory: URL?, version: String, cacheDirectory: URL? = nil) {
        self.directory = directory
        self.version = version
        extractionDirectory = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentSpeed/Relays", isDirectory: true)
    }

    /// Relays are not loaded on local-only runs. A compressed bundle expands only the requested architecture,
    /// into a private cache; returned URLs stay valid even after this bundle instance is released.
    private func materialize(_ arch: RemoteArch, in directory: URL) -> URL? {
        let raw = directory.appendingPathComponent(RemoteRelayName.bundled(arch))
        if FileManager.default.fileExists(atPath: raw.path) { return raw }
        let packed = raw.appendingPathExtension("lzma")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: packed.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        let stamp = Stamp(size: size, modified: attributes[.modificationDate] as? Date ?? .distantPast)
        return extractionLock.withLock {
            if let (cachedStamp, output) = extracted[arch], cachedStamp == stamp,
               FileManager.default.fileExists(atPath: output.path) { return output }
            do {
                let packedData = try Data(contentsOf: packed)
                let data = try (packedData as NSData).decompressed(using: .lzma) as Data
                guard !data.isEmpty else { return nil }
                let digest = FileDigest.sha256(of: data)
                let output = extractionDirectory.appendingPathComponent(raw.lastPathComponent + "-" + digest)
                try FileManager.default.createDirectory(at: extractionDirectory, withIntermediateDirectories: true,
                                                       attributes: [.posixPermissions: 0o700])
                if (try? FileDigest.sha256(of: output)) != digest { try data.write(to: output, options: .atomic) }
                extracted[arch] = (stamp, output)
                return output
            } catch { return nil }
        }
    }

    /// The app's relay folder and version.
    public static func current(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> RemoteRelayBundle {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        if let override = environment[overrideVariable], !override.isEmpty {
            return RemoteRelayBundle(directory: URL(fileURLWithPath: override, isDirectory: true), version: version)
        }
        return RemoteRelayBundle(directory: bundle.resourceURL?.appendingPathComponent("relay", isDirectory: true),
                                 version: version)
    }

    /// The executable for `arch` with its digest; nil when it is missing or unreadable.
    public func executable(for arch: RemoteArch) -> RemoteRelayExecutable? {
        guard let directory else { return nil }
        guard let url = materialize(arch, in: directory) else { return nil }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        let stamp = Stamp(size: size, modified: attributes[.modificationDate] as? Date ?? .distantPast)
        if let (cachedStamp, cached) = cache.withLock({ $0[arch] }), cachedStamp == stamp { return cached }
        guard let digest = try? FileDigest.sha256(of: url) else {
            Self.logger.error("Bundled relay for \(arch.rawValue, privacy: .public) is unreadable")
            return nil
        }
        let executable = RemoteRelayExecutable(
            url: url, arch: arch, sha256: digest, size: size,
            installedName: RemoteRelayName.installed(version: version, arch: arch, sha256: digest)
        )
        cache.withLock { $0[arch] = (stamp, executable) }
        return executable
    }
}
