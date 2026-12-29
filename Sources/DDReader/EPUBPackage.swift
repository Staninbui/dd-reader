import Foundation

struct EPUBChapter: Equatable, Sendable {
    let spineIndex: Int
    let id: String
    let archivePath: String
    let mediaType: String
    let title: String
    let fragment: String?
}

struct EPUBTOCItem: Equatable, Sendable {
    let title: String
    let spineIndex: Int
    let fragment: String?
    let archivePath: String
}

final class EPUBBook: Sendable {
    let id: UUID
    let url: URL
    let title: String
    let displayTitle: String
    let authors: [String]
    let languageHint: String?
    let opfPath: String
    let chapters: [EPUBChapter]
    let toc: [EPUBTOCItem]
    let archive: EPUBArchive?

    static let placeholder = EPUBBook()

    private init() {
        self.id = UUID()
        self.url = URL(fileURLWithPath: "/dev/null")
        self.title = ""
        self.displayTitle = ""
        self.authors = []
        self.languageHint = nil
        self.opfPath = ""
        self.chapters = []
        self.toc = []
        self.archive = nil
    }

    init(url: URL) throws {
        let archive = try EPUBArchive(url: url)

        // 1. DRM / encryption checks
        if archive.contains("META-INF/rights.xml") || archive.contains("META-INF/license.lcpl") {
            throw EPUBError.encrypted
        }
        var encryptedURIs: [String] = []
        if let encEntry = archive.entry(for: "META-INF/encryption.xml") {
            let encData = try archive.readData(for: encEntry)
            encryptedURIs = try Self.parseEncryptionXML(encData)
        }

        // 2. Legacy Apple fixed-layout check
        if let ibooksEntry = archive.entry(for: "META-INF/com.apple.ibooks.display-options.xml") {
            let ibooksData = try archive.readData(for: ibooksEntry)
            if Self.isAppleFixedLayout(ibooksData) {
                throw EPUBError.fixedLayout
            }
        }

        // 3. Container -> OPF path
        let containerData = try archive.readData(for: "META-INF/container.xml")
        let opfPath = try Self.parseContainerXML(containerData)
        let opfData = try archive.readData(for: opfPath)
        let opf = try Self.parseOPFXML(opfData, opfPath: opfPath)

        if opf.isFixedLayout {
            throw EPUBError.fixedLayout
        }

        // 4. Validate spine items & filter readable HTML/XHTML chapters
        var spineChapters: [EPUBChapter] = []
        var pathToSpineIndex: [String: Int] = [:]
        var allSpinePaths: Set<String> = []

        for itemref in opf.spine {
            if itemref.isFixedLayout {
                throw EPUBError.fixedLayout
            }
            guard let manifestItem = opf.manifest[itemref.idref],
                  let resolved = manifestItem.resolvedPath else {
                throw EPUBError.corrupt
            }
            allSpinePaths.insert(resolved)
            let baseType = manifestItem.mediaType
                .split(separator: ";", maxSplits: 1)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
            guard baseType == "application/xhtml+xml" || baseType == "text/html" else {
                continue
            }
            // Eagerly read and verify CRC/inflate bounds for readable spine chapters.
            _ = try archive.readData(for: resolved)
            let spineIndex = spineChapters.count
            if pathToSpineIndex[resolved] == nil {
                pathToSpineIndex[resolved] = spineIndex
            }
            spineChapters.append(EPUBChapter(
                spineIndex: spineIndex,
                id: manifestItem.id,
                archivePath: resolved,
                mediaType: baseType,
                title: "",
                fragment: nil
            ))
        }

        // 5. Verify encryption.xml targets only non-spine font resources
        if !encryptedURIs.isEmpty {
            let manifestByPath = Dictionary(
                opf.manifest.values.compactMap { item -> (String, OPFManifestItem)? in
                    guard let p = item.resolvedPath else { return nil }
                    return (p, item)
                },
                uniquingKeysWith: { first, _ in first }
            )
            for uri in encryptedURIs {
                let decoded = uri.removingPercentEncoding ?? uri
                guard let normalized = EPUBArchive.normalizePath(decoded), !normalized.isEmpty else {
                    throw EPUBError.encrypted
                }
                if allSpinePaths.contains(normalized) {
                    throw EPUBError.encrypted
                }
                if let item = manifestByPath[normalized] {
                    if !Self.isFontMediaType(item.mediaType, path: normalized) {
                        throw EPUBError.encrypted
                    }
                } else if !Self.hasFontExtension(normalized) {
                    throw EPUBError.encrypted
                }
            }
        }

        if spineChapters.isEmpty {
            throw EPUBError.empty
        }

        // 6. Parse TOC (EPUB 3 Nav -> EPUB 2 NCX -> spine fallback)
        var parsedTOC: [EPUBTOCItem] = []
        if let navItem = opf.manifest.values.first(where: { $0.properties.contains("nav") }),
           let navPath = navItem.resolvedPath,
           let navData = try? archive.readData(for: navPath) {
            parsedTOC = Self.parseNavTOC(navData, navPath: navPath, pathToSpineIndex: pathToSpineIndex)
        }
        if parsedTOC.isEmpty {
            let ncxItem = opf.spineTocID.flatMap { opf.manifest[$0] }
                ?? opf.manifest.values.first(where: { $0.mediaType.lowercased() == "application/x-dtbncx+xml" })
            if let ncxItem, let ncxPath = ncxItem.resolvedPath,
               let ncxData = try? archive.readData(for: ncxPath) {
                parsedTOC = Self.parseNCXTOC(ncxData, ncxPath: ncxPath, pathToSpineIndex: pathToSpineIndex)
            }
        }

        var firstTitleBySpine: [Int: String] = [:]
        for item in parsedTOC where firstTitleBySpine[item.spineIndex] == nil {
            firstTitleBySpine[item.spineIndex] = item.title
        }

        let finalChapters = spineChapters.enumerated().map { idx, ch in
            let fallbackTitle = tr("第 \(idx + 1) 章")
            let resolvedTitle = firstTitleBySpine[idx] ?? fallbackTitle
            return EPUBChapter(
                spineIndex: ch.spineIndex,
                id: ch.id,
                archivePath: ch.archivePath,
                mediaType: ch.mediaType,
                title: resolvedTitle,
                fragment: ch.fragment
            )
        }

        if parsedTOC.isEmpty {
            parsedTOC = finalChapters.map {
                EPUBTOCItem(title: $0.title, spineIndex: $0.spineIndex, fragment: nil, archivePath: $0.archivePath)
            }
        }

        let fallbackName = url.deletingPathExtension().lastPathComponent
        let cleanTitle = opf.title.trimmingCharacters(in: .whitespacesAndNewlines)

        self.id = UUID()
        self.url = url
        self.title = cleanTitle
        self.displayTitle = cleanTitle.isEmpty ? fallbackName : cleanTitle
        self.authors = opf.authors
        self.languageHint = Self.normalizeLanguageHint(opf.language)
        self.opfPath = opfPath
        self.chapters = finalChapters
        self.toc = parsedTOC
        self.archive = archive
    }

