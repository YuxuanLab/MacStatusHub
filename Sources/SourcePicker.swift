import AgentSpeedCore
import AppKit

/// A draft selection, owned by the sheet. Changes reach the monitor together on Apply.
@MainActor final class SourcePicker: Surface {
    private var draft: Set<SourceKind>
    private let pinned: SourceKind?
    private let summary: NSTextField
    var selection: SourceSelection { SourceSelection(draft) }
    var changed: ((Bool) -> Void)?
    init(_ original: SourceSelection, quota: BarQuota) {
        draft = Set(original.groups)
        pinned = quota.source
        let height = CGFloat(SourceKind.hubList.count) * 50
        summary = NSTextField(labelWithString: "")
        super.init(NSRect(x: 0, y: 0, width: 338, height: height + 35), .clear)
        for (i, source) in SourceKind.hubList.enumerated() {
            let top = CGFloat(i) * 50
            if i > 0 { rule(top, 0) }
            let mark = SourceMark(source, x: 3, y: top + 10)
            let nativeBounds = mark.bounds
            mark.frame = NSRect(x: 3, y: top + 10, width: 30, height: 30)
            mark.bounds = nativeBounds
            addSubview(mark)
            text(44, top + 3, 238, 23, source.usageTitle, 14, .semibold, Palette.ink)
            let hint: String
            switch source {
            case .codex: hint = "客户端、CLI 和本机归档"
            case .antigravity: hint = "Gemini 编程会话与 agy 额度"
            case .claudeCode: hint = "Code 和桌面端的本机编程记录"
            case .grokBuild: hint = "本机会话与账期日志"
            case .deepseek: hint = "DSH 和本机 API 用量回执"
            case .gemini: hint = "单独统计 Gemini CLI 会话"
            default: hint = source.title
            }
            text(44, top + 25, 238, 21, hint, 12, .regular, Palette.muted)
            let sw = toggle(291, top + 14, source.usageTitle, draft.contains(source)) { [weak self] on in
                guard let self else { return }
                if on { self.draft.insert(source) } else { self.draft.remove(source) }
                self.updateSummary()
            }
            sw.identifier = NSUserInterfaceItemIdentifier("source." + source.rawValue)
        }
        summary.frame = NSRect(x: 0, y: height + 9, width: 338, height: 22)
        summary.font = .systemFont(ofSize: 12.5, weight: .medium)
        summary.alignment = .center
        addSubview(summary)
        updateSummary()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func updateSummary() {
        let empty = draft.isEmpty
        let hidden = pinned.map { !draft.contains($0) } ?? false
        summary.textColor = empty || hidden ? Palette.amber : Palette.muted
        if empty {
            summary.show("全部暂停请关闭「读取本机 AI 会话用量」")
        } else if hidden {
            summary.show("已选 \(draft.count) 项 · 当前固定的额度将暂时隐藏")
        } else {
            summary.show("已选 \(draft.count) / \(SourceKind.hubList.count) 项")
        }
        changed?(!empty)
    }
}

@MainActor extension Dashboard {
    func editSources() {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let sheet = NSAlert()
        sheet.messageText = "选择 AI 来源"
        sheet.informativeText = "只统计选中的来源。关闭后将停止读取该来源的用量和额度，原有文件会保留。"
        let content = SourcePicker(activity.selection, quota: activity.quotaChoice)
        sheet.accessoryView = content
        let apply = sheet.addButton(withTitle: "应用")
        apply.isEnabled = !content.selection.groups.isEmpty
        content.changed = { [weak apply] available in apply?.isEnabled = available }
        sheet.addButton(withTitle: "取消")
        sheet.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.changeSources?(content.selection)
        }
    }
}
