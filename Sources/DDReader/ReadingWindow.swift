import PDFKit

final class ReadingWindow: NSWindow {
    weak var reader: Reader? {
        didSet {
            NotificationCenter.default.addObserver(self, selector: #selector(cancelLookup),
                name: NSApplication.didResignActiveNotification, object: nil)
        }
    }

    private enum Lookup {
        case idle
        case pending(NSEvent)
        case link(PDFAnnotation, CGPoint)
        case sliding(ColumnSelection, PDFSelection)
        // Keep the origin in window coordinates while the preview bar resizes.
        case selecting(CGPoint, ColumnSelection?)
        case cancelled

        var active: Bool {
            switch self {
            case .pending, .link, .sliding, .selecting: true
            case .idle, .cancelled: false
            }
        }
    }

    private static let holdMS = 250
    private static let tolerance: CGFloat = 5
    private static let previewMS = 120
    private var lookup = Lookup.idle
    var trackingLookup: Bool { lookup.active }
    private var scheduled: DispatchWorkItem?
    private var lastHint = ""

    var scheduleLookup: (Int, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }
    var resumeNative: ((NSEvent, NSEvent) -> Void)?

    private func after(_ ms: Int, _ action: @escaping @MainActor (ReadingWindow) -> Void) {
        scheduled?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        scheduled = work
        scheduleLookup(ms, work)
    }

    private func finish(_ state: Lookup = .idle) {
        scheduled?.cancel()
        scheduled = nil
        lookup = state
    }

    @objc func cancelLookup() {
        // Swallow the rest of an interrupted mouse sequence, including its up.
        if lookup.active { finish(.cancelled) }
        reader?.clearQuery()
    }

    override func resignKey() {
        // The system language download sheet takes key status from its own reader.
        if attachedSheet == nil || workspace?.panel.preparingTranslation != true { cancelLookup() }
        super.resignKey()
    }

    private func activate() {
        guard case let .pending(down) = lookup, let reader else { return }
        let view = reader.view
        let start = view.convert(down.locationInWindow, from: nil)
        makeFirstResponder(view)
        view.clearSelection()
        guard var column = reader.beginSelection(at: start, free: false) else {
            finish(.cancelled)
            reader.preview(at: start)
            return
        }
        guard let word = WordPreview.word(at: start, in: view, column: column) else {
            finish(.cancelled)
            return
        }
        column.prepareSlide()
        lookup = .sliding(column, word)
        highlight(word, message: "", finished: false)
    }

    private func highlight(_ selection: PDFSelection, message: String, finished: Bool) {
        guard let reader else { return }
        // Pointer jitter within one snapped range must not keep postponing its preview.
        if !finished, lastHint == message, let current = reader.view.currentSelection,
           let page = selection.pages.first {
            let count = selection.numberOfTextRanges(on: page)
            if current.numberOfTextRanges(on: page) == count && (0..<count).allSatisfy({
                current.range(at: $0, on: page) == selection.range(at: $0, on: page)
            }) { return }
        }
        lastHint = message
        reader.view.currentSelection = selection
        reader.querySelection = reader.view.currentSelection
        if finished {
            finish()
            reader.previewSelection(message: message)
        } else {
            after(Self.previewMS) { window in
                guard case .sliding = window.lookup, let reader = window.reader,
                      reader.view.currentSelection === selection else { return }
                reader.previewSelection(message: message)
            }
        }
    }

    private func track(_ event: NSEvent, in reader: Reader) -> Bool {
        let up = event.type == .leftMouseUp
        switch lookup {
        case .idle: return false
        case .cancelled:
            if up { finish() }
        case let .link(link, origin):
            guard up else { return true }
            finish()
            let local = reader.view.convert(event.locationInWindow, from: nil)
            if let page = link.page, page.document === reader.view.document,
               link.bounds.contains(reader.view.convert(local, to: page)) {
                reader.navigation.visit(link.destination, link: link, click: origin)
            }
        case let .pending(down):
            let p = event.locationInWindow, start = down.locationInWindow
            if up || hypot(p.x - start.x, p.y - start.y) > Self.tolerance {
                finish()
                forward(down, followedBy: event)
            }
        case let .selecting(origin, existing):
            let view = reader.view
            let start = view.convert(origin, from: nil)
            let point = view.convert(event.locationInWindow, from: nil)
            if up { finish() }
            if existing == nil && hypot(point.x - start.x, point.y - start.y) < 3 {
                if up { reader.preview(at: start) }
                return true
            }
            if let drag = existing ?? reader.beginSelection(at: start, free: reader.mode == .free) {
                if !up { lookup = .selecting(origin, drag) }
                reader.update(drag, to: point, finished: up)
            } else if up {
                reader.preview(at: start)
            }
        case let .sliding(column, word):
            let view = reader.view
            let point = view.convert(event.locationInWindow, from: nil)
            guard column.page.document === view.document, view.bounds.contains(point) else {
                if up { cancelLookup() }
                return true
            }
            let local = view.convert(point, to: column.page)
            if word.selectionsByLine().contains(where: { $0.bounds(for: column.page).contains(local) }) {
                highlight(word, message: "", finished: up)
            } else if case let .selected(selection, limited) = column.select(to: local) {
                highlight(selection, message: limited ? "已限制在起始栏正文" : "", finished: up)
            } else {
                highlight(word, message: "栏位不明确，请确认选区", finished: up)
            }
        }
        return true
    }

    private func forward(_ down: NSEvent, followedBy event: NSEvent) {
        if let resumeNative { resumeNative(down, event); return }
        // PDFKit may run its own tracking loop inside mouseDown.
        NSApp.postEvent(event, atStart: true)
        super.sendEvent(down)
    }

