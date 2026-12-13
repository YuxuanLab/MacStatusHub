import AppKit

/// The menu-bar app has no Edit menu. Route only the shortcuts for this field
/// while its secure editor has focus. Leave copy/cut and all other keys to AppKit.
@MainActor final class DeepSeekKeyField: NSSecureTextField {
    var pasteSelection: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        guard event.type == .keyDown, modifiers == .command, isEditable, isEnabled,
            let editor = currentEditor(), window?.firstResponder === editor
        else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "v":
            pasteSelection?()
            return true
        case "a":
            editor.selectAll(nil)
            return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}

/// No pasteboard access when building the sheet, changing focus or validating
/// the key. Only an explicit paste action reads plain text. Never submit on paste.
@MainActor final class DeepSeekKeyInput: NSView, NSTextFieldDelegate {
    let field = DeepSeekKeyField(frame: NSRect(x: 0, y: 25, width: 260, height: 28))
    let pasteButton = NSButton(title: "粘贴", target: nil, action: nil)
    private let hint = NSTextField(labelWithString: "")
    private weak var confirm: NSButton?
    private let readText: () -> String?
    private var pasteFailed = false

    init(
        confirm: NSButton,
        readText: @escaping () -> String? = { NSPasteboard.general.string(forType: .string) }
    ) {
        self.confirm = confirm
        self.readText = readText
        super.init(frame: NSRect(x: 0, y: 0, width: 336, height: 56))
        field.placeholderString = "DeepSeek API Key"
        field.setAccessibilityLabel("DeepSeek API Key")
        field.identifier = NSUserInterfaceItemIdentifier("deepseek.key")
        field.delegate = self
        field.pasteSelection = { [weak self] in self?.paste(replaceAll: false) }
        addSubview(field)
        pasteButton.frame = NSRect(x: 266, y: 23, width: 70, height: 32)
        pasteButton.bezelStyle = .rounded
        pasteButton.target = self
        pasteButton.action = #selector(pasteKey)
        pasteButton.toolTip = "粘贴并替换整个密钥"
        pasteButton.identifier = NSUserInterfaceItemIdentifier("deepseek.paste")
        addSubview(pasteButton)
        hint.frame = NSRect(x: 0, y: 0, width: 336, height: 20)
        hint.font = .systemFont(ofSize: 12)
        addSubview(hint)
        validateInput()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var value: String {
        (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @objc private func pasteKey() { paste(replaceAll: true) }

    private func paste(replaceAll: Bool) {
        let text = readText()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard BalanceTransport.acceptsKey(text) else {
            pasteFailed = true
            confirm?.isEnabled = false
            hint.textColor = .systemRed
            hint.stringValue = text.isEmpty ? "剪贴板没有文字，请先复制密钥。" : "粘贴失败，请只复制一行 API Key。"
            return
        }
        if field.currentEditor() == nil { window?.makeFirstResponder(field) }
        if let editor = field.currentEditor() as? NSTextView {
            let range =
                replaceAll ? NSRange(location: 0, length: editor.string.utf16.count) : editor.selectedRange()
            editor.insertText(text, replacementRange: range)
        } else {
            field.stringValue = text
        }
        validateInput()
    }

    func controlTextDidChange(_ obj: Notification) { validateInput() }

    private func validateInput() {
        pasteFailed = false
        let key = value
        let valid = BalanceTransport.acceptsKey(key)
        confirm?.isEnabled = valid
        hint.textColor = key.isEmpty || valid ? .secondaryLabelColor : .systemRed
        hint.stringValue = key.isEmpty ? "⌘V 粘贴，⌘A 全选" : valid ? "密钥已填入，确认后才会发送。" : "请检查密钥格式，不能包含空格或换行。"
    }

    /// Drop the input on every exit, including cancellation. Never fall back to
    /// an older key when the user tried to replace it and the paste failed.
    func finish(confirmed: Bool) -> String? {
        defer {
            field.currentEditor()?.string = ""
            field.stringValue = ""
            validateInput()
        }
        guard confirmed, !pasteFailed else { return nil }
        let key = value
        return BalanceTransport.acceptsKey(key) ? key : nil
    }
}