    func chapterIndex(forArchivePath path: String) -> Int? {
        chapters.first(where: { $0.archivePath == path })?.spineIndex
    }

    // MARK: - Helpers

    private static let allowedFontAlgorithms: Set<String> = [
        "http://www.idpf.org/2008/embedding",
        "http://ns.adobe.com/pdf/enc#embed"
    ]

    private static func isFontMediaType(_ mediaType: String, path: String) -> Bool {
        let lower = mediaType.lowercased()
        if lower.hasPrefix("font/") || lower.hasPrefix("application/font") || lower.hasPrefix("application/x-font") || lower == "application/vnd.ms-opentype" {
            return true
        }
        return hasFontExtension(path)
    }

    private static func hasFontExtension(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["otf", "ttf", "woff", "woff2", "eot"].contains(ext)
    }

    static func normalizeLanguageHint(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased().replacingOccurrences(of: "_", with: "-")
        if lower == "ja" || lower.hasPrefix("ja-") { return "ja" }
        if lower.hasPrefix("zh") {
            if lower.contains("hant") || lower.hasSuffix("-tw") || lower.hasSuffix("-hk") || lower.hasSuffix("-mo") {
                return "zh-Hant"
            }
            return "zh-Hans"
        }
        return lower.split(separator: "-").first.map(String.init) ?? lower
    }

