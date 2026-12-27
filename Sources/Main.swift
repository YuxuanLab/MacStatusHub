import AgentSpeedCore
import AppKit

@main @MainActor enum Start {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        if let verb = CommandLine.arguments.dropFirst().first,
            ["--usage-week", "--rebuild-week"].contains(verb)
        {
            let args = CommandLine.arguments
            let selection: SourceSelection
            if args.count == 2 {
                selection = .current
            } else if args.count == 3, let selected = SourceSelection.worker(args[2]) {
                selection = selected
            } else {
                exit(2)
            }
            var config = HubInputs.configuration(selection)
            config.rebuildUsageCache = verb == "--rebuild-week"
            if let directory = config.usageCacheDirectory { UsageCache.expireOldFiles(directory) }
            let snapshot = WeekSummary.scan(configuration: config)
            guard let output = try? JSONEncoder().encode(snapshot) else { exit(1) }
            FileHandle.standardOutput.write(output)
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = HubApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class HubApp: NSObject, NSApplicationDelegate {
    let activity = Activity()
    lazy var sampler = Sampler { [weak self] value in
        self?.dashboard.sys = value
        self?.apply()
    }
    lazy var dashboard = Dashboard(activity)
    lazy var panel = HubPanel(size: NSSize(width: Page.width, height: Page.home.height))
    private let viewport = NSScrollView()
    private(set) var details: DetailWindow?
    private var mini: MiniWindow?
    private var bar: NSStatusItem?
    private var columns: [Column]?
    private let panelClicks = PanelClicks()
    private var suspended = false
    private var mustCompact = false
    private var lastLeft: CGFloat?
    private var lastTop: CGFloat?
    private weak var panelScreen: NSScreen?
    private var lastTip = ""
    private var lastAIText = ""
    private var lastMenuUpdate = 0.0
    private var printingAI = false
    private var pressureWarning = false
    private var releaseCheckDue = 0.0
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if !CHECKS
            if let id = Bundle.main.bundleIdentifier,
                let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: {
                    $0.processIdentifier != getpid()
                })
            {
                other.activate(options: [])
                NSApp.terminate(nil)
                return
            }
        #endif
        dashboard.resized = { [weak self] _ in
            guard let self else { return }
            if self.panel.isVisible {
                self.position()
                self.updateSampling()
            }
        }
        dashboard.closePanel = { [weak self] in self?.dismiss() }
        dashboard.change = { [weak self] key, value in self?.preference(key, value) }
        dashboard.changeSources = { [weak self] selection in self?.setSources(selection) }
        dashboard.quotaSelection = { [weak self] pick, used in self?.changeQuota(pick, used: used) }
        // AI data arrives independently of hardware samples, including short bursts
        // and transitions back to reference/idle. Never poll providers from this callback.
        activity.onUpdate = { [weak self] in
            guard let self else { return }
            let generating = self.activity.totalRate > 0
            if self.printingAI != generating {
                self.printingAI = generating
                self.sampler.setLiveAI(generating)
            }
            self.renderMenu(aiOnly: true)
            if self.panel.isVisible { self.dashboard.refresh() }
            if let details = self.details, details.showing { details.page.refresh() }
            if self.mini != nil { self.mini?.update(self.dashboard.sys, self.activity) }
        }
        panel.dismissed = { [weak self] in self?.dismiss() }
        viewport.frame = panel.contentView?.bounds ?? .zero
        viewport.drawsBackground = false
        viewport.scrollerStyle = .overlay
        viewport.autohidesScrollers = true
        viewport.documentView = dashboard.view
        panel.contentView = viewport
        if let v = dashboard.view as? Surface { v.corner = 21 }
        configureDesign()
        dashboard.home()
        #if !CHECKS || PERSONAL
            if Pref.watch.value { activity.start() } else { activity.stop() }
            sampler.start()
        #endif
        #if CHECKS
            startReview()
        #else
            createItem()
            apply()
            syncMini()
            // Preload once; no persistent agy process. Do not query on every panel redraw.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                self?.activity.updateGeminiIfDue(visible: true)
            }
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(sleepNow), name: NSWorkspace.willSleepNotification, object: nil)
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(wakeNow), name: NSWorkspace.didWakeNotification, object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(screenChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(spaceChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in self?.adaptWidth() }
        #endif
    }
    private func configureDesign() {
        let settings = AppearanceSettings.shared
        panel.appearance = settings.mode.appearance
        NSApp.applicationIconImage = HubMark.image(settings.theme, side: 128)
        settings.didChange = { [weak self] layoutChanged in
            guard let self else { return }
            let settings = AppearanceSettings.shared
            self.panel.appearance = settings.mode.appearance
            self.details?.updateLook(layoutChanged)
            self.mini?.appearance = settings.mode.appearance
            guard layoutChanged else { return }
            NSApp.applicationIconImage = HubMark.image(settings.theme, side: 128)
            self.dashboard.render(self.dashboard.route)
            if let old = self.mini {
                let origin = old.frame.origin
                old.orderOut(nil)
                self.mini = nil
                self.syncMini()
                self.mini?.setFrameOrigin(origin)
            }
            // Only the compact, monochrome status mark varies between designs.
            if self.columns?.isEmpty == true {
                self.columns = nil
                self.apply(immediate: true)
            }
        }
        dashboard.openDetails = { [weak self] page in self?.openDetails(page) }
    }

    func openDetails(_ page: Page) {
        guard !suspended else { return }
        if details == nil {
            let content = Dashboard(activity)
            content.weekReader = dashboard.weekReader
            content.releases = dashboard.releases
            content.change = dashboard.change
            content.changeSources = dashboard.changeSources
            content.quotaSelection = dashboard.quotaSelection
            let win = DetailWindow(page: content, screen: panelScreen ?? NSScreen.main)
            content.closePanel = { [weak win] in win?.close() }
            content.returnToHub = { [weak self, weak win] in
                win?.close()
                self?.showPanel()
            }
            win.visibilityChanged = { [weak self] in self?.updateSampling() }
            win.onClose = { [weak self] in
                self?.details = nil
                self?.updateSampling()
            }
            details = win
        }
        dismiss()
        details?.page.sys = dashboard.sys
        details?.open(page)
        if page == .accounts {
            activity.refreshVisibleCaches(accountsOpen: true)
            activity.updateCodexIfDue(visible: true)
        }
    }

    private func updateSampling() {
        guard !suspended else { return }
        #if !CHECKS || PERSONAL
            let visible = details?.showing == true
            let route = visible ? details?.page.route : nil
            sampler.mode(
                open: panel.isVisible || route == .mac || route == .agents,
                details: route == .mac || (panel.isVisible && dashboard.route == .mac))
        #endif
    }

    private func createItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "MacStatusHubBar"
        if let b = item.button {
            b.imagePosition = .imageOnly
            b.setAccessibilityLabel("状态中心")
            b.toolTip = "状态中心 · 点击查看总览，右键打开菜单"
            b.target = self
            b.action = #selector(itemClicked(_:))
            b.sendAction(on: [.leftMouseDown, .rightMouseUp])
        }
        bar = item
    }
    private func setSources(_ selection: SourceSelection) {
        guard selection != activity.selection, !selection.groups.isEmpty else { return }
        dashboard.weekReader.reset()
        activity.dayGuard.flush()
        UsageCache.clear()
        selection.save(to: .standard)
        activity.setSources(selection)
        if Pref.watch.value && !suspended && !activity.enabled { activity.start() }
        printingAI = false
        sampler.setLiveAI(false)
        dashboard.home()
        if let details { details.page.refresh() }
        mustCompact = false
        apply(immediate: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.adaptWidth() }
    }

    func preference(_ key: Pref, _ enabled: Bool) {
        key.set(enabled)
        if key == .autoCheck { if enabled { dashboard.releases.check() } else { dashboard.releases.stop() } }
        if key == .watch {
            dashboard.weekReader.reset()
            if enabled && !suspended {
                activity.start()
                activity.updateGeminiIfDue(visible: true)
            } else {
                activity.stop()
                if !enabled { UsageCache.clear() }
                printingAI = false
                sampler.setLiveAI(false)
            }
        }
        if key == .autoAgy && enabled && !suspended { activity.updateGeminiIfDue(visible: true) }
        if key == .floating { syncMini() }
        if key == .compact || key == .processor || key == .network || key == .aiBar || key == .ram {
            mustCompact = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.adaptWidth() }
        }
        apply(immediate: true)
    }
    private func syncMini() {
        if Pref.floating.value {
            if mini == nil {
                mini = MiniWindow(
                    open: { [weak self] in self?.showPanel() },
                    hide: { [weak self] in self?.preference(.floating, false) })
            }
            mini?.update(dashboard.sys, activity)
            if !suspended { mini?.orderFrontRegardless() }
        } else {
            mini?.orderOut(nil)
            mini = nil
        }
    }
    func apply(immediate: Bool = false) {
        if suspended { return }
        let tick = ProcessInfo.processInfo.systemUptime
        let sys = dashboard.sys
        #if !CHECKS
            if tick >= releaseCheckDue {
                releaseCheckDue = tick + 1800
                dashboard.releases.check()
            }
        #endif
        activity.updateGeminiIfDue(visible: panel.isVisible || details?.showing == true)
        activity.refreshVisibleCaches(
            accountsOpen: details?.showing == true && details?.page.route == .accounts)
        activity.updateCodexIfDue(visible: panel.isVisible || (details?.showing == true && details?.page.route == .accounts))
        if immediate || tick - lastMenuUpdate > 1.70 {
            lastMenuUpdate = tick
            renderMenu(aiOnly: false)
        }
        if let details, details.showing {
            details.page.sys = sys
            details.page.refresh()
        }
        mini?.update(sys, activity)
        if panel.isVisible { dashboard.refresh() }
    }
    private func renderMenu(aiOnly: Bool) {
        guard !suspended, let button = bar?.button else { return }
        let aiText = "AI \(activity.compact) · \(activity.menuQuotaText)"
        if aiOnly && lastAIText == aiText { return }
        lastAIText = aiText
        let sys = dashboard.sys
        let next = mustCompact ? [] : MenuGraphic.columns(sys, activity)
        let warn = sys.pressureAlert.active && Pref.memoryAlert.value
        if columns != next || warn != pressureWarning {
            columns = next
            pressureWarning = warn
            button.toolTip = warn ? "内存压力持续偏高 · 点开总览，再点顶部查看占用分析" : "状态中心 · 点击查看总览，右键打开菜单"
            let graphic = MenuGraphic.image(next)
            button.image = warn ? graphic.map(WarningBadge.add) : graphic
            if let width = button.image?.size.width {
                let target = ceil(width) + 10
                if bar?.length != target { bar?.length = target }
            }
        }
        let cpu = sys.busy.map { "\($0)%" } ?? "—"
        let tip =
            "状态中心　CPU \(cpu) · \(sys.temperature)\n内存已用 \(sys.ramPercent)，\(sys.ramAmount) · 压力\(sys.pressure)　↑ \(Format.rate(sys.up)) ↓ \(Format.rate(sys.down))\n\(aiText)"
        if tip != lastTip {
            button.setAccessibilityValue(tip)
            lastTip = tip
        }
    }
    @objc private func itemClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp
            || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        {
            dismiss()
            let menu = NSMenu()
            let label = NSMenuItem(title: "菜单栏额度", action: nil, keyEquivalent: "")
            label.isEnabled = false
            menu.addItem(label)
            for choice in BarQuota.allCases where activity.selection.allowsQuota(choice) {
                let item = NSMenuItem(
                    title: choice.title, action: #selector(switchSource(_:)), keyEquivalent: "")
                item.representedObject = choice.rawValue
                item.target = self
                item.state = activity.quotaChoice == choice ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let rows: [(String, Selector)] = [
                ("打开状态中心", #selector(showPanel)), ("显示偏好…", #selector(showPrefs)),
                ("退出状态中心", #selector(quit)),
            ]
            for (i, row) in rows.enumerated() {
                if i == 2 { menu.addItem(.separator()) }
                let item = NSMenuItem(title: row.0, action: row.1, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 5), in: sender)
        } else if panelClicks.shouldOpen(visible: panel.isVisible, event: NSApp.currentEvent) {
            showPanel()
        } else {
            dismiss()
        }
    }
    func changeQuota(_ option: BarQuota, used: Bool) {
        guard activity.selection.allowsQuota(option) else { return }
        activity.select(option, used: used)
        mustCompact = false
        apply(immediate: true)
        if panel.isVisible { dashboard.refresh() }
    }
    @objc private func switchSource(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let choice = BarQuota(rawValue: raw) {
            changeQuota(choice, used: activity.showUsed)
        }
    }
    @objc func showPrefs() { openDetails(.prefs) }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func showPanel() {
        guard !suspended else { return }
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        panelScreen = screen
        let f = bar?.button?.window?.frame
        if let screen {
            let nearMenu = abs(screen.frame.maxY - point.y) < 45
            if nearMenu {
                lastLeft = point.x
            } else if let f, screen.frame.contains(f.origin) {
                lastLeft = f.midX
            } else {
                lastLeft = screen.visibleFrame.maxX - Page.width / 2 - 14
            }
            lastTop = screen.visibleFrame.maxY - 5
        }
        dashboard.home()
        position()
        panel.makeKeyAndOrderFront(nil)
        activity.updateGeminiIfDue(visible: true)
        activity.updateCodexIfDue(visible: true)
        updateSampling()
        panelClicks.watch(panel, button: bar?.button) { [weak self] in self?.dismiss() }
    }
    // Only short displays need a scroll bar. Preserve the larger type in both layouts.
    func fitPanel(in frame: NSRect) -> NSSize {
        let preferred = dashboard.preferredContentSize
        let height = min(preferred.height, frame.height - 10)
        viewport.hasVerticalScroller = height < preferred.height
        dashboard.view.scroll(.zero)
        return NSSize(width: preferred.width, height: height)
    }
    private func position() {
        guard let f = (panelScreen ?? NSScreen.main)?.visibleFrame else { return }
        let size = fitPanel(in: f)
        let x = min(f.maxX - size.width - 6, max(f.minX + 6, (lastLeft ?? f.midX) - size.width / 2))
        let y = max(f.minY + 4, min(f.maxY - 5, lastTop ?? f.maxY - 5) - size.height)
        panel.setFrame(NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: size), display: true)
        panel.invalidateShadow()
    }
    func dismiss() {
        guard panel.isVisible || panelClicks.watching else { return }
        panelClicks.stop()
        panel.orderOut(nil)
        updateSampling()
    }
    private func adaptWidth() {
        guard let w = bar?.button?.window, !Pref.compact.value, !mustCompact else { return }
        // Fall back to an icon when the full item has no usable position, e.g. behind the notch.
        if !w.isVisible || w.frame.width < 10
            || !NSScreen.screens.contains(where: { $0.frame.intersects(w.frame) })
        {
            mustCompact = true
            apply(immediate: true)
        }
    }
    @objc func sleepNow() {
        dismiss()
        dashboard.weekReader.reset()
        suspended = true
        printingAI = false
        sampler.stop()
        activity.stop()
        mini?.orderOut(nil)
    }
    @objc func wakeNow() {
        suspended = false
        releaseCheckDue = 0
        dashboard.sys = Computer()
        sampler.start()
        updateSampling()
        if Pref.watch.value { activity.start() }
        syncMini()
        apply(immediate: true)
    }
    @objc func spaceChanged() { dismiss() }
    @objc func screenChanged() {
        mustCompact = false
        apply(immediate: true)
        if let mini, !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(mini.frame) }),
            let f = NSScreen.main?.visibleFrame
        {
            mini.setFrameOrigin(NSPoint(x: f.maxX - 184, y: f.maxY - 90))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.adaptWidth() }
    }
    func applicationDidResignActive(_ notification: Notification) {
        details?.level = .normal
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !panel.isVisible { showPanel() }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        activity.dayGuard.flush()
        dismiss()
        mini?.orderOut(nil)
        activity.stop()
        sampler.stop()
        if let bar { NSStatusBar.system.removeStatusItem(bar) }
    }
}
