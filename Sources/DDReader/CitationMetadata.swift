import AppKit
import Foundation
import PDFKit

protocol CitationTransport: Sendable {
    func get(_ url: URL) async throws -> Data
}

enum CitationTransportError: Error, Equatable, Sendable {
    case http(Int)
    case malformed
}

struct URLSessionCitationTransport: CitationTransport {
    private let session: URLSession

    init(timeout: TimeInterval = 6) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
    }

    func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("DDReader/1.8 (https://github.com/Staninbui/dd-reader)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw CitationTransportError.http(http.statusCode)
        }
        return data
    }
}

enum CrossrefParser {
    private struct Envelope: Decodable {
        let message: Message?
    }

    private struct Message: Decodable {
        struct Author: Decodable {
            let given: String?
            let family: String?
            let name: String?
        }

        struct DateField: Decodable {
            let dateParts: [[Int]]?

            enum CodingKeys: String, CodingKey {
                case dateParts = "date-parts"
            }
        }

        let type: String?
        let title: [String]?
        let author: [Author]?
        let publishedPrint: DateField?
        let publishedOnline: DateField?
        let issued: DateField?
        let created: DateField?
        let containerTitle: [String]?
        let publisher: String?
        let volume: String?
        let issue: String?
        let page: String?
        let doi: String?
        let url: String?

        enum CodingKeys: String, CodingKey {
            case type, title, author, issued, created, publisher, volume, issue, page
            case publishedPrint = "published-print"
            case publishedOnline = "published-online"
            case containerTitle = "container-title"
            case doi = "DOI"
            case url = "URL"
        }
    }

    static func parse(data: Data) throws -> CitationMetadata? {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw CitationTransportError.malformed
        }
        guard let message = envelope.message else {
            throw CitationTransportError.malformed
        }

        let entryKind = mapType(message.type)
        let title = message.title?
            .map(cleanInlineMarkup)
            .first(where: { !$0.isEmpty })

        let authors: [String] = (message.author ?? []).compactMap { author in
            let given = author.given.map(cleanInlineMarkup) ?? ""
            let family = author.family.map(cleanInlineMarkup) ?? ""
            let combined = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
            if !combined.isEmpty { return combined }
            let org = author.name.map(cleanInlineMarkup) ?? ""
            return org.isEmpty ? nil : org
        }

        let year = [message.publishedPrint, message.publishedOnline, message.issued, message.created]
            .compactMap { $0?.dateParts?.first?.first }
            .first(where: { (1000...9999).contains($0) })

        let container = message.containerTitle?
            .map(cleanInlineMarkup)
            .first(where: { !$0.isEmpty })

        let libraryKind: LibraryKind = entryKind == .book ? .book : .paper
        let journal = entryKind == .inproceedings ? nil : container
        let booktitle = entryKind == .inproceedings ? container : nil

        let metadata = CitationMetadata(
            title: title,
            authors: authors,
            year: year,
            kind: libraryKind,
            entryKind: entryKind,
            journal: journal,
            booktitle: booktitle,
            publisher: nonEmpty(message.publisher.map(cleanInlineMarkup)),
            volume: nonEmpty(message.volume.map(cleanInlineMarkup)),
            number: nonEmpty(message.issue.map(cleanInlineMarkup)),
            pages: nonEmpty(message.page.map(cleanInlineMarkup)),
            doi: nonEmpty(message.doi),
            arxivID: nil,
            url: nonEmpty(message.url)
        )

