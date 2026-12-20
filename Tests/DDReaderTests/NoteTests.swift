import AppKit
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct NoteTests {
    private final class StubTranslator: DeviceTranslating {
        var support: TranslationSupport
        var output: String
        init(support: TranslationSupport, output: String = "") {
            self.support = support
            self.output = output
        }
        func status(_ pair: TranslationPair) async -> TranslationSupport { support }
        func prepare(_ pair: TranslationPair) async throws {}
        func translate(_ source: String, pair: TranslationPair) async throws -> String { output }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DD-F12-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSimplePDF(_ pages: [[String]], to url: URL) throws {
        let doc = PDFDocument()
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        for (i, lines) in pages.enumerated() {
            let data = NSMutableData()
            var box = rect
            let ctx = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSColor.white.setFill()
            rect.fill()
            for (lineIndex, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: 50, y: 710 - lineIndex * 36),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
            let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
            doc.insert(page, at: i)
        }
        try #require(doc.write(to: url))
    }

    private func host(_ r: Reader, translation: TranslationModel? = nil) -> ReadingWindow {
        let w = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 940, height: 700),
                              styleMask: .titled, backing: .buffered, defer: false)
        w.reader = r
        NotificationCenter.default.removeObserver(w, name: NSApplication.didResignActiveNotification, object: nil)
        let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        w.contentView = ReadingWorkspace(reader: r, dictionary: session, translation: translation)
        w.contentView?.layoutSubtreeIfNeeded()
        return w
    }

    private func selectText(_ needle: String, on page: PDFPage, in reader: Reader) throws {
        let str = try #require(page.string) as NSString
        let range = str.range(of: needle)
        try #require(range.location != NSNotFound)
        let sel = try #require(page.selection(for: range))
        reader.view.currentSelection = sel
        reader.previewSelection()
    }

    private func keyEvent(_ window: NSWindow, characters: String, keyCode: UInt16,
                          modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    @Test func highlightAndNoteOnSampleAPhraseStayScopedAndLeaveMissingChapterEmpty() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleA = dir.appendingPathComponent("A-columns.pdf")
        try ColumnSample.columns.pdf().write(to: sampleA, options: .atomic)
        let notesURL = dir.appendingPathComponent("notes.json")

        let store = NoteStore(storageURL: notesURL)
        let r = Reader(notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(sampleA)
        space.layoutSubtreeIfNeeded()

        let doc = try #require(r.view.document)
        let page = try #require(doc.page(at: 0))

        // Select phrase "levels off" in left column — must NOT auto-expand to whole sentence.
        try selectText("levels off", on: page, in: r)
        space.layoutSubtreeIfNeeded()
        try #require(r.previewResult?.query == "levels off")
        try #require(r.sentence == nil)

        // Highlight via real ReadingWindow action.
        w.highlightSelection()
        #expect(r.sentence == nil)
        #expect(store.highlights.count == 1)
        let hl = try #require(store.highlights.first)
        #expect(hl.pageIndex == 0)
        #expect(!hl.lineRects.isEmpty)
        #expect(page.annotations.contains { $0.userName == HighlightRenderer.annotationTag })

        // Compose & save a note with thought on the same phrase.
        w.composeNote()
        space.layoutSubtreeIfNeeded()
        let composer = space.panel.noteComposer
        #expect(!composer.isHidden)
        #expect(composer.frame.height >= 120)
        #expect(composer.textView.frame.width > 100 && composer.textView.frame.height >= 40)
        composer.setThought("左栏短语想法")
        composer.submit()
        space.layoutSubtreeIfNeeded()

        #expect(r.sentence == nil)
        #expect(store.notes.count == 1)
        let note = try #require(store.notes.first)
        #expect(note.source.rawQuote == "levels off")
        #expect(!note.source.rawQuote.contains("As the batch size"))
        #expect(note.thought == "左栏短语想法")
        #expect(note.source.chapterTitle == nil)
        #expect(note.source.printedPageLabel == nil)
        #expect(note.source.pageIndex == 0)
        #expect(!note.source.lineRects.isEmpty)
        #expect(!note.source.prefix.isEmpty || !note.source.suffix.isEmpty)
        #expect(note.source.columnSide == "left")
        #expect(note.source.columnFractionX < 0.5)
        #expect(note.documentTitle == "A-columns.pdf")

        // Right-column phrase records right column metadata & highlight stays on right column.
        try selectText("RIGHT_COLUMN_ONLY", on: page, in: r)
        w.highlightSelection()
        w.composeNote()
        composer.setThought("")
        composer.submit()
        #expect(store.notes.count == 2)
        let rightNote = try #require(store.notes.last)
        #expect(rightNote.source.rawQuote == "RIGHT_COLUMN_ONLY")
        #expect(rightNote.thought.isEmpty)
        #expect(rightNote.source.columnSide == "right")
        #expect(rightNote.source.columnFractionX > 0.5)
    }

    @Test func draftPersistsAcrossPageSwitchCollapseDocumentSwitchAndReload() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dURL = try SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf")
        let otherURL = dir.appendingPathComponent("Other.pdf")
        try makeSimplePDF([["Another book page one."]], to: otherURL)
        let notesURL = dir.appendingPathComponent("notes.json")

        let store = NoteStore(storageURL: notesURL, debounceInterval: 0.08)
        let r = Reader(notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(dURL)
        space.layoutSubtreeIfNeeded()

        let page1 = try #require(r.view.document?.page(at: 0))
        try selectText("Throughput", on: page1, in: r)
        space.layoutSubtreeIfNeeded()
        w.composeNote()
        space.layoutSubtreeIfNeeded()

        let composer = space.panel.noteComposer
        composer.setThought("中文草稿：先记录一点想法")
        #expect(composer.draftStatusLabel.stringValue.contains("草稿"))
        #expect(store.notes.isEmpty)
        #expect(store.drafts.count == 1)
        #expect(store.drafts.first?.isDraft == true)

        // Wait past debounce and confirm draft persisted to disk as draft (not note).
        try await Task.sleep(for: .milliseconds(160))
        let diskCheck = NoteStore(storageURL: notesURL)
        diskCheck.load()
        #expect(diskCheck.notes.isEmpty)
        #expect(diskCheck.drafts.count == 1)
        #expect(diskCheck.drafts.first?.thought == "中文草稿：先记录一点想法")

        // Collapse floating card / toggle sidebar & switch page.
        w.returnToText()
        r.jump("2")
        #expect(r.pageNumber == 2)
        #expect(store.drafts.count == 1)

        // Switch to another document (flushes drafts) and return to D.pdf page 1.
        try r.open(otherURL)
        try r.open(dURL)
        let p1Again = try #require(r.view.document?.page(at: 0))
        try selectText("Throughput", on: p1Again, in: r)
        space.layoutSubtreeIfNeeded()
        #expect(space.panel.noteButton.title.contains("草稿"))
        w.composeNote()
        space.layoutSubtreeIfNeeded()
        #expect(space.panel.noteComposer.textView.string == "中文草稿：先记录一点想法")
    }

    @Test func imeCompositionBlocksSaveAndCommandReturnSavesOnceAndRestoresFocus() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleA = dir.appendingPathComponent("A-columns.pdf")
        try ColumnSample.columns.pdf().write(to: sampleA, options: .atomic)
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(sampleA)

        let page = try #require(r.view.document?.page(at: 0))
        try selectText("throughput", on: page, in: r)
        w.composeNote()
        space.layoutSubtreeIfNeeded()

        let tv = space.panel.noteComposer.textView
        #expect(w.firstResponder === tv)

        // Simulate active IME composition (hasMarkedText() == true).
        tv.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(tv.hasMarkedText())

        // Plain Return during IME candidate confirmation MUST NOT trigger save.
        w.sendEvent(try keyEvent(w, characters: "\r", keyCode: 36, modifiers: []))
        #expect(store.notes.isEmpty)
        #expect(!space.panel.noteComposer.isHidden)

        // ⌘↩ while IME is actively composing (hasMarkedText() == true) MUST NOT trigger save.
        tv.string = ""
        tv.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(tv.hasMarkedText())
        w.sendEvent(try keyEvent(w, characters: "\r", keyCode: 36, modifiers: [.command]))
        #expect(store.notes.isEmpty)
        #expect(!space.panel.noteComposer.isHidden)

        // Esc while IME is composing must NOT close composer.
        w.sendEvent(try keyEvent(w, characters: "\u{1b}", keyCode: 53, modifiers: []))
        #expect(!space.panel.noteComposer.isHidden)

        // ⌘F while editing note must NOT steal focus into search bar.
        w.openSearch()
        #expect(!space.searchBar.isOpen)
        #expect(w.firstResponder === tv)

        // Commit IME text, then press ⌘↩ -> saves exactly once & returns focus to PDFView.
        tv.unmarkText()
        tv.string = ""
        tv.insertText("中文确认后的想法", replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(!tv.hasMarkedText())
        w.sendEvent(try keyEvent(w, characters: "\r", keyCode: 36, modifiers: [.command]))

        #expect(store.notes.count == 1)
        #expect(store.notes.first?.thought == "中文确认后的想法")
        #expect(store.drafts.isEmpty)
        #expect(space.panel.noteComposer.isHidden)
        #expect(w.firstResponder === r.view)

        // Repeating ⌘↩ after composer closed must not duplicate notes.
        w.sendEvent(try keyEvent(w, characters: "\r", keyCode: 36, modifiers: [.command]))
        #expect(store.notes.count == 1)
    }

    @Test func persistenceUndoZoomStabilityAndReadOnlyOriginalPDF() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dSrc = try SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf")
        let dCopy = dir.appendingPathComponent("D-readonly.pdf")
        try FileManager.default.copyItem(at: dSrc, to: dCopy)
        let hashBefore = try ReadingHistory.fingerprint(of: dCopy)
        let mtimeBefore = try FileManager.default.attributesOfItem(atPath: dCopy.path)[.modificationDate] as? Date

        let notesURL = dir.appendingPathComponent("notes.json")
        let store1 = NoteStore(storageURL: notesURL)
        let r1 = Reader(notes: store1)
        let w1 = host(r1)
        let space1 = try #require(w1.contentView as? ReadingWorkspace)
        try r1.open(dCopy)
        space1.layoutSubtreeIfNeeded()

        let page1 = try #require(r1.view.document?.page(at: 0))
        try selectText("Throughput levels off", on: page1, in: r1)
        w1.highlightSelection()
        w1.composeNote()
        space1.panel.noteComposer.setThought("第一页吞吐量摘录")
        space1.panel.noteComposer.submit()

        #expect(store1.highlights.count == 1)
        #expect(store1.notes.count == 1)
        #expect(store1.notes.first?.source.chapterTitle == "Contents")

        // Verify Labels.pdf printed page label captured accurately.
        let labelsURL = try SelectionRegressionTests.fixtures.get().appendingPathComponent("Labels.pdf")
        try r1.open(labelsURL)
        // Previous document's in-memory highlight annotations were cleaned up on switch.
        #expect(!page1.annotations.contains { $0.userName == HighlightRenderer.annotationTag })
        let labelPage1 = try #require(r1.view.document?.page(at: 0))
        try selectText("Missing", on: labelPage1, in: r1)
        w1.composeNote()
        space1.panel.noteComposer.setThought("印刷页测试")
        space1.panel.noteComposer.submit()
        #expect(store1.notes.last?.source.printedPageLabel == "i")

        // Cold restart: reload NoteStore & Reader from disk.
        let store2 = NoteStore(storageURL: notesURL)
        store2.load()
        let r2 = Reader(notes: store2)
        let w2 = host(r2)
        let space2 = try #require(w2.contentView as? ReadingWorkspace)
        try r2.open(dCopy)
        space2.layoutSubtreeIfNeeded()

        let reloadedPage1 = try #require(r2.view.document?.page(at: 0))
        let hlAnnots = reloadedPage1.annotations.filter { $0.userName == HighlightRenderer.annotationTag }
        #expect(!hlAnnots.isEmpty)
        let expectedRange = (try #require(reloadedPage1.string) as NSString).range(of: "Throughput levels off")
        let expectedRect = WordPreview.bounds(of: expectedRange, on: reloadedPage1)

        // Highlight stays aligned across zoom scales and window widths.
        for (width, scale) in [(520, CGFloat(0.75)), (940, CGFloat(1.8))] {
            w2.setContentSize(CGSize(width: width, height: 680))
            r2.fitsWidth = false
            r2.view.scaleFactor = scale
            space2.layoutSubtreeIfNeeded()
            let annotUnion = hlAnnots.reduce(CGRect.null) { $0.union($1.bounds) }
            let annotInView = r2.view.convert(annotUnion, from: reloadedPage1)
            let textInView = r2.view.convert(expectedRect, from: reloadedPage1)
            #expect(abs(annotInView.midX - textInView.midX) < 3)
            #expect(abs(annotInView.midY - textInView.midY) < 3)
        }

        // Highlight does not interfere with F10 search or F02 lookup on highlighted text.
        w2.openSearch()
        r2.search.search("Throughput")
        await r2.search.waitUntilFinished()
        #expect(r2.search.matches.count == 2)
        w2.closeSearch()
        let midPt = r2.view.convert(CGPoint(x: expectedRect.minX + 12, y: expectedRect.midY), from: reloadedPage1)
        r2.preview(at: midPt)
        #expect(r2.previewResult?.query == "Throughput")

        // Undo new highlight does NOT lose existing note; undo note deletion restores note.
        let noteCountBefore = store2.notes.count
        let hlCountBefore = store2.highlights.count
        try selectText("See Table 1", on: reloadedPage1, in: r2)
        w2.highlightSelection()
        #expect(store2.highlights.count == hlCountBefore + 1)
        w2.undoManager?.undo()
        #expect(store2.highlights.count == hlCountBefore)
        #expect(store2.notes.count == noteCountBefore)
        w2.undoManager?.redo()
        #expect(store2.highlights.count == hlCountBefore + 1)

        let noteToDelete = try #require(store2.notes.first)
        r2.deleteNote(id: noteToDelete.id, undoManager: w2.undoManager)
        #expect(store2.notes.count == noteCountBefore - 1)
        w2.undoManager?.undo()
        #expect(store2.notes.count == noteCountBefore)
        #expect(store2.notes.contains { $0.id == noteToDelete.id })

        // Verify original PDF SHA-256 and mtime are strictly unchanged.
        let hashAfter = try ReadingHistory.fingerprint(of: dCopy)
        let mtimeAfter = try FileManager.default.attributesOfItem(atPath: dCopy.path)[.modificationDate] as? Date
        #expect(hashAfter == hashBefore)
        #expect(mtimeAfter == mtimeBefore)
    }

    @Test func notesIndependentFromReadingHistoryAndSameNameDifferentContentIsolated() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dirA = dir.appendingPathComponent("A", isDirectory: true)
        let dirB = dir.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let pdfA = dirA.appendingPathComponent("Report.pdf")
        let pdfB = dirB.appendingPathComponent("Report.pdf")
        try makeSimplePDF([["Alpha architecture report throughput."]], to: pdfA)
        try makeSimplePDF([["Beta quantum compiler latency."]], to: pdfB)

        let history = ReadingHistory(storageURL: dir.appendingPathComponent("history.json"))
        let notes = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(history: history, notes: notes)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)

        try r.open(pdfA)
        let pA = try #require(r.view.document?.page(at: 0))
        try selectText("Alpha", on: pA, in: r)
        w.highlightSelection()
        w.composeNote()
        space.panel.noteComposer.setThought("Note A")
        space.panel.noteComposer.submit()
        try selectText("throughput", on: pA, in: r)
        w.composeNote()
        space.panel.noteComposer.setThought("Draft A")
        notes.flushDrafts()

        try r.open(pdfB)
        let pB = try #require(r.view.document?.page(at: 0))
        // Different content with same filename must NOT inherit pdfA's highlights, notes, or drafts.
        #expect(notes.highlights(for: r.currentFingerprint ?? "").isEmpty)
        #expect(notes.notes(for: r.currentFingerprint ?? "").isEmpty)
        #expect(notes.drafts(for: r.currentFingerprint ?? "").isEmpty)
        #expect(!pB.annotations.contains { $0.userName == HighlightRenderer.annotationTag })

        // Removing a record or clearing all ReadingHistory must NOT affect NoteStore.
        try #require(history.records.count == 2)
        history.remove(id: history.records[0].id)
        history.clearAll()
        #expect(history.records.isEmpty)
        #expect(notes.highlights.count == 1)
        #expect(notes.notes.count == 1)
        #expect(notes.drafts.count == 1)

        // NoteStore has no 50-item cap.
        let fpA = try ReadingHistory.fingerprint(of: pdfA)
        for i in 0..<55 {
            let snap = SelectionSnapshot(
                pageIndex: 0, printedPageLabel: nil, chapterTitle: nil,
                rawQuote: "Quote \(i)", normalizedQuote: "Quote \(i)",
                prefix: "", suffix: "",
                lineRects: [CodableRect(CGRect(x: 10, y: 10, width: 50, height: 12))],
                lineRanges: [CodableRange(NSRange(location: i, length: 5))],
                columnFractionX: 0.3, columnSide: nil
            )
            _ = notes.addNote(
                documentFingerprint: fpA, documentTitle: "Report.pdf", pageCount: 1,
                lastPath: pdfA.path, source: snap, thought: "Thought \(i)",
                translation: nil, translationSource: nil
            )
        }
        let reloaded = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        reloaded.load()
        #expect(reloaded.notes.count == 56)
    }

    @Test func corruptFileAndUnsupportedVersionBackedUpBeforeContinuing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Malformed JSON -> backed up as .corrupt
        let badURL = dir.appendingPathComponent("bad-notes.json")
        let badRaw = Data("{corrupt json payload".utf8)
        try badRaw.write(to: badURL)
        let store1 = NoteStore(storageURL: badURL)
        store1.load()
        let backup1 = URL(fileURLWithPath: badURL.path + ".corrupt")
        #expect(FileManager.default.fileExists(atPath: backup1.path))
        #expect(try Data(contentsOf: backup1) == badRaw)
        #expect(store1.lastLoadIssue != nil)
        #expect(store1.notes.isEmpty)

        // 2. Unsupported future version -> backed up as .corrupt
        let futureURL = dir.appendingPathComponent("future-notes.json")
        let futureRaw = Data(#"{"version":999,"documents":{},"highlights":[],"notes":[],"drafts":[]}"#.utf8)
        try futureRaw.write(to: futureURL)
        let store2 = NoteStore(storageURL: futureURL)
        store2.load()
        let backup2 = URL(fileURLWithPath: futureURL.path + ".corrupt")
        #expect(FileManager.default.fileExists(atPath: backup2.path))
        #expect(try Data(contentsOf: backup2) == futureRaw)
        if case let .unsupportedVersion(ver, _) = store2.lastLoadIssue {
            #expect(ver == 999)
        } else {
            Issue.record("Expected unsupportedVersion(999), got \(String(describing: store2.lastLoadIssue))")
        }
    }

    @Test func optionalTranslationShownOnlyWhenAvailableAndDoesNotBlockSaving() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sampleA = dir.appendingPathComponent("A-columns.pdf")
        try ColumnSample.columns.pdf().write(to: sampleA, options: .atomic)

        // 1. Translation available -> checkbox visible and optional.
        let store1 = NoteStore(storageURL: dir.appendingPathComponent("notes-t1.json"))
        let model1 = TranslationModel(service: StubTranslator(support: .installed, output: "吞吐量趋于平稳。"))
        let r1 = Reader(notes: store1)
        let w1 = host(r1, translation: model1)
        let space1 = try #require(w1.contentView as? ReadingWorkspace)
        try r1.open(sampleA)
        let p1 = try #require(r1.view.document?.page(at: 0))
        try selectText("As the batch size increases, throughput", on: p1, in: r1)
        await model1.pending?.value
        space1.layoutSubtreeIfNeeded()

        w1.composeNote()
        space1.layoutSubtreeIfNeeded()
        let c1 = space1.panel.noteComposer
        #expect(!c1.attachTranslationCheckbox.isHidden)

        // Save WITHOUT translation checked.
        c1.attachTranslationCheckbox.state = .off
        c1.setThought("不附译文")
        c1.submit()
        #expect(store1.notes.count == 1)
        #expect(store1.notes[0].translation == nil)
        #expect(store1.notes[0].translationSource == nil)

        // Save WITH translation checked.
        w1.composeNote()
        space1.layoutSubtreeIfNeeded()
        c1.attachTranslationCheckbox.state = .on
        c1.setThought("附带译文")
        c1.submit()
        #expect(store1.notes.count == 2)
        #expect(store1.notes[1].translation == "吞吐量趋于平稳。")
        #expect(store1.notes[1].translationSource == "Apple 设备端翻译")

        // 2. Translation unavailable -> checkbox hidden, saving still works.
        let store2 = NoteStore(storageURL: dir.appendingPathComponent("notes-t2.json"))
        let model2 = TranslationModel(service: StubTranslator(support: .missing))
        let r2 = Reader(notes: store2)
        let w2 = host(r2, translation: model2)
        let space2 = try #require(w2.contentView as? ReadingWorkspace)
        try r2.open(sampleA)
        let p2 = try #require(r2.view.document?.page(at: 0))
        try selectText("levels off", on: p2, in: r2)
        await model2.pending?.value
        space2.layoutSubtreeIfNeeded()

        w2.composeNote()
        space2.layoutSubtreeIfNeeded()
        let c2 = space2.panel.noteComposer
        #expect(c2.attachTranslationCheckbox.isHidden)
        c2.setThought("离线无译文仍可保存")
        c2.submit()
        #expect(store2.notes.count == 1)
        #expect(store2.notes[0].translation == nil)
        #expect(store2.notes[0].thought == "离线无译文仍可保存")
    }

    @Test func chapterMatcherPureFunctionAndSharedAnchorMatching() throws {
        let entries = [
            OutlineChapterEntry(title: "Introduction", pageIndex: 0, y: 740),
            OutlineChapterEntry(title: "Background", pageIndex: 0, y: 420),
            OutlineChapterEntry(title: "Method", pageIndex: 2, y: 700),
            OutlineChapterEntry(title: "Experiments", pageIndex: 2, y: 300)
        ]
        #expect(ChapterMatcher.currentChapterIndex(in: [], pageIndex: 0, y: 500) == nil)
        #expect(ChapterMatcher.currentChapterIndex(in: entries, pageIndex: 0, y: 760) == 0)
        #expect(ChapterMatcher.currentChapterIndex(in: entries, pageIndex: 0, y: 600) == 0)
        #expect(ChapterMatcher.currentChapterIndex(in: entries, pageIndex: 0, y: 380) == 1)
        #expect(ChapterMatcher.currentChapterIndex(in: entries, pageIndex: 1, y: 500) == 1)
        #expect(ChapterMatcher.currentChapterIndex(in: entries, pageIndex: 2, y: 500) == 2)
        #expect(ChapterMatcher.currentChapterIndex(in: entries, pageIndex: 2, y: 200) == 3)

        // Shared anchor lookup on D.pdf
        _ = NSApplication.shared
        let dURL = try SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf")
        let r = Reader()
        try r.open(dURL)
        let doc = try #require(r.view.document)
        let uniqueAnchor = ReadingAnchor(quote: "See footnote 1 for details.", prefix: "", suffix: "", columnFractionX: 0.3)
        if case let .unique(pageIndex, _) = DocumentAnchor.locateAnchor(uniqueAnchor, in: doc, reader: r) {
            #expect(pageIndex == 1)
        } else {
            Issue.record("Expected unique match on page 2")
        }
        let repeatedAnchor = ReadingAnchor(quote: "Throughput levels off before memory runs out.", prefix: "", suffix: "", columnFractionX: 0.3)
        if case let .ambiguous(count, _) = DocumentAnchor.locateAnchor(repeatedAnchor, in: doc, reader: r) {
            #expect(count == 2)
        } else {
            Issue.record("Expected ambiguous match count == 2")
        }
        let missingAnchor = ReadingAnchor(quote: "NONEXISTENT_PHRASE_XYZ", prefix: "", suffix: "", columnFractionX: 0.3)
        #expect(DocumentAnchor.locateAnchor(missingAnchor, in: doc, reader: r) == .notFound)
    }

    @Test func composerRealWindowLayoutFloatingAndPinnedAndEscPreservesDraft() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleA = dir.appendingPathComponent("A-columns.pdf")
        try ColumnSample.columns.pdf().write(to: sampleA, options: .atomic)
        let notesURL = dir.appendingPathComponent("notes.json")

        let store = NoteStore(storageURL: notesURL, debounceInterval: 10.0)
        let r = Reader(notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(sampleA)
        let page = try #require(r.view.document?.page(at: 0))

        for width in [520, 940] {
            w.setContentSize(CGSize(width: width, height: 680))
            space.layoutSubtreeIfNeeded()
            try selectText("levels off", on: page, in: r)
            space.layoutSubtreeIfNeeded()

            #expect(!space.card.isHidden)
            #expect(space.panel.highlightButton.frame.width > 20 && space.panel.highlightButton.frame.height >= 16)
            #expect(space.panel.noteButton.frame.width > 20 && space.panel.noteButton.frame.height >= 16)

            // Floating mode: open composer via real button / action, verify real layout (no manual frame).
            w.composeNote()
            space.layoutSubtreeIfNeeded()
            let composer = space.panel.noteComposer
            #expect(!composer.isHidden)
            #expect(composer.frame.width >= 240 && composer.frame.height >= 120)
            #expect(composer.scrollView.frame.height >= 70)
            #expect(composer.saveButton.frame.width > 40 && composer.saveButton.frame.height >= 16)

            // Type Chinese draft and press Esc -> collapses composer, restores PDF focus, flushes & preserves draft.
            composer.setThought("窄宽测试草稿 w=\(width)")
            w.sendEvent(try keyEvent(w, characters: "\u{1b}", keyCode: 53, modifiers: []))
            space.layoutSubtreeIfNeeded()
            #expect(composer.isHidden)
            #expect(w.firstResponder === r.view)
            #expect(store.notes.isEmpty)
            #expect(store.drafts.count == 1)

            // Verify flush wrote draft to disk immediately even with 10s debounce.
            let disk = NoteStore(storageURL: notesURL)
            disk.load()
            #expect(disk.drafts.first?.thought == "窄宽测试草稿 w=\(width)")

            // Pinned sidebar mode: toggle pin, re-open composer, verify draft restored & layout visible.
            space.togglePin()
            space.layoutSubtreeIfNeeded()
            w.composeNote()
            space.layoutSubtreeIfNeeded()
            #expect(!composer.isHidden)
            #expect(composer.textView.string == "窄宽测试草稿 w=\(width)")
            #expect(composer.frame.width >= 220 && composer.frame.height >= 120)
            space.togglePin()
            composer.collapse()
            space.layoutSubtreeIfNeeded()
        }
    }

    @Test func highlightThenTypeNonEmptyNoteAndSavePreservesHighlightUndo() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleA = dir.appendingPathComponent("A-columns.pdf")
        try ColumnSample.columns.pdf().write(to: sampleA, options: .atomic)
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(sampleA)
        space.layoutSubtreeIfNeeded()

        let page = try #require(r.view.document?.page(at: 0))

        // Case 1: highlightSelection -> type non-empty text via insertText -> ⌘↩ save -> undo removes highlight, keeps note.
        try selectText("levels off", on: page, in: r)
        space.layoutSubtreeIfNeeded()
        w.highlightSelection()
        try #require(store.highlights.count == 1)
        try #require(w.undoManager?.undoActionName == "新增高亮")

        w.composeNote()
        space.layoutSubtreeIfNeeded()
        let tv = space.panel.noteComposer.textView
        try #require(w.firstResponder === tv)
        for ch in ["测", "试", "想", "法"] {
            tv.insertText(ch, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        try #require(tv.string == "测试想法")

        w.sendEvent(try keyEvent(w, characters: "\r", keyCode: 36, modifiers: [.command]))
        space.layoutSubtreeIfNeeded()
        try #require(store.notes.count == 1)
        try #require(store.notes.first?.thought == "测试想法")
        try #require(w.firstResponder === r.view)

        #expect(w.undoManager?.canUndo == true)
        #expect(w.undoManager?.undoActionName == "新增高亮")
        w.undoManager?.undo()
        #expect(store.highlights.count == 0)
        #expect(!page.annotations.contains { $0.userName == HighlightRenderer.annotationTag })
        #expect(store.notes.count == 1)

        w.undoManager?.redo()
        #expect(store.highlights.count == 1)
        #expect(page.annotations.contains { $0.userName == HighlightRenderer.annotationTag })
        #expect(store.notes.count == 1)

        // Neighboring case 2: highlightSelection -> type text -> collapse without saving -> undo still removes highlight, draft intact.
        try selectText("throughput", on: page, in: r)
        w.highlightSelection()
        try #require(store.highlights.count == 2)
        w.composeNote()
        space.layoutSubtreeIfNeeded()
        for ch in ["草", "稿", "收", "起"] {
            tv.insertText(ch, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        w.sendEvent(try keyEvent(w, characters: "\u{1b}", keyCode: 53, modifiers: []))
        space.layoutSubtreeIfNeeded()
        try #require(space.panel.noteComposer.isHidden)
        try #require(store.drafts.count == 1)
        try #require(w.firstResponder === r.view)

        #expect(w.undoManager?.undoActionName == "新增高亮")
        w.undoManager?.undo()
        #expect(store.highlights.count == 1)
        #expect(store.drafts.count == 1)
        w.undoManager?.redo()
        #expect(store.highlights.count == 2)

        // Neighboring case 3: save note first -> add new highlight -> undo removes new highlight, keeps note.
        try selectText("RIGHT_COLUMN_ONLY", on: page, in: r)
        w.composeNote()
        space.layoutSubtreeIfNeeded()
        for ch in ["先", "保", "存"] {
            tv.insertText(ch, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        w.sendEvent(try keyEvent(w, characters: "\r", keyCode: 36, modifiers: [.command]))
        try #require(store.notes.count == 2)

        w.highlightSelection()
        try #require(store.highlights.count == 3)
        #expect(w.undoManager?.undoActionName == "新增高亮")
        w.undoManager?.undo()
        #expect(store.highlights.count == 2)
        #expect(store.notes.count == 2)
        w.undoManager?.redo()
        #expect(store.highlights.count == 3)
    }

    @Test func crossPageSelectionHighlightsAllPagesPersistsAcrossReopenAndUndoesAtomically() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("SixPages.pdf")
        try makeSimplePDF([
            ["Page 1 header line.", "Page 1 middle context before quote.", "Page 1 ending phrase alpha bravo."],
            ["Page 2 opening phrase charlie delta.", "Page 2 following context after quote.", "Page 2 footer line."],
            ["Page 3 text."], ["Page 4 text."], ["Page 5 text."], ["Page 6 text."]
        ], to: pdfURL)

        let notesURL = dir.appendingPathComponent("notes.json")
        let store1 = NoteStore(storageURL: notesURL)
        let r1 = Reader(notes: store1)
        let w1 = host(r1)
        let space1 = try #require(w1.contentView as? ReadingWorkspace)
        try r1.open(pdfURL)
        r1.fitsWidth = false
        r1.view.scaleFactor = 1.48
        space1.layoutSubtreeIfNeeded()

        let doc1 = try #require(r1.view.document)
        let p1 = try #require(doc1.page(at: 0))
        let p2 = try #require(doc1.page(at: 1))
        let p1Str = try #require(p1.string) as NSString
        let p2Str = try #require(p2.string) as NSString
        let rStart = p1Str.range(of: "alpha bravo.")
        let rEnd = p2Str.range(of: "charlie delta.")
        try #require(rStart.location != NSNotFound && rEnd.location != NSNotFound)

        let crossSel = try #require(doc1.selection(
            from: p1, atCharacterIndex: rStart.location,
            to: p2, atCharacterIndex: NSMaxRange(rEnd) - 1
        ))
        try #require(crossSel.pages.count == 2)

        r1.view.currentSelection = crossSel
        r1.previewSelection()
        space1.layoutSubtreeIfNeeded()

        // Highlight cross-page selection -> must store & render annotations on BOTH page 1 and page 2.
        w1.highlightSelection()
        try #require(store1.highlights.count == 1)
        let hl = try #require(store1.highlights.first)
        #expect(hl.allPageRegions.map(\.pageIndex) == [0, 1])
        #expect(hl.allPageRegions.allSatisfy { !$0.lineRects.isEmpty })
        #expect(p1.annotations.contains { HighlightRenderer.isHighlightAnnotation($0) })
        #expect(p2.annotations.contains { HighlightRenderer.isHighlightAnnotation($0) })

        // Compose & save a note on the cross-page selection -> snapshot must match both pages consistently.
        w1.composeNote()
        space1.layoutSubtreeIfNeeded()
        let tv = space1.panel.noteComposer.textView
        tv.insertText("跨页摘录想法", replacementRange: NSRange(location: NSNotFound, length: 0))
        w1.sendEvent(try keyEvent(w1, characters: "\r", keyCode: 36, modifiers: [.command]))
        try #require(store1.notes.count == 1)
        let note = try #require(store1.notes.first)
        #expect(note.source.rawQuote.contains("alpha bravo"))
        #expect(note.source.rawQuote.contains("charlie delta"))
        #expect(note.source.allPageRegions.map(\.pageIndex) == [0, 1])
        #expect(note.source.spansMultiplePages)
        #expect(note.source.endPageIndex == 1)
        #expect(note.source.prefix.contains("ending phrase"))
        #expect(note.source.suffix.contains("following context"))

        // Cold reopen renders highlight on BOTH page 1 and page 2.
        let store2 = NoteStore(storageURL: notesURL)
        store2.load()
        let r2 = Reader(notes: store2)
        _ = host(r2)
        try r2.open(pdfURL)
        let doc2 = try #require(r2.view.document)
        let rp1 = try #require(doc2.page(at: 0))
        let rp2 = try #require(doc2.page(at: 1))
        #expect(rp1.annotations.contains { HighlightRenderer.isHighlightAnnotation($0) })
        #expect(rp2.annotations.contains { HighlightRenderer.isHighlightAnnotation($0) })

        // Single undo on w1 removes highlight from BOTH page 1 and page 2 at once, keeping the note!
        #expect(w1.undoManager?.undoActionName == "新增高亮")
        w1.undoManager?.undo()
        #expect(store1.highlights.isEmpty)
        #expect(!p1.annotations.contains { HighlightRenderer.isHighlightAnnotation($0) })
        #expect(!p2.annotations.contains { HighlightRenderer.isHighlightAnnotation($0) })
        #expect(store1.notes.count == 1)

        // Single redo restores BOTH pages at once.
        w1.undoManager?.redo()
        #expect(store1.highlights.count == 1)
        #expect(p1.annotations.contains { HighlightRenderer.isHighlightAnnotation($0) })
        #expect(p2.annotations.contains { HighlightRenderer.isHighlightAnnotation($0) })
    }
}
