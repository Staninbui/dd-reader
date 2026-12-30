import AppKit
import Foundation

struct EPUBCursorHit: Equatable, Sendable {
    let word: String
    let sentence: String
    let chapterIndex: Int
    let blockIndex: Int
    let wordRangeInBlock: NSRange
    let sentenceRangeInBlock: NSRange
    let boundingRectInView: CGRect
}

enum EPUBTextExtractor {
    static func extract(
        atUTF16Offset offset: Int,
        in blockText: String,
        languageHint: String?
    ) -> (word: String, sentence: String, wordRange: NSRange, sentenceRange: NSRange)? {
        let ns = blockText as NSString
        guard offset >= 0, offset < ns.length else { return nil }

        let charRange = ns.rangeOfComposedCharacterSequence(at: offset)
        let charString = ns.substring(with: charRange)
        if charString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }

        let wordRange: NSRange
        if isCJK(charString) {
            if let cjkRange = CJKWords.word(at: offset, in: ns, hint: languageHint),
               cjkRange.length > 0, NSMaxRange(cjkRange) <= ns.length {
                wordRange = cjkRange
            } else {
                wordRange = charRange
            }
        } else if isLatinWordLetter(charString) {
            wordRange = expandLatinWord(around: charRange, in: ns)
        } else if isInternalJoiner(charString),
                  charRange.location > 0,
                  NSMaxRange(charRange) < ns.length {
            let left = ns.rangeOfComposedCharacterSequence(at: charRange.location - 1)
            let right = ns.rangeOfComposedCharacterSequence(at: NSMaxRange(charRange))
            guard isLatinWordLetter(ns.substring(with: left)),
                  isLatinWordLetter(ns.substring(with: right)) else {
                return nil
            }
            wordRange = expandLatinWord(around: left, in: ns)
        } else {
            return nil
        }

        let word = ns.substring(with: wordRange)
        guard !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let units = SentenceUnits.split(blockText)
        guard !units.isEmpty else {
            return (word, blockText, wordRange, NSRange(location: 0, length: ns.length))
        }

        let targetIndex = units.firstIndex(where: { NSIntersectionRange($0, wordRange).length > 0 })
            ?? units.firstIndex(where: { NSLocationInRange(wordRange.location, $0) })
            ?? 0

        let unitStrings = units.map { ns.substring(with: $0) }
        let boundaries = unitStrings.indices.map { SentenceUnits.boundary(after: $0, in: unitStrings) }
        let stops = boundaries.indices.filter { boundaries[$0] != .inside }

        let startUnit = stops.last(where: { $0 < targetIndex }).map { $0 + 1 } ?? 0
        let endUnit = stops.first(where: { $0 >= targetIndex }) ?? (units.count - 1)

        let sentenceRange = NSUnionRange(units[startUnit], units[endUnit])
        let sentence = ns.substring(with: sentenceRange)

