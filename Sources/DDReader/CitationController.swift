import AppKit
import PDFKit

@MainActor
final class CitationController: NSObject {
    private weak var reader: Reader?
    private weak var window: ReadingWindow?
    private weak var library: LibraryStore?
    private let service: CitationLookupService
    private let pasteboard: NSPasteboard
    private let confirmMismatchOverride: (@MainActor (String, String) async -> CitationMismatchChoice)?
    private(set) var currentTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    init(
        reader: Reader,
        window: ReadingWindow,
        library: LibraryStore? = nil,
        online: OnlineAccess = .shared,
        transport: any CitationTransport = URLSessionCitationTransport(),
        pasteboard: NSPasteboard = .general,
        confirmMismatch: (@MainActor (String, String) async -> CitationMismatchChoice)? = nil
    ) {
        self.reader = reader
        self.window = window
        self.library = library
        self.service = CitationLookupService(transport: transport, online: online)
        self.pasteboard = pasteboard
        self.confirmMismatchOverride = confirmMismatch
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInvalidation),
            name: .PDFViewDocumentChanged,
            object: reader.view
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInvalidation),
            name: NSWindow.willCloseNotification,
            object: window
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleInvalidation() {
        cancelPendingLookup()
    }

    func cancelPendingLookup() {
        generation &+= 1
        currentTask?.cancel()
        currentTask = nil
    }

    func copyCitationAndSource() {
        guard let reader, let window, !window.showsLibrary, let doc = reader.view.document else { return }
        guard doc.allowsCopying else {
            cancelPendingLookup()
            showNotice(tr("这个 PDF 不允许复制文字"), success: false, inLibrary: false)
            return
        }
        guard let selection = reader.view.currentSelection else { return }
        let cleanedQuote = CitationFormatter.cleanQuote(selection: selection, document: doc)
        guard !cleanedQuote.isEmpty else { return }

        let pages = pageRefs(for: selection, in: doc, reader: reader)
        let capturedFingerprint = reader.currentFingerprint
        let fileName = reader.currentURL?.lastPathComponent ?? reader.currentDisplayName
        let fallbackTitle = LibraryItem.nameWithoutExtension(fileName)
        let libraryItem = capturedFingerprint.flatMap { library?.item(fingerprint: $0) }
        let extraction = CitationMetadataExtractor.extractFromOpenDocument(
            document: doc,
            fileName: fileName,
            item: libraryItem
        )

        cancelPendingLookup()
        generation &+= 1
        let token = generation

        currentTask = Task { @MainActor [weak self, weak doc] in
            guard let self else { return }
            defer {
                if self.generation == token {
                    self.currentTask = nil
                }
            }
            let outcome = await self.service.resolve(
                local: extraction.metadata,
                lockedFields: extraction.lockedFields,
                confirmMismatch: { [weak self, weak doc] localTitle, onlineTitle in
                    guard let self,
                          self.isCurrentDocumentLookup(token: token, document: doc, fingerprint: capturedFingerprint) else {
                        return .cancel
                    }
                    return await self.promptMismatch(localTitle: localTitle, onlineTitle: onlineTitle)
                }
            )
            guard self.isCurrentDocumentLookup(token: token, document: doc, fingerprint: capturedFingerprint),
                  !outcome.cancelled else { return }

            let formatted = CitationFormatter.formatCitation(
                quote: cleanedQuote,
                metadata: outcome.metadata,
                pages: pages,
                fallbackTitle: fallbackTitle
            )
            self.writeToPasteboard(formatted)
            if let fallback = outcome.fallbackNotice {
                self.showNotice(fallback, success: false, inLibrary: false)
            } else {
                self.showNotice(tr("已复制引文和出处"), success: true, inLibrary: false)
            }
        }
    }

    func copyBibTeX() {
        guard let reader, let window, !window.showsLibrary,
              let doc = reader.view.document, !doc.isLocked else { return }

        let capturedFingerprint = reader.currentFingerprint
        let fileName = reader.currentURL?.lastPathComponent ?? reader.currentDisplayName
        let fallbackTitle = LibraryItem.nameWithoutExtension(fileName)
        let libraryItem = capturedFingerprint.flatMap { library?.item(fingerprint: $0) }
        let extraction = CitationMetadataExtractor.extractFromOpenDocument(
            document: doc,
            fileName: fileName,
            item: libraryItem
        )

        cancelPendingLookup()
        generation &+= 1
        let token = generation

        currentTask = Task { @MainActor [weak self, weak doc] in
            guard let self else { return }
            defer {
                if self.generation == token {
                    self.currentTask = nil
                }
            }
            let outcome = await self.service.resolve(
                local: extraction.metadata,
                lockedFields: extraction.lockedFields,
                confirmMismatch: { [weak self, weak doc] localTitle, onlineTitle in
                    guard let self,
                          self.isCurrentDocumentLookup(token: token, document: doc, fingerprint: capturedFingerprint) else {
                        return .cancel
                    }
                    return await self.promptMismatch(localTitle: localTitle, onlineTitle: onlineTitle)
                }
            )
            guard self.isCurrentDocumentLookup(token: token, document: doc, fingerprint: capturedFingerprint),
                  !outcome.cancelled else { return }

            let bibtex = CitationFormatter.formatBibTeX(outcome.metadata, fallbackTitle: fallbackTitle)
            self.writeToPasteboard(bibtex)
            if let fallback = outcome.fallbackNotice {
                self.showNotice(fallback, success: false, inLibrary: false)
            } else {
                self.showNotice(tr("已复制 BibTeX"), success: true, inLibrary: false)
            }
        }
    }

    func copyBibTeX(for item: LibraryItem) {
        guard let window else { return }
        let startingShowsLibrary = window.showsLibrary
        let isMissing = library?.missing.contains(item.id) == true
        let fallbackTitle = LibraryItem.nameWithoutExtension(item.fileName)

        cancelPendingLookup()
        generation &+= 1
        let token = generation

        currentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == token {
                    self.currentTask = nil
                }
            }

            let fileExtraction: CitationMetadataExtractor.FileExtraction
            if !item.path.isEmpty && !isMissing {
                let url = URL(fileURLWithPath: item.path)
                let fileName = item.fileName
                fileExtraction = await LibraryFiles.inBackground {
                    CitationMetadataExtractor.extractFromFile(url: url, fileName: fileName)
                }
            } else {
                let nameArXiv = DocumentIdentity.arXivID(in: LibraryItem.nameWithoutExtension(item.fileName))
                fileExtraction = CitationMetadataExtractor.FileExtraction(
                    facts: nil,
                    doi: nil,
                    arxivID: nameArXiv,
                    readable: false
                )
            }

            guard !Task.isCancelled,
                  self.generation == token,
                  let window = self.window,
                  window.showsLibrary == startingShowsLibrary else { return }

            let local = CitationMetadataExtractor.mergeLibraryItem(item, fileExtraction: fileExtraction)
            guard local.hasUsableMetadata else {
                self.showNotice(tr("这个文件现在打不开，无法生成 BibTeX"), success: false, inLibrary: startingShowsLibrary)
                return
            }

            let outcome = await self.service.resolve(
                local: local.metadata,
                lockedFields: local.lockedFields,
                confirmMismatch: { [weak self] localTitle, onlineTitle in
                    guard let self,
                          self.isCurrentLibraryLookup(token: token, startingShowsLibrary: startingShowsLibrary) else {
                        return .cancel
                    }
                    return await self.promptMismatch(localTitle: localTitle, onlineTitle: onlineTitle)
                }
            )
            guard self.isCurrentLibraryLookup(token: token, startingShowsLibrary: startingShowsLibrary),
                  !outcome.cancelled else { return }

            let bibtex = CitationFormatter.formatBibTeX(outcome.metadata, fallbackTitle: fallbackTitle)
            self.writeToPasteboard(bibtex)
            if let fallback = outcome.fallbackNotice {
                self.showNotice(fallback, success: false, inLibrary: startingShowsLibrary)
            } else {
                self.showNotice(tr("已复制 BibTeX"), success: true, inLibrary: startingShowsLibrary)
            }
        }
    }

    private func isCurrentDocumentLookup(token: UInt64, document: PDFDocument?, fingerprint: String?) -> Bool {
        guard !Task.isCancelled,
              generation == token,
              let reader,
              let window,
              !window.showsLibrary,
              let document,
              reader.view.document === document,
              reader.currentFingerprint == fingerprint else {
            return false
        }
        return true
    }

    private func isCurrentLibraryLookup(token: UInt64, startingShowsLibrary: Bool) -> Bool {
        guard !Task.isCancelled,
              generation == token,
              let window,
              window.showsLibrary == startingShowsLibrary else {
            return false
        }
        return true
    }

    private func promptMismatch(localTitle: String, onlineTitle: String) async -> CitationMismatchChoice {
        if let confirmMismatchOverride {
            return await confirmMismatchOverride(localTitle, onlineTitle)
        }
        let prompt = CitationMismatchPrompt(localTitle: localTitle, onlineTitle: onlineTitle)
        return await prompt.run(in: window)
    }

    private func pageRefs(for selection: PDFSelection, in document: PDFDocument, reader: Reader) -> [CitationPageRef] {
        var indices: [Int] = []
        var seen: Set<Int> = []
        for piece in selection.selectionsByLine() {
            guard let page = piece.pages.first, page.document === document else { continue }
            let idx = document.index(for: page)
            if idx != NSNotFound && seen.insert(idx).inserted {
                indices.append(idx)
            }
        }
        for page in selection.pages where page.document === document {
            let idx = document.index(for: page)
            if idx != NSNotFound && seen.insert(idx).inserted {
                indices.append(idx)
            }
        }
        return indices.sorted().compactMap { idx in
            guard let page = document.page(at: idx) else { return nil }
            return CitationPageRef(pageIndex: idx, printedLabel: reader.printedLabel(for: page))
        }
    }

    private func writeToPasteboard(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func showNotice(_ text: String, success: Bool, inLibrary: Bool) {
        if inLibrary {
            window?.contentView?.showNotice(text, success: success, bottom: 24)
        } else {
            reader?.view.showNotice(text, success: success)
        }
    }
}
