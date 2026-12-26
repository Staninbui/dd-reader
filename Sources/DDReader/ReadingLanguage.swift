import AppKit
import NaturalLanguage
import PDFKit

/// A language the reader can read, translate into, and hear spoken.
struct ReadingLanguage: Hashable, Sendable {
    /// The BCP 47 code the Translation framework takes: en, ja, zh-Hans …
    let code: String
    /// Its names in Simplified Chinese, which the tables know in the other languages.
    private let chineseName: String
    private let chineseShort: String
    /// Full name for menus and messages.
    var name: String { tr(stored: chineseName) }
    /// One or two characters for the 英→简中 label.
    var short: String { tr(stored: chineseShort) }
    /// Speech voice locales that read this language, best first.
    let voiceLocales: [String]
    /// Any other voice locale starting with this prefix also reads it.
    let voicePrefix: String?

    static let english = ReadingLanguage(code: "en", chineseName: "英语", chineseShort: "英", // kept
                                         voiceLocales: ["en-US", "en-GB"], voicePrefix: "en-")
    static let japanese = ReadingLanguage(code: "ja", chineseName: "日语", chineseShort: "日", // kept
                                          voiceLocales: ["ja-JP"], voicePrefix: "ja-")
    static let korean = ReadingLanguage(code: "ko", chineseName: "韩语", chineseShort: "韩", // kept
                                        voiceLocales: ["ko-KR"], voicePrefix: "ko-")
    static let simplifiedChinese = ReadingLanguage(code: "zh-Hans", chineseName: "简体中文", chineseShort: "简中", // kept
                                                   voiceLocales: ["zh-CN"], voicePrefix: nil)
    static let traditionalChinese = ReadingLanguage(code: "zh-Hant", chineseName: "繁体中文", chineseShort: "繁中", // kept
                                                    voiceLocales: ["zh-TW", "zh-HK"], voicePrefix: nil)
    static let french = ReadingLanguage(code: "fr", chineseName: "法语", chineseShort: "法", // kept
                                        voiceLocales: ["fr-FR", "fr-CA"], voicePrefix: "fr-")
    static let german = ReadingLanguage(code: "de", chineseName: "德语", chineseShort: "德", // kept
                                        voiceLocales: ["de-DE"], voicePrefix: "de-")
    static let spanish = ReadingLanguage(code: "es", chineseName: "西班牙语", chineseShort: "西", // kept
                                         voiceLocales: ["es-ES", "es-MX"], voicePrefix: "es-")
    static let italian = ReadingLanguage(code: "it", chineseName: "意大利语", chineseShort: "意", // kept
                                         voiceLocales: ["it-IT"], voicePrefix: "it-")
    static let portuguese = ReadingLanguage(code: "pt", chineseName: "葡萄牙语", chineseShort: "葡", // kept
                                            voiceLocales: ["pt-BR", "pt-PT"], voicePrefix: "pt-")
    static let russian = ReadingLanguage(code: "ru", chineseName: "俄语", chineseShort: "俄", // kept
                                         voiceLocales: ["ru-RU"], voicePrefix: "ru-")

    /// Languages a book can be in, in menu order.
    static let all: [ReadingLanguage] = [english, japanese, simplifiedChinese, traditionalChinese, korean,
                                         french, german, spanish, italian, portuguese, russian]
    /// Languages a translation can go into.
    static let targets: [ReadingLanguage] = [simplifiedChinese, traditionalChinese, english, japanese, korean]

    /// The language for a stored or detected code. Unknown codes fall back to English,
    /// so an old preference file or an odd detector answer never breaks a lookup.
    static func named(_ code: String?) -> ReadingLanguage {
        guard let code else { return english }
        if let exact = all.first(where: { $0.code == code }) { return exact }
        let lower = code.lowercased()
        if lower.hasPrefix("zh") {
            return lower.contains("hant") || lower.hasSuffix("-tw") || lower.hasSuffix("-hk")
                ? traditionalChinese : simplifiedChinese
        }
        let base = lower.split(separator: "-").first.map(String.init) ?? lower
        return all.first { $0.code == base } ?? english
    }

    var isLatin: Bool { LanguageDetector.latin.contains(code) }