        return (word, sentence, wordRange, sentenceRange)
    }

    /// Expands an arbitrary UTF-16 range within `blockText` to the enclosing sentence(s),
    /// reusing `SentenceUnits` boundary rules (abbreviations like `Fig. 4`, decimals like `3.14`, CJK).
    static func sentence(covering range: NSRange, in blockText: String) -> (sentence: String, sentenceRange: NSRange)? {
        let ns = blockText as NSString
        guard ns.length > 0, range.location >= 0, range.location < ns.length else { return nil }
        let clampedLength = max(1, min(range.length, ns.length - range.location))
        let clamped = NSRange(location: range.location, length: clampedLength)

        let units = SentenceUnits.split(blockText)
        guard !units.isEmpty else {
            let full = NSRange(location: 0, length: ns.length)
            return (blockText, full)
        }

        let firstUnit = units.firstIndex(where: { NSIntersectionRange($0, clamped).length > 0 })
            ?? units.firstIndex(where: { NSLocationInRange(clamped.location, $0) })
            ?? 0
        let lastOffset = max(clamped.location, NSMaxRange(clamped) - 1)
        let lastUnit = units.lastIndex(where: { NSIntersectionRange($0, clamped).length > 0 })
            ?? units.lastIndex(where: { NSLocationInRange(lastOffset, $0) })
            ?? firstUnit

        let unitStrings = units.map { ns.substring(with: $0) }
        let boundaries = unitStrings.indices.map { SentenceUnits.boundary(after: $0, in: unitStrings) }
        let stops = boundaries.indices.filter { boundaries[$0] != .inside }

        let startUnit = stops.last(where: { $0 < firstUnit }).map { $0 + 1 } ?? 0
        let endUnit = stops.first(where: { $0 >= lastUnit }) ?? (units.count - 1)

        let sentenceRange = NSUnionRange(units[startUnit], units[endUnit])
        let sentence = ns.substring(with: sentenceRange)
        return (sentence, sentenceRange)
    }

    private static func isCJK(_ str: String) -> Bool {
        str.unicodeScalars.contains { CJKWords.isWordPart($0) }
    }

    private static func isLatinWordLetter(_ str: String) -> Bool {
        str.unicodeScalars.contains { $0.properties.isAlphabetic && !CJKWords.isWordPart($0) }
    }

    private static func isInternalJoiner(_ str: String) -> Bool {
        str.count == 1 && "-'’_".contains(str)
    }

    private static func expandLatinWord(around seed: NSRange, in ns: NSString) -> NSRange {
        var start = seed.location
        while start > 0 {
            let prev = ns.rangeOfComposedCharacterSequence(at: start - 1)
            let prevStr = ns.substring(with: prev)
            if isLatinWordLetter(prevStr) {
                start = prev.location
            } else if isInternalJoiner(prevStr), prev.location > 0 {
                let before = ns.rangeOfComposedCharacterSequence(at: prev.location - 1)
                if isLatinWordLetter(ns.substring(with: before)) {
                    start = before.location
                } else {
                    break
                }
            } else {
                break
            }
        }

        var end = NSMaxRange(seed)
        while end < ns.length {
            let next = ns.rangeOfComposedCharacterSequence(at: end)
            let nextStr = ns.substring(with: next)
            if isLatinWordLetter(nextStr) {
                end = NSMaxRange(next)
            } else if isInternalJoiner(nextStr), NSMaxRange(next) < ns.length {
                let after = ns.rangeOfComposedCharacterSequence(at: NSMaxRange(next))
                if isLatinWordLetter(ns.substring(with: after)) {
                    end = NSMaxRange(after)
                } else {
                    break
                }
            } else {
                break
            }
        }

        return NSRange(location: start, length: end - start)
    }
}

@MainActor
final class EPUBSession {
    static let defaultFontSize: CGFloat = 18
    static let minFontSize: CGFloat = 12
    static let maxFontSize: CGFloat = 36
    static let fontSizeStep: CGFloat = 2

    private(set) var book: EPUBBook = .placeholder
    private(set) var hasOpenBook = false
    private(set) var chapterIndex = 0
    private(set) var pendingFragment: String?
    private(set) var fontSize: CGFloat = EPUBSession.defaultFontSize

    var onChapterChange: (() -> Void)?
    var onFontSizeChange: (() -> Void)?

    var chapters: [EPUBChapter] { book.chapters }
    var toc: [EPUBTOCItem] { book.toc }
    var languageHint: String? { book.languageHint }
    var currentChapter: EPUBChapter? {
        chapters.indices.contains(chapterIndex) ? chapters[chapterIndex] : nil
    }
    var canGoPrevious: Bool { hasOpenBook && chapterIndex > 0 }
    var canGoNext: Bool { hasOpenBook && chapterIndex + 1 < chapters.count }

    func open(_ url: URL) throws {
        let loaded = try EPUBBook(url: url)
        open(loaded)
    }

    func open(_ loadedBook: EPUBBook) {
        book = loadedBook
        hasOpenBook = true
        chapterIndex = 0
        pendingFragment = nil
        onChapterChange?()
    }

    func clearPendingFragment() {
        pendingFragment = nil
    }

