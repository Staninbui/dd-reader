import AppKit
import PDFKit
import Testing
@testable import DDReader

/// PDFs that need a password: opened with it, never saved without it, and the password kept nowhere.
@MainActor
@Suite(.exclusive)
struct PasswordTests {
    private static let password = "sample-lantern-42"
    private static let owner = "sample-owner-77"
    private static let words = "Only the reader with the password sees this."

    private func inTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-password-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func locked(_ name: String = "Locked.pdf", in dir: URL) throws -> URL {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let url = dir.appendingPathComponent(name)
        let keys = [kCGPDFContextUserPassword: Self.password, kCGPDFContextOwnerPassword: Self.owner] as CFDictionary
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, keys))
        for index in 1...3 {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 50, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "\(Self.words) \(index)")), context)
            context.endPDFPage()
        }
        context.closePDF()
        try #require(PDFDocument(url: url)?.isLocked == true)
        return url
    }

    private func opened(_ url: URL) throws -> PDFDocument {
        let document = try #require(PDFDocument(url: url))
        #expect(document.isLocked, "the copy asks for the password")
        #expect(PDFDocument(url: url)?.unlock(withPassword: "") != true)
        #expect(document.unlock(withPassword: Self.password))
        return document
    }

    // MARK: Opening

    @Test func theRightPasswordOpensItAndWordsCanBeLookedUp() throws {
        try inTempDir { dir in
            let url = try locked(in: dir)
            let bytes = try Data(contentsOf: url)
            let reader = Reader()
            #expect(throws: Reader.OpenError.locked) { try reader.open(url) }
            #expect(throws: Reader.OpenError.wrongPassword) { try reader.open(url, password: "nope") }
            #expect(throws: Reader.OpenError.wrongPassword) { try reader.open(url, password: "") }
            #expect(reader.view.document == nil)
            try reader.open(url, password: Self.password)
            #expect(reader.view.document?.pageCount == 3)
            let page = try #require(reader.view.document?.page(at: 0))
            #expect(page.string?.contains("Only the reader") == true)
            // The file is read a second time to tell scans from text; that copy has to open too.
            #expect(reader.hasTextLayer(page))
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test func theOwnersPasswordOpensItToo() throws {
        try inTempDir { dir in
            let reader = Reader()
            try reader.open(try locked(in: dir), password: Self.owner)
            #expect(reader.view.document?.pageCount == 3)
        }
    }

    @Test func aWrongPasswordLeavesTheOpenBookAlone() throws {
        try inTempDir { dir in
            let url = try locked(in: dir), other = dir.appendingPathComponent("Open.pdf")
            let plain = PDFDocument()
            for index in 0..<3 { plain.insert(PDFPage(), at: index) }
            try #require(plain.write(to: other))
            let reader = Reader()
            try reader.open(other)
            reader.jump("2")
            let before = reader.view.document
            for password in [nil, "nope"] {
                #expect(throws: Reader.OpenError.self) { try reader.open(url, password: password) }
                #expect(reader.view.document === before)
                #expect(reader.pageNumber == 2)
                #expect(reader.protection == nil)
            }
        }
    }

    @Test func thePlaceIsKeptAndThePasswordIsAskedAgain() throws {
        try inTempDir { dir in
            let url = try locked(in: dir)
            let historyURL = dir.appendingPathComponent("history.json")
            let first = Reader(history: ReadingHistory(storageURL: historyURL))
            try first.open(url, password: Self.password)
            first.jump("3")
            first.history?.flushCurrent()

            let history = ReadingHistory(storageURL: historyURL)
            history.load()
            let record = try #require(history.records.first)
            let second = Reader(history: history)
            #expect(throws: Reader.OpenError.locked) { try second.openRecent(record) }
            _ = try second.openRecent(record, password: Self.password)
            #expect(second.pageNumber == 3)
        }
    }

    // MARK: Keeping the password to ourselves

    @Test func thePasswordIsForgottenWithTheNextBookAndWrittenNowhere() throws {
        try inTempDir { dir in
            let url = try locked(in: dir), other = dir.appendingPathComponent("Open.pdf")
            let plain = PDFDocument()
            plain.insert(PDFPage(), at: 0)
            try #require(plain.write(to: other))
            let stores = dir.appendingPathComponent("stores", isDirectory: true)
            try FileManager.default.createDirectory(at: stores, withIntermediateDirectories: true)
            let history = ReadingHistory(storageURL: stores.appendingPathComponent("history.json"))
            let notes = NoteStore(storageURL: stores.appendingPathComponent("notes.json"))
            let reader = Reader(history: history, notes: notes)
            try reader.open(url, password: Self.password)
            let protection = try #require(reader.protection)
            #expect(!"\(protection)".contains(Self.password) && !String(reflecting: protection).contains(Self.password))
            let page = try #require(reader.view.document?.page(at: 0))
            reader.view.currentSelection = try #require(page.selection(for: NSRange(location: 0, length: 4)))
            #expect(reader.highlightCurrentSelection(undoManager: nil, kind: .defaultKind) != nil)
            history.flushCurrent()
            for file in try FileManager.default.contentsOfDirectory(at: stores, includingPropertiesForKeys: nil) {
                let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
                #expect(!text.contains(Self.password), "\(file.lastPathComponent)")
            }
            try reader.open(other)
            #expect(reader.protection == nil)
        }
    }

    // MARK: Copies

    @Test func anAnnotatedCopyAsksForTheSamePassword() throws {
        try inTempDir { dir in
            let url = try locked(in: dir)
            let reader = Reader(notes: NoteStore(storageURL: dir.appendingPathComponent("notes.json")))
            try reader.open(url, password: Self.password)
            let page = try #require(reader.view.document?.page(at: 0))
            reader.view.currentSelection = try #require(page.selection(for: NSRange(location: 0, length: 4)))
            #expect(reader.highlightCurrentSelection(undoManager: nil, kind: .defaultKind) != nil)
            let copyURL = dir.appendingPathComponent("copy.pdf")
            let summary = try reader.exportAnnotatedCopy(to: copyURL)
            #expect(summary.markCount == 1 && summary.needsPassword)
            let copy = try opened(copyURL)
            #expect(copy.pageCount == 3)
            #expect(copy.page(at: 0)?.annotations.count == 1)
            #expect(copy.page(at: 0)?.string?.contains("Only the reader") == true)
            // It opens here again as well.
            try reader.open(copyURL, password: Self.password)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.contains(".ddreader-") })
        }
    }

    @Test func aFilledFormAsksForTheSamePassword() throws {
        try inTempDir { dir in
            let blank = dir.appendingPathComponent("blank.pdf"), url = dir.appendingPathComponent("form.pdf")
            try SampleForm.data().write(to: blank)
            let form = try #require(PDFDocument(url: blank))
            try #require(form.write(to: url, withOptions: [.userPasswordOption: Self.password, .ownerPasswordOption: Self.owner]))
            try #require(PDFDocument(url: url)?.isLocked == true)
            func field(_ name: String, in document: PDFDocument?) throws -> PDFAnnotation {
                try #require(document?.page(at: 0)?.annotations.first { $0.fieldName == name })
            }
            let reader = Reader()
            try reader.open(url, password: Self.password)
            #expect(reader.formSession != nil)
            try field("name", in: reader.view.document).widgetStringValue = "斎藤 博"
            try field("agree", in: reader.view.document).buttonWidgetState = .onState
            let copyURL = dir.appendingPathComponent("filled.pdf")
            try reader.saveForm(to: copyURL)
            #expect(!reader.hasUnsavedForm())
            let copy = try opened(copyURL)
            #expect(FormFilling.text(of: try field("name", in: copy)) == "斎藤 博")

            let again = Reader()
            try again.open(copyURL, password: Self.password)
            #expect(try field("name", in: again.view.document).widgetStringValue == "斎藤 博")
            #expect(try field("agree", in: again.view.document).buttonWidgetState == .onState)
        }
    }

    /// Should a written file come out open, it is thrown away instead of being handed over.
    @Test func aCopyThatLostItsPasswordIsNotKept() throws {
        try inTempDir { dir in
            let url = try locked(in: dir)
            let document = try #require(PDFDocument(url: url))
            #expect(document.unlock(withPassword: Self.password))
            let protection = PDFProtection(document, password: Self.password)
            let target = dir.appendingPathComponent("copy.pdf")
            #expect(throws: PDFFileWriter.Failure.passwordLost) {
                try PDFFileWriter.write(document, to: target, protection: protection, finish: { staged in
                    let open = PDFDocument()
                    open.insert(PDFPage(), at: 0)
                    #expect(open.write(to: staged))
                })
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["Locked.pdf"])
        }
    }

    @Test func aFileWithoutAPasswordIsWrittenAsBefore() throws {
        try inTempDir { dir in
            let url = dir.appendingPathComponent("plain.pdf")
            let plain = PDFDocument()
            plain.insert(PDFPage(), at: 0)
            try #require(plain.write(to: url))
            let reader = Reader()
            // A password that nobody asked for changes nothing.
            try reader.open(url, password: Self.password)
            #expect(reader.protection == nil)
        }
    }

    // MARK: Library

    @Test func theLibraryTakesItUnderItsNameWithoutLookingInside() throws {
        try inTempDir { dir in
            let url = try locked("Harbor lease 2026.pdf", in: dir)
            let reading = try #require(LibraryFiles.read(url))
            #expect(reading.facts.pageCount == 0 && reading.facts.earlyText.isEmpty && reading.facts.lines.isEmpty)
            #expect(DocumentIdentity.identify(reading.facts, fileName: url.lastPathComponent).title == "Harbor lease 2026")
            let cover = dir.appendingPathComponent("cover.jpg")
            #expect(!LibraryFiles.makeCover(of: url, at: cover))
            #expect(!FileManager.default.fileExists(atPath: cover.path))
        }
    }

    // MARK: Asking

    @Test func thePromptAsksAndSaysWhenItWasWrong() {
        _ = NSApplication.shared
        let prompt = PasswordPrompt(fileName: "Lease.pdf", again: false)
        #expect(prompt.alert.messageText.contains("Lease.pdf"))
        #expect(prompt.alert.informativeText.contains("不会保存"))
        #expect(prompt.alert.buttons.map(\.title) == ["打开", "取消"])
        #expect(!prompt.alert.buttons[0].isEnabled, "nothing typed yet")
        prompt.field.stringValue = Self.password
        prompt.typed()
        #expect(prompt.alert.buttons[0].isEnabled)
        let again = PasswordPrompt(fileName: "Lease.pdf", again: true)
        #expect(again.alert.messageText.contains("密码不对"))
        #expect(again.field.stringValue.isEmpty)
    }
}
