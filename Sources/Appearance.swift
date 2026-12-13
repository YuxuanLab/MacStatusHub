import AgentSpeedCore
import AppKit

enum ColorMode: String, CaseIterable {
    case system, light, dark
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    @MainActor var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Store an independent mode for each design. The application's own appearance
/// stays inherited, so the template status item always matches the menu bar.
@MainActor final class AppearanceSettings {
    #if CHECKS
        static let shared = AppearanceSettings(
            defaults: UserDefaults(suiteName: "HubReview." + UUID().uuidString)!)
    #else
        static let shared = AppearanceSettings(defaults: .standard)
    #endif
    private let defaults: UserDefaults
    private(set) var theme: HubTheme
    private(set) var mode: ColorMode
    var didChange: ((_ layoutChanged: Bool) -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let theme = HubTheme(rawValue: defaults.string(forKey: "designTheme") ?? "") ?? .harbor
        self.theme = theme
        mode = Self.mode(for: theme, in: defaults)
    }
    private static func mode(for theme: HubTheme, in defaults: UserDefaults) -> ColorMode {
        ColorMode(rawValue: defaults.string(forKey: "colorMode." + theme.rawValue) ?? "") ?? .system
    }
    func select(_ newTheme: HubTheme) {
        guard newTheme != theme else { return }
        theme = newTheme
        mode = Self.mode(for: theme, in: defaults)
        defaults.set(theme.rawValue, forKey: "designTheme")
        didChange?(true)
    }
    func selectMode(_ newMode: ColorMode) {
        guard newMode != mode else { return }
        mode = newMode
        defaults.set(mode.rawValue, forKey: "colorMode." + theme.rawValue)
        didChange?(false)
    }
}

@MainActor enum Palette {
    static var theme: HubTheme { AppearanceSettings.shared.theme }
    static func pick(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let x = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((x >> 16) & 255) / 255, green: CGFloat((x >> 8) & 255) / 255,
                blue: CGFloat(x & 255) / 255, alpha: 1)
        }
    }
    @MainActor private struct Scheme {
        let paper, ink, bg, card, good, muted, line, accent, violet: NSColor
        let top, base, cpu, ram, track, navigation: NSColor
    }
    private static let harbor = Scheme(
        paper: pick(0xFBFCFF, 0x141F31), ink: pick(0x102039, 0xF0F6FF),
        bg: pick(0xEBF2FB, 0x101A2B), card: pick(0xFFFFFF, 0x1A293F),
        good: pick(0x00775F, 0x61E3C5), muted: pick(0x485C78, 0xB6C8E3),
        line: pick(0xD5E0EF, 0x33465D), accent: pick(0x0664DD, 0x73B4FF),
        violet: pick(0x7346CC, 0xBDA3FF), top: pick(0xF4FAFF, 0x1C3450),
        base: pick(0xE7F1FF, 0x142339), cpu: pick(0x0AAE92, 0x4DDFC3),
        ram: pick(0x3488FA, 0x66ABFF), track: pick(0xD2DEED, 0x344962),
        navigation: pick(0x0868DE, 0x195CAF))
    private static let signal = Scheme(
        paper: pick(0xFAFCFC, 0x181D21), ink: pick(0x12292C, 0xF4F7F8),
        bg: pick(0xEDF4F2, 0x101517), card: pick(0xFFFFFF, 0x20262A),
        good: pick(0x00734D, 0x65E8B7), muted: pick(0x475E60, 0xBECDD3),
        line: pick(0xD1E1DF, 0x394248), accent: pick(0x00775F, 0x69F5C1),
        violet: pick(0x6846BD, 0xC4AEFF), top: pick(0xF6FBFA, 0x20272D),
        base: pick(0xEAF5F2, 0x171D22), cpu: pick(0x008B65, 0x6AF4BF),
        ram: pick(0x7753CC, 0xC0ABFF), track: pick(0xCDDFDC, 0x41494E),
        navigation: pick(0x08735B, 0x205B49))
    private static var scheme: Scheme { theme == .harbor ? harbor : signal }
    static var paper: NSColor { scheme.paper }
    static var ink: NSColor { scheme.ink }
    static var bg: NSColor { scheme.bg }
    static var card: NSColor { scheme.card }
    static var good: NSColor { scheme.good }
    static var muted: NSColor { scheme.muted }
    static var reuse: NSColor { theme == .harbor ? good : violet }
    static var line: NSColor { scheme.line }
    static var accent: NSColor { scheme.accent }
    static var violet: NSColor { scheme.violet }
    static var top: NSColor { scheme.top }
    static var base: NSColor { scheme.base }
    static var cpu: NSColor { scheme.cpu }
    static var ram: NSColor { scheme.ram }
    static var track: NSColor { scheme.track }
    static var navigation: NSColor { scheme.navigation }
    static let amber = pick(0xA65500, 0xFFC568)
    static let critical = pick(0xC12832, 0xFF9993)
    private static let deepSeekBlue = pick(0x1560BB, 0x71AFFF)
    private static let claudeRed = pick(0xB13837, 0xFF8B81)
    private static let geminiPink = pick(0xAD2874, 0xFF97D1)
    static func color(_ kind: SourceKind) -> NSColor {
        switch kind {
        case .codex: return accent
        case .antigravity: return violet
        case .deepseek: return theme == .signal ? deepSeekBlue : good
        case .claudeCode: return claudeRed
        case .gemini: return geminiPink
        case .grokBuild: return amber
        default: return muted
        }
    }
}