    private var workspace: ReadingWorkspace? { reader?.view.superview as? ReadingWorkspace }

    @objc func querySelection() {
        guard let reader else { return }
        makeFirstResponder(reader.view)
        if reader.sentence != nil { reader.restoreSelection() }
        else { reader.previewSelection() }
    }

    @objc func toggleSentence() {
        guard let reader else { return }
        makeFirstResponder(reader.view)
        if reader.sentence == nil { reader.expandSentence() }
        else { reader.restoreSelection() }
    }

    @objc func toggleSidebar() { workspace?.togglePin() }

    @objc func toggleNotesSidebar() {
        workspace?.toggleNotesSidebar()
    }

    @objc func highlightSelection() {
        guard let reader, reader.view.document != nil else { return }
        if reader.highlightCurrentSelection(undoManager: undoManager) != nil {
            reader.view.showNotice("已高亮选区")
        }
    }

    @objc func removeHighlightsInSelection() {
        guard let reader, reader.view.document != nil else { return }
        _ = reader.removeHighlightsInCurrentSelection(undoManager: undoManager)
    }

    @objc func composeNote() {
        guard let reader, reader.view.document != nil, reader.notes != nil else { return }
        if reader.previewResult == nil && reader.view.currentSelection != nil {
            reader.previewSelection()
        }
        guard reader.currentSelectionSnapshot() != nil else { return }
        if workspace?.sidebarTab == .notes {
            workspace?.selectSidebarTab(.query)
        }
        workspace?.panel.openNoteComposer()
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(removeHighlightsInSelection) {
            return reader?.hasHighlightsInCurrentSelection == true
        }
        if menuItem.action == #selector(highlightSelection) || menuItem.action == #selector(composeNote) {
            return reader?.view.document != nil && reader?.view.currentSelection != nil
        }
        return super.validateMenuItem(menuItem)
    }

    private var editingNonSearchText: Bool {
        guard let editor = firstResponder as? NSTextView else { return false }
        if workspace?.searchBar.isEditing(editor) == true { return false }
        if let delegate = editor.delegate as? NSView,
           delegate.accessibilityLabel() == "页码" { return false }
        return true
    }

    @objc func openSearch() {
        guard reader?.view.document != nil, !editingNonSearchText else { return }
        workspace?.searchBar.focus()
    }

    @objc func nextSearchMatch() {
        guard workspace?.searchBar.isOpen == true else { return }
        reader?.search.next()
    }

    @objc func previousSearchMatch() {
        guard workspace?.searchBar.isOpen == true else { return }
        reader?.search.previous()
    }

    @objc func closeSearch() {
        workspace?.searchBar.close()
    }

    @objc func returnToText() {
        let scope = reader?.sentence
        cancelLookup()
        if let scope, !scope.wasQuery, scope.page.document === reader?.view.document {
            reader?.view.currentSelection = scope.original
        }
        makeFirstResponder(reader?.view)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            if let noteView = firstResponder as? NoteTextView {
                if noteView.hasMarkedText() {
                    super.sendEvent(event)
                } else if noteView === workspace?.notesSidebar.inlineTextView {
                    workspace?.notesSidebar.cancelActiveEdit()
                } else {
                    workspace?.panel.noteComposer.collapse()
                }
                return
            }
            if lookup.active || workspace?.panel.editingQuery == true {
                returnToText()
                return
            }
            if workspace?.searchBar.isOpen == true {
                if let editor = firstResponder as? NSTextView {
                    if workspace?.searchBar.isEditing(editor) == true {
                        if editor.hasMarkedText() {
                            super.sendEvent(event)
                        } else {
                            closeSearch()
                        }
                        return
                    }
                } else {
                    closeSearch()
                    return
                }
            }
            if !(firstResponder is NSTextView) && (reader?.hasQuery == true || workspace?.panel.hasContent == true) {
                returnToText()
                return
            }
        }
        if event.type == .scrollWheel && lookup.active { cancelLookup() }
        guard let reader, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) else {
            super.sendEvent(event)
            return
        }
        let view = reader.view
        let point = view.convert(event.locationInWindow, from: nil)
        if event.type == .leftMouseDown {
            if lookup.active { cancelLookup() }
            finish()
            let hit = contentView?.hitTest(event.locationInWindow)
            if view.document != nil, view.bounds.contains(point),
               hit?.isDescendant(of: view) == true, !(hit is NSScroller) {
                reader.dismissPreview()
                if reader.mode != .normal || event.modifierFlags.contains(.option) {
                    makeFirstResponder(view)
                    lookup = .selecting(event.locationInWindow, nil)
                    return
                }
                if event.clickCount == 1, event.modifierFlags.intersection([.shift, .control, .command]).isEmpty,
                   let page = view.page(for: point, nearest: false) {
                    let local = view.convert(point, to: page)
                    let interactiveAnnotation = page.annotations.reversed().first {
                        !HighlightRenderer.isHighlightAnnotation($0) && $0.bounds.contains(local)
                    }
                    if let annotation = interactiveAnnotation {
                        if annotation.type == "Link" || annotation.type == PDFAnnotationSubtype.link.rawValue,
                           annotation.action is PDFActionGoTo || annotation.action == nil && annotation.url == nil {
                            lookup = .link(annotation, local)
                            return
                        }
                        super.sendEvent(event)
                        return
                    }
                    lookup = .pending(event)
                    after(Self.holdMS) { $0.activate() }
                    return
                }
            }
        } else if track(event, in: reader) {
            return
        }
        super.sendEvent(event)
    }
}
