import AppKit
import PDFKit

/// The key that, while held, looks up the word under the pointer without clicking.
enum HoverModifier: String, CaseIterable, Sendable {
    case option, control, function, off

    var title: String {
        switch self {
        case .option: tr("按住 ⌥ Option")
        case .control: tr("按住 ⌃ Control")
        case .function: tr("按住 fn")
        case .off: tr("关闭", "开关")
        }
    }

    var flag: NSEvent.ModifierFlags? {
        switch self {
        case .option: .option
        case .control: .control
        case .function: .function
        case .off: nil
        }
    }

    /// True only while this key alone is held, so shortcuts such as ⌥⌘G or
    /// ⇧⌥ typing never turn into lookups.
    func isHeld(in flags: NSEvent.ModifierFlags) -> Bool {
        guard let flag else { return false }
        let others = flags.intersection([.shift, .control, .option, .command])
        // Some keyboards report fn with other keys, so only the fn choice looks at it.
        if self == .function { return flags.contains(flag) && others.isEmpty }
        return others == flag
    }
}

/// Reader-chosen lookup gestures. Stored only on this Mac.
@MainActor
final class LookupGestures {
    static let shared = LookupGestures(storageURL: LookupGestures.defaultStorageURL())

    private struct Payload: Codable {
        var version = 1
        var hoverModifier: String
        var lookUpAfterDrag: Bool
    }

    private let storageURL: URL
    private(set) var hoverModifier: HoverModifier = .option
    private(set) var lookUpAfterDrag = true
    private var observers: [@MainActor () -> Void] = []
    private(set) var lastSaveFailed = false

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_LOOKUP_GESTURES_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/lookup-gestures.json")
    }

    init(storageURL: URL) {
        self.storageURL = storageURL
        load()
    }

    func setHoverModifier(_ modifier: HoverModifier) {
        guard hoverModifier != modifier else { return }
        hoverModifier = modifier
        changed()
    }

    func setLookUpAfterDrag(_ on: Bool) {
        guard lookUpAfterDrag != on else { return }
        lookUpAfterDrag = on
        changed()
    }

    func addObserver(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    /// A plain drag is handed to PDFKit. Only a release that leaves readable
    /// text selected opens the preview; a stray drag over blank space does not.
    static func worthLookingUp(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    private func changed() {
        save()
        for observer in observers { observer() }
    }

    // A missing or unreadable file keeps the defaults: ⌥ hover and lookup after drag.
    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return }
        hoverModifier = HoverModifier(rawValue: payload.hoverModifier) ?? .option
        lookUpAfterDrag = payload.lookUpAfterDrag
    }

    private func save() {
        let payload = Payload(hoverModifier: hoverModifier.rawValue, lookUpAfterDrag: lookUpAfterDrag)
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: storageURL, options: .atomic)
            lastSaveFailed = false
        } catch {
            lastSaveFailed = true
        }
    }
}

@MainActor
extension PDFSelection {
    /// Same characters on the same first page. PDFKit hands out new selection
    /// objects, so identity alone cannot tell a repeated hover from a new word.
    func coversSameText(as other: PDFSelection) -> Bool {
        guard let page = pages.first, other.pages.first === page, pages.count == other.pages.count else {
            return false
        }
        let count = numberOfTextRanges(on: page)
        guard other.numberOfTextRanges(on: page) == count else { return false }
        return (0..<count).allSatisfy { range(at: $0, on: page) == other.range(at: $0, on: page) }
    }
}

/// The 查询 menu items for lookup gestures. Kept here so the app's menu code
/// only has to attach them.
@MainActor
final class LookupGestureMenu: NSObject {
    private let gestures: LookupGestures
    private var hoverItems: [NSMenuItem] = []
    private let dragItem: NSMenuItem

    init(gestures: LookupGestures = .shared) {
        self.gestures = gestures
        dragItem = NSMenuItem(title: tr("拖选松手即查询"), action: nil, keyEquivalent: "")
        super.init()
    }

    func install(in menu: NSMenu) {
        menu.addItem(.separator())
        let hoverItem = menu.addItem(withTitle: tr("悬停查词"), action: nil, keyEquivalent: "")
        let hoverMenu = NSMenu(title: tr("悬停查词"))
        hoverItem.submenu = hoverMenu
        hoverItems = HoverModifier.allCases.map { modifier in
            let item = hoverMenu.addItem(withTitle: modifier.title, action: #selector(chooseHover(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = modifier.rawValue
            return item
        }
        dragItem.target = self
        dragItem.action = #selector(toggleDrag)
        dragItem.toolTip = tr("普通拖选松开鼠标后直接显示查询，四个词以上（中日文十个字以上）自动翻译")
        menu.addItem(dragItem)
        refresh()
        gestures.addObserver { [weak self] in self?.refresh() }
    }

    @objc private func chooseHover(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let modifier = HoverModifier(rawValue: raw) else { return }
        gestures.setHoverModifier(modifier)
    }

    @objc private func toggleDrag() {
        gestures.setLookUpAfterDrag(!gestures.lookUpAfterDrag)
    }

    private func refresh() {
        for item in hoverItems {
            item.state = item.representedObject as? String == gestures.hoverModifier.rawValue ? .on : .off
        }
        dragItem.state = gestures.lookUpAfterDrag ? .on : .off
    }
}
