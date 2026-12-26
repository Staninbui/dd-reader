import AppKit
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

/// The macOS dictionary's entry for "people", as one paragraph, the way DCSCopyTextDefinition returns it.
let peopleEntry = "people peo·ple | ˈpēp(ə)l | noun 1 [treated as plural] human beings in general or "
    + "considered collectively: the earthquake killed 30,000 people. • (the people) the citizens of a "
    + "country, especially when considered in relation to those who govern them: his economic reforms no "
    + "longer have the support of the people. • (the People) US English the state prosecution in a trial: "
    + "pretrial statements made by the People's witnesses. 2 [treated as singular or plural] (plural peoples) "
    + "the men, women, and children of a particular nation, community, or ethnic group: the native peoples "
    + "of Canada. 3 (one's people) [treated as plural] the supporters or employees of a person in a position "
    + "of power or authority: I've had my people watching the house for some time now. • dated one's parents "
    + "or relatives: my people live in West Virginia. verb [with object] (of a group of people) inhabit (a "
    + "place): an arid mountain region peopled by warring clans. • fill or be present in (a place, "
    + "environment, or domain): the street is peopled with traffic. PHRASES of all people used to express "
    + "surprise. DERIVATIVES peopler noun ORIGIN Middle English: from Anglo-Norman French poeple."

