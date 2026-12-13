import AppKit

@MainActor extension Dashboard {
    func instruments() {
        let width = Page.width
        let header = InstrumentPanel(
            NSRect(x: 0, y: 0, width: width, height: Page.instrumentHeight), .clear, 21)
        view.addSubview(header)
        let ink = Palette.ink
        let subtle = Palette.muted
        if route == .mac {
            header.button(12, 8, 42, 40, "", "chevron.left", ink, help: "返回") { [weak self] in self?.back()
            }
        } else {
            header.symbolView("laptopcomputer", at: NSPoint(x: 34, y: 28), size: 18, color: ink)
        }
        let hardware = Computer.hardware.replacingOccurrences(of: "   ·   ", with: "  ·  ")
        let machine = header.text(54, 11, 195, 34, hardware, 15, .semibold, ink)
        if route == .home {
            let end = min(258, 62 + ceil(machine.intrinsicContentSize.width))
            header.symbolView("chevron.right", at: NSPoint(x: end, y: 28), size: 11, color: subtle)
        }
        machine.toolTip = Computer.hardware
        let dot = Surface(NSRect(x: 277, y: 24, width: 8, height: 8), Palette.cpu, 4)
        header.addSubview(dot)
        let pressure = header.text(292, 11, 104, 34, "", 13.5, .medium, subtle)
        let cpu: NSTextField
        let ram: NSTextField
        let update: @MainActor (Computer) -> Void
        switch Palette.theme {
        case .harbor:
            let cpuRing = UtilizationDial(x: 22, y: 61, size: 66, symbol: "cpu", tint: Palette.cpu)
            let ramRing = UtilizationDial(x: 211, y: 61, size: 66, symbol: "memorychip", tint: Palette.ram)
            header.addSubview(cpuRing)
            header.addSubview(ramRing)
            header.text(100, 60, 108, 24, "CPU 占用", 14, .medium, subtle)
            header.text(290, 60, 144, 24, "已用内存", 14, .medium, subtle)
            cpu = header.text(99, 84, 111, 40, "—", 30, .semibold, ink, .left, mono: true)
            ram = header.text(289, 84, 150, 40, "—", 30, .semibold, ink, .left, mono: true)
            update = { data in
                cpuRing.show(data.busy)
                ramRing.show(data.memory?.percent)
            }
        case .signal:
            let trends = SystemTrends(in: header)
            header.text(22, 52, 44, 40, "CPU", 16, .semibold, subtle)
            header.text(232, 52, 42, 40, "内存", 16, .semibold, subtle)
            cpu = header.text(68, 51, 134, 40, "—", 30, .semibold, ink, .left, mono: true)
            ram = header.text(276, 51, 163, 40, "—", 30, .semibold, ink, .left, mono: true)
            update = { data in trends.show(data) }
        }
        ram.setAccessibilityLabel("已用内存")
        let divider = Surface(NSRect(x: 22, y: 144, width: width - 44, height: 0.5), Palette.line)
        header.addSubview(divider)
        let spec: [(String, String, CGFloat, CGFloat, NSColor)] = [
            ("thermometer.medium", "温度", 22, 94, subtle),
            ("fan", "风扇", 126, 96, subtle),
            ("arrow.up", "上传", 231, 100, Palette.cpu),
            ("arrow.down", "下载", 336, 100, Palette.ram),
        ]
        var labels = [NSTextField]()
        var values = [NSTextField]()
        for (symbol, title, x, w, color) in spec {
            header.symbolView(symbol, at: NSPoint(x: x + 8, y: 164), size: 13, color: color)
            labels.append(header.text(x + 21, 153, w - 21, 22, title, 13, .medium, subtle))
            values.append(header.text(x, 175, w, 27, "—", 16, .semibold, ink, .left, mono: true))
        }
        // The two attributed runs share a baseline. Only the numeric part is emphasized.
        func value(_ field: NSTextField, _ number: String, _ unit: String, _ size: CGFloat) {
            guard field.stringValue != number + unit else { return }
            let s = NSMutableAttributedString(
                string: number,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
                    .foregroundColor: ink,
                ])
            if !unit.isEmpty {
                s.append(
                    NSAttributedString(
                        string: unit,
                        attributes: [
                            .font: NSFont.monospacedDigitSystemFont(
                                ofSize: size > 20 ? 14 : 13, weight: .medium), .foregroundColor: subtle,
                        ]))
            }
            field.attributedStringValue = s
        }
        bind { d in
            let m = d.sys
            let color: NSColor
            switch m.levels.pressure {
            case 1: color = Palette.cpu
            case 2: color = Palette.amber
            case 4: color = Palette.critical
            default: color = subtle
            }
            if dot.fill != color {
                dot.fill = color
                dot.needsDisplay = true
            }
            pressure.show("内存压力" + m.pressure)
            update(m)
            cpu.show(m.busy.map { "\($0)%" } ?? "—")
            let ramSize: CGFloat = (m.memory?.percent == 100 && m.ramAmount.count > 7) ? 26 : 30
            value(ram, m.ramPercent, m.memory == nil ? "" : "  " + m.ramAmount, ramSize)
            let thermal = m.cooling.cpuC.isFinite
            labels[0].show(thermal ? "温度" : "热状态")
            value(
                values[0], thermal ? String(format: "%.1f", m.cooling.cpuC) : m.thermalText,
                thermal ? " °C" : "", 16)
            for (field, reading) in zip(values.dropFirst(), [m.fan, Format.rate(m.up), Format.rate(m.down)]) {
                let parts = reading.split(separator: " ", maxSplits: 1)
                value(field, String(parts[0]), parts.count > 1 ? " " + parts[1] : "", 16)
            }
        }
        if route == .home {
            header.button(0, 0, width, Page.instrumentHeight, "", nil, ink, help: "打开系统占用和应用排行") {
                [weak self] in self?.go(.mac)
            }
        } else {
            values[0].toolTip = "可用 CPU 温度测点的平均值，读取失败时显示系统热状态"
            values[1].toolTip = "仅读取转速，风扇由 macOS 自动调节"
        }
        header.rule(Page.instrumentHeight - 0.5, 0)
        let settings = header.button(398, 9, 40, 38, "", "slider.horizontal.3", ink, help: "显示偏好") {
            [weak self] in
            self?.go(.prefs)
        }
        let updateMark = Surface(NSRect(x: 430, y: 11, width: 8, height: 8), Palette.cpu, 4)
        updateMark.isHidden = true
        header.addSubview(updateMark)
        bind { d in
            if updateMark.isHidden == d.hasNewRelease {
                updateMark.isHidden = !d.hasNewRelease
                settings.toolTip = d.hasNewRelease ? "公开版有更新，点开显示偏好查看" : "显示偏好"
            }
        }
    }
}