    /// Which of the installed voice locales read this language, preferred ones first.
    func voices(among installed: [String]) -> [String] {
        let available = Set(installed)
        let preferred = voiceLocales.filter(available.contains)
        let others = available.subtracting(preferred).filter { locale in
            guard let voicePrefix else { return false }
            return locale.hasPrefix(voicePrefix)
        }
        return preferred + others.sorted()
    }

    /// Short title for a voice locale in the 发音 menu.
    static func voiceTitle(_ locale: String) -> String {
        let titles = [
            "en-US": tr("美式"), "en-GB": tr("英式"), "en-AU": tr("澳式"), "en-IE": tr("爱尔兰"), "en-IN": tr("印度"), "en-ZA": tr("南非"),
            "ja-JP": tr("日语"), "ko-KR": tr("韩语"), "zh-CN": tr("普通话"), "zh-TW": tr("台湾国语"), "zh-HK": tr("粤语"),
            "fr-FR": tr("法国"), "fr-CA": tr("加拿大"), "de-DE": tr("德语"), "es-ES": tr("西班牙"), "es-MX": tr("墨西哥"),
            "it-IT": tr("意大利语"), "pt-BR": tr("巴西"), "pt-PT": tr("葡萄牙"), "ru-RU": tr("俄语")
        ]
        return titles[locale] ?? locale
    }

    /// Whether a selection reads like a sentence rather than a word or short phrase.
    /// Space-separated text needs four words; Chinese and Japanese, which have no spaces,
    /// need ten characters.
    static func isSentenceLike(_ text: String) -> Bool {
        if text.split(whereSeparator: \.isWhitespace).count >= 4 { return true }
        let wide = text.unicodeScalars.filter { LanguageDetector.isCJK($0) }.count
        return wide >= 10
    }

    /// Too long to be an idiom, so no dictionary is asked about it. “On the other hand” still is.
    static func isWholeSentence(_ text: String) -> Bool {
        if text.split(whereSeparator: \.isWhitespace).count > 6 { return true }
        return text.unicodeScalars.filter { LanguageDetector.isCJK($0) }.count >= 10
    }
}

/// Which language a piece of text is in. Script decides first, because kana, hangul
/// and Han characters are certain. Only Latin text goes to the statistical recognizer,
/// and short Latin text follows the book's language instead of a guess.
enum LanguageDetector {
    static let latin = ["en", "fr", "de", "es", "it", "pt"]

    private static let latinModels: [NLLanguage: String] = [
        .english: "en", .french: "fr", .german: "de", .spanish: "es", .italian: "it", .portuguese: "pt"
    ]

