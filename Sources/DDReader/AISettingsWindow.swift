import AppKit

/// Service address, model and API key for AI explanations. The key goes straight
/// into the Keychain and is never shown again; the field is cleared after saving.
@MainActor
final class AISettingsWindowController: NSWindowController {
    private let settings: AISettingsStore
    private let keys: any AIKeyStore
    private let online: OnlineAccess

    let enableBox = NSButton(checkboxWithTitle: "允许 AI 解释联网", target: nil, action: nil)
    let presets = NSPopUpButton()
    let baseField = NSTextField()
    let modelField = NSTextField()
    let keyField = NSSecureTextField()
    let saveButton = NSButton(title: "保存", target: nil, action: nil)
    let deleteKeyButton = NSButton(title: "删除已保存的 key", target: nil, action: nil)
    let keyStatus = NSTextField(wrappingLabelWithString: "")
    let statusLabel = NSTextField(wrappingLabelWithString: "")

    init(settings: AISettingsStore = .shared, keys: any AIKeyStore = KeychainAIKeyStore(),
         online: OnlineAccess = .shared) {
        self.settings = settings
        self.keys = keys
        self.online = online
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 520),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        win.title = "AI 解释设置"
        win.backgroundColor = Theme.chrome
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 440, height: 440)
        super.init(window: win)
        buildUI()
        online.addObserver { [weak self] in self?.refreshSwitch() }
        loadFields()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        loadFields()
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let heading = NSTextField(labelWithString: "AI 解释")
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let caption = NSTextField(wrappingLabelWithString:
            "选中文字后，在查询面板点「AI 解释」，用你自己的 API key 请求兼容 OpenAI 接口的服务（DeepSeek、OpenAI、本机 Ollama 等）。"
            + "只有点按钮时才发送：选中的文字和同一页前后各约 \(ExplainRequest.contextLimit) 字原文。"
            + "不发送文件名、路径、笔记或其他页面。费用由你的服务账户承担。")
        caption.font = .systemFont(ofSize: 11.5)
        caption.textColor = .secondaryLabelColor

        enableBox.target = self
        enableBox.action = #selector(toggleEnabled)

        presets.addItem(withTitle: "选择常用服务…")
        for preset in AIServiceSettings.presets { presets.addItem(withTitle: preset.title) }
        presets.target = self
        presets.action = #selector(choosePreset)
        presets.controlSize = .small

        baseField.placeholderString = "https://api.deepseek.com"
        baseField.setAccessibilityLabel("服务地址")
        modelField.placeholderString = "deepseek-chat"
        modelField.setAccessibilityLabel("模型名称")
        keyField.placeholderString = "粘贴 API key（保存后清空输入框，本机 Ollama 可留空）"
        keyField.setAccessibilityLabel("API key")

        for (button, selector) in [(saveButton, #selector(save)), (deleteKeyButton, #selector(deleteKey))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = selector
        }
        saveButton.keyEquivalent = "\r"
        keyStatus.font = .systemFont(ofSize: 11.5)
        keyStatus.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: 12)

        func fieldLabel(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: 12, weight: .medium)
            return field
        }
        let keyNote = NSTextField(wrappingLabelWithString:
            "key 只存在本机钥匙串（不同步），按服务地址分开保存，所以不会被发到别的地址。")
        keyNote.font = .systemFont(ofSize: 11.5)
        keyNote.textColor = .secondaryLabelColor
        let buttons = NSStackView(views: [saveButton, deleteKeyButton, NSView()])
        buttons.spacing = 8
        let serviceCard = CardView(fullWidthStack([
            presets, fieldLabel("服务地址"), baseField, fieldLabel("模型"), modelField,
            fieldLabel("API key"), keyField, keyStatus, keyNote, buttons
        ], spacing: 6))
        let root = fullWidthStack([heading, caption, enableBox, serviceCard, statusLabel], spacing: 10)
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            root.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -14),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16)
        ])
    }

    private func loadFields() {
        let current = settings.settings
        baseField.stringValue = current?.baseURL ?? ""
        modelField.stringValue = current?.model ?? ""
        keyField.stringValue = ""
        statusLabel.stringValue = ""
        refreshSwitch()
        refreshKeyStatus()
    }

    private func refreshSwitch() {
        enableBox.state = online.isEnabled(.aiExplanation) ? .on : .off
    }

    private func refreshKeyStatus() {
        guard let endpoint = try? AIEndpoint.chatURL(from: baseField.stringValue) else {
            keyStatus.stringValue = ""
            deleteKeyButton.isEnabled = false
            return
        }
        let account = AIEndpoint.keyAccount(for: endpoint)
        let saved = keys.hasKey(account: account)
        keyStatus.stringValue = saved ? "已为 \(account) 保存 key。输入新的 key 会替换它。" : "还没有为 \(account) 保存 key。"
        deleteKeyButton.isEnabled = saved
    }

    @objc private func toggleEnabled() {
        if enableBox.state == .off {
            online.setEnabled(.aiExplanation, false)
            return
        }
        let alert = NSAlert()
        alert.messageText = "打开「\(OnlineFeature.aiExplanation.title)」？"
        alert.informativeText = OnlineFeature.aiExplanation.consent
        alert.addButton(withTitle: "打开")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            online.setEnabled(.aiExplanation, true)
        }
        refreshSwitch()
    }

    @objc private func choosePreset() {
        let index = presets.indexOfSelectedItem - 1
        guard AIServiceSettings.presets.indices.contains(index) else { return }
        let preset = AIServiceSettings.presets[index].settings
        baseField.stringValue = preset.baseURL
        modelField.stringValue = preset.model
        presets.selectItem(at: 0)
        statusLabel.stringValue = "已填入示例，模型名称可以按需修改，然后点「保存」。"
        refreshKeyStatus()
    }

    @objc private func save() {
        let value = AIServiceSettings(baseURL: baseField.stringValue, model: modelField.stringValue).trimmed
        let endpoint: URL
        do {
            endpoint = try AIEndpoint.chatURL(from: value.baseURL)
        } catch {
            show((error as? AIError ?? .invalidBaseURL).message, ok: false)
            return
        }
        guard !value.model.isEmpty else {
            show(AIError.missingModel.message, ok: false)
            return
        }
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        keyField.stringValue = ""
        if !key.isEmpty {
            do {
                try keys.saveKey(key, account: AIEndpoint.keyAccount(for: endpoint))
            } catch {
                show("API key 没能存入钥匙串，请再试一次。", ok: false)
                return
            }
        }
        settings.save(value)
        refreshKeyStatus()
        if settings.lastSaveFailed {
            show("服务地址和模型这次有效，但没能写入文件，重启后需要重新填写。", ok: false)
        } else if !online.isEnabled(.aiExplanation) {
            show("已保存。勾选上方「允许 AI 解释联网」后就能使用。", ok: true)
        } else {
            show("已保存。", ok: true)
        }
    }

    @objc private func deleteKey() {
        guard let endpoint = try? AIEndpoint.chatURL(from: baseField.stringValue) else { return }
        do {
            try keys.deleteKey(account: AIEndpoint.keyAccount(for: endpoint))
            show("已从钥匙串删除这个服务的 key。", ok: true)
        } catch {
            show("没能删除钥匙串里的 key，请再试一次。", ok: false)
        }
        refreshKeyStatus()
    }

    private func show(_ message: String, ok: Bool) {
        statusLabel.stringValue = message
        statusLabel.textColor = ok ? Theme.statusGreen : Theme.statusRed
    }
}