/// Themes are selected directly from the two illustrated buttons. Native controls
/// handle the mode and keyboard navigation.
@MainActor final class AppearanceCard: Surface {
    private let choices = AppearanceSettings.shared
    static let height: CGFloat = 124
    init(y: CGFloat) {
        super.init(NSRect(x: 14, y: y, width: 428, height: Self.height), Palette.card, 17)
        for (i, theme) in HubTheme.allCases.enumerated() {
            let on = theme == choices.theme
            let x = 12 + CGFloat(i) * 206
            let tile = Surface(
                NSRect(x: x, y: 11, width: 198, height: 58),
                on ? Palette.accent.withAlphaComponent(0.105) : Palette.bg, 12)
            addSubview(tile)
            let icon = NSImageView(frame: NSRect(x: 11, y: 9, width: 40, height: 40))
            icon.image = HubMark.image(theme, side: 40)
            tile.addSubview(icon)
            tile.text(62, 6, 99, 24, theme.title, 16, .semibold, Palette.ink)
            tile.text(62, 28, 99, 23, theme.caption, 13, .medium, Palette.muted)
            tile.symbolView(
                on ? "checkmark.circle.fill" : "circle", at: NSPoint(x: 174, y: 29),
                size: 17, color: on ? Palette.accent : Palette.muted)
            let button = tile.button(
                0, 0, 198, 58, "", nil, Palette.accent, help: theme.title + " · " + theme.caption
            ) {
                AppearanceSettings.shared.select(theme)
            }
            button.setAccessibilityValue(on ? "已选中" : "未选中")
            button.identifier = NSUserInterfaceItemIdentifier("theme." + theme.rawValue)
        }
        text(16, 77, 114, 36, choices.theme.title + "外观", 14, .medium, Palette.ink)
        let control = NSSegmentedControl(
            labels: ColorMode.allCases.map(\.title), trackingMode: .selectOne,
            target: self, action: #selector(changeMode(_:)))
        control.frame = NSRect(x: 136, y: 80, width: 281, height: 32)
        control.selectedSegment = ColorMode.allCases.firstIndex(of: choices.mode)!
        control.identifier = NSUserInterfaceItemIdentifier("theme.mode")
        control.setAccessibilityLabel("外观模式")
        control.toolTip = "每个主题单独记住明暗模式"
        addSubview(control)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func changeMode(_ control: NSSegmentedControl) {
        let options = ColorMode.allCases
        if options.indices.contains(control.selectedSegment) {
            choices.selectMode(options[control.selectedSegment])
        }
    }
}
