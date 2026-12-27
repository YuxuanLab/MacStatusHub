import AgentSpeedCore
import Foundation

enum Pref: String, CaseIterable {
    case network, processor, ram, aiBar, watch, autoCodex, autoAgy, floating, compact, memoryAlert, autoCheck
    var title: String {
        switch self {
        case .memoryAlert: return "内存压力持续偏高时显示警示图标"
        case .autoCheck: return "每天检查 GitHub 公开版更新"
        case .network: return "上传与下载速度"
        case .processor: return "CPU 占用与温度"
        case .ram: return "已用内存百分比"
        case .aiBar: return "AI 总输出速度"
        case .watch: return "读取本机 AI 会话用量"
        case .autoCodex: return "自动核对 Codex 额度（联网）"
        case .autoAgy: return "自动查询 Antigravity 额度（联网）"
        case .floating: return "桌面迷你悬浮窗"
        case .compact: return "紧凑模式 · 仅显示状态图标"
        }
    }
    var defaultValue: Bool {
        switch self {
        case .watch, .autoCodex, .autoAgy: return BuildProfile.personal
        case .autoCheck, .floating, .compact: return false
        case .memoryAlert: return true
        case .network, .processor, .ram, .aiBar: return true
        }
    }
    var value: Bool {
        #if CHECKS
            return self == .watch || (self != .autoAgy && self != .autoCodex && defaultValue)
        #else
            return UserDefaults.standard.object(forKey: rawValue) as? Bool ?? defaultValue
        #endif
    }
    func set(_ v: Bool) { UserDefaults.standard.set(v, forKey: rawValue) }
}

enum BuildProfile {
    #if PERSONAL
        static let personal = true
    #else
        static let personal = false
    #endif
    static var name: String { personal ? "个人版" : "版本" }
}

/// Local choices are display groups. A stored allowlist never silently opts into
/// a new provider. The separate watch switch pauses all selected groups.
struct SourceSelection: Equatable, Sendable {
    private static let key = "monitoredSources"
    static let all = SourceSelection(Set(SourceKind.hubList))
    let groups: [SourceKind]
    let monitored: Set<SourceKind>
    let primary: [SourceKind]
    let secondary: [SourceKind]

    init(_ choices: Set<SourceKind>) {
        let accepted = Set(choices.map(\.usageGroup))
        groups = SourceKind.hubList.filter(accepted.contains)
        primary = groups.filter { $0 == .codex || $0 == .antigravity }
        secondary = groups.filter { $0 != .codex && $0 != .antigravity }
        monitored = SourceKind.monitored.filter { accepted.contains($0.usageGroup) }
    }

    static func saved(in defaults: UserDefaults) -> SourceSelection {
        guard let names = defaults.stringArray(forKey: key) else { return .all }
        return SourceSelection(Set(names.compactMap(SourceKind.init(rawValue:))))
    }
    static var current: SourceSelection {
        #if CHECKS
            .all
        #else
            saved(in: .standard)
        #endif
    }
    func save(to defaults: UserDefaults) { defaults.set(groups.map(\.rawValue), forKey: Self.key) }
    func allows(_ source: SourceKind) -> Bool { monitored.contains(source) }
    func allowsQuota(_ pick: BarQuota) -> Bool { pick.source.map(allows) ?? true }

    var workerArgument: String { groups.map(\.rawValue).joined(separator: ",") }
    static func worker(_ input: String) -> SourceSelection? {
        let raw = input.components(separatedBy: ",")
        let items = raw.compactMap(SourceKind.init(rawValue:))
        guard !items.isEmpty, items.count == raw.count,
            items.allSatisfy(SourceKind.hubList.contains)
        else { return nil }
        return SourceSelection(Set(items))
    }
}
