import AppKit
import Foundation
import Testing
@testable import DDReader

private func snapshot(_ quote: String, page: Int = 0, label: String? = nil, chapter: String? = nil,
                      y: CGFloat = 700) -> SelectionSnapshot {
    SelectionSnapshot(pageIndex: page, printedPageLabel: label, chapterTitle: chapter,
                      rawQuote: quote, normalizedQuote: quote, prefix: "", suffix: "",
                      lineRects: [CodableRect(CGRect(x: 40, y: y, width: 200, height: 14))],
                      lineRanges: [CodableRange(NSRange(location: 0, length: quote.count))],
                      columnFractionX: 0.3, columnSide: nil)
}

private func note(_ quote: String, thought: String = "", page: Int = 0, label: String? = nil, chapter: String? = nil,
                  translation: String? = nil, translationSource: String? = nil,
                  fingerprint: String = "fp-a", title: String = "Deep Learning.pdf",
                  id: UUID = UUID()) -> ReadingNote {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    return ReadingNote(id: id, documentFingerprint: fingerprint, documentTitle: title, pageCount: 300,
                       source: snapshot(quote, page: page, label: label, chapter: chapter),
                       thought: thought, translation: translation, translationSource: translationSource,
                       createdAt: now, updatedAt: now)
}

private func book(_ notes: [ReadingNote], fingerprint: String = "fp-a", title: String = "Deep Learning") -> NoteExportBook {
    NoteExportBook(fingerprint: fingerprint, title: title, pageCount: 300, notes: notes)
}

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-Obsidian-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite struct ObsidianMarkdownTests {
    @Test func newFileHasFrontMatterTitleAndOwnedBlock() {
        let id = UUID(uuidString: "1A2B3C4D-0000-0000-0000-000000000000")!
        let text = ObsidianMarkdown.document(
            existing: nil,
            book: book([note("Batch size matters.\nUp to a point.", thought: "显存先满。", label: "42",
                             chapter: "Chapter 8\nOptimization", translation: "批量大小很重要。",
                             translationSource: "Apple 翻译", id: id)]),
            includeTranslation: true)
        #expect(text.hasPrefix("---\ntitle: \"Deep Learning\"\nsource: DD Reader\npages: 300\ntags:\n  - dd-reader\n---\n\n# Deep Learning\n\n"))
        #expect(text.contains("<!-- dd-reader:start fingerprint=fp-a -->"))
        #expect(text.contains("### 印刷页 42 · Chapter 8 Optimization\n"))
        #expect(text.contains("> Batch size matters.\n> Up to a point.\n"))
        #expect(text.contains("\n显存先满。\n"))
        #expect(text.contains("**译文**（Apple 翻译）：批量大小很重要。"))
        #expect(text.contains("\n^ddr-1a2b3c4d\n"))
        #expect(text.hasSuffix("<!-- dd-reader:end -->\n"))
    }

    @Test func translationLeftOutWhenSwitchedOff() {
        let text = ObsidianMarkdown.document(existing: nil,
                                             book: book([note("Quote", translation: "译文", translationSource: "Apple 翻译")]),
                                             includeTranslation: false)
        #expect(!text.contains("译文"))
    }

    @Test func pageWithoutPrintedLabelUsesPDFPage() {
        let lines = ObsidianMarkdown.noteLines(note("Quote", page: 6), includeTranslation: true)
        #expect(lines.first == "### PDF 第 7 页")
        // No thought: the quote is followed directly by the block id.
        #expect(lines.last?.hasPrefix("^ddr-") == true)
        #expect(lines[lines.count - 2] == "")
        #expect(lines[lines.count - 3] == "> Quote")
    }

    @Test func reExportReplacesOnlyTheOwnedBlock() {
        let first = ObsidianMarkdown.document(existing: nil, book: book([note("Old quote")]), includeTranslation: true)
        // The reader adds a tag and writes their own text above and below the block in Obsidian.
        let edited = first
            .replacingOccurrences(of: "  - dd-reader\n", with: "  - dd-reader\n  - ml\n")
            .replacingOccurrences(of: "# Deep Learning\n\n", with: "# Deep Learning\n\n我自己写的总结。\n\n")
            + "\n## 读后感\n还要再读一遍。\n"
        let second = ObsidianMarkdown.document(existing: edited, book: book([note("New quote")]), includeTranslation: true)
        #expect(second.contains("  - ml\n"))
        #expect(second.contains("我自己写的总结。"))
        #expect(second.contains("## 读后感\n还要再读一遍。"))
        #expect(second.contains("> New quote"))
        #expect(!second.contains("Old quote"))
        #expect(second.components(separatedBy: "dd-reader:start").count == 2)
    }

    @Test func ownerFingerprintIsReadFromTheStartMarker() {
        let text = ObsidianMarkdown.document(existing: nil, book: book([note("Q")], fingerprint: "abc123"), includeTranslation: true)
        #expect(ObsidianMarkdown.ownerFingerprint(of: text) == "abc123")
        #expect(ObsidianMarkdown.ownerFingerprint(of: "# Just my own note") == nil)
        #expect(ObsidianMarkdown.ownedRange(in: "<!-- dd-reader:start fingerprint=x --> no end") == nil)
    }

    @Test func fileNamesAreSafe() {
        #expect(ObsidianMarkdown.fileName(forTitle: "Deep Learning") == "Deep Learning.md")
        #expect(ObsidianMarkdown.fileName(forTitle: "Deep Learning", attempt: 2) == "Deep Learning (2).md")
        #expect(ObsidianMarkdown.safeName("a/b:c#d^e[f]g|h") == "a b c d e f g h")
        #expect(ObsidianMarkdown.safeName("../../etc") == "etc")
        #expect(ObsidianMarkdown.safeName("   ") == "未命名文档")
        #expect(ObsidianMarkdown.safeName(String(repeating: "长", count: 300)).count == 120)
    }

    @Test func titleWithQuotesIsEscapedInFrontMatter() {
        let front = ObsidianMarkdown.frontMatter(for: book([], title: "The \"Best\" Book"))
        #expect(front.contains("title: \"The \\\"Best\\\" Book\""))
    }

    @Test func subfolderCannotLeaveTheVault() {
        let settings = ObsidianExportSettings(vaultPath: "/tmp/vault", subfolder: "../Reading/./DD Reader/")
        #expect(settings.subfolderComponents == ["Reading", "DD Reader"])
        #expect(settings.folderURL?.path == "/tmp/vault/Reading/DD Reader")
        #expect(settings.folderDisplayPrefix == "Reading/DD Reader/")
        #expect(ObsidianExportSettings(vaultPath: "/tmp/vault", subfolder: "").folderURL?.path == "/tmp/vault")
        #expect(ObsidianExportSettings(vaultPath: nil).folderURL == nil)
    }

    @Test func settingsMissingFieldsTakeDefaults() throws {
        let decoded = try JSONDecoder().decode(ObsidianExportSettings.self, from: Data(#"{"vaultPath":"/v"}"#.utf8))
        #expect(decoded == ObsidianExportSettings(vaultPath: "/v", subfolder: "DD Reader", includeTranslation: true))
    }
}

@Suite struct ObsidianExporterTests {
    @Test func writesOneFilePerBookAndUpdatesItInPlace() throws {
        let vault = try tempDir()
        defer { try? FileManager.default.removeItem(at: vault) }
        let exporter = ObsidianExporter(settings: ObsidianExportSettings(vaultPath: vault.path))
        let first = try exporter.export(book([note("One")]))
        #expect(first.created)
        #expect(first.fileURL.path == vault.appendingPathComponent("DD Reader/Deep Learning.md").path)
        let second = try exporter.export(book([note("One"), note("Two", page: 1)]))
        #expect(!second.created)
        #expect(second.fileURL.lastPathComponent == first.fileURL.lastPathComponent)
        #expect(second.noteCount == 2)
        let text = try String(contentsOf: second.fileURL, encoding: .utf8)
        #expect(text.contains("> Two"))
        let files = try FileManager.default.contentsOfDirectory(atPath: vault.appendingPathComponent("DD Reader").path)
        #expect(files == ["Deep Learning.md"])
    }

    @Test func leavesTheReadersOwnFileWithTheSameNameAlone() throws {
        let vault = try tempDir()
        defer { try? FileManager.default.removeItem(at: vault) }
        let folder = vault.appendingPathComponent("DD Reader")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mine = folder.appendingPathComponent("Deep Learning.md")
        try Data("# 我自己的笔记".utf8).write(to: mine)
        let result = try ObsidianExporter(settings: ObsidianExportSettings(vaultPath: vault.path)).export(book([note("Q")]))
        #expect(result.fileURL.lastPathComponent == "Deep Learning (2).md")
        #expect(try String(contentsOf: mine, encoding: .utf8) == "# 我自己的笔记")
    }

    @Test func twoBooksWithTheSameTitleGetTwoFiles() throws {
        let vault = try tempDir()
        defer { try? FileManager.default.removeItem(at: vault) }
        let exporter = ObsidianExporter(settings: ObsidianExportSettings(vaultPath: vault.path))
        let a = try exporter.export(book([note("A")], fingerprint: "fp-a"))
        let b = try exporter.export(book([note("B", fingerprint: "fp-b")], fingerprint: "fp-b"))
        #expect(a.fileURL.lastPathComponent != b.fileURL.lastPathComponent)
        // Exporting the first book again finds its own file, not the other one.
        #expect(try exporter.export(book([note("A2")], fingerprint: "fp-a")).fileURL.lastPathComponent == a.fileURL.lastPathComponent)
    }

    @Test func renamedBookKeepsItsFile() throws {
        let vault = try tempDir()
        defer { try? FileManager.default.removeItem(at: vault) }
        let exporter = ObsidianExporter(settings: ObsidianExportSettings(vaultPath: vault.path))
        let first = try exporter.export(book([note("A")], title: "Old Name"))
        let again = try exporter.export(book([note("A")], title: "New Name"))
        #expect(again.fileURL.lastPathComponent == first.fileURL.lastPathComponent)
    }

    @Test func refusesWithoutVaultOrNotes() throws {
        #expect(throws: NoteExportError.noFolderChosen) {
            try ObsidianExporter(settings: ObsidianExportSettings()).export(book([note("Q")]))
        }
        #expect(throws: NoteExportError.nothingToExport) {
            try ObsidianExporter(settings: ObsidianExportSettings(vaultPath: "/tmp")).export(book([]))
        }
        let missing = "/tmp/dd-no-such-vault-\(UUID().uuidString)"
        #expect(throws: NoteExportError.folderMissing(missing)) {
            try ObsidianExporter(settings: ObsidianExportSettings(vaultPath: missing)).export(book([note("Q")]))
        }
    }

    @Test func recognisesAVault() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!ObsidianExporter.looksLikeVault(dir))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        #expect(ObsidianExporter.looksLikeVault(dir))
    }
}

