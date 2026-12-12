import Foundation

/// Only the user-selected labels are saved. Property lists are never executed or modified.
enum LocalServices {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    static let limit = 8
    private static let key = "selectedLaunchAgents"
    static var selected: [String] {
        get {
            #if CHECKS
                return []
            #else
                return validated(UserDefaults.standard.stringArray(forKey: key) ?? [])
            #endif
        }
        set { UserDefaults.standard.set(validated(newValue), forKey: key) }
    }

    static func validated(_ labels: [String]) -> [String] {
        var result = [String]()
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        for label in labels where result.count < limit {
            guard !label.isEmpty, label.utf8.count <= 240, !label.hasPrefix("."),
                !label.contains(".."), label.unicodeScalars.allSatisfy(allowed.contains),
                !result.contains(label)
            else { continue }
            result.append(label)
        }
        return result
    }

    // Only enumerate filenames when the selection menu is opened.
    static func choices(in folder: URL = root) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name -> String? in
            guard name.hasSuffix(".plist") else { return nil }
            return validated([String(name.dropLast(6))]).first
        }.sorted()
    }

    static func installedJobs(_ active: [String: String], labels: [String], root: URL = root) -> [String] {
        validated(labels).filter { id in
            active[id] != nil
                || FileManager.default.fileExists(atPath: root.appendingPathComponent(id + ".plist").path)
        }
    }

    static func parse(_ data: Data, labels: [String]) -> [String: String] {
        let ids = Set(validated(labels))
        var result = [String: String]()
        for row in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let columns = row.split { $0 == "\t" || $0 == " " }
            guard columns.count == 3, ids.contains(String(columns[2])), Int(columns[1]) != nil else {
                continue
            }
            result[String(columns[2])] =
                columns[0] != "-" ? "运行中" : (columns[1] == "0" ? "已加载 · 未运行" : "上次退出码 \(columns[1])")
        }
        return result
    }

    static func states(for labels: [String]) -> [String: String] {
        guard !validated(labels).isEmpty else { return [:] }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["list"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? parse(data, labels: labels) : [:]
    }
}