        let hasAny = metadata.title != nil || !metadata.authors.isEmpty || metadata.year != nil
            || metadata.journal != nil || metadata.booktitle != nil || metadata.doi != nil
        return hasAny ? metadata : nil
    }

    private static func mapType(_ raw: String?) -> CitationSourceKind {
        switch raw?.lowercased() {
        case "journal-article": .article
        case "proceedings-article": .inproceedings
        case "book", "monograph", "edited-book", "reference-book": .book
        default: .misc
        }
    }

    static func cleanInlineMarkup(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let decoded = WiktionaryParser.decodeEntities(stripped)
        return DocumentIdentity.squeeze(decoded)
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

enum ArXivParser {
    private final class Delegate: NSObject, XMLParserDelegate {
        var inEntry = false
        var inAuthor = false
        var currentElement = ""
        var currentText = ""

        var isErrorEntry = false
        var entryID: String?
        var title: String?
        var authors: [String] = []
        var year: Int?
        var doi: String?
        var journalRef: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = (qName?.isEmpty == false ? qName! : elementName).lowercased()
            currentElement = name
            currentText = ""
            if name == "entry" || name.hasSuffix(":entry") {
                inEntry = true
                entryID = nil
                title = nil
                authors = []
                year = nil
                doi = nil
                journalRef = nil
            } else if inEntry && (name == "author" || name.hasSuffix(":author")) {
                inAuthor = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            currentText += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = (qName?.isEmpty == false ? qName! : elementName).lowercased()
            let trimmed = DocumentIdentity.squeeze(WiktionaryParser.decodeEntities(currentText))
            if inEntry {
                if name == "entry" || name.hasSuffix(":entry") {
                    inEntry = false
                    inAuthor = false
                    parser.abortParsing()
                    return
                }
                if inAuthor {
                    if name == "name" || name.hasSuffix(":name"), !trimmed.isEmpty {
                        authors.append(trimmed)
                    } else if name == "author" || name.hasSuffix(":author") {
                        inAuthor = false
                    }
                } else {
                    switch name {
                    case "id":
                        if trimmed.contains("arxiv.org/api/errors") {
                            isErrorEntry = true
                        } else if !trimmed.isEmpty {
                            entryID = trimmed
                        }
                    case "title":
                        if !trimmed.isEmpty {
                            title = CrossrefParser.cleanInlineMarkup(trimmed)
                        }
                    case "published":
                        if trimmed.count >= 4, let parsedYear = Int(trimmed.prefix(4)), (1900...9999).contains(parsedYear) {
                            year = parsedYear
                        }
                    case "arxiv:doi", "doi":
                        if !trimmed.isEmpty { doi = trimmed }
                    case "arxiv:journal_ref", "journal_ref":
                        if !trimmed.isEmpty { journalRef = trimmed }
                    default:
                        if name.hasSuffix(":doi"), !trimmed.isEmpty {
                            doi = trimmed
                        } else if name.hasSuffix(":journal_ref"), !trimmed.isEmpty {
                            journalRef = trimmed
                        }
                    }
                }
            }
            currentText = ""
            currentElement = ""
        }
    }

    static func parse(data: Data) throws -> CitationMetadata? {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        let ok = parser.parse()
        if !ok && !delegate.isErrorEntry && delegate.title == nil && delegate.authors.isEmpty {
            throw CitationTransportError.malformed
        }
        if delegate.isErrorEntry {
            return nil
        }
        guard delegate.title != nil || !delegate.authors.isEmpty || delegate.year != nil else {
            return nil
        }
        let arxivID = delegate.entryID.flatMap(DocumentIdentity.arXivID(in:))
        return CitationMetadata(
            title: delegate.title,
            authors: delegate.authors,
            year: delegate.year,
            kind: .paper,
            entryKind: delegate.journalRef != nil ? .article : .misc,
            journal: delegate.journalRef,
            doi: delegate.doi,
            arxivID: arxivID,
            url: delegate.entryID
        )
    }
}

enum CitationMetadataMatcher {
    static func isMeaningfulTitle(_ title: String?) -> Bool {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return false
        }
        if DocumentIdentity.isJunk(title: trimmed, fileName: "") {
            return false
        }
        let lowered = trimmed.lowercased()
        if lowered.range(of: #"^(?:arxiv:)?(?:\d{4}\.\d{4,5}|[a-z-]+(?:\.[a-z-]+)?/\d{7})(?:v\d+)?$"#, options: .regularExpression) != nil {
            return false
        }
        return true
    }

    static func isSignificantTitleMismatch(local: String?, online: String?) -> Bool {
        guard isMeaningfulTitle(local),
              let localTitle = local?.trimmingCharacters(in: .whitespacesAndNewlines),
              let onlineTitle = online?.trimmingCharacters(in: .whitespacesAndNewlines),
              !onlineTitle.isEmpty else {
            return false
        }

        let localPlain = foldedAlnum(localTitle)
        let onlinePlain = foldedAlnum(onlineTitle)
        if localPlain.isEmpty || onlinePlain.isEmpty { return false }
        if localPlain == onlinePlain { return false }

        let localTokens = tokens(in: localTitle)
        let onlineTokens = tokens(in: onlineTitle)
        if localTokens.isEmpty || onlineTokens.isEmpty { return false }

        let shorterCount = min(localPlain.count, onlinePlain.count)
        let shorterTokens = min(localTokens.count, onlineTokens.count)
        if (localPlain.contains(onlinePlain) || onlinePlain.contains(localPlain)),
           shorterCount >= 8 || shorterTokens >= 2 {
            return false
        }

        let intersection = localTokens.intersection(onlineTokens).count
        let union = localTokens.union(onlineTokens).count
        guard union > 0 else { return false }
        let jaccard = Double(intersection) / Double(union)
        return jaccard < 0.45
    }

    private static func foldedAlnum(_ text: String) -> String {
        String(LibrarySearchFields.fold(text).filter { $0.isLetter || $0.isNumber })
    }

    private static func tokens(in text: String) -> Set<String> {
        let folded = LibrarySearchFields.fold(text)
        var result: Set<String> = []
        var latinBuffer = ""
        var cjkChars: [Character] = []

        func flushLatin() {
            if !latinBuffer.isEmpty {
                result.insert(latinBuffer)
                latinBuffer = ""
            }
        }

        for char in folded {
            if char.unicodeScalars.contains(where: DocumentIdentity.isCJK) {
                flushLatin()
                cjkChars.append(char)
                result.insert(String(char))
            } else if char.isLetter || char.isNumber {
                latinBuffer.append(char)
            } else {
                flushLatin()
            }
        }
        flushLatin()

        if cjkChars.count >= 2 {
            for index in 0..<(cjkChars.count - 1) {
                result.insert(String([cjkChars[index], cjkChars[index + 1]]))
            }
        }
        return result
    }
}