@MainActor
@Suite struct ObsidianExportStoreTests {
    @Test func bookCarriedToANewVersionIsExportedOnceAsTheNewVersion() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        _ = store.addNote(documentFingerprint: "old", documentTitle: "Book v1.pdf", pageCount: 10, lastPath: "/x/v1.pdf",
                          source: snapshot("from v1", page: 2), thought: "", translation: nil, translationSource: nil)
        _ = store.addNote(documentFingerprint: "new", documentTitle: "Book v2.pdf", pageCount: 12, lastPath: "/x/v2.pdf",
                          source: snapshot("from v2", page: 0), thought: "", translation: nil, translationSource: nil)
        _ = store.addNote(documentFingerprint: "other", documentTitle: "Other.pdf", pageCount: 5, lastPath: "/x/o.pdf",
                          source: snapshot("other"), thought: "", translation: nil, translationSource: nil)
        store.addDocumentLink(DocumentVersionLink(id: UUID(), targetFingerprint: "new", sourceFingerprint: "old",
                                                  migratedHighlightIDs: [], relocatedHighlights: nil,
                                                  unmigratedHighlightCount: 0, createdAt: Date()))
        let books = store.exportBooks()
        #expect(books.map(\.fingerprint) == ["new", "other"])
        let newBook = try #require(books.first)
        #expect(newBook.title == "Book v2")
        #expect(newBook.pageCount == 12)
        // Reading order: page 1 before page 3.
        #expect(newBook.notes.map(\.source.normalizedQuote) == ["from v2", "from v1"])
        #expect(store.exportBook(for: "nobody", pageLayouts: [:]) == nil)
    }

    @Test func settingsStoreRoundTrips() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sub/obsidian-export.json")
        let store = ObsidianExportSettingsStore(storageURL: url)
        #expect(store.settings == ObsidianExportSettings())
        let value = ObsidianExportSettings(vaultPath: "/Users/me/Vault", subfolder: "Books", includeTranslation: false)
        #expect(store.save(value))
        #expect(ObsidianExportSettingsStore(storageURL: url).settings == value)
    }
}

