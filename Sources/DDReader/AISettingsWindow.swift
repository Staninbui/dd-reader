import AppKit

/// Where the answers of the AI come from, for 问 AI, DD助手 and the companion alike: a model
/// on this Mac (free, nothing leaves it) or a cloud service with the reader's own key. The model
/// is picked from the list the service reports, and can still be typed by hand.
@MainActor
final class AISettingsWindowController: NSWindowController, NSComboBoxDelegate {
    enum Mode: Int { case local = 0, cloud = 1 }

    private let settings: AISettingsStore
    /// A model an earlier version kept for DD助手 alone. What is saved here replaces it.
    private let own: AISettingsStore
    private let keys: any AIKeyStore
    private let online: OnlineAccess
    private let catalog: AIModelCatalog
    private let probe: AIModelCatalog
    private var detected: [LocalServer] = []
    private var listing: Task<Void, Never>?

    let modeSwitch = NSSegmentedControl(labels: [tr("本机模型"), tr("云端服务")], trackingMode: .selectOne, target: nil, action: nil)
    let caption = NSTextField(wrappingLabelWithString: "")
    let localCaption = NSTextField(wrappingLabelWithString: "")
    let findButton = NSButton(title: tr("查找本机服务"), target: nil, action: nil)
    let localServers = NSPopUpButton()
    let enableBox = NSButton(checkboxWithTitle: tr("允许 AI 联网（云端服务需要）"), target: nil, action: nil)
    let presets = NSPopUpButton()
    let baseField = NSTextField()
    let modelBox = NSComboBox()
    let refreshButton = NSButton(title: tr("刷新模型列表"), target: nil, action: nil)
    let keyField = NSSecureTextField()
    let saveButton = NSButton(title: tr("保存"), target: nil, action: nil)
    let deleteKeyButton = NSButton(title: tr("删除已保存的 key"), target: nil, action: nil)
    let clearButton = NSButton(title: tr("停用 AI"), target: nil, action: nil)
    let keyStatus = NSTextField(wrappingLabelWithString: "")
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    private var cloudViews: [NSView] = []
    private var localViews: [NSView] = []

