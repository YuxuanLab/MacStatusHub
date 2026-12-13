import AppKit

/// A single reusable, non-modal detail window. The popup keeps its own home view.
/// A second dashboard shares the live activity and receives the same hardware snapshot.
@MainActor final class DetailWindow: NSWindow, NSWindowDelegate {
    let page: Dashboard
    private let root: Surface
    private let sidebar: Surface
    private let scroll = NSScrollView()
    private var selected: Page?
    private var lastRoute: Page?
    var visibilityChanged: (() -> Void)?
    var onClose: (() -> Void)?
    var showing: Bool { isVisible && !isMiniaturized && occlusionState.contains(.visible) }

    init(page: Dashboard, screen: NSScreen?) {
        self.page = page
        let available = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        let width = Page.width + 184
        let height = min(830, max(400, available.height - 50))
        let frame = NSRect(
            x: available.midX - width / 2, y: available.midY - height / 2,
            width: width, height: height
        ).integral
        root = Surface(NSRect(origin: .zero, size: frame.size), Palette.bg)
        sidebar = Surface(NSRect(x: 0, y: 0, width: 170, height: frame.height))
        super.init(
            contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        title = "状态中心"
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        appearance = AppearanceSettings.shared.mode.appearance
        contentView = root
        root.addSubview(sidebar)
        scroll.frame = NSRect(x: 170, y: 34, width: Page.width, height: frame.height - 48)
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 16
        scroll.layer?.masksToBounds = true
        scroll.documentView = page.view
        root.addSubview(scroll)
        delegate = self
        page.resized = { [weak self] route in self?.layoutPage(route) }
    }

    func open(_ route: Page) {
        page.navigate(to: route)
        if isMiniaturized { deminiaturize(nil) }
        #if !CHECKS
            // The non-activating popup can leave another app in front. Bring
            // this window forward explicitly, even during the activation handoff.
            level = .floating
            NSApp.activate()
            makeKeyAndOrderFront(nil)
            orderFrontRegardless()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.showing, self.level == .floating else { return }
                // A failed activation must never leave an unowned floating window.
                if !self.isKeyWindow || !NSApp.isActive {
                    self.level = .normal
                    self.orderFrontRegardless()
                }
            }
        #endif
        visibilityChanged?()
    }
    func updateLook(_ layoutChanged: Bool) {
        appearance = AppearanceSettings.shared.mode.appearance
        guard layoutChanged else { return }
        root.fill = Palette.bg
        root.needsDisplay = true
        selected = nil
        page.render(page.route)
    }
    private func layoutPage(_ route: Page) {
        scroll.hasVerticalScroller = page.preferredContentSize.height > scroll.bounds.height
        if route != lastRoute { page.view.scroll(.zero) }
        lastRoute = route
        let section = page.sidebarSelection
        if selected != section {
            selected = section
            buildSidebar(section)
        }
        visibilityChanged?()
    }
    private func buildSidebar(_ current: Page) {
        for child in sidebar.subviews { child.removeFromSuperview() }
        let icon = NSImageView(frame: NSRect(x: 19, y: 46, width: 36, height: 36))
        icon.image = HubMark.image(Palette.theme, side: 36)
        sidebar.addSubview(icon)
        sidebar.text(64, 43, 100, 25, "状态中心", 16, .semibold, Palette.ink)
        sidebar.text(64, 65, 100, 19, Palette.theme.title, 12.5, .medium, Palette.muted)
        let items: [(Page, String, String)] = [
            (.mac, "系统状态", "laptopcomputer"), (.agents, "实时任务", "waveform.path.ecg"),
            (.accounts, "账号额度", "square.3.layers.3d"), (.usage, "用量统计", "chart.bar"),
            (.prefs, "显示偏好", "slider.horizontal.3"),
        ]
        for (index, item) in items.enumerated() {
            let (route, name, symbol) = item
            let top = 103 + CGFloat(index) * 44
            let active = route == current
            let ink: NSColor = active ? .white : Palette.ink
            let row = Surface(
                NSRect(x: 12, y: top, width: 146, height: 39),
                active ? Palette.navigation : .clear, 10)
            sidebar.addSubview(row)
            row.symbolView(symbol, at: NSPoint(x: 24, y: 19.5), size: 16, color: ink)
            row.text(46, 0, 96, 39, name, 15, active ? .semibold : .medium, ink)
            let button = row.button(0, 0, 146, 39, "", nil, ink, help: name) { [weak self] in
                guard let self, self.page.route != route else { return }
                self.page.navigate(to: route)
            }
            button.setAccessibilityValue(active ? "已选中" : "未选中")
            button.identifier = NSUserInterfaceItemIdentifier("sidebar." + route.rawValue)
        }
    }
    // Accessory apps do not have a standard File menu to route Command-W.
    // Leave text editing, popups and modal sheet keystrokes with their own responders.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if attachedSheet == nil && modifiers == .command
            && event.charactersIgnoringModifiers?.lowercased() == "w"
        {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if attachedSheet == nil && event.keyCode == 53
            && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        {
            cancelOperation(nil)
        } else {
            super.keyDown(with: event)
        }
    }
    override func cancelOperation(_ sender: Any?) {
        if attachedSheet == nil { performClose(sender) }
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        visibilityChanged?()
        if showing { page.refresh() }
    }
    func windowDidResignKey(_ notification: Notification) { level = .normal }
    func windowWillClose(_ notification: Notification) {
        level = .normal
        onClose?()
    }
    func windowDidMiniaturize(_ notification: Notification) {
        level = .normal
        visibilityChanged?()
    }
    func windowDidDeminiaturize(_ notification: Notification) { visibilityChanged?() }
}