@MainActor
@Suite(.exclusive)
struct PanelLayoutTests {
    @Test func definitionBreaksIntoSensesAndBlocks() {
        let lines = DefinitionLayout.lines(peopleEntry)
        #expect(lines.first == .init(kind: .headword, text: "people peo·ple | ˈpēp(ə)l |"))
        #expect(lines[1] == .init(kind: .partOfSpeech, text: "noun"))
        #expect(lines[2].kind == .sense && lines[2].text.hasPrefix("1 [treated as plural]"))
        // "30,000 people" is no sense number.
        #expect(lines[2].text.hasSuffix("killed 30,000 people."))
        #expect(lines.filter { $0.kind == .sense }.map { $0.text.prefix(2) } == ["1 ", "2 ", "3 "])
        #expect(lines.filter { $0.kind == .bullet }.count == 4)
        #expect(lines.contains(.init(kind: .partOfSpeech, text: "verb")))
        #expect(lines.contains { $0.kind == .sense && $0.text.hasPrefix("[with object]") } == false)
        #expect(lines.contains { $0.text.hasPrefix("[with object] (of a group of people)") })
        #expect(lines.filter { $0.kind == .section }.map { $0.text.split(separator: " ").first }
                == ["PHRASES", "DERIVATIVES", "ORIGIN"])
        // Only line breaks are added.
        let joined = DefinitionLayout.formatted(peopleEntry).replacingOccurrences(of: "\n", with: " ")
        #expect(joined.filter { !$0.isWhitespace } == peopleEntry.filter { !$0.isWhitespace })
    }

    @Test func otherEntriesKeepTheirText() {
        for text in ["ひと【人】 ①人間。人類。② 世間の人。", "吞吐量\n\nthroughput noun the amount of material.",
                     "water noun liquid. ORIGIN Old English wæter."] {
            let formatted = DefinitionLayout.formatted(text)
            #expect(formatted.filter { !$0.isWhitespace } == text.filter { !$0.isWhitespace })
        }
        #expect(DefinitionLayout.formatted("ひと【人】 ①人間。人類。② 世間の人。") == "ひと【人】 ①人間。人類。② 世間の人。")
        #expect(DefinitionLayout.formatted("water noun liquid. ORIGIN Old English wæter.")
                == "water noun liquid.\nORIGIN Old English wæter.")
    }

    private func button(_ label: String, in root: NSView) -> NSButton? {
        if let b = root as? NSButton, b.accessibilityLabel() == label { return b }
        return root.subviews.lazy.compactMap { button(label, in: $0) }.first
    }

    private func textScroll(_ label: String, in root: NSView) -> NSScrollView? {
        if let s = root as? NSScrollView, s.documentView?.accessibilityLabel() == label { return s }
        return root.subviews.lazy.compactMap { textScroll(label, in: $0) }.first
    }

    @Test func noteEditorTakesTheSidebarAndTheEntryStaysFolded() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-panel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = Reader(notes: NoteStore(storageURL: dir.appendingPathComponent("notes.json")))
        let session = DictionarySession(service: TestDictionary(["throughput": peopleEntry, "levels": peopleEntry]),
                                        speaker: Speaker())
        let workspace = ReadingWorkspace(reader: r, dictionary: session, translation: TranslationModel(service: FixtureTranslator()))
        workspace.frame.size = CGSize(width: 1100, height: 900)
        workspace.layoutSubtreeIfNeeded()
        r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        let page = try #require(r.view.currentPage)
        let selection = try #require(page.selection(for: (page.string! as NSString).range(of: "throughput")))
        r.view.currentSelection = selection
        r.previewSelection()
        await session.search("throughput").value
        workspace.togglePin()
        workspace.layoutSubtreeIfNeeded()
        let panel = workspace.panel
        let entry = try #require(textScroll("本地释义", in: panel))

        // Folded: about five lines, with 展开 offered, and the sidebar's spare height left empty.
        #expect(panel.dictionaryFolded)
        #expect(!panel.stretches)
        #expect(entry.frame.height < 130)
        #expect(entry.frame.height > 60)
        let expand = try #require(button("展开释义", in: panel))

        // Expanded with no note open, the entry takes the sidebar as before.
        expand.performClick(nil)
        workspace.layoutSubtreeIfNeeded()
        #expect(panel.stretches)
        #expect(entry.frame.height > 300)

        // Writing a note: the editor sits under 记一笔, above the entry, and gets the spare
        // height; an expanded entry scrolls in a fixed height instead of filling.
        panel.openNoteComposer()
        workspace.layoutSubtreeIfNeeded()
        let composer = panel.noteComposer
        #expect(!composer.isHidden)
        #expect(entry.frame.height <= DictionaryBar.expandedCardHeight)
        let withExpanded = composer.scrollView.frame.height
        #expect(withExpanded >= NoteComposerView.editorHeight)
        #expect(composer.convert(composer.bounds, to: nil).maxY > entry.convert(entry.bounds, to: nil).maxY)
        try #require(button("收起释义", in: panel)).performClick(nil)
        workspace.layoutSubtreeIfNeeded()
        #expect(entry.frame.height < 130)
        #expect(composer.scrollView.frame.height > withExpanded + 150)
        #expect(composer.scrollView.frame.height > entry.frame.height * 3)

        // A new word starts folded again.
        composer.collapse()
        try #require(button("展开释义", in: panel)).performClick(nil)
        #expect(panel.stretches)
        await session.search("levels").value
        workspace.layoutSubtreeIfNeeded()
        #expect(panel.dictionaryFolded)
        #expect(!panel.stretches)
    }

    @Test func floatingCardGrowsForTheNoteEditor() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-panel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = Reader(notes: NoteStore(storageURL: dir.appendingPathComponent("notes.json")))
        let session = DictionarySession(service: TestDictionary(["throughput": peopleEntry]), speaker: Speaker())
        let workspace = ReadingWorkspace(reader: r, dictionary: session, translation: TranslationModel(service: FixtureTranslator()))
        workspace.frame.size = CGSize(width: 1100, height: 800)
        workspace.layoutSubtreeIfNeeded()
        r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        let page = try #require(r.view.currentPage)
        let selection = try #require(page.selection(for: (page.string! as NSString).range(of: "throughput")))
        r.view.currentSelection = selection
        r.previewSelection()
        await session.search("throughput").value
        workspace.layoutSubtreeIfNeeded()
        let before = workspace.panel.preferredHeight
        workspace.panel.openNoteComposer()
        workspace.layoutSubtreeIfNeeded()
        #expect(workspace.panel.preferredHeight >= before + 200)
        #expect(workspace.panel.noteComposer.scrollView.frame.height >= NoteComposerView.editorHeight)
    }
}
