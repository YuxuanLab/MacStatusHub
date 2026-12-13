import AppKit

/// A menu extra can forward the same press to both the global monitor and
/// the status button. Match that press exactly, without debouncing fast clicks.
struct PanelGesture {
    private var openingPress: TimeInterval?
    private var dismissedBy: TimeInterval?

    mutating func shouldOpen(visible: Bool, press: TimeInterval?) -> Bool {
        defer { dismissedBy = nil }
        if let press, press > 0, dismissedBy == press { return false }
        return !visible
    }

    mutating func opened(at press: TimeInterval?) {
        openingPress = press
        dismissedBy = nil
    }

    mutating func shouldDismiss(
        at point: NSPoint, time: TimeInterval,
        button: NSRect?, panel: NSRect
    ) -> Bool {
        if let start = openingPress, time > 0, time <= start { return false }
        if panel.contains(point) || button?.contains(point) == true { return false }
        dismissedBy = time
        return true
    }
}

/// Listen only while the panel is open. Events inside the app are delivered by
/// a local monitor. Events posted to other apps arrive via the global monitor.
@MainActor final class PanelClicks {
    private var local: Any?
    private var global: Any?
    private var gesture = PanelGesture()
    var watching: Bool { local != nil || global != nil }

    func shouldOpen(visible: Bool, event: NSEvent?) -> Bool {
        gesture.shouldOpen(visible: visible, press: event?.type == .leftMouseDown ? event?.timestamp : nil)
    }

    func watch(_ panel: HubPanel, button: NSStatusBarButton?, dismiss: @escaping @MainActor () -> Void) {
        gesture.opened(at: NSApp.currentEvent?.timestamp)
        guard !watching else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let handle: @MainActor (NSEvent) -> Void = { [weak self, weak panel, weak button] event in
            guard let self, let panel, panel.isVisible else { return }
            if let window = event.window, window === panel || window === button?.window { return }
            let item = button.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) }
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            if self.gesture.shouldDismiss(at: point, time: event.timestamp, button: item, panel: panel.frame)
            {
                dismiss()
            }
        }
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated { handle(event) }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated { handle(event) }
            return event
        }
    }

    func stop() {
        if let local {
            NSEvent.removeMonitor(local)
            self.local = nil
        }
        if let global {
            NSEvent.removeMonitor(global)
            self.global = nil
        }
    }
}