    static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: true
        default: false
        }
    }

    static func isHangul(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: true
        default: false
        }
    }

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isIdeographic || isKana(scalar) || isHangul(scalar)
    }

    /// - Parameter hint: the book's language, used when the text alone cannot tell.
    static func detect(_ text: String, hint: String? = nil) -> String {
        var kana = 0, hangul = 0, han = 0, latinLetters = 0, cyrillic = 0
        for scalar in text.unicodeScalars {
            if isKana(scalar) { kana += 1 }
            else if isHangul(scalar) { hangul += 1 }
            else if scalar.properties.isIdeographic { han += 1 }
            else if (0x0400...0x04FF).contains(scalar.value) { cyrillic += 1 }
            else if scalar.properties.isAlphabetic, scalar.value < 0x0250 { latinLetters += 1 }
        }
        let hint = hint.map { ReadingLanguage.named($0).code }
        guard kana + hangul + han + latinLetters + cyrillic > 0 else { return hint ?? "en" }
        // Japanese prose always carries kana, even when English terms outnumber it.
        // A few CJK characters inside a long English text (an author's name) do not count.
        if kana > 0, (kana + han) * 4 >= latinLetters { return "ja" }
        if hangul > 0, hangul * 4 >= latinLetters { return "ko" }
        if han > 0, han * 4 >= latinLetters {
            // Kanji alone, inside a Japanese book, is Japanese.
            if let hint, ["ja", "zh-Hans", "zh-Hant"].contains(hint) { return hint }
            let recognizer = NLLanguageRecognizer()
            recognizer.languageConstraints = [.simplifiedChinese, .traditionalChinese]
            recognizer.processString(text)
            return recognizer.dominantLanguage == .traditionalChinese ? "zh-Hant" : "zh-Hans"
        }
        if cyrillic > latinLetters { return "ru" }
        // A word or two cannot be told apart reliably: stay with the book.
        if latinLetters < 15 {
            if let hint, latin.contains(hint) { return hint }
            return "en"
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = Array(latinModels.keys)
        if let hint, let model = latinModels.first(where: { $0.value == hint })?.key {
            var hints = Dictionary(uniqueKeysWithValues: latinModels.keys.map { ($0, 0.1) })
            hints[model] = 0.5
            recognizer.languageHints = hints
        }
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).max(by: { $0.value < $1.value }),
              best.value >= 0.5, let code = latinModels[best.key] else {
            if let hint, latin.contains(hint) { return hint }
            return "en"
        }
        return code
    }

    /// The language of a book, from the text of its first pages. Nil when the PDF has
    /// no text layer to read.
    static func document(_ document: PDFDocument, pages: Int = 8, characters: Int = 4000) -> String? {
        var sample = ""
        for index in 0..<min(document.pageCount, pages) {
            guard let text = document.page(at: index)?.string else { continue }
            sample += text + "\n"
            if sample.count >= characters { break }
        }
        guard sample.unicodeScalars.contains(where: { $0.properties.isAlphabetic }) else { return nil }
        return detect(String(sample.prefix(characters)))
    }

    /// Words inside a run of Chinese, Japanese or Korean text, which has no spaces to split on.
    static func words(in text: String, language: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        tokenizer.setLanguage(NLLanguage(rawValue: language))
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = String(text[range])
            // Lone particles such as の or は are not worth looking up.
            let lone = word.count == 1 && word.unicodeScalars.allSatisfy { isKana($0) }
            if !lone, word.unicodeScalars.contains(where: { isCJK($0) || $0.properties.isAlphabetic }),
               !result.contains(word) {
                result.append(word)
            }
            return result.count < 32
        }
        return result
    }
}

/// The language of the open book, worked out once per document.
@MainActor
final class DocumentLanguageCache {
    static let shared = DocumentLanguageCache()
    private weak var document: PDFDocument?
    private var language: String?

    func language(for document: PDFDocument?) -> String? {
        guard let document else { return nil }
        if document !== self.document {
            self.document = document
            language = LanguageDetector.document(document)
        }
        return language
    }

    /// A page of a scan got its text. If the first pages told nothing, this one may.
    func learned(from page: PDFPage) {
        guard language(for: page.document) == nil, let text = page.string,
              text.unicodeScalars.filter({ $0.properties.isAlphabetic }).count >= 40 else { return }
        language = LanguageDetector.detect(String(text.prefix(4000)))
    }
}

extension Reader {
    /// The open book's language, from its first pages. Used when a selection is too short
    /// to tell on its own.
    var documentLanguage: String? { DocumentLanguageCache.shared.language(for: view.document) }

    /// The book's language, unless the selection sits on a line that shows its own, such as
    /// a line of Chinese inside a Japanese book.
    var selectionLanguageHint: String? {
        let book = documentLanguage
        guard let selection = view.currentSelection, let page = selection.pages.first,
              let first = selection.selectionsByLine().first else { return book }
        let box = first.bounds(for: page)
        guard !box.isNull, !box.isEmpty,
              let line = page.selectionForLine(at: CGPoint(x: box.midX, y: box.midY))?.string else { return book }
        return CJKWords.lineLanguage(line) ?? book
    }
}

/// From which language into which a selection is translated.
struct TranslationPair: Hashable, Sendable {
    var source: String
    var target: String

    static let englishToChinese = TranslationPair(source: "en", target: "zh-Hans")

    var sourceLanguage: ReadingLanguage { .named(source) }
    var targetLanguage: ReadingLanguage { .named(target) }
    /// The text is already in the language the reader wants.
    var isIdentity: Bool { source == target }
    /// 英→简中
    var label: String { sourceLanguage.short + "→" + targetLanguage.short }
}

/// The reader's translation languages: the target, and optionally a fixed source for books
/// the detector gets wrong. Stored only on this Mac.
@MainActor
final class TranslationLanguages {
    static let shared = TranslationLanguages(storageURL: TranslationLanguages.defaultStorageURL())

    private struct Payload: Codable {
        var version = 1
        var target: String
        var source: String?
    }

