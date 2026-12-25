import Foundation

/// What a file in the library is. Decides how it is shown: a book by its cover, a paper by its title.
enum LibraryKind: String, Codable, CaseIterable, Sendable {
    case book, paper, other

    var title: String {
        switch self {
        case .book: tr("书籍")
        case .paper: tr("论文")
        case .other: tr("资料")
        }
    }

    var symbol: String {
        switch self {
        case .book: "book.closed"
        case .paper: "doc.text"
        case .other: "folder"
        }
    }
}

enum LibraryProgress: Equatable, Sendable { case unread, reading, finished }

/// Set by hand in the library's menu.
enum LibraryMark: String, Codable, Sendable { case finished, unread }

/// One file the library knows. What was read from the file and what the reader typed are kept
/// apart, so reading the file again never overwrites a correction.
struct LibraryItem: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var fingerprint: String
    var fileName: String
    var path: String
    var bookmarkData: Data?
    var addedAt: Date
    var pageCount: Int

    // Read from the file. `indexVersion` 0 means that has not happened yet.
    var indexVersion: Int
    var title: String?
    var authors: [String]
    var year: Int?
    var kind: LibraryKind
    /// The first pages as plain text (an abstract, a preface), only for searching.
    var text: String?

    // Typed or picked by the reader.
    var ownTitle: String?
    var ownAuthors: [String]?
    var ownYear: Int?
    var ownKind: LibraryKind?
    var collections: [String]
    var mark: LibraryMark?
    var markedAt: Date?

    // Where reading stopped, copied from the reading history. It stays when the history is cleared.
    var page: Int?
    var openedAt: Date?

    init(id: UUID = UUID(), fingerprint: String, fileName: String, path: String, bookmarkData: Data? = nil,
         addedAt: Date, pageCount: Int = 0, indexVersion: Int = 0, title: String? = nil, authors: [String] = [],
         year: Int? = nil, kind: LibraryKind = .other, text: String? = nil, collections: [String] = [],
         page: Int? = nil, openedAt: Date? = nil) {
        self.id = id
        self.fingerprint = fingerprint
        self.fileName = fileName
        self.path = path
        self.bookmarkData = bookmarkData
        self.addedAt = addedAt
        self.pageCount = pageCount
        self.indexVersion = indexVersion
        self.title = title
        self.authors = authors
        self.year = year
        self.kind = kind
        self.text = text
        self.collections = collections
        self.page = page
        self.openedAt = openedAt
    }

    var shownTitle: String {
        ownTitle ?? title ?? Self.nameWithoutExtension(fileName)
    }
    var shownAuthors: [String] { ownAuthors ?? authors }
    var shownYear: Int? { ownYear ?? year }
    var shownKind: LibraryKind { ownKind ?? kind }

    /// Up to three names, then 等.
    var authorLine: String {
        let names = shownAuthors
        guard names.count > 3 else { return names.joined(separator: ", ") }
        return tr("\(names.prefix(3).joined(separator: ", ")) 等")
    }

    var progress: LibraryProgress {
        if mark == .finished { return .finished }
        if mark == .unread, let markedAt, (openedAt ?? .distantPast) <= markedAt { return .unread }
        guard let page, openedAt != nil else { return .unread }
        return pageCount > 0 && page + 1 >= pageCount ? .finished : .reading
    }

    /// 0...1 of the pages.
    var fraction: Double {
        switch progress {
        case .unread: 0
        case .finished: 1
        case .reading: pageCount > 0 ? min(1, Double((page ?? 0) + 1) / Double(pageCount)) : 0
        }
    }

    /// New files and files just read both come first.
    var lastTouched: Date { max(openedAt ?? .distantPast, addedAt) }

    static func nameWithoutExtension(_ name: String) -> String {
        name.lowercased().hasSuffix(".pdf") ? String(name.dropLast(4)) : name
    }
}

/// An item together with what the notes know about it, ready to show and search.
struct LibraryEntry: Equatable, Identifiable, Sendable {
    let item: LibraryItem
    let noteCount: Int
    let noteText: String
    var missing = false
    let search: LibrarySearchFields

    var id: UUID { item.id }

    init(item: LibraryItem, noteCount: Int = 0, noteText: String = "", missing: Bool = false,
         search: LibrarySearchFields? = nil) {
        self.item = item
        self.noteCount = noteCount
        self.noteText = noteText
        self.missing = missing
        self.search = search ?? LibrarySearchFields(item: item, noteText: noteText)
    }
}

/// Searchable text with case, accents and full/half width removed, made once per item.
struct LibrarySearchFields: Equatable, Sendable {
    let title: String
    let authors: String
    let year: String
    let collections: String
    let fileName: String
    let notes: String
    let text: String