    init(settings: AISettingsStore = .shared, own: AISettingsStore = AssistantModels.ownChoice, keys: any AIKeyStore = KeychainAIKeyStore(),
         online: OnlineAccess = .shared, catalog: AIModelCatalog = AIModelCatalog(),
         probe: AIModelCatalog = AIModelCatalog(transport: URLSessionAITransport(timeout: 2))) {
        self.settings = settings
        self.own = own
        self.keys = keys
        self.online = online
        self.catalog = catalog
        self.probe = probe
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        win.title = tr("AI 设置")
        win.backgroundColor = Theme.chrome
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 460, height: 480)
        super.init(window: win)
        buildUI()
        online.addObserver { [weak self] in self?.refreshSwitch() }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        loadFields()
    }

    private var mode: Mode { Mode(rawValue: modeSwitch.selectedSegment) ?? .local }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let heading = NSTextField(labelWithString: tr("AI 设置"))
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        caption.font = .systemFont(ofSize: 11.5)
        caption.textColor = Theme.textSecondary

        modeSwitch.selectedSegment = Mode.local.rawValue
        modeSwitch.target = self
        modeSwitch.action = #selector(modeChanged)
        modeSwitch.setAccessibilityLabel(tr("模型来源"))

        localCaption.stringValue = tr("模型跑在这台 Mac 上：选中的文字不出本机，也没有查询费用，不需要联网开关。"
            + "会自动找 Ollama；其他兼容 OpenAI 接口的本机服务，把地址填在下面也能用。")
        localCaption.font = .systemFont(ofSize: 11.5)
        localCaption.textColor = Theme.textSecondary
        findButton.bezelStyle = .rounded
        findButton.target = self
        findButton.action = #selector(findLocal)
        localServers.controlSize = .small
        localServers.target = self
        localServers.action = #selector(chooseLocalServer)
        localServers.setAccessibilityLabel(tr("找到的本机服务"))
        localServers.isHidden = true
        let findRow = NSStackView(views: [findButton, localServers, NSView()])
        findRow.spacing = 8

        enableBox.target = self
        enableBox.action = #selector(toggleEnabled)
        enableBox.allowsMixedState = true
        presets.addItem(withTitle: tr("选择常用服务…"))
        for preset in AIServiceSettings.cloudPresets { presets.addItem(withTitle: preset.title) }
        presets.target = self
        presets.action = #selector(choosePreset)
        presets.controlSize = .small

        baseField.setAccessibilityLabel(tr("服务地址"))
        baseField.delegate = self
        modelBox.placeholderString = tr("点「刷新模型列表」后从下拉框选，或直接输入")
        modelBox.setAccessibilityLabel(tr("模型"))
        modelBox.completes = true
        modelBox.numberOfVisibleItems = 12
        modelBox.delegate = self
        modelBox.setContentHuggingPriority(.defaultLow, for: .horizontal)
        refreshButton.controlSize = .small
        refreshButton.bezelStyle = .rounded
        refreshButton.target = self
        refreshButton.action = #selector(refreshModels)
        let modelRow = NSStackView(views: [modelBox, refreshButton])
        modelRow.spacing = 6

        keyField.placeholderString = tr("粘贴 API key（保存后清空输入框）")
        keyField.setAccessibilityLabel("API key")
        for (button, selector) in [(saveButton, #selector(save)), (deleteKeyButton, #selector(deleteKey)),
                                   (clearButton, #selector(clearSettings))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = selector
        }
        saveButton.keyEquivalent = "\r"
        keyStatus.font = .systemFont(ofSize: 11.5)
        keyStatus.textColor = Theme.textSecondary
        statusLabel.font = .systemFont(ofSize: 12)

        func fieldLabel(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: 12, weight: .medium)
            return field
        }
        let keyLabel = fieldLabel("API key")
        let keyNote = NSTextField(wrappingLabelWithString:
            tr("key 只存在本机钥匙串（不同步），按服务地址分开保存，所以不会被发到别的地址。费用由你的服务账户承担。"))
        keyNote.font = .systemFont(ofSize: 11.5)
        keyNote.textColor = Theme.textSecondary
        let buttons = NSStackView(views: [saveButton, deleteKeyButton, NSView(), clearButton])
        buttons.spacing = 8
        localViews = [localCaption, findRow]
        cloudViews = [enableBox, presets, keyLabel, keyField, keyStatus, keyNote, deleteKeyButton]
        let serviceCard = CardView(fullWidthStack([
            localCaption, findRow, enableBox, presets, fieldLabel(tr("服务地址")), baseField,
            fieldLabel(tr("模型")), modelRow, keyLabel, keyField, keyStatus, keyNote, buttons
        ], spacing: 6))
        let root = fullWidthStack([heading, caption, modeSwitch, serviceCard, statusLabel], spacing: 10)
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            root.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -14),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16)
        ])
        applyMode()
    }

    private func loadFields() {
        let current = settings.settings ?? own.settings
        baseField.stringValue = current?.baseURL ?? ""
        setModels([], selected: current?.model ?? "")
        keyField.stringValue = ""
        statusLabel.stringValue = ""
        modeSwitch.selectedSegment = (current?.isLocal ?? true) ? Mode.local.rawValue : Mode.cloud.rawValue
        refreshSwitch()
        refreshCaption()
        applyMode()
        if current == nil {
            // First visit: look for a model server on this Mac and offer it.
            findLocal()
        } else if current?.isLocal == true || mayListModels {
            refreshModels()
        }
    }

    private func applyMode() {
        for view in localViews { view.isHidden = mode != .local }
        for view in cloudViews { view.isHidden = mode != .cloud }
        localServers.isHidden = mode != .local || detected.isEmpty
        baseField.placeholderString = mode == .local ? "http://127.0.0.1:11434/v1" : "https://api.openai.com/v1"
        refreshKeyStatus()
    }

    private func refreshSwitch() {
        enableBox.state = OnlineConsent.mark(.ai, online)
    }

    private func refreshCaption() {
        caption.stringValue = tr("「问 AI」、DD助手和读书精灵都用这里的模型，选一次就行。在DD助手输入框的左下角也能换，换了就一起换。")
        if let mine = own.settings, mine != settings.settings {
            caption.stringValue += "\n" + tr("DD助手现在单独用 \(mine.model)。在这里点「保存」后，三个都用同一个模型。")
        }
    }

    private var mayListModels: Bool { online.allows(.explanation) || online.allows(.assistant) }

    private func refreshKeyStatus() {
        guard mode == .cloud, let endpoint = try? AIEndpoint.chatURL(from: baseField.stringValue) else {
            keyStatus.stringValue = ""
            deleteKeyButton.isEnabled = false
            return
        }
        let account = AIEndpoint.keyAccount(for: endpoint)
        let saved = keys.hasKey(account: account)
        keyStatus.stringValue = saved ? tr("已为 \(account) 保存 key。输入新的 key 会替换它。") : tr("还没有为 \(account) 保存 key。")
        deleteKeyButton.isEnabled = saved
    }

    private func setModels(_ names: [String], selected: String) {
        modelBox.removeAllItems()
        modelBox.addItems(withObjectValues: names)
        modelBox.stringValue = selected
    }

    private func isLocalAddress(_ text: String) -> Bool {
        AIServiceSettings(baseURL: text, model: "").isLocal
    }

    // MARK: Actions

    @objc private func modeChanged() {
        listing?.cancel()
        statusLabel.stringValue = ""
        // Never carry a cloud address into local mode or the other way round.
        if isLocalAddress(baseField.stringValue) != (mode == .local) {
            baseField.stringValue = ""
            setModels([], selected: "")
        }
        applyMode()
        if mode == .local { findLocal() }
    }

    @objc private func findLocal() {
        listing?.cancel()
        findButton.isEnabled = false
        show(tr("正在查找这台 Mac 上的模型服务…"), ok: true)
        listing = Task { [weak self, probe] in
            let found = await probe.detectLocalServers()
            guard !Task.isCancelled, let self else { return }
            self.findButton.isEnabled = true
            self.detected = found
            self.localServers.removeAllItems()
            for server in found {
                self.localServers.addItem(withTitle: tr("\(server.name)（\(server.models.count) 个模型）"))
            }
            self.applyMode()
            guard let first = found.first else {
                if self.settings.settings == nil {
                    // Nothing on this Mac: start on the cloud side instead.
                    self.modeSwitch.selectedSegment = Mode.cloud.rawValue
                    self.applyMode()
                    self.show(tr("这台 Mac 上没有找到正在运行的 Ollama。启动后切回「本机模型」再找一次，或者先用云端服务。"), ok: false)
                } else {
                    self.show(tr("没有找到正在运行的 Ollama。请先打开它，或者在下面填别的本机服务的地址。"), ok: false)
                }
                return
            }
            let current = found.first(where: { $0.baseURL == self.baseField.stringValue }) ?? first
            if let index = found.firstIndex(of: current) { self.localServers.selectItem(at: index) }
            self.use(current)
        }
    }

    @objc private func chooseLocalServer() {
        guard detected.indices.contains(localServers.indexOfSelectedItem) else { return }
        use(detected[localServers.indexOfSelectedItem])
    }

    private func use(_ server: LocalServer) {
        modeSwitch.selectedSegment = Mode.local.rawValue
        baseField.stringValue = server.baseURL
        applyMode()
        let keep = server.models.contains(modelBox.stringValue) ? modelBox.stringValue : (server.models.first ?? "")
        setModels(server.models, selected: keep)
        if server.models.isEmpty {
            show(tr("找到 \(server.name)，但还没有下载模型。先在 \(server.name) 里下载一个，再点「刷新模型列表」。"), ok: false)
        } else {
            show(tr("找到 \(server.name)，有 \(server.models.count) 个模型。选一个后点「保存」。"), ok: true)
        }
    }

    @objc private func refreshModels() {
        let base = baseField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return }
        let endpoint: URL
        do {
            endpoint = try AIEndpoint.chatURL(from: base)
        } catch {
            show((error as? AIError ?? .invalidBaseURL).message, ok: false)
            return
        }
        let local = AIEndpoint.isLocal(endpoint)
        var key: String?
        if !local {
            guard mayListModels else {
                show(tr("列出云端模型要先勾选「允许 AI 联网」。也可以直接输入模型名称。"), ok: false)
                return
            }
            let typed = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            key = typed.isEmpty ? (try? keys.loadKey(account: AIEndpoint.keyAccount(for: endpoint))) : typed
            guard let key, !key.isEmpty else {
                show(tr("先填写 API key，才能列出这个服务的模型。"), ok: false)
                return
            }
        }
        listing?.cancel()
        refreshButton.isEnabled = false
        show(tr("正在读取模型列表…"), ok: true)
        listing = Task { [weak self, catalog, key] in
            let outcome: Result<[String], any Error>
            do {
                outcome = .success(try await catalog.models(base: base, key: key))
            } catch {
                outcome = .failure(error)
            }
            guard let self else { return }
            self.refreshButton.isEnabled = true
            guard !Task.isCancelled else { return }
            switch outcome {
            case let .success(names):
                let current = self.modelBox.stringValue
                self.setModels(names, selected: current.isEmpty ? (names.first ?? "") : current)
                self.show(names.isEmpty ? tr("这个服务没有列出可用的模型，可以直接输入模型名称。")
                          : tr("共 \(names.count) 个模型，从下拉框里选一个。"), ok: !names.isEmpty)
            case let .failure(error):
                self.show(tr("\(((error as? AIError) ?? .malformed).message) 也可以直接输入模型名称。"), ok: false)
            }
        }
    }

    @objc private func toggleEnabled() {
        // The press has already moved the check mark on; what counts is what was allowed before.
        if online.isEnabled(.ai) {
            online.setEnabled(.ai, false)
        } else {
            _ = OnlineConsent.ask(.ai, online, offersOff: true)
        }
        refreshSwitch()
    }

    @objc private func choosePreset() {
        let index = presets.indexOfSelectedItem - 1
        guard AIServiceSettings.cloudPresets.indices.contains(index) else { return }
        let preset = AIServiceSettings.cloudPresets[index].settings
        baseField.stringValue = preset.baseURL
        setModels([], selected: preset.model)
        presets.selectItem(at: 0)
        show(tr("已填入服务地址。填好 API key 后可以点「刷新模型列表」选模型，然后点「保存」。"), ok: true)
        refreshKeyStatus()
    }

    @objc private func save() {
        let value = AIServiceSettings(baseURL: baseField.stringValue, model: modelBox.stringValue).trimmed
        let endpoint: URL
        do {
            endpoint = try AIEndpoint.chatURL(from: value.baseURL)
        } catch {
            show((error as? AIError ?? .invalidBaseURL).message, ok: false)
            return
        }
        let local = AIEndpoint.isLocal(endpoint)
        if mode == .local && !local {
            show(tr("本机模型的地址要是 127.0.0.1 或 localhost。云端服务请切到「云端服务」。"), ok: false)
            return
        }
        guard !value.model.isEmpty else {
            show(AIError.missingModel.message, ok: false)
            return
        }
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        keyField.stringValue = ""
        if !key.isEmpty && !local {
            do {
                try keys.saveKey(key, account: AIEndpoint.keyAccount(for: endpoint))
            } catch {
                show(tr("API key 没能存入钥匙串，请再试一次。"), ok: false)
                return
            }
        }
        if let mine = own.settings {
            settings.remember(mine)
            own.clear()
        }
        settings.save(value)
        refreshCaption()
        refreshKeyStatus()
        if settings.lastSaveFailed {
            show(tr("这次设置有效，但没能写入文件，重启后需要重新填写。"), ok: false)
        } else if local {
            show(tr("已保存。选中文字后就能用本机模型解释，不出本机，也不收费。"), ok: true)
        } else if !online.isEnabled(.ai) {
            show(tr("已保存。勾选上方「允许 AI 联网」后就能使用。"), ok: true)
        } else {
            show(tr("已保存。"), ok: true)
        }
    }

    @objc private func deleteKey() {
        guard let endpoint = try? AIEndpoint.chatURL(from: baseField.stringValue) else { return }
        do {
            try keys.deleteKey(account: AIEndpoint.keyAccount(for: endpoint))
            show(tr("已从钥匙串删除这个服务的 key。"), ok: true)
        } catch {
            show(tr("没能删除钥匙串里的 key，请再试一次。"), ok: false)
        }
        refreshKeyStatus()
    }

    @objc private func clearSettings() {
        listing?.cancel()
        for before in [own.settings, settings.settings].compactMap({ $0 }) { settings.remember(before) }
        settings.clear()
        own.clear()
        refreshCaption()
        baseField.stringValue = ""
        setModels([], selected: "")
        show(tr("已停用。再点「问 AI」时会请你重新选模型。钥匙串里的 key 保留，需要时可以删除。"), ok: true)
        refreshKeyStatus()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === baseField { refreshKeyStatus() }
    }

    private func show(_ message: String, ok: Bool) {
        statusLabel.stringValue = message
        statusLabel.textColor = ok ? Theme.statusGreen : Theme.statusRed
    }
}