    private let storageURL: URL
    private(set) var target = TranslationLanguages.defaultTarget
    /// Until the reader picks one, translations go into the language of the menus.
    static var defaultTarget: String { AppLanguage.current.rawValue }
    /// Nil means 自动识别.
    private(set) var sourceOverride: String?
    private var observers: [@MainActor () -> Void] = []
    private(set) var lastSaveFailed = false

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_TRANSLATION_LANGUAGES_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/translation-languages.json")
    }

    init(storageURL: URL) {
        self.storageURL = storageURL
        load()
    }

    func setTarget(_ code: String) {
        let code = ReadingLanguage.named(code).code
        guard ReadingLanguage.targets.contains(where: { $0.code == code }), target != code else { return }
        target = code
        changed()
    }

    func setSourceOverride(_ code: String?) {
        let code = code.map { ReadingLanguage.named($0).code }
        guard sourceOverride != code else { return }
        sourceOverride = code
        changed()
    }

    func addObserver(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    /// The pair for a selection: the fixed source if the reader set one, otherwise the
    /// detected language, with the book's language as the hint for short selections.
    func pair(for text: String, hint: String?) -> TranslationPair {
        TranslationPair(source: sourceOverride ?? LanguageDetector.detect(text, hint: hint), target: target)
    }

    /// The language of a looked-up word, for its pronunciation.
    func language(of text: String, hint: String?) -> String {
        sourceOverride ?? LanguageDetector.detect(text, hint: hint)
    }

    /// Keeps what is only a default so far, so that another language for the menus leaves it alone.
    func writeDownDefaults() {
        if !FileManager.default.fileExists(atPath: storageURL.path) { save() }
    }

    private func changed() {
        save()
        for observer in observers { observer() }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return }
        let stored = ReadingLanguage.named(payload.target).code
        if ReadingLanguage.targets.contains(where: { $0.code == stored }) { target = stored }
        sourceOverride = payload.source.map { ReadingLanguage.named($0).code }
    }

    private func save() {
        let payload = Payload(target: target, source: sourceOverride)
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(payload).write(to: storageURL, options: .atomic)
            lastSaveFailed = false
        } catch {
            lastSaveFailed = true
        }
    }
}

/// The 查询 › 翻译成 and 查询 › 原文语言 menus.
@MainActor
final class TranslationLanguageMenu: NSObject {
    private let languages: TranslationLanguages
    private var targetItems: [NSMenuItem] = []
    private var sourceItems: [NSMenuItem] = []

    init(languages: TranslationLanguages = .shared) {
        self.languages = languages
        super.init()
    }

    func install(in menu: NSMenu) {
        menu.addItem(.separator())
        let targetItem = menu.addItem(withTitle: tr("翻译成"), action: nil, keyEquivalent: "")
        let targetMenu = NSMenu(title: tr("翻译成"))
        targetItem.submenu = targetMenu
        targetItems = ReadingLanguage.targets.map { language in
            let item = targetMenu.addItem(withTitle: language.name, action: #selector(chooseTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = language.code
            return item
        }
        let sourceItem = menu.addItem(withTitle: tr("原文语言"), action: nil, keyEquivalent: "")
        sourceItem.toolTip = tr("自动识别读不准时，可以固定原文语言")
        let sourceMenu = NSMenu(title: tr("原文语言"))
        sourceItem.submenu = sourceMenu
        let automatic = sourceMenu.addItem(withTitle: tr("自动识别"), action: #selector(chooseSource(_:)), keyEquivalent: "")
        automatic.target = self
        sourceMenu.addItem(.separator())
        sourceItems = [automatic] + ReadingLanguage.all.map { language in
            let item = sourceMenu.addItem(withTitle: language.name, action: #selector(chooseSource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = language.code
            return item
        }
        refresh()
        languages.addObserver { [weak self] in self?.refresh() }
    }

    @objc private func chooseTarget(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        languages.setTarget(code)
    }

    @objc private func chooseSource(_ sender: NSMenuItem) {
        languages.setSourceOverride(sender.representedObject as? String)
    }

    private func refresh() {
        for item in targetItems {
            item.state = item.representedObject as? String == languages.target ? .on : .off
        }
        for item in sourceItems {
            item.state = item.representedObject as? String == languages.sourceOverride ? .on : .off
        }
    }
}