    init(item: LibraryItem, noteText: String) {
        title = Self.fold(item.shownTitle)
        authors = Self.fold(item.shownAuthors.joined(separator: ", "))
        year = item.shownYear.map(String.init) ?? ""
        collections = Self.fold(item.collections.joined(separator: "\n"))
        fileName = Self.fold(item.fileName)
        notes = Self.fold(noteText)
        text = Self.fold(item.text ?? "")
    }

    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    static func fold(_ text: String) -> String {
        text.folding(options: options, locale: nil)
    }
}

/// Left column, upper part: which files.
enum LibraryShelf: Hashable, Sendable {
    case all
    case kind(LibraryKind)
    case collection(String)

    var title: String {
        switch self {
        case .all: tr("全部")
        case let .kind(kind): kind.title
        case let .collection(name): name
        }
    }
}

/// Left column, middle part: narrows whichever shelf is chosen.
enum LibraryFilter: String, CaseIterable, Sendable {
    case reading, unread, finished, noted

    var title: String {
        switch self {
        case .reading: tr("在读")
        case .unread: tr("未读")
        case .finished: tr("读完了")
        case .noted: tr("有笔记")
        }
    }

    var symbol: String {
        switch self {
        case .reading: "circle.lefthalf.filled"
        case .unread: "circle"
        case .finished: "checkmark.circle"
        case .noted: "note.text"
        }
    }

    func accepts(_ entry: LibraryEntry) -> Bool {
        switch self {
        case .reading: entry.item.progress == .reading
        case .unread: entry.item.progress == .unread
        case .finished: entry.item.progress == .finished
        case .noted: entry.noteCount > 0
        }
    }
}

enum LibrarySort: String, CaseIterable, Sendable {
    case recent, added, title, author, year

    var label: String {
        switch self {
        case .recent: tr("最近阅读")
        case .added: tr("最近添加")
        case .title: tr("标题")
        case .author: tr("作者")
        case .year: tr("年份（新的在前）")
        }
    }
}

/// Why a file was found, when its title and authors don't already show it.
struct LibraryHit: Equatable, Sendable {
    enum Source: String, Sendable {
        case notes, text, fileName, collection

        var title: String {
            switch self {
            case .notes: tr("你的笔记")
            case .text: tr("前几页")
            case .fileName: tr("文件名")
            case .collection: tr("合集")
            }
        }
    }
    let source: Source
    let snippet: String
}

struct LibraryMatch: Equatable, Identifiable, Sendable {
    let entry: LibraryEntry
    var hit: LibraryHit?
    var id: UUID { entry.id }
}

/// What to show for one choice of shelf, filter, sorting and search words.
struct LibraryResult: Equatable, Sendable {
    var matches: [LibraryMatch] = []
    var continueReading: [LibraryEntry] = []
    var shelfCounts: [LibraryShelf: Int] = [:]
    var filterCounts: [LibraryFilter: Int] = [:]
    /// Files that match the search words anywhere in the library.
    var matchesEverywhere = 0
}

struct LibraryQuery: Equatable, Sendable {
    var shelf = LibraryShelf.all
    var filter: LibraryFilter?
    var sort = LibrarySort.recent
    var words = ""

    /// Fewer files than this all fit on screen, so a second list of them would only repeat.
    static let continueReadingMinimum = 6

    var terms: [String] { Self.terms(in: words) }
    var isSearching: Bool { !terms.isEmpty }

    static func terms(in words: String) -> [String] {
        LibrarySearchFields.fold(words)
            .split(whereSeparator: { $0.isWhitespace || ",，、;；".contains($0) })
            .map(String.init)
    }

    func run(on entries: [LibraryEntry], collections: [String] = []) -> LibraryResult {
        let terms = self.terms
        var found: [(entry: LibraryEntry, score: Double)] = []
        if terms.isEmpty {
            found = entries.map { ($0, 0) }
        } else {
            for entry in entries {
                if let score = Self.score(entry, terms: terms) { found.append((entry, score)) }
            }
        }

        var result = LibraryResult(matchesEverywhere: found.count)
        // Each part of the left column counts what the other part would leave, so a number
        // always says how many files a click brings.
        for (entry, _) in found {
            let inShelf = contains(entry)
            if inShelf {
                for option in LibraryFilter.allCases where option.accepts(entry) {
                    result.filterCounts[option, default: 0] += 1
                }
            }
            if filter?.accepts(entry) ?? true {
                result.shelfCounts[.all, default: 0] += 1
                result.shelfCounts[.kind(entry.item.shownKind), default: 0] += 1
                for name in entry.item.collections { result.shelfCounts[.collection(name), default: 0] += 1 }
            }
        }
        for name in collections where result.shelfCounts[.collection(name)] == nil {
            result.shelfCounts[.collection(name)] = 0
        }

        let shown = found.filter { contains($0.entry) && (filter?.accepts($0.entry) ?? true) }
        if terms.isEmpty {
            result.matches = Self.sorted(shown.map { $0.entry }, by: sort).map { LibraryMatch(entry: $0) }
            if shelf == .all, filter == nil, entries.count >= Self.continueReadingMinimum {
                result.continueReading = Array(entries.filter { $0.item.progress == .reading && !$0.missing }
                    .sorted { ($0.item.openedAt ?? .distantPast) > ($1.item.openedAt ?? .distantPast) }
                    .prefix(3))
            }
        } else {
            result.matches = shown
                .sorted {
                    $0.score != $1.score ? $0.score > $1.score : $0.entry.item.lastTouched > $1.entry.item.lastTouched
                }
                .map { LibraryMatch(entry: $0.entry, hit: Self.hit(in: $0.entry, terms: terms)) }
        }
        return result
    }