enum CitationMismatchChoice: Equatable, Sendable {
    case useOnline
    case keepLocal
    case cancel
}

@MainActor
final class CitationMismatchPrompt {
    let alert: NSAlert

    init(localTitle: String, onlineTitle: String) {
        let alert = NSAlert()
        alert.messageText = tr("联网查到的标题和本机认出的不一样")
        alert.informativeText = tr("本机标题：\(localTitle)\n联网标题：\(onlineTitle)\n\n要使用联网查到的作者、年份和标题吗？")
        alert.addButton(withTitle: tr("使用联网结果"))
        alert.addButton(withTitle: tr("仍用本机结果"))
        alert.addButton(withTitle: tr("取消"))
        self.alert = alert
    }

    func run(in window: NSWindow?) async -> CitationMismatchChoice {
        let response: NSApplication.ModalResponse
        if let window, window.isVisible {
            response = await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) { reply in
                    continuation.resume(returning: reply)
                }
            }
        } else {
            response = alert.runModal()
        }
        switch response {
        case .alertFirstButtonReturn: return .useOnline
        case .alertSecondButtonReturn: return .keepLocal
        default: return .cancel
        }
    }
}

struct CitationResolutionOutcome: Equatable, Sendable {
    var metadata: CitationMetadata
    var usedOnline: Bool
    var cancelled: Bool
    var fallbackNotice: String?
}

struct CitationLockedFields: Equatable, Sendable {
    var title = false
    var authors = false
    var year = false
    var kind = false
}

@MainActor
final class CitationLookupService {
    private let transport: any CitationTransport
    private let online: OnlineAccess
    private var cache: [String: CitationMetadata] = [:]

    init(transport: any CitationTransport = URLSessionCitationTransport(), online: OnlineAccess = .shared) {
        self.transport = transport
        self.online = online
    }

    func resolve(
        local: CitationMetadata,
        lockedFields: CitationLockedFields = CitationLockedFields(),
        confirmMismatch: @MainActor (String, String) async -> CitationMismatchChoice
    ) async -> CitationResolutionOutcome {
        guard online.isEnabled(.citationLookup) else {
            return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: false, fallbackNotice: nil)
        }

        let doi = local.doi?.trimmingCharacters(in: .whitespacesAndNewlines)
        let arxivID = local.arxivID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDOI = doi?.isEmpty == false ? doi : nil
        let cleanArXiv = arxivID?.isEmpty == false ? arxivID : nil

