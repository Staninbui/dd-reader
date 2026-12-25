import AppKit
import os

/// The four languages DD Reader speaks. The Chinese written in the code is Simplified; the other
/// three come from the tables beside this file.
enum AppLanguage: String, CaseIterable, Sendable {
    case simplified = "zh-Hans"
    case traditional = "zh-Hant"
    case english = "en"
    case japanese = "ja"

    /// Its name in itself, so a reader who cannot read the menu still finds their language.
    var ownName: String {
        switch self {
        case .simplified: "简体中文" // kept: each language is named in itself
        case .traditional: "繁體中文" // kept
        case .english: "English"
        case .japanese: "日本語" // kept
        }
    }

    /// For dates and counts of days.
    var locale: Locale {
        switch self {
        case .simplified: Locale(identifier: "zh_Hans")
        case .traditional: Locale(identifier: "zh_Hant_TW")
        case .english: Locale(identifier: "en_US")
        case .japanese: Locale(identifier: "ja_JP")
        }
    }

    /// How it is named to a model that has to answer in it.
    var nameForModel: String {
        switch self {
        case .simplified: "简体中文" // kept: for the model
        case .traditional: "繁体中文（台湾用语）" // kept: for the model
        case .english: "英语" // kept: for the model
        case .japanese: "日语" // kept: for the model
        }
    }

    private static let launched = OSAllocatedUnfairLock(initialState: AppLanguage.simplified)

    /// Another language for a piece of work: tests, and the question asked in the language just chosen.
    @TaskLocal static var forNow: AppLanguage?

    /// Set once when the app starts. Windows build their words once, so a new choice shows after
    /// the app is opened again.
    static var current: AppLanguage { forNow ?? launched.withLock { $0 } }

    static func start(as language: AppLanguage) { launched.withLock { $0 = language } }

    /// The first of the reader's languages that DD Reader speaks, else English.
    static func best(among preferred: [String]) -> AppLanguage {
        for code in preferred {
            let parts = code.lowercased().replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
            switch parts.first {
            case "zh":
                if parts.contains("hans") { return .simplified }
                return parts.contains(where: ["hant", "tw", "hk", "mo"].contains) ? .traditional : .simplified
            case "yue": return .traditional
            case "ja": return .japanese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }
}

/// Which language the reader chose. It is kept where macOS keeps an app's own language, so
/// 系统设置 › 语言与地区 › 应用程序 and the menu here always say the same, and the system's own
/// panels (打开, 存储) follow it too.
struct LanguageChoice {
    static let key = "AppleLanguages"
    /// Set the first time a version with several languages runs.
    static let settledKey = "DDReader.languageSettled"

    let defaults: UserDefaults
    /// The app's own domain in the defaults.
    let domain: String

    init(defaults: UserDefaults = .standard,
         domain: String = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName) {
        self.defaults = defaults
        self.domain = domain
    }

    /// What was chosen for this app, or nil when it goes by the system.
    var chosen: AppLanguage? {
        guard let codes = defaults.persistentDomain(forName: domain)?[Self.key] as? [String], !codes.isEmpty else { return nil }
        return .best(among: codes)
    }

    /// The language the app opens in.
    var language: AppLanguage { .best(among: defaults.stringArray(forKey: Self.key) ?? []) }

    /// The language after the app is opened again.
    var next: AppLanguage { chosen ?? .best(among: Self.systemLanguages()) }

    func choose(_ language: AppLanguage?) {
        if let language { defaults.set([language.rawValue], forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
        defaults.set(true, forKey: Self.settledKey)
    }

    static func systemLanguages() -> [String] {
        CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
                               kCFPreferencesAnyHost) as? [String] ?? []
    }

    /// Before 1.6 the app spoke only Simplified Chinese. A reader who used it then keeps that until
    /// they choose another; someone new gets their system's language. Returns true when it was kept.
    @discardableResult
    func settle(startedWithLanguage: Bool = CommandLine.arguments.contains("-" + LanguageChoice.key)) -> Bool {
        // `-AppleLanguages (en)` is for trying a language once, so nothing is written.
        guard !startedWithLanguage, defaults.object(forKey: Self.settledKey) == nil else { return false }
        let known = defaults.bool(forKey: HelpCenter.seenQuickStartKey) && chosen == nil
        if known { choose(.simplified) }
        defaults.set(true, forKey: Self.settledKey)
        return known
    }
}

extension AppLanguage {
    /// Call before anything else in the app is made.
    @MainActor
    static func startUp(_ choice: LanguageChoice = LanguageChoice()) {
        let kept = choice.settle()
        start(as: choice.language)
        guard kept else { return }
        // The translation and the companion went by Chinese as well. Written down now, they stay
        // Chinese when the reader tries another language for the menus.
        TranslationLanguages.shared.writeDownDefaults()
        for (key, value) in [(Live2DPanelController.languageKey, CompanionLanguage.chinese.rawValue),
                             (Live2DPanelController.hearingKey, CompanionHearing.chinese.rawValue)]
        where choice.defaults.object(forKey: key) == nil {
            choice.defaults.set(value, forKey: key)
        }
    }
}

/// DD Reader › 语言.
@MainActor
final class AppLanguageMenu: NSObject {
    private let choice: LanguageChoice
    private var items: [NSMenuItem] = []
    /// Asked for when the reader wants the new language at once.
    var onReopen: (() -> Void)?

    init(choice: LanguageChoice = LanguageChoice()) {
        self.choice = choice
        super.init()
    }

    func install(in menu: NSMenu) {
        // With the English word beside it, whoever ended up in a language they cannot read finds the way back.
        let title = AppLanguage.current == .english ? tr("语言") : tr("语言") + " (Language)"
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let languages = NSMenu(title: title)
        item.submenu = languages
        let system = languages.addItem(withTitle: tr("跟随系统"), action: #selector(pick(_:)), keyEquivalent: "")
        system.target = self
        languages.addItem(.separator())
        items = [system] + AppLanguage.allCases.map { language in
            let item = languages.addItem(withTitle: language.ownName, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = language.rawValue
            return item
        }
        refresh()
    }

    private func refresh() {
        for item in items { item.state = item.representedObject as? String == choice.chosen?.rawValue ? .on : .off }
    }

    @objc private func pick(_ sender: NSMenuItem) {
        choice.choose((sender.representedObject as? String).flatMap(AppLanguage.init(rawValue:)))
        refresh()
        let next = choice.next
        guard next != AppLanguage.current else { return }
        // Asked in the language that was just picked.
        let now = AppLanguage.$forNow.withValue(next) {
            let alert = NSAlert()
            alert.messageText = tr("重新打开 DD Reader，就会换成\(next.ownName)")
            alert.informativeText = tr("读到哪里、笔记、书库和设置都不会变。翻译成什么语言、精灵说什么语言，在各自的菜单里另外选。")
            alert.addButton(withTitle: tr("现在重新打开"))
            alert.addButton(withTitle: tr("稍后"))
            return alert.runModal() == .alertFirstButtonReturn
        }
        if now { onReopen?() }
    }
}

/// Opens the app again once this one has saved everything and is gone, so two of them never
/// write the same files.
enum AppReopener {
    static func reopenAfterQuit(bundle: Bundle = .main) {
        guard bundle.bundleURL.pathExtension == "app" else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$2\"", "reopen",
                             String(ProcessInfo.processInfo.processIdentifier), bundle.bundleURL.path]
        try? process.run()
    }
}
