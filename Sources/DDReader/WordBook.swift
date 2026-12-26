import Foundation

/// 生词本: the looked-up words as a list to leaf through. It only sorts and picks from what
/// `VocabularyStore` keeps; practising them is left to Anki.
@MainActor
enum WordBook {
    enum Order: String, CaseIterable {
        case recent, often, name

        var title: String {
            switch self {
            case .recent: tr("最近查的在前")
            case .often: tr("查得多的在前")
            case .name: tr("按字母顺序")
            }
        }
    }

    struct Book: Equatable {
        let fingerprint: String
        let title: String
        let count: Int
    }

    struct Meaning: Equatable {
        var sound = ""
        var lines: [String] = []
        var commonness = 0
    }

    /// The books words were looked up in, the latest one first.
    static func books(in entries: [VocabularyEntry]) -> [Book] {
        var newest: [String: WordContext] = [:]
        var counts: [String: Int] = [:]
        for entry in entries {
            for context in entry.contexts where (newest[context.documentFingerprint]?.lookedUpAt ?? .distantPast) < context.lookedUpAt {
                newest[context.documentFingerprint] = context
            }
            for book in Set(entry.contexts.map { $0.documentFingerprint }) { counts[book, default: 0] += 1 }
        }
        return newest.values
            .sorted { $0.lookedUpAt != $1.lookedUpAt ? $0.lookedUpAt > $1.lookedUpAt : $0.bookTitle < $1.bookTitle }
            .map { Book(fingerprint: $0.documentFingerprint, title: $0.bookTitle, count: counts[$0.documentFingerprint] ?? 0) }
    }

    /// Several words in the search box must all be there: in the word, its meaning, its sentences or the
    /// names of its books. Words that match by themselves come first.
    static func shown(_ entries: [VocabularyEntry], book: String? = nil, matching query: String = "",
                      order: Order = .recent) -> [VocabularyEntry] {
        let wanted = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let found = entries.filter { entry in
            if let book, !entry.appears(in: book) { return false }
            guard !wanted.isEmpty else { return true }
            // The start of an entry is the meaning; further down stand idioms and other words.
            let text = ([entry.key, String(entry.definition.prefix(400))]
                + entry.contexts.flatMap { [$0.surface, $0.sentence, $0.bookTitle] }).joined(separator: "\n")
            return wanted.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
        func isBefore(_ a: VocabularyEntry, _ b: VocabularyEntry) -> Bool {
            if order == .often, a.lookupCount != b.lookupCount { return a.lookupCount > b.lookupCount }
            if order != .name, a.lastLookedUpAt != b.lastLookedUpAt { return a.lastLookedUpAt > b.lastLookedUpAt }
            return a.key < b.key
        }
        func matches(_ entry: VocabularyEntry) -> Bool { wanted.allSatisfy { entry.key.contains($0.lowercased()) } }
        let sorted = found.sorted(by: isBefore)
        return wanted.isEmpty ? sorted : sorted.filter(matches) + sorted.filter { !matches($0) }
    }

    /// Where the word was read, in this book only when one is chosen.
    static func contexts(of entry: VocabularyEntry, in book: String?) -> [WordContext] {
        entry.contexts.filter { book == nil || $0.documentFingerprint == book }
    }

    /// From the offline dictionary, so that words kept before it came have it too; else the start of what was kept.
    static func meaning(of entry: VocabularyEntry, dictionary: OfflineDictionary?, target: String) -> Meaning {
        if let word = dictionary?.entry(for: entry.term), let answer = OfflineAnswer(word, target: target) {
            let short = Gloss.short(answer.short)
            return Meaning(sound: short.sound, lines: short.lines, commonness: word.commonness)
        }
        let short = Gloss.short(entry.definition)
        return Meaning(sound: short.sound, lines: short.lines)
    }

    /// Where the word stands in the text of its page: in the sentence it was looked up in, or else the
    /// first time it is there.
    static func place(of context: WordContext, in pageText: String) -> NSRange? {
        guard !context.surface.isEmpty else { return nil }
        let text = pageText as NSString
        var first: NSRange?
        var from = 0
        while from < text.length {
            let range = text.range(of: context.surface, options: .caseInsensitive, range: NSRange(location: from, length: text.length - from))
            guard range.location != NSNotFound, range.length > 0 else { break }
            if VocabularyContext.sentence(in: pageText, around: range) == context.sentence { return range }
            if first == nil { first = range }
            from = NSMaxRange(range)
        }
        return first
    }
}