        guard cleanDOI != nil || cleanArXiv != nil else {
            return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: false, fallbackNotice: nil)
        }

        var fetched: CitationMetadata?
        var attempted = false
        var failed = false

        if let cleanDOI {
            if Task.isCancelled {
                return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
            }
            attempted = true
            let cacheKey = "doi:\(cleanDOI.lowercased())"
            if let cached = cache[cacheKey] {
                fetched = cached
            } else if let url = crossrefURL(for: cleanDOI) {
                do {
                    let data = try await transport.get(url)
                    if Task.isCancelled {
                        return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
                    }
                    if let parsed = try CrossrefParser.parse(data: data) {
                        storeInCache(parsed, forKey: cacheKey)
                        fetched = parsed
                    } else {
                        failed = true
                    }
                } catch {
                    if Task.isCancelled || Self.isCancellationError(error) {
                        return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
                    }
                    failed = true
                }
            } else {
                failed = true
            }
        }

        if fetched == nil, let cleanArXiv {
            if Task.isCancelled {
                return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
            }
            attempted = true
            let cacheKey = "arxiv:\(cleanArXiv.lowercased())"
            if let cached = cache[cacheKey] {
                fetched = cached
                failed = false
            } else if let url = arXivURL(for: cleanArXiv) {
                do {
                    let data = try await transport.get(url)
                    if Task.isCancelled {
                        return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
                    }
                    if let parsed = try ArXivParser.parse(data: data) {
                        storeInCache(parsed, forKey: cacheKey)
                        fetched = parsed
                        failed = false
                    } else {
                        failed = true
                    }
                } catch {
                    if Task.isCancelled || Self.isCancellationError(error) {
                        return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
                    }
                    failed = true
                }
            } else {
                failed = true
            }
        }

        if Task.isCancelled {
            return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
        }

        guard let remote = fetched else {
            let notice = (attempted && failed) || attempted ? tr("未能联网补全，已复制本机信息") : nil
            return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: false, fallbackNotice: notice)
        }

        if CitationMetadataMatcher.isSignificantTitleMismatch(local: local.title, online: remote.title) {
            guard !Task.isCancelled else {
                return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
            }
            let choice = await confirmMismatch(local.title ?? "", remote.title ?? "")
            guard !Task.isCancelled else {
                return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
            }
            switch choice {
            case .cancel:
                return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: true, fallbackNotice: nil)
            case .keepLocal:
                return CitationResolutionOutcome(metadata: local, usedOnline: false, cancelled: false, fallbackNotice: nil)
            case .useOnline:
                let merged = merge(local: local, remote: remote, lockedFields: CitationLockedFields(), preferOnlineCore: true)
                return CitationResolutionOutcome(metadata: merged, usedOnline: true, cancelled: false, fallbackNotice: nil)
            }
        }

        let merged = merge(local: local, remote: remote, lockedFields: lockedFields, preferOnlineCore: false)
        return CitationResolutionOutcome(metadata: merged, usedOnline: true, cancelled: false, fallbackNotice: nil)
    }

    private static func isCancellationError(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private func storeInCache(_ metadata: CitationMetadata, forKey key: String) {
        if cache.count >= 256 {
            cache.removeAll()
        }
        cache[key] = metadata
    }

    private func merge(
        local: CitationMetadata,
        remote: CitationMetadata,
        lockedFields: CitationLockedFields,
        preferOnlineCore: Bool
    ) -> CitationMetadata {
        func pick(_ first: String?, _ second: String?) -> String? {
            if let f = first?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty { return f }
            if let s = second?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
            return nil
        }

        let resolvedTitle: String?
        if preferOnlineCore {
            resolvedTitle = pick(remote.title, local.title)
        } else if lockedFields.title {
            resolvedTitle = local.title
        } else if CitationMetadataMatcher.isMeaningfulTitle(local.title) {
            resolvedTitle = local.title
        } else {
            resolvedTitle = pick(remote.title, local.title)
        }

        let resolvedAuthors: [String]
        if preferOnlineCore {
            resolvedAuthors = !remote.authors.isEmpty ? remote.authors : local.authors
        } else if lockedFields.authors {
            resolvedAuthors = local.authors
        } else {
            resolvedAuthors = !local.authors.isEmpty ? local.authors : remote.authors
        }

        let resolvedYear: Int?
        if preferOnlineCore {
            resolvedYear = remote.year ?? local.year
        } else if lockedFields.year {
            resolvedYear = local.year
        } else {
            resolvedYear = local.year ?? remote.year
        }

        let resolvedKind = lockedFields.kind ? local.kind : local.kind
        let resolvedEntryKind: CitationSourceKind? = (remote.entryKind == .misc && (lockedFields.kind || local.kind == .book))
            ? local.entryKind
            : (remote.entryKind ?? local.entryKind)

        return CitationMetadata(
            title: resolvedTitle,
            authors: resolvedAuthors,
            year: resolvedYear,
            kind: resolvedKind,
            entryKind: resolvedEntryKind,
            journal: pick(local.journal, remote.journal),
            booktitle: pick(local.booktitle, remote.booktitle),
            publisher: pick(local.publisher, remote.publisher),
            volume: pick(local.volume, remote.volume),
            number: pick(local.number, remote.number),
            pages: pick(local.pages, remote.pages),
            doi: pick(local.doi, remote.doi),
            arxivID: pick(local.arxivID, remote.arxivID),
            url: pick(local.url, remote.url)
        )
    }

    private func crossrefURL(for doi: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        guard let encoded = doi.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "https://api.crossref.org/works/\(encoded)")
    }

    private func arXivURL(for id: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "export.arxiv.org"
        components.path = "/api/query"
        components.queryItems = [URLQueryItem(name: "id_list", value: id)]
        return components.url
    }
}

