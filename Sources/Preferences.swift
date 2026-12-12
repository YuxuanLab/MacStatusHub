import Foundation

enum Pref: String, CaseIterable {
    case network, processor, ram, aiBar, watch, autoAgy, floating, compact
    var title: String {
        switch self {
        case .network: return "上传与下载速度"
        case .processor: return "CPU 占用与温度"
        case .ram: return "已用内存百分比"
        case .aiBar: return "AI 总输出速度"
        case .watch: return "读取本机 AI 会话用量"
        case .autoAgy: return "自动查询 Gemini 额度（可能联网）"
        case .floating: return "桌面迷你悬浮窗"
        case .compact: return "紧凑模式 · 仅显示状态图标"
        }
    }
    var defaultValue: Bool {
        switch self {
        case .watch, .autoAgy, .floating, .compact: return false
        case .network, .processor, .ram, .aiBar: return true
        }
    }
    var value: Bool {
        #if CHECKS
            return self == .watch || defaultValue
        #else
            return UserDefaults.standard.object(forKey: rawValue) as? Bool ?? defaultValue
        #endif
    }
    func set(_ v: Bool) { UserDefaults.standard.set(v, forKey: rawValue) }
}