    private func contains(_ entry: LibraryEntry) -> Bool {
        switch shelf {
        case .all: true
        case let .kind(kind): entry.item.shownKind == kind
        case let .collection(name): entry.item.collections.contains(name)
        }
    }

    static func sorted(_ entries: [LibraryEntry], by sort: LibrarySort) -> [LibraryEntry] {
        func byTitle(_ a: LibraryEntry, _ b: LibraryEntry) -> Bool {
            a.item.shownTitle.localizedStandardCompare(b.item.shownTitle) == .orderedAscending
        }
        switch sort {
        case .recent: return entries.sorted { $0.item.lastTouched > $1.item.lastTouched }
        case .added: return entries.sorted { $0.item.addedAt > $1.item.addedAt }
        case .title: return entries.sorted(by: byTitle)
        case .author:
            return entries.sorted { a, b in
                let first = a.item.shownAuthors.first ?? "", second = b.item.shownAuthors.first ?? ""
                if first.isEmpty != second.isEmpty { return second.isEmpty }
                let order = first.localizedStandardCompare(second)
                return order == .orderedSame ? byTitle(a, b) : order == .orderedAscending
            }
        case .year:
            return entries.sorted { a, b in
                let first = a.item.shownYear ?? Int.min, second = b.item.shownYear ?? Int.min
                return first == second ? byTitle(a, b) : first > second
            }
        }
    }

    /// Every word must be found somewhere. The place decides the order: a title beats a note,
    /// and a note beats the first pages. nil when a word is nowhere.
    static func score(_ entry: LibraryEntry, terms: [String]) -> Double? {
        let fields = entry.search
        var total = 0.0
        for term in terms {
            let best: Double
            if let place = fields.title.range(of: term) {
                best = startsWord(place.lowerBound, in: fields.title) ? 12 : 9
            } else if let place = fields.authors.range(of: term) {
                best = startsWord(place.lowerBound, in: fields.authors) ? 10 : 7
            } else if fields.year == term {
                best = 8
            } else if fields.collections.contains(term) {
                best = 6
            } else if fields.notes.contains(term) {
                best = 4
            } else if fields.fileName.contains(term) {
                best = 3
            } else if fields.text.contains(term) {
                best = 1
            } else {
                return nil
            }
            total += best
        }
        return total
    }

    private static func startsWord(_ index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return true }
        let before = text[text.index(before: index)]
        return !(before.isLetter || before.isNumber)
    }

    /// The place to quote for the first word that the title, authors and year don't show.
    static func hit(in entry: LibraryEntry, terms: [String]) -> LibraryHit? {
        let fields = entry.search
        guard let term = terms.first(where: {
            !fields.title.contains($0) && !fields.authors.contains($0) && fields.year != $0
        }) else { return nil }
        if fields.collections.contains(term) {
            let name = entry.item.collections.first { LibrarySearchFields.fold($0).contains(term) } ?? ""
            return LibraryHit(source: .collection, snippet: name)
        }
        if fields.notes.contains(term), let quote = snippet(of: term, in: entry.noteText) {
            return LibraryHit(source: .notes, snippet: quote)
        }
        if fields.fileName.contains(term) {
            return LibraryHit(source: .fileName, snippet: entry.item.fileName)
        }
        guard let quote = snippet(of: term, in: entry.item.text ?? "") else { return nil }
        return LibraryHit(source: .text, snippet: quote)
    }

    static func snippet(of term: String, in text: String, before: Int = 24, after: Int = 90) -> String? {
        guard let range = text.range(of: term, options: LibrarySearchFields.options) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
        let body = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + body + (end < text.endIndex ? "…" : "")
    }

    /// Where the search words stand in a line on screen, for marking them.
    static func highlights(of terms: [String], in text: String) -> [NSRange] {
        let source = text as NSString
        var ranges: [NSRange] = []
        for term in terms where !term.isEmpty {
            var from = 0
            while from < source.length {
                let found = source.range(of: term, options: LibrarySearchFields.options,
                                         range: NSRange(location: from, length: source.length - from))
                guard found.location != NSNotFound, found.length > 0 else { break }
                ranges.append(found)
                from = NSMaxRange(found)
            }
        }
        return ranges
    }
}