enum CitationMetadataExtractor {
    struct LocalExtraction: Sendable {
        let metadata: CitationMetadata
        let lockedFields: CitationLockedFields
        let hasUsableMetadata: Bool
    }

    struct FileExtraction: Sendable {
        let facts: DocumentFacts?
        let doi: String?
        let arxivID: String?
        let readable: Bool
    }

    static func pageZeroIdentifiers(in pdf: PDFDocument?, fileName: String) -> (doi: String?, arxivID: String?) {
        let nameArXiv = DocumentIdentity.arXivID(in: LibraryItem.nameWithoutExtension(fileName))
        guard let pdf, !pdf.isLocked, pdf.pageCount > 0, let page0 = pdf.page(at: 0) else {
            return (nil, nameArXiv)
        }

        let attributes = pdf.documentAttributes ?? [:]
        var attributeStrings: [String] = []
        for key in [
            PDFDocumentAttribute.titleAttribute,
            PDFDocumentAttribute.authorAttribute,
            PDFDocumentAttribute.subjectAttribute,
            PDFDocumentAttribute.keywordsAttribute
        ] {
            if let s = attributes[key] as? String {
                attributeStrings.append(s)
            } else if let list = attributes[key] as? [String] {
                attributeStrings.append(contentsOf: list)
            }
        }

        let rawPage0 = page0.string ?? ""
        let linesPage0 = page0.rotation == 0 ? LibraryFiles.lines(of: page0, box: page0.bounds(for: .cropBox)).map(\.text).joined(separator: "\n") : ""

        let candidates = [rawPage0, linesPage0] + attributeStrings
        var foundDOI: String?
        var foundArXiv: String?

        for text in candidates {
            if foundDOI == nil {
                foundDOI = DocumentIdentity.doi(in: text)
            }
            if foundArXiv == nil {
                foundArXiv = DocumentIdentity.arXivID(in: text)
            }
            if foundDOI != nil && foundArXiv != nil { break }
        }
        return (foundDOI, foundArXiv ?? nameArXiv)
    }

    static func facts(of pdf: PDFDocument) -> DocumentFacts? {
        guard !pdf.isLocked, pdf.pageCount > 0, let first = pdf.page(at: 0) else { return nil }
        let attributes = pdf.documentAttributes ?? [:]
        var facts = DocumentFacts(pageCount: pdf.pageCount)
        facts.metaTitle = attributes[PDFDocumentAttribute.titleAttribute] as? String
        facts.metaAuthor = attributes[PDFDocumentAttribute.authorAttribute] as? String
        if let made = attributes[PDFDocumentAttribute.creationDateAttribute] as? Date {
            facts.metaYear = Calendar(identifier: .gregorian).component(.year, from: made)
        }
        let box = first.bounds(for: .cropBox)
        let size = first.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        facts.landscape = size.width > size.height * 1.15
        facts.hasForm = first.annotations.contains { $0.type == "Widget" || $0.type == PDFAnnotationSubtype.widget.rawValue }
        for index in 0..<min(pdf.pageCount, pdf.pageCount >= 100 ? 6 : 3) where facts.earlyText.count < 12_000 {
            guard let page = pdf.page(at: index) else { continue }
            let raw = page.string ?? ""
            let lines = page.rotation == 0 ? LibraryFiles.lines(of: page, box: page.bounds(for: .cropBox)) : []
            if index == 0 {
                facts.lines = PageLine.topDown(lines)
                if let id = DocumentIdentity.arXivID(in: raw) { facts.earlyText = "arXiv:\(id)\n" }
            }
            facts.earlyText += LibraryFiles.text(of: lines, raw: raw) + "\n"
        }
        return facts
    }