@MainActor
@Suite struct CompanionBubbleMenuTests {
    @Test func bubbleMenuIsLightToMatchTheWhiteBalloon() throws {
        let view = ComicBubbleView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        view.appearance = NSAppearance(named: .darkAqua)
        view.contextMenu = {
            let menu = NSMenu(title: "精灵的话")
            menu.addItem(withTitle: "复制", action: nil, keyEquivalent: "")
            return menu
        }
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 20, y: 40),
                                                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(view.menu(for: event))
        #expect(menu.appearance?.name == .aqua)
    }

    @Test func noMenuStaysNoMenu() throws {
        let view = ComicBubbleView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        view.contextMenu = { nil }
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
                                                    timestamp: 0, windowNumber: 0, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(view.menu(for: event) == nil)
    }
}

@Suite struct ObsidianPageItemTests {
    private func item(_ text: String, page: Int, y: CGFloat, kind: PageItemKind = .sticky) -> PageItem {
        PageItem(documentFingerprint: "fp-a", pageIndex: page, kind: kind,
                 frame: CGRect(x: 40, y: y, width: 22, height: 22), text: text,
                 createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func stickyNotesAndTextBoxesFollowTheNotesInPageOrder() {
        var b = book([note("Quote")])
        b.pageItems = [item("second page", page: 1, y: 500, kind: .textBox), item("lower", page: 0, y: 100),
                       item("upper\nline two", page: 0, y: 600), item("   ", page: 0, y: 300)]
        let text = ObsidianMarkdown.document(existing: nil, book: b, includeTranslation: true)
        #expect(text.contains("### 便签和文本框\n\n- PDF 第 1 页 · 便签：upper line two\n- PDF 第 1 页 · 便签：lower\n- PDF 第 2 页 · 文本框：second page\n\n<!-- dd-reader:end -->"))
        #expect(b.writtenPageItems.count == 3)
    }

    @Test func aBookWithOnlyStickyNotesCanBeExported() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var b = book([])
        b.pageItems = [item("only this", page: 2, y: 300)]
        let result = try ObsidianExporter(settings: ObsidianExportSettings(vaultPath: dir.path)).export(b)
        #expect(result.noteCount == 1)
        let text = try String(contentsOf: result.fileURL, encoding: .utf8)
        #expect(text.contains("- PDF 第 3 页 · 便签：only this"))
    }
}

@MainActor
@Suite struct ObsidianLaterToUnderstandTests {
    @Test func obsidianExportDistinguishesUnresolvedVsResolvedAndReExportsWithoutDuplicates() throws {
        let vault = try tempDir()
        defer { try? FileManager.default.removeItem(at: vault) }
        let exporter = ObsidianExporter(settings: ObsidianExportSettings(vaultPath: vault.path))

        let pendingID = UUID(uuidString: "11111111-0000-0000-0000-000000000001")!
        let resolvedID = UUID(uuidString: "22222222-0000-0000-0000-000000000002")!
        let regularID = UUID(uuidString: "33333333-0000-0000-0000-000000000003")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let pendingNote = ReadingNote(
            id: pendingID, documentFingerprint: "fp-later", documentTitle: "Deep Learning.pdf", pageCount: 300,
            source: snapshot("Vanishing gradients stall deep networks.", page: 1, chapter: "Chapter 2", y: 650),
            thought: "", translation: nil, translationSource: nil,
            createdAt: now, updatedAt: now, laterStatus: .pending, laterAnswer: nil
        )
        let resolvedNote = ReadingNote(
            id: resolvedID, documentFingerprint: "fp-later", documentTitle: "Deep Learning.pdf", pageCount: 300,
            source: snapshot("Residual skip connections preserve gradient flow.", page: 4, chapter: "Chapter 5", y: 600),
            thought: "为什么跳跃连接有效？", translation: nil, translationSource: nil,
            createdAt: now, updatedAt: now, laterStatus: .resolved, laterAnswer: "恒等映射让梯度直接回传。"
        )
        let regularNote = note("Regular highlight note.", thought: "普通笔记", page: 6, chapter: "Chapter 7",
                               fingerprint: "fp-later", id: regularID)

        let first = try exporter.export(book([pendingNote, resolvedNote, regularNote], fingerprint: "fp-later"))
        #expect(first.created)
        let initialText = try String(contentsOf: first.fileURL, encoding: .utf8)

        #expect(initialText.contains("- [ ] **稍后弄懂**"))
        #expect(initialText.contains("- [x] **已弄懂**"))
        #expect(initialText.contains("**解答**：恒等映射让梯度直接回传。"))
        #expect(initialText.contains("^ddr-11111111"))
        #expect(initialText.contains("^ddr-22222222"))
        #expect(initialText.contains("^ddr-33333333"))
        // Regular note keeps exact 1.8.0 structure (no task checkbox line before its quote).
        #expect(!initialText.contains("### PDF 第 7 页 · Chapter 7\n\n- ["))

        // User edits outside the DD Reader owned block in Obsidian.
        let userEdited = initialText
            .replacingOccurrences(of: "  - dd-reader\n", with: "  - dd-reader\n  - review\n")
            .replacingOccurrences(of: "# Deep Learning\n\n", with: "# Deep Learning\n\n阅读前序言。\n\n")
            + "\n## 读后总结\n这里保留手写笔记。\n"
        try Data(userEdited.utf8).write(to: first.fileURL, options: .atomic)

        // Resolve the first item with an answer and re-export.
        var updatedPending = pendingNote
        updatedPending.laterStatus = .resolved
        updatedPending.laterAnswer = "使用残差或归一化即可缓解。"
        let second = try exporter.export(book([updatedPending, resolvedNote, regularNote], fingerprint: "fp-later"))
        #expect(!second.created)
        #expect(second.fileURL == first.fileURL)

        let files = try FileManager.default.contentsOfDirectory(atPath: vault.appendingPathComponent("DD Reader").path)
        #expect(files == ["Deep Learning.md"])

        let finalText = try String(contentsOf: second.fileURL, encoding: .utf8)
        #expect(finalText.contains("  - review\n"))
        #expect(finalText.contains("阅读前序言。"))
        #expect(finalText.contains("## 读后总结\n这里保留手写笔记。"))
        #expect(!finalText.contains("- [ ] **稍后弄懂**"))
        #expect(finalText.contains("- [x] **已弄懂**"))
        #expect(finalText.contains("**解答**：使用残差或归一化即可缓解。"))
        #expect(finalText.components(separatedBy: "dd-reader:start").count == 2)
        #expect(finalText.components(separatedBy: "^ddr-11111111").count == 2)
        #expect(finalText.components(separatedBy: "^ddr-22222222").count == 2)
        #expect(finalText.components(separatedBy: "^ddr-33333333").count == 2)
    }

