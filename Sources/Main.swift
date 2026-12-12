import AgentSpeedCore
import AppKit

@main @MainActor enum Start {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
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
    private var mini: MiniWindow?
    private var bar: NSStatusItem?
    private var columns: [Column]?
    private var globalClick: Any?
    private var suspended = false
    private var mustCompact = false
    private var lastLeft: CGFloat?
    private var lastTop: CGFloat?
    private weak var panelScreen: NSScreen?
    private var lastTip = ""
    private var lastMenuUpdate = 0.0
    private var printingAI = false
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
        dashboard.resized = { [weak self] page in
            guard let self else { return }
            if self.panel.isVisible {
                self.position()
                self.sampler.mode(open: true, details: page == .mac)
            }
        }
        dashboard.closePanel = { [weak self] in self?.dismiss() }
        dashboard.change = { [weak self] key, value in self?.preference(key, value) }
        dashboard.quotaSelection = { [weak self] pick, used in self?.changeQuota(pick, used: used) }
        // Publish the newest AI result to an open view. A closed menu consumes the
        // same result on the next hardware tick rather than scheduling a second redraw.
        activity.onUpdate = { [weak self] in
            guard let self else { return }
            let generating = self.activity.totalRate > 0
            if self.printingAI != generating {
                self.printingAI = generating
                self.sampler.setLiveAI(generating)
                if generating && ProcessInfo.processInfo.systemUptime - self.lastMenuUpdate > 0.55 {
                    self.apply(immediate: true)
                    return
                }
            }
            if self.panel.isVisible { self.dashboard.refresh() }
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
        dashboard.home()
        #if CHECKS
            // Documentation builds must never sample a developer's computer or accounts.
            startReview()
        #else
            if Pref.watch.value { activity.start() } else { activity.stop() }
            sampler.start()
            createItem()
            apply()
            syncMini()
            // Automatic reports require both local monitoring and a separate opt-in.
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
    private func createItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "MacStatusHubBar"
        if let b = item.button {
            b.imagePosition = .imageOnly
            b.setAccessibilityLabel("状态中心")
            b.toolTip = "状态中心 · 点击查看总览，右键打开菜单"
            b.target = self
            b.action = #selector(itemClicked(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        bar = item
    }
    func preference(_ key: Pref, _ enabled: Bool) {
        key.set(enabled)
        if key == .watch {
            if enabled && !suspended {
                activity.start()
                activity.updateGeminiIfDue(visible: true)
            } else {
                activity.stop()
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
        activity.updateGeminiIfDue(visible: panel.isVisible)
        if let button = bar?.button, immediate || tick - lastMenuUpdate > 1.70 {
            lastMenuUpdate = tick
            let next = mustCompact ? [] : MenuGraphic.columns(sys, activity)
            if columns != next {
                columns = next
                button.image = MenuGraphic.image(next)
                if let width = button.image?.size.width {
                    let target = ceil(width) + 10
                    if bar?.length != target { bar?.length = target }
                }
            }
            let cpu = sys.busy.map { "\($0)%" } ?? "—"
            let q = activity.menuQuotaText
            let tip =
                "状态中心　CPU \(cpu) · \(sys.temperature)\n内存已用 \(sys.ramPercent)，\(sys.ramAmount) · 压力\(sys.pressure)　↑ \(Format.rate(sys.up)) ↓ \(Format.rate(sys.down))\nAI \(activity.compact) · \(q)"
            if tip != lastTip {
                button.setAccessibilityValue(tip)
                lastTip = tip
            }
        }
        mini?.update(sys, activity)
        if panel.isVisible { dashboard.refresh() }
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
            for choice in BarQuota.allCases {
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
        } else if panel.isVisible {
            dismiss()
        } else {
            showPanel()
        }
    }
    func changeQuota(_ option: BarQuota, used: Bool) {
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
    @objc func showPrefs() {
        showPanel()
        dashboard.go(.prefs)
    }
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
        sampler.mode(open: true, details: false)
        if globalClick == nil {
            globalClick = NSEvent.addGlobalMonitorForEvents(matching: [
                .leftMouseDown, .rightMouseDown, .otherMouseDown,
            ]) { [weak self] _ in
                DispatchQueue.main.async { self?.dismiss() }
            }
        }
    }
    // Preserve legibility and access to the bottom controls on short screens.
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
        guard panel.isVisible || globalClick != nil else { return }
        panel.orderOut(nil)
        if let globalClick {
            NSEvent.removeMonitor(globalClick)
            self.globalClick = nil
        }
        sampler.mode(open: false, details: false)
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
        suspended = true
        printingAI = false
        sampler.stop()
        activity.stop()
        mini?.orderOut(nil)
    }
    @objc func wakeNow() {
        suspended = false
        sampler.start()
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
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !panel.isVisible { showPanel() }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        dismiss()
        mini?.orderOut(nil)
        activity.stop()
        sampler.stop()
        if let bar { NSStatusBar.system.removeStatusItem(bar) }
    }
}