    @MainActor
    static func extractFromOpenDocument(
        document: PDFDocument?,
        fileName: String,
        item: LibraryItem?
    ) -> LocalExtraction {
        let ids = pageZeroIdentifiers(in: document, fileName: fileName)
        let needsIdentity = item == nil || (item?.indexVersion ?? 0) < LibraryStore.indexVersion
        let identity = (needsIdentity ? document.flatMap(facts(of:)).map { DocumentIdentity.identify($0, fileName: fileName) } : nil)

        let locked = CitationLockedFields(
            title: item?.ownTitle != nil,
            authors: item?.ownAuthors != nil,
            year: item?.ownYear != nil,
            kind: item?.ownKind != nil
        )

        let title = item?.ownTitle
            ?? ((item?.indexVersion ?? 0) >= LibraryStore.indexVersion ? item?.title : (item?.title ?? identity?.title))
        let authors: [String]
        if let ownAuthors = item?.ownAuthors {
            authors = ownAuthors
        } else if let item, item.indexVersion >= LibraryStore.indexVersion {
            authors = item.authors
        } else if let item, !item.authors.isEmpty {
            authors = item.authors
        } else {
            authors = identity?.authors ?? []
        }

        let year = item?.ownYear
            ?? ((item?.indexVersion ?? 0) >= LibraryStore.indexVersion ? item?.year : (item?.year ?? identity?.year))
        let kind = item?.ownKind
            ?? ((item?.indexVersion ?? 0) >= LibraryStore.indexVersion ? item?.kind : (identity?.kind ?? item?.kind))
            ?? .paper

        let metadata = CitationMetadata(
            title: title,
            authors: authors,
            year: year,
            kind: kind,
            doi: ids.doi,
            arxivID: ids.arxivID
        )
        return LocalExtraction(metadata: metadata, lockedFields: locked, hasUsableMetadata: true)
    }

    nonisolated static func extractFromFile(url: URL, fileName: String) -> FileExtraction {
        let nameArXiv = DocumentIdentity.arXivID(in: LibraryItem.nameWithoutExtension(fileName))
        guard LibraryFiles.isOnThisMac(url),
              let pdf = PDFDocument(url: url),
              !pdf.isLocked,
              pdf.pageCount > 0 else {
            return FileExtraction(facts: nil, doi: nil, arxivID: nameArXiv, readable: false)
        }
        let ids = pageZeroIdentifiers(in: pdf, fileName: fileName)
        let facts = Self.facts(of: pdf)
        return FileExtraction(facts: facts, doi: ids.doi, arxivID: ids.arxivID, readable: true)
    }

    @MainActor
    static func mergeLibraryItem(_ item: LibraryItem, fileExtraction: FileExtraction) -> LocalExtraction {
        let locked = CitationLockedFields(
            title: item.ownTitle != nil,
            authors: item.ownAuthors != nil,
            year: item.ownYear != nil,
            kind: item.ownKind != nil
        )

        let needsIdentity = item.indexVersion < LibraryStore.indexVersion
        let identity = needsIdentity ? fileExtraction.facts.map { DocumentIdentity.identify($0, fileName: item.fileName) } : nil

        let title = item.ownTitle
            ?? (item.indexVersion >= LibraryStore.indexVersion ? item.title : (item.title ?? identity?.title))
        let authors: [String]
        if let ownAuthors = item.ownAuthors {
            authors = ownAuthors
        } else if item.indexVersion >= LibraryStore.indexVersion {
            authors = item.authors
        } else if !item.authors.isEmpty {
            authors = item.authors
        } else {
            authors = identity?.authors ?? []
        }

        let year = item.ownYear
            ?? (item.indexVersion >= LibraryStore.indexVersion ? item.year : (item.year ?? identity?.year))
        let kind = item.ownKind
            ?? (item.indexVersion >= LibraryStore.indexVersion ? item.kind : (identity?.kind ?? item.kind))

        let usable = fileExtraction.readable
            || item.ownTitle != nil
            || item.title != nil
            || !authors.isEmpty
            || year != nil
            || fileExtraction.arxivID != nil
            || DocumentIdentity.isMeaningful(fileName: LibraryItem.nameWithoutExtension(item.fileName))

        let metadata = CitationMetadata(
            title: title,
            authors: authors,
            year: year,
            kind: kind,
            doi: fileExtraction.doi,
            arxivID: fileExtraction.arxivID
        )
        return LocalExtraction(metadata: metadata, lockedFields: locked, hasUsableMetadata: usable)
    }
}