    @Test func obsidianExportLocalizesLaterMarkersAndReadsFromNoteStore() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))

        let (pending, _) = store.markLaterToUnderstand(
            documentFingerprint: "fp-store",
            documentTitle: "Book.pdf",
            pageCount: 10,
            lastPath: "/tmp/Book.pdf",
            source: snapshot("First confusing passage.", page: 0, y: 700)
        )
        let (resolved, _) = store.markLaterToUnderstand(
            documentFingerprint: "fp-store",
            documentTitle: "Book.pdf",
            pageCount: 10,
            lastPath: "/tmp/Book.pdf",
            source: snapshot("Second confusing passage.", page: 1, y: 600)
        )
        _ = store.updateLaterAnswer(id: resolved.id, answer: "Now understood")
        _ = store.setLaterStatus(id: resolved.id, status: .resolved)
        _ = pending

        let exportedBook = try #require(store.exportBook(for: "fp-store", pageLayouts: [:]))
        let english = AppLanguage.$forNow.withValue(.english) {
            ObsidianMarkdown.document(existing: nil, book: exportedBook, includeTranslation: true)
        }
        #expect(english.contains("- [ ] **Review Later**"))
        #expect(english.contains("- [x] **Resolved**"))
        #expect(english.contains("**Answer**: Now understood"))
    }
}