    func goToChapter(_ index: Int, fragment: String? = nil) {
        guard !chapters.isEmpty else { return }
        let clamped = max(0, min(index, chapters.count - 1))
        chapterIndex = clamped
        pendingFragment = fragment
        onChapterChange?()
    }

    func nextChapter() {
        guard canGoNext else { return }
        goToChapter(chapterIndex + 1)
    }

    func previousChapter() {
        guard canGoPrevious else { return }
        goToChapter(chapterIndex - 1)
    }

    func increaseFontSize() {
        setFontSize(fontSize + Self.fontSizeStep)
    }

    func decreaseFontSize() {
        setFontSize(fontSize - Self.fontSizeStep)
    }

    func setFontSize(_ size: CGFloat) {
        let clamped = max(Self.minFontSize, min(Self.maxFontSize, size))
        guard clamped != fontSize else { return }
        fontSize = clamped
        onFontSizeChange?()
    }
}

enum ActiveDocumentKind: Equatable, Sendable {
    case none
    case pdf
    case epub
}

@MainActor
struct ReaderDocumentState {
    /// App-level PDF/Step-3/Step-4 menu actions disabled while an EPUB is on screen.
    static let pdfOnlyApplicationActionsInEPUB: Set<String> = [
        "previousLocation",
        "nextLocation",
        "toggleOutline",
        "editPage",
        "toggleNightPages",
        "openGlossary",
        "toggleWordMarks",
        "exportBookToObsidian",
        "exportAnnotatedPDF",
        "exportBookToAnki",
        "toggleAssistant",
        "newAssistantChat",
        "toggleLive2DPrototype",
        "talkToCompanion"
    ]

    private(set) var activeDocument: ActiveDocumentKind = .none

    var isViewingEPUB: Bool { activeDocument == .epub }
    var canReturnFromLibrary: Bool { activeDocument != .none }

    mutating func activatePDF(
        window: ReadingWindow,
        workspace: NSView?,
        epubReaderView: NSView?,
        libraryView: NSView
    ) {
        activeDocument = .pdf
        syncVisibility(
            window: window,
            workspace: workspace,
            epubReaderView: epubReaderView,
            libraryView: libraryView,
            showLibrary: false
        )
    }

    mutating func activateEPUB(
        window: ReadingWindow,
        workspace: NSView?,
        epubReaderView: NSView?,
        libraryView: NSView
    ) {
        activeDocument = .epub
        syncVisibility(
            window: window,
            workspace: workspace,
            epubReaderView: epubReaderView,
            libraryView: libraryView,
            showLibrary: false
        )
    }

    func showLibrary(
        window: ReadingWindow,
        workspace: NSView?,
        epubReaderView: NSView?,
        libraryView: NSView
    ) {
        syncVisibility(
            window: window,
            workspace: workspace,
            epubReaderView: epubReaderView,
            libraryView: libraryView,
            showLibrary: true
        )
    }

    func hideLibrary(
        window: ReadingWindow,
        workspace: NSView?,
        epubReaderView: NSView?,
        libraryView: NSView
    ) {
        syncVisibility(
            window: window,
            workspace: workspace,
            epubReaderView: epubReaderView,
            libraryView: libraryView,
            showLibrary: false
        )
    }

    private func syncVisibility(
        window: ReadingWindow,
        workspace: NSView?,
        epubReaderView: NSView?,
        libraryView: NSView,
        showLibrary: Bool
    ) {
        let epubView = epubReaderView as? EPUBReaderView
        if let epubView {
            window.epubReaderView = epubView
        }
        window.isViewingEPUB = (activeDocument == .epub)
        if activeDocument != .epub {
            epubView?.dismissLookup()
        } else if showLibrary {
            epubView?.cancelPendingHover()
        }
        if showLibrary {
            libraryView.isHidden = false
            workspace?.isHidden = true
            epubReaderView?.isHidden = true
        } else {
            let viewingEPUB = activeDocument == .epub
            workspace?.isHidden = viewingEPUB
            epubReaderView?.isHidden = !viewingEPUB
            libraryView.isHidden = true
        }
    }
}
