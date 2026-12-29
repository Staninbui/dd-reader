import AppKit
import Testing
@testable import DDReader

@MainActor
private final class ToolbarTarget: NSObject {
    var modeChanges = 0
    @objc func noop() {}
    @objc func modeChanged() { modeChanges += 1 }
}

@MainActor
private func makeToolbar(_ target: ToolbarTarget) -> MainToolbar {
    _ = NSApplication.shared
    return MainToolbar(actions: .init(
        target: target, library: #selector(ToolbarTarget.noop), outline: #selector(ToolbarTarget.noop), history: #selector(ToolbarTarget.noop),
        recent: #selector(ToolbarTarget.noop), open: #selector(ToolbarTarget.noop),
        mode: #selector(ToolbarTarget.modeChanged), window: target,
        split: #selector(ToolbarTarget.noop),
        find: #selector(ToolbarTarget.noop), notes: #selector(ToolbarTarget.noop),
        assistant: #selector(ToolbarTarget.noop)))
}

@MainActor
private func item(_ toolbar: MainToolbar, _ id: NSToolbarItem.Identifier) -> NSToolbarItem? {
    toolbar.toolbar(toolbar.toolbar, itemForItemIdentifier: id, willBeInsertedIntoToolbar: true)
}

@Suite(.exclusive)
@MainActor
struct ToolbarTests {
    @Test func usesLabeledCustomizableToolbar() {
        let target = ToolbarTarget()
        let main = makeToolbar(target)
        #expect(main.toolbar.displayMode == .iconAndLabel)
        #expect(main.toolbar.allowsUserCustomization)
        #expect(main.toolbar.autosavesConfiguration)
    }

    @Test func defaultItemsKeepTheirOrderAndAreAllAllowed() {
        let main = makeToolbar(ToolbarTarget())
        let defaults = main.toolbarDefaultItemIdentifiers(main.toolbar)
        #expect(defaults == [MainToolbar.ID.library, MainToolbar.ID.outline, MainToolbar.ID.history, MainToolbar.ID.recent,
                             MainToolbar.ID.open, .flexibleSpace, MainToolbar.ID.title, MainToolbar.ID.mode,
                             .flexibleSpace, MainToolbar.ID.split, MainToolbar.ID.find, MainToolbar.ID.notes, MainToolbar.ID.assistant])
        let allowed = Set(main.toolbarAllowedItemIdentifiers(main.toolbar))
        #expect(Set(defaults).isSubset(of: allowed))
        #expect(allowed.contains(.space))
    }

    @Test func everyItemHasLabelTooltipAndPaletteName() throws {
        let main = makeToolbar(ToolbarTarget())
        let expected: [NSToolbarItem.Identifier: String] = [
            MainToolbar.ID.library: "书库", MainToolbar.ID.outline: "目录", MainToolbar.ID.history: "后退/前进",
            MainToolbar.ID.recent: "最近", MainToolbar.ID.open: "打开",
            MainToolbar.ID.mode: "选择模式", MainToolbar.ID.split: "并排", MainToolbar.ID.find: "查找", MainToolbar.ID.notes: "笔记",
            MainToolbar.ID.assistant: "DD助手"
        ]
        for (id, label) in expected {
            let made = try #require(item(main, id), "missing \(id.rawValue)")
            #expect(made.label == label)
            #expect(!made.paletteLabel.isEmpty)
            #expect(made.toolTip?.isEmpty == false, "no tooltip on \(id.rawValue)")
        }
        let title = try #require(item(main, MainToolbar.ID.title))
        #expect(title.label.isEmpty)
        #expect(title.paletteLabel == "当前文档")
    }

    @Test func shortcutsStayInTooltips() throws {
        let main = makeToolbar(ToolbarTarget())
        #expect(try #require(item(main, MainToolbar.ID.open)).toolTip?.contains("⌘O") == true)
        #expect(try #require(item(main, MainToolbar.ID.split)).toolTip?.contains("⌘\\") == true)
        #expect(try #require(item(main, MainToolbar.ID.find)).toolTip?.contains("⌘F") == true)
        #expect(try #require(item(main, MainToolbar.ID.outline)).toolTip?.contains("⌘T") == true)
        #expect(try #require(item(main, MainToolbar.ID.notes)).toolTip?.contains("⇧⌘L") == true)
        let history = try #require(item(main, MainToolbar.ID.history) as? NSToolbarItemGroup)
        #expect(history.subitems.map { $0.toolTip ?? "" } == ["后退 ⌘[", "前进 ⌘]"])
    }

    @Test func everySymbolExists() {
        #expect(MainToolbar.symbolNames.contains("square.split.2x1"))
        for name in MainToolbar.symbolNames {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "missing SF Symbol \(name)")
        }
        #expect(NSImage(systemSymbolName: "character.book.closed", accessibilityDescription: nil) != nil)
    }

    @Test func modeSegmentsFollowReaderModes() throws {
        #expect(MainToolbar.modeSegments.map(\.label) == ["普通", "同栏", "自由"])
        for (index, segment) in MainToolbar.modeSegments.enumerated() {
            #expect(segment.mode.rawValue == index)
            #expect(Reader.Mode(rawValue: index) == segment.mode)
        }
        let main = makeToolbar(ToolbarTarget())
        let group = try #require(item(main, MainToolbar.ID.mode) as? NSToolbarItemGroup)
        #expect(group.subitems.map(\.label) == ["普通", "同栏", "自由"])
        #expect(group.subitems.allSatisfy { $0.image != nil && $0.toolTip?.isEmpty == false })
        #expect(group.selectionMode == .selectOne)
    }

    @Test func modeSelectionSurvivesToolbarRearranging() throws {
        let main = makeToolbar(ToolbarTarget())
        let group = try #require(item(main, MainToolbar.ID.mode) as? NSToolbarItemGroup)
        #expect(main.selectedModeIndex == 0)
        group.selectedIndex = 2
        #expect(main.selectedModeIndex == 2)
        #expect(Reader.Mode(rawValue: main.selectedModeIndex) == .free)
        // Customizing the toolbar recreates the item; the chosen mode must stay.
        let again = try #require(item(main, MainToolbar.ID.mode) as? NSToolbarItemGroup)
        #expect(again.selectedIndex == 2)
        #expect(main.selectedModeIndex == 2)
    }

    @Test func itemsFollowDocumentState() throws {
        let main = makeToolbar(ToolbarTarget())
        let outline = try #require(item(main, MainToolbar.ID.outline))
        let find = try #require(item(main, MainToolbar.ID.find))
        let mode = try #require(item(main, MainToolbar.ID.mode))
        let history = try #require(item(main, MainToolbar.ID.history) as? NSToolbarItemGroup)
        #expect(!outline.isEnabled && !find.isEnabled && !mode.isEnabled)

        main.update(documentName: "paper.pdf", canGoBack: true, canGoForward: false)
        #expect(outline.isEnabled && find.isEnabled && mode.isEnabled)
        #expect(history.subitems.map(\.isEnabled) == [true, false])

        main.update(documentName: nil, canGoBack: false, canGoForward: false)
        #expect(!outline.isEnabled && !find.isEnabled && !mode.isEnabled)
    }

    @Test func paletteCopiesDoNotReplaceLiveItems() throws {
        let main = makeToolbar(ToolbarTarget())
        let live = try #require(item(main, MainToolbar.ID.recent))
        let copy = main.toolbar(main.toolbar, itemForItemIdentifier: MainToolbar.ID.recent,
                                willBeInsertedIntoToolbar: false)
        #expect(copy !== live)
        #expect(main.recentItem === live)
    }

    @Test func assistantButtonShowsWhatWaits() {
        let main = makeToolbar(ToolbarTarget())
        main.updateAssistant(waiting: 2, showing: true)
        #expect(main.assistantButton.title == "2")
        #expect(main.assistantButton.state == .on)
        #expect(main.assistantButton.accessibilityLabel() == "DD助手，2 件事等你决定")
        main.updateAssistant(waiting: 0, showing: false)
        #expect(main.assistantButton.title.isEmpty)
        #expect(main.assistantButton.state == .off)
    }

    @Test func notesButtonShowsCountAndState() {
        let main = makeToolbar(ToolbarTarget())
        main.updateNotes(count: 3, showing: true)
        #expect(main.notesButton.title == "3")
        #expect(main.notesButton.state == .on)
        #expect(main.notesButton.accessibilityLabel() == "笔记侧栏，3 条笔记")
        main.updateNotes(count: 0, showing: false)
        #expect(main.notesButton.title.isEmpty)
        #expect(main.notesButton.imagePosition == .imageOnly)
    }

    @Test func labeledModeReservesMoreRoomThanIconsOnly() {
        #expect(MainToolbar.reservedWidth(for: .iconAndLabel) > MainToolbar.reservedWidth(for: .iconOnly))
    }

    @Test func splitButtonTracksStateAndMigratesOnce() throws {
        let suite = "DDReader.ToolbarSplitTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let main = makeToolbar(ToolbarTarget())
        main.update(documentName: nil, canGoBack: false, canGoForward: false, inLibrary: false, isSplit: false)
        #expect(!main.splitButton.isEnabled)
        #expect(main.splitButton.state == .off)

        main.update(documentName: "paper.pdf", canGoBack: false, canGoForward: false, inLibrary: false, isSplit: true)
        #expect(main.splitButton.isEnabled)
        #expect(main.splitButton.state == .on)

        main.update(documentName: "paper.pdf", canGoBack: false, canGoForward: false, inLibrary: true, isSplit: true)
        #expect(!main.splitButton.isEnabled)

        // Simulate a legacy toolbar that lacks ID.split: addSplitItemOnce inserts it before ID.find once.
        let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 940, height: 600),
                           styleMask: [.titled], backing: .buffered, defer: false)
        win.toolbar = main.toolbar
        if let idx = main.toolbar.items.firstIndex(where: { $0.itemIdentifier == MainToolbar.ID.split }) {
            main.toolbar.removeItem(at: idx)
        }
        try #require(!main.toolbar.items.contains(where: { $0.itemIdentifier == MainToolbar.ID.split }))
        main.addSplitItemOnce(defaults: defaults)
        let ids = main.toolbar.items.map(\.itemIdentifier)
        let splitIdx = try #require(ids.firstIndex(of: MainToolbar.ID.split))
        let findIdx = try #require(ids.firstIndex(of: MainToolbar.ID.find))
        #expect(splitIdx < findIdx)

        // Removing it afterwards must stay removed on a second migration call.
        main.toolbar.removeItem(at: splitIdx)
        main.addSplitItemOnce(defaults: defaults)
        #expect(!main.toolbar.items.contains(where: { $0.itemIdentifier == MainToolbar.ID.split }))
    }
}
