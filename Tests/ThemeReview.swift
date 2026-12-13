import AppKit

@MainActor extension HubApp {
    private func verifyPanelClicks() {
        let button = NSRect(x: -550, y: 800, width: 296, height: 24)
        let popup = NSRect(x: -640, y: 220, width: 456, height: 569)
        let outside = NSPoint(x: -180, y: 782)
        var input = PanelGesture()
        precondition(input.shouldOpen(visible: false, press: 1))
        input.opened(at: 1)
        precondition(!input.shouldDismiss(at: outside, time: 1, button: button, panel: popup))
        precondition(
            !input.shouldDismiss(at: NSPoint(x: -401, y: 621), time: 1.1, button: button, panel: popup))
        precondition(
            !input.shouldDismiss(at: NSPoint(x: -428, y: 810), time: 2, button: button, panel: popup))
        precondition(!input.shouldOpen(visible: true, press: 2))
        // Status bar replicas sometimes deliver a global copy before the button action.
        input.opened(at: 3)
        precondition(input.shouldDismiss(at: outside, time: 4, button: nil, panel: popup))
        precondition(!input.shouldOpen(visible: false, press: 4))
        precondition(input.shouldOpen(visible: false, press: 4.001))
        input.opened(at: 4.001)
        precondition(!input.shouldDismiss(at: outside, time: 4, button: nil, panel: popup))
        precondition(input.shouldDismiss(at: outside, time: 5, button: button, panel: popup))
        var visible = false
        for i in 0..<20 {
            let t = 6 + Double(i) / 100
            visible = input.shouldOpen(visible: visible, press: t)
            if visible { input.opened(at: t) }
            precondition(visible == i.isMultiple(of: 2))
        }
        print(
            "Status button toggles passed: 20 rapid presses, global copies, outside, inside and delayed press."
        )
    }

    func verifyThemes(_ save: (String, NSBitmapImageRep) -> Void) {
        verifyPanelClicks()
        let suite = "ThemeReview." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("unknown", forKey: "designTheme")
        defaults.set("other", forKey: "colorMode.harbor")
        let stored = AppearanceSettings(defaults: defaults)
        precondition(stored.theme == .harbor && stored.mode == .system)
        stored.selectMode(.light)
        stored.select(.signal)
        precondition(stored.mode == .system)
        stored.selectMode(.dark)
        let relaunched = AppearanceSettings(defaults: defaults)
        precondition(relaunched.theme == .signal && relaunched.mode == .dark)
        relaunched.select(.harbor)
        precondition(relaunched.mode == .light)

        let settings = AppearanceSettings.shared
        let original = NSApp.appearance
        let quota = activity.quotaChoice
        let originalColumns = MenuGraphic.columns(dashboard.sys, activity)
        dashboard.home()
        openDetails(.prefs)
        let win = details!
        precondition(win.collectionBehavior.contains(.moveToActiveSpace))
        precondition(win.collectionBehavior.contains(.fullScreenAuxiliary))
        win.level = .floating
        win.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: win))
        precondition(win.level == .normal)
        openDetails(.prefs)
        precondition(details === win && win.page.route == .prefs)
        let root = win.contentView!
        @MainActor func walk(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap { walk($0) } }
        @MainActor func find<T: NSView>(_ name: String) -> T {
            guard let v = walk(root).first(where: { $0.identifier?.rawValue == name }) as? T else {
                preconditionFailure("Missing " + name)
            }
            return v
        }
        @MainActor func capture(_ name: String, _ v: NSView) {
            v.layoutSubtreeIfNeeded()
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
            save(name, rep)
        }
        @MainActor func chooseMode(_ mode: ColorMode) {
            let control: NSSegmentedControl = find("theme.mode")
            control.selectedSegment = ColorMode.allCases.firstIndex(of: mode)!
            control.sendAction(control.action, to: control.target)
            precondition(settings.mode == mode)
        }
        for theme in HubTheme.allCases {
            let button: ActionButton = find("theme." + theme.rawValue)
            button.performClick(nil)
            precondition(settings.theme == theme && win.page.route == .prefs)
            let actions = (walk(root) + walk(dashboard.view)).compactMap { $0 as? ActionButton }
            precondition(!actions.contains { $0.title.contains("本机服务") || $0.toolTip == "本机服务" })
            precondition(!Page.allCases.contains { $0.rawValue == "本机服务" })
            precondition(actions.filter { $0.identifier?.rawValue.hasPrefix("sidebar.") == true }.count == 5)
            let dials = walk(dashboard.view).filter { $0 is UtilizationDial }.count
            let trends = walk(dashboard.view).filter { $0 is TrendLine }.count
            precondition(dials == (theme == .harbor ? 2 : 0) && trends == (theme == .signal ? 2 : 0))
            let retain = dashboard.view.subviews.first
            for mode in [ColorMode.light, .dark, .system] {
                chooseMode(mode)
                if mode == .system { precondition(win.appearance == nil && panel.appearance == nil) }
                for style in [NSAppearance.Name.aqua, .darkAqua] {
                    NSApp.appearance = NSAppearance(named: style)
                    let expected = mode.appearance?.name ?? style
                    for view in [root, dashboard.view, win.page.view] {
                        let actual = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
                        precondition(
                            actual == expected,
                            "\(theme) \(mode) system \(style) got \(String(describing: actual))")
                    }
                }
                precondition(dashboard.view.subviews.first === retain)
                precondition(
                    activity.quotaChoice == quota
                        && MenuGraphic.columns(dashboard.sys, activity) == originalColumns)
                precondition(MenuGraphic.image([])?.isTemplate == true)
                if mode != .system {
                    capture(theme.rawValue + "-" + mode.rawValue, dashboard.view)
                    capture(theme.rawValue + "-" + mode.rawValue + "-settings", root)
                }
            }
            for route in [Page.mac, .agents, .accounts, .usage, .prefs] {
                let button: ActionButton = find("sidebar." + route.rawValue)
                button.performClick(nil)
                precondition(win.page.route == route)
                capture(theme.rawValue + "-detail-" + String(describing: route), root)
            }
        }
        settings.select(.harbor)
        NSApp.appearance = original
        win.close()
        precondition(details == nil && settings.mode == .system)
        print(
            "Themes passed: two layouts × three modes, OS light/dark inheritance, per-theme defaults, native sidebar, quota unchanged."
        )
    }
}