    private static func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...])
        }
        return elementName
    }

    // MARK: - XML Parsers

    private static func parseEncryptionXML(_ data: Data) throws -> [String] {
        let delegate = EncryptionXMLDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), !delegate.failed else {
            throw EPUBError.encrypted
        }
        for entry in delegate.entries {
            guard let algo = entry.algorithm, allowedFontAlgorithms.contains(algo),
                  let uri = entry.uri, !uri.isEmpty else {
                throw EPUBError.encrypted
            }
        }
        return delegate.entries.compactMap(\.uri)
    }

    private static func isAppleFixedLayout(_ data: Data) -> Bool {
        let delegate = AppleDisplayOptionsDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.isFixedLayout
    }

    private static func parseContainerXML(_ data: Data) throws -> String {
        let delegate = ContainerXMLDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), let path = delegate.opfPath,
              let normalized = EPUBArchive.normalizePath(path.removingPercentEncoding ?? path),
              !normalized.isEmpty else {
            throw EPUBError.corrupt
        }
        return normalized
    }

    private struct OPFManifestItem {
        let id: String
        let href: String
        let mediaType: String
        let properties: Set<String>
        let resolvedPath: String?
    }

    private struct OPFSpineItem {
        let idref: String
        let isFixedLayout: Bool
    }

    private struct ParsedOPF {
        let title: String
        let authors: [String]
        let language: String?
        let isFixedLayout: Bool
        let manifest: [String: OPFManifestItem]
        let spine: [OPFSpineItem]
        let spineTocID: String?
    }

    private static func parseOPFXML(_ data: Data, opfPath: String) throws -> ParsedOPF {
        let delegate = OPFXMLDelegate(opfPath: opfPath)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.sawPackage else {
            throw EPUBError.corrupt
        }
        return ParsedOPF(
            title: delegate.title,
            authors: delegate.authors,
            language: delegate.language,
            isFixedLayout: delegate.isFixedLayout,
            manifest: delegate.manifest,
            spine: delegate.spine,
            spineTocID: delegate.spineTocID
        )
    }

    private static func parseNavTOC(_ data: Data, navPath: String, pathToSpineIndex: [String: Int]) -> [EPUBTOCItem] {
        let delegate = NavXMLDelegate(navPath: navPath, pathToSpineIndex: pathToSpineIndex)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.preferredItems
    }

    private static func parseNCXTOC(_ data: Data, ncxPath: String, pathToSpineIndex: [String: Int]) -> [EPUBTOCItem] {
        let delegate = NCXXMLDelegate(ncxPath: ncxPath, pathToSpineIndex: pathToSpineIndex)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.items
    }

    // MARK: - XMLParser Delegates

    private final class EncryptionXMLDelegate: NSObject, XMLParserDelegate {
        struct Item {
            var algorithm: String?
            var uri: String?
        }

        var entries: [Item] = []
        var failed = false
        private var current: Item?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = EPUBBook.localName(elementName)
            switch local {
            case "EncryptedData":
                current = Item()
            case "EncryptionMethod":
                current?.algorithm = attributeDict["Algorithm"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            case "CipherReference":
                current?.uri = attributeDict["URI"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if EPUBBook.localName(elementName) == "EncryptedData", let item = current {
                entries.append(item)
                current = nil
            }
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            failed = true
        }
    }

    private final class AppleDisplayOptionsDelegate: NSObject, XMLParserDelegate {
        var isFixedLayout = false
        private var inFixedLayoutOption = false
        private var buffer = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if EPUBBook.localName(elementName) == "option",
               attributeDict["name"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "fixed-layout" {
                inFixedLayoutOption = true
                buffer = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inFixedLayoutOption {
                buffer += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if inFixedLayoutOption && EPUBBook.localName(elementName) == "option" {
                if buffer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true" {
                    isFixedLayout = true
                }
                inFixedLayoutOption = false
                buffer = ""
            }
        }
    }

    private final class ContainerXMLDelegate: NSObject, XMLParserDelegate {
        var opfPath: String?
        private var firstPath: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            guard EPUBBook.localName(elementName) == "rootfile",
                  let fullPath = attributeDict["full-path"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !fullPath.isEmpty else { return }
            if firstPath == nil {
                firstPath = fullPath
            }
            let mediaType = attributeDict["media-type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if mediaType == "application/oebps-package+xml" || opfPath == nil {
                opfPath = fullPath
            }
        }
    }

    private final class OPFXMLDelegate: NSObject, XMLParserDelegate {
        let opfPath: String
        var sawPackage = false
        var title = ""
        var authors: [String] = []
        var language: String?
        var isFixedLayout = false
        var manifest: [String: OPFManifestItem] = [:]
        var spine: [OPFSpineItem] = []
        var spineTocID: String?

        private var inMetadata = false
        private var currentElement: String?
        private var currentMetaProperty: String?
        private var buffer = ""

        init(opfPath: String) {
            self.opfPath = opfPath
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = EPUBBook.localName(elementName)
            let qLocal = qName.map { EPUBBook.localName($0) } ?? local
            let name = local.isEmpty ? qLocal : local

            switch name {
            case "package":
                sawPackage = true
            case "metadata":
                inMetadata = true
            case "title", "creator", "language":
                if inMetadata {
                    currentElement = name
                    buffer = ""
                }
            case "meta":
                if inMetadata {
                    if let legacyName = attributeDict["name"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                       legacyName == "fixed-layout",
                       let content = attributeDict["content"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                       content == "true" {
                        isFixedLayout = true
                    }
                    if let prop = attributeDict["property"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                       prop == "rendition:layout" {
                        currentElement = "meta"
                        currentMetaProperty = prop
                        buffer = ""
                    }
                }
            case "item":
                if let id = attributeDict["id"], !id.isEmpty,
                   let href = attributeDict["href"] {
                    let mediaType = attributeDict["media-type"] ?? ""
                    let props = Set((attributeDict["properties"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
                    let resolved = EPUBArchive.resolvePath(href, relativeTo: opfPath)
                    manifest[id] = OPFManifestItem(
                        id: id,
                        href: href,
                        mediaType: mediaType,
                        properties: props,
                        resolvedPath: resolved
                    )
                }
            case "spine":
                spineTocID = attributeDict["toc"]
            case "itemref":
                if let idref = attributeDict["idref"], !idref.isEmpty {
                    let props = Set((attributeDict["properties"] ?? "").split(whereSeparator: \.isWhitespace).map { $0.lowercased() })
                    let fxl = props.contains("rendition:layout-pre-paginated") || props.contains("layout-pre-paginated")
                    spine.append(OPFSpineItem(idref: idref, isFixedLayout: fxl))
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if currentElement != nil {
                buffer += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = EPUBBook.localName(elementName)
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if inMetadata {
                switch name {
                case "metadata":
                    inMetadata = false
                case "title":
                    if title.isEmpty && !trimmed.isEmpty { title = trimmed }
                case "creator":
                    if !trimmed.isEmpty { authors.append(trimmed) }
                case "language":
                    if language == nil && !trimmed.isEmpty { language = trimmed }
                case "meta":
                    if currentMetaProperty == "rendition:layout", trimmed.lowercased() == "pre-paginated" {
                        isFixedLayout = true
                    }
                    currentMetaProperty = nil
                default:
                    break
                }
            }
            if currentElement == name {
                currentElement = nil
                buffer = ""
            }
        }
    }

    private final class NavXMLDelegate: NSObject, XMLParserDelegate {
        let navPath: String
        let pathToSpineIndex: [String: Int]
        var preferredItems: [EPUBTOCItem] { tocNavItems.isEmpty ? firstNavItems : tocNavItems }

        private var tocNavItems: [EPUBTOCItem] = []
        private var firstNavItems: [EPUBTOCItem] = []
        private var navDepth = 0
        private var inTOCNav = false
        private var capturingFirstNav = false
        private var currentHref: String?
        private var linkBuffer = ""

        init(navPath: String, pathToSpineIndex: [String: Int]) {
            self.navPath = navPath
            self.pathToSpineIndex = pathToSpineIndex
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = EPUBBook.localName(elementName).lowercased()
            if local == "nav" {
                navDepth += 1
                let epubType = attributeDict.first(where: { EPUBBook.localName($0.key).lowercased() == "type" })?.value ?? ""
                let tokens = epubType.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
                if tokens.contains("toc") {
                    inTOCNav = true
                } else if firstNavItems.isEmpty {
                    capturingFirstNav = true
                }
            } else if local == "a", (inTOCNav || capturingFirstNav), let href = attributeDict["href"] {
                currentHref = href
                linkBuffer = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if currentHref != nil {
                linkBuffer += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = EPUBBook.localName(elementName).lowercased()
            if local == "a", let href = currentHref {
                let title = linkBuffer.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !title.isEmpty, let resolved = EPUBArchive.resolvePath(href, relativeTo: navPath),
                   let spineIndex = pathToSpineIndex[resolved] {
                    let fragment = href.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init)
                    let item = EPUBTOCItem(title: title, spineIndex: spineIndex, fragment: fragment, archivePath: resolved)
                    if inTOCNav { tocNavItems.append(item) }
                    else if capturingFirstNav { firstNavItems.append(item) }
                }
                currentHref = nil
                linkBuffer = ""
            } else if local == "nav" {
                navDepth = max(0, navDepth - 1)
                if navDepth == 0 {
                    inTOCNav = false
                    capturingFirstNav = false
                }
            }
        }
    }

    private final class NCXXMLDelegate: NSObject, XMLParserDelegate {
        let ncxPath: String
        let pathToSpineIndex: [String: Int]
        var items: [EPUBTOCItem] = []

        private var inNavMap = false
        private var navPointStack: [(title: String, src: String?)] = []
        private var inNavLabel = false
        private var inText = false
        private var textBuffer = ""

        init(ncxPath: String, pathToSpineIndex: [String: Int]) {
            self.ncxPath = ncxPath
            self.pathToSpineIndex = pathToSpineIndex
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = EPUBBook.localName(elementName).lowercased()
            switch local {
            case "navmap":
                inNavMap = true
            case "navpoint":
                if inNavMap {
                    navPointStack.append((title: "", src: nil))
                }
            case "navlabel":
                if !navPointStack.isEmpty { inNavLabel = true }
            case "text":
                if inNavLabel {
                    inText = true
                    textBuffer = ""
                }
            case "content":
                if !navPointStack.isEmpty, let src = attributeDict["src"] {
                    navPointStack[navPointStack.count - 1].src = src
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText {
                textBuffer += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let local = EPUBBook.localName(elementName).lowercased()
            switch local {
            case "text":
                if inText, !navPointStack.isEmpty {
                    let clean = textBuffer.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    if navPointStack[navPointStack.count - 1].title.isEmpty {
                        navPointStack[navPointStack.count - 1].title = clean
                    }
                }
                inText = false
                textBuffer = ""
            case "navlabel":
                inNavLabel = false
            case "navpoint":
                if let finished = navPointStack.popLast(),
                   let src = finished.src,
                   !finished.title.isEmpty,
                   let resolved = EPUBArchive.resolvePath(src, relativeTo: ncxPath),
                   let spineIndex = pathToSpineIndex[resolved] {
                    let fragment = src.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init)
                    items.append(EPUBTOCItem(title: finished.title, spineIndex: spineIndex, fragment: fragment, archivePath: resolved))
                }
            case "navmap":
                inNavMap = false
            default:
                break
            }
        }
    }
}
