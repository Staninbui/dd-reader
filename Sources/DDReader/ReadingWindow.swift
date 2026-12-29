import PDFKit

final class ReadingWindow: NSWindow {
    weak var reader: Reader? {
        didSet {
            NotificationCenter.default.addObserver(self, selector: #selector(suspendLookup),
                name: NSApplication.didResignActiveNotification, object: nil)
            // Hover lookup needs pointer moves without a pressed button.
            acceptsMouseMovedEvents = true
        }
    }

    /// Double-click, hover key and lookup-after-drag choices. Tests inject their own.
    var gestures = LookupGestures.shared

    /// Covers the reading page while it is on screen; the page keeps its place underneath.
    weak var library: LibraryView?
    /// True while the active document is an EPUB (gating PDF hover, lookup, and menus).
    var isViewingEPUB = false
    /// Active EPUB reader view, when an EPUB has been opened.
    weak var epubReaderView: EPUBReaderView?
    private var epubMouseDown: (location: CGPoint, pointInEPUB: CGPoint, clickCount: Int)?
    /// Puts the companion's answer away. False when none is up.
    var closeAnswer: (() -> Bool)?
    var showsLibrary: Bool { library?.isHidden == false }

    private enum Lookup {
        case idle
        case pending(NSEvent)
        case link(PDFAnnotation, CGPoint)
        case sliding(ColumnSelection, PDFSelection)
        // Keep the origin in window coordinates while the preview bar resizes.
        case selecting(CGPoint, ColumnSelection?)
        // A plain drag over a recognized page that PDFKit would select in the wrong order.
        case reading(ColumnSelection)
        // A plain drag handed to PDFKit. Its release opens the preview.
        case native
        case cancelled
        // A press on a sticky note or text box: a drag moves it, a click opens its editor.
        // Keeps the item, its page, the press in window coordinates, its frame then, and whether it moved.
        case pageItem(UUID, Int, CGPoint, CGRect, Bool)

        var active: Bool {
            switch self {
            case .pending, .link, .sliding, .selecting, .reading, .pageItem: true
            case .idle, .native, .cancelled: false
            }
        }
    }

    private static let holdMS = 250
    private static let tolerance: CGFloat = 5
    private static let previewMS = 120
    private var lookup = Lookup.idle
    private var hoverPending = false
    var trackingLookup: Bool { lookup.active }
    private var scheduled: DispatchWorkItem?
    private var lastHint = ""

    var scheduleLookup: (Int, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }
    var resumeNative: ((NSEvent, NSEvent) -> Void)?
    /// Tests stand in for PDFKit's own drag tracking after a native hand-off.
    var continueNative: ((NSEvent) -> Void)?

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
        hoverPending = false
        lookup = state
    }

    @objc func cancelLookup() {
        // A sticky note dragged halfway goes back where it was.
        if case let .pageItem(id, _, _, _, _) = lookup { reader?.redrawPageItem(id: id) }
        // Swallow the rest of an interrupted mouse sequence, including its up.
        if lookup.active { finish(.cancelled) }
        reader?.clearQuery()
    }

    /// Switching to another app or window interrupts a press or drag still in
    /// progress, but a finished selection and its preview stay, so the reader
    /// comes back to the line they were on. Esc still clears them.
    @objc func suspendLookup() {
        if isViewingEPUB {
            cancelHover()
            epubMouseDown = nil
            epubReaderView?.cancelPendingHover()
            return
        }
        if lookup.active {
            cancelLookup()
        } else if case .cancelled = lookup {
            // Keep swallowing the rest of an already interrupted mouse sequence.
        } else {
            finish()
        }
    }

    override func resignKey() {
        // The system language download sheet takes key status from its own reader.
        let preparing = workspace?.panel.preparingTranslation == true
            || epubReaderView?.preparingTranslation == true
        if attachedSheet == nil || !preparing { suspendLookup() }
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
            // Same answer as a click: say why nothing was picked, e.g. on punctuation.
            reader.dismissPreview()
            reader.miss(at: start, view.page(for: start, nearest: false).map(reader.scans.messageWithoutWord) ?? tr("此处没有可提取的词"))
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
        case .native:
            // PDFKit keeps tracking the drag. Once it sees the release, preview its selection.
            if let continueNative { continueNative(event) } else { super.sendEvent(event) }
            if up { finishNativeDrag() }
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
                if !up, let drag = scrambledDrag(from: start, in: reader) {
                    finish(.reading(drag))
                    return track(event, in: reader)
                }
                // A drag that leaves before the hold is a normal PDFKit selection.
                finish(!up && gestures.lookUpAfterDrag ? .native : .idle)
                forward(down, followedBy: event)
            }
        case let .reading(drag):
            if up { finish() }
            guard drag.page.document === reader.view.document else { return true }
            reader.update(drag, to: reader.view.convert(event.locationInWindow, from: nil), finished: false)
            // It behaves like PDFKit's own: closing the preview keeps it.
            reader.querySelection = nil
            if up, gestures.lookUpAfterDrag { reader.lookUpNativeSelection(message: "") }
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
        case let .pageItem(id, pageIndex, origin, original, moved):
            let view = reader.view
            guard let page = view.document?.page(at: pageIndex), let bounds = reader.pageBounds(pageIndex) else {
                if up { finish() }
                return true
            }
            let p = event.locationInWindow
            let start = view.convert(view.convert(origin, from: nil), to: page)
            let now = view.convert(view.convert(p, from: nil), to: page)
            let isMoved = moved || hypot(p.x - origin.x, p.y - origin.y) > Self.tolerance
            let frame = isMoved
                ? PageItemLayout.clamp(original.offsetBy(dx: now.x - start.x, dy: now.y - start.y), to: bounds)
                : original
            if up {
                finish()
                if isMoved { reader.movePageItem(id: id, to: frame, undoManager: undoManager) }
                else { reader.editPageItem(id: id) }
            } else {
                lookup = .pageItem(id, pageIndex, origin, original, isMoved)
                if isMoved { reader.previewPageItemFrame(id: id, frame: frame) }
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
                highlight(selection, message: limited ? tr("已限制在起始栏正文") : "", finished: up)
            } else {
                highlight(word, message: tr("栏位不明确，请确认选区"), finished: up)
            }
        }
        return true
    }

    private func scrambledDrag(from start: CGPoint, in reader: Reader) -> ColumnSelection? {
        let point = reader.view.convert(start, from: nil)
        guard let page = reader.view.page(for: point, nearest: false), reader.hasTextLayer(page),
              PageReading.of(page)?.isScrambled == true else { return nil }
        makeFirstResponder(reader.view)
        return reader.beginSelection(at: point, free: true)
    }

    private func forward(_ down: NSEvent, followedBy event: NSEvent) {
        if let resumeNative { resumeNative(down, event); return }
        // PDFKit may run its own tracking loop inside mouseDown.
        NSApp.postEvent(event, atStart: true)
        super.sendEvent(down)
        // When that loop already consumed the release, the drag is over here.
        if case .native = lookup,
           NSApp.currentEvent?.type == .leftMouseUp || NSEvent.pressedMouseButtons & 1 == 0 {
            finishNativeDrag()
        }
    }

    private func finishNativeDrag() {
        finish()
        reader?.lookUpNativeSelection()
    }

    // MARK: - Hover lookup

    private func hover(_ event: NSEvent) {
        guard !isViewingEPUB, let reader, reader.view.document != nil,
              gestures.hoverModifier.isHeld(in: event.modifierFlags),
              !lookup.active, !(firstResponder is NSTextView) else {
            cancelHover()
            return
        }
        let location = event.type == .flagsChanged ? mouseLocationOutsideOfEventStream : event.locationInWindow
        let view = reader.view
        let hit = contentView?.hitTest(location)
        guard view.bounds.contains(view.convert(location, from: nil)),
              hit?.isDescendant(of: view) == true, !(hit is NSScroller) else {
            cancelHover()
            return
        }
        // Pressing the key looks up at once. Moving waits for the pointer to settle.
        let delay = event.type == .flagsChanged ? 0 : Self.previewMS
        after(delay) { window in
            window.hoverPending = false
            guard !window.lookup.active, let reader = window.reader else { return }
            reader.hoverPreview(at: reader.view.convert(location, from: nil))
        }
        hoverPending = true
    }

    private func hoverEPUB(_ event: NSEvent) {
        guard let epub = epubReaderView, epub.session.hasOpenBook,
              gestures.hoverModifier.isHeld(in: event.modifierFlags),
              !(firstResponder is NSTextView) else {
            cancelHover()
            return
        }
        let location = event.type == .flagsChanged ? mouseLocationOutsideOfEventStream : event.locationInWindow
        let hit = contentView?.hitTest(location)
        let pointInWeb = epub.webView.convert(location, from: nil)
        guard epub.webView.bounds.contains(pointInWeb),
              hit?.isDescendant(of: epub.webView) == true,
              hit?.isDescendant(of: epub.lookupCard) != true,
              !(hit is NSScroller) else {
            cancelHover()
            return
        }
        let delay = event.type == .flagsChanged ? 0 : Self.previewMS
        after(delay) { window in
            window.hoverPending = false
            guard window.isViewingEPUB, !window.showsLibrary,
                  let epub = window.epubReaderView else { return }
            epub.hoverLookUp(at: epub.convert(location, from: nil))
        }
        hoverPending = true
    }

    private func cancelHover() {
        guard hoverPending else { return }
        hoverPending = false
        scheduled?.cancel()
        scheduled = nil
    }

    private var workspace: ReadingWorkspace? { reader?.view.superview as? ReadingWorkspace }

    @objc func querySelection() {
        if isViewingEPUB {
            epubReaderView?.queryCurrentSelectionOrToggleSentence()
            return
        }
        guard let reader else { return }
        makeFirstResponder(reader.view)
        if reader.sentence != nil { reader.restoreSelection() }
        else { reader.previewSelection() }
    }

    @objc func toggleSentence() {
        if isViewingEPUB {
            epubReaderView?.toggleSentenceExpansion()
            return
        }
        guard let reader else { return }
        makeFirstResponder(reader.view)
        if reader.sentence == nil { reader.expandSentence() }
        else { reader.restoreSelection() }
    }

    @objc func toggleSidebar() {
        if isViewingEPUB {
            epubReaderView?.toggleLookupPin()
            return
        }
        workspace?.togglePin()
    }

    @objc func toggleNotesSidebar() {
        guard !isViewingEPUB else { return }
        workspace?.toggleNotesSidebar()
    }

    @objc func highlightSelection() {
        guard !isViewingEPUB, let reader, reader.view.document != nil else { return }
        if let mark = reader.highlightCurrentSelection(undoManager: undoManager) {
            reader.view.showNotice(mark.kind.style == .highlight ? tr("已高亮选区") : tr("已给选区加\(mark.kind.title)"), success: true)
        }
    }

    /// 查询 › 标记选区为 › …: the item's token names the kind.
    @objc func markSelectionAs(_ sender: NSMenuItem) {
        guard !isViewingEPUB, let reader, reader.view.document != nil,
              let token = sender.representedObject as? String,
              let kind = MarkKind(token: token) else { return }
        reader.markSelection(as: kind, undoManager: undoManager)
    }

    @objc func removeHighlightsInSelection() {
        guard !isViewingEPUB, let reader, reader.view.document != nil else { return }
        _ = reader.removeHighlightsInCurrentSelection(undoManager: undoManager)
    }

    @objc func composeNote() {
        guard !isViewingEPUB, let reader, reader.view.document != nil, reader.notes != nil else { return }
        if reader.previewResult == nil && reader.view.currentSelection != nil {
            reader.previewSelection()
        }
        guard reader.currentSelectionSnapshot() != nil else { return }
        if workspace?.sidebarTab == .notes {
            workspace?.selectSidebarTab(.query)
        }
        workspace?.panel.openNoteComposer()
    }

    /// 查询 › 加便签 (⌥⌘N): beside the selection, or in the middle of the page on screen.
    @objc func addStickyNote() {
        guard !isViewingEPUB, let reader, reader.view.document != nil else { return }
        reader.addPageItemAtDefaultPlace(.sticky)
    }

    /// 查询 › 加文本框 (⌥⌘T).
    @objc func addTextBox() {
        guard !isViewingEPUB, let reader, reader.view.document != nil else { return }
        reader.addPageItemAtDefaultPlace(.textBox)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // These commands work on the page, which the library covers.
        if showsLibrary, menuItem.target === self { return menuItem.action == #selector(openSearch) }
        if isViewingEPUB, menuItem.target === self {
            guard let epub = epubReaderView, epub.session.hasOpenBook else { return false }
            switch menuItem.action {
            case #selector(querySelection), #selector(toggleSentence),
                 #selector(toggleSidebar), #selector(returnToText):
                return true
            default:
                return false
            }
        }
        if menuItem.action == #selector(addStickyNote) || menuItem.action == #selector(addTextBox) {
            return reader?.view.document != nil && reader?.notes != nil
        }
        if menuItem.action == #selector(removeHighlightsInSelection) {
            return reader?.hasHighlightsInCurrentSelection == true
        }
        if menuItem.action == #selector(markSelectionAs(_:)) {
            let token = menuItem.representedObject as? String
            menuItem.state = token == reader?.markPreferences.lastKind.token ? .on : .off
            return reader?.view.document != nil && reader?.view.currentSelection != nil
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
           delegate === workspace?.hud?.pageField { return false }
        return true
    }

    @objc func openSearch() {
        if showsLibrary {
            library?.focusSearch()
            return
        }
        guard !isViewingEPUB, reader?.view.document != nil, !editingNonSearchText else { return }
        workspace?.searchBar.focus()
    }

    @objc func nextSearchMatch() {
        guard !isViewingEPUB, workspace?.searchBar.isOpen == true else { return }
        reader?.search.next()
    }

    @objc func previousSearchMatch() {
        guard !isViewingEPUB, workspace?.searchBar.isOpen == true else { return }
        reader?.search.previous()
    }

    @objc func closeSearch() {
        guard !isViewingEPUB else { return }
        workspace?.searchBar.close()
    }

    @objc func returnToText() {
        if isViewingEPUB {
            cancelHover()
            epubMouseDown = nil
            epubReaderView?.returnToText()
            return
        }
        let scope = reader?.sentence
        cancelLookup()
        if let scope, !scope.wasQuery, scope.page.document === reader?.view.document {
            reader?.view.currentSelection = scope.original
        }
        makeFirstResponder(reader?.view)
    }

    override func sendEvent(_ event: NSEvent) {
        if showsLibrary {
            if event.type == .keyDown, event.keyCode == 53, !(firstResponder is NSTextView), closeAnswer?() == true { return }
            super.sendEvent(event)
            return
        }
        if isViewingEPUB {
            handleEPUBEvent(event)
            return
        }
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
            if !(firstResponder is NSTextView), workspace?.references.closeOne() == true { return }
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
            if !(firstResponder is NSTextView), closeAnswer?() == true { return }
            if !(firstResponder is NSTextView), workspace?.references.closeOne(pinnedToo: true) == true { return }
        }
        if event.type == .keyDown, event.keyCode == 48, let reader, reader.formSession != nil, reader.formEditor == nil,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           !(firstResponder is NSTextView), (firstResponder as? NSView)?.isDescendant(of: reader.view) == true {
            reader.editFormField(after: reader.lastFormField, backwards: event.modifierFlags.contains(.shift))
            return
        }
        if event.type == .scrollWheel && lookup.active { cancelLookup() }
        if event.type == .mouseMoved || event.type == .flagsChanged { hover(event) }
        if event.type == .mouseMoved, !lookup.active {
            workspace?.references.pointerMoved(to: event.locationInWindow, over: contentView?.hitTest(event.locationInWindow),
                                               flags: event.modifierFlags)
        }
        if event.type == .leftMouseDown { workspace?.references.pressed(at: event.locationInWindow) }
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
            if let editor = reader.formEditor {
                if hit?.isDescendant(of: editor.container) == true {
                    super.sendEvent(event)
                    return
                }
                reader.finishFormEditing()
            }
            if view.document != nil, view.bounds.contains(point),
               hit?.isDescendant(of: view) == true, !(hit is NSScroller) {
                reader.dismissPreview()
                // Sticky notes and text boxes sit above the text: pressing one moves or edits it.
                if event.clickCount <= 2,
                   event.modifierFlags.intersection([.shift, .control, .command, .option]).isEmpty,
                   let page = view.page(for: point, nearest: false), let doc = view.document {
                    let pageIndex = doc.index(for: page)
                    if pageIndex != NSNotFound,
                       let item = reader.pageItemHit(pageIndex: pageIndex, pagePoint: view.convert(point, to: page)) {
                        makeFirstResponder(view)
                        lookup = .pageItem(item.id, pageIndex, event.locationInWindow, item.frame.cgRect, false)
                        return
                    }
                }
                // A form field takes the click in every selection mode, or it could not be filled in.
                // Text is typed into this app's own box; buttons and menus are PDFKit's.
                if !event.modifierFlags.contains(.option), let key = reader.formTextField(at: point) {
                    // The rest of this press has nothing left to do.
                    finish(.cancelled)
                    reader.editFormField(key)
                    return
                }
                if !event.modifierFlags.contains(.option), let page = view.page(for: point, nearest: false),
                   page.annotations.contains(where: {
                       FormFilling.isFillable($0) && $0.bounds.contains(view.convert(point, to: page))
                   }) {
                    super.sendEvent(event)
                    return
                }
                if reader.mode != .normal || event.modifierFlags.contains(.option) {
                    makeFirstResponder(view)
                    lookup = .selecting(event.locationInWindow, nil)
                    return
                }
                if event.clickCount <= 2, event.modifierFlags.intersection([.shift, .control, .command]).isEmpty,
                   let page = view.page(for: point, nearest: false) {
                    let local = view.convert(point, to: page)
                    let interactiveAnnotation = page.annotations.reversed().first {
                        !HighlightRenderer.isHighlightAnnotation($0) && $0.bounds.contains(local)
                    }
                    if let annotation = interactiveAnnotation {
                        if event.clickCount == 1,
                           annotation.type == "Link" || annotation.type == PDFAnnotationSubtype.link.rawValue,
                           annotation.action is PDFActionGoTo || annotation.action == nil && annotation.url == nil {
                            lookup = .link(annotation, local)
                            return
                        }
                        super.sendEvent(event)
                        return
                    }
                    lookup = .pending(event)
                    // A double-click is a long press that needs no wait: it looks up the
                    // word at once, and keeping the button down slides like a hold.
                    if event.clickCount == 2 { activate() }
                    else { after(Self.holdMS) { $0.activate() } }
                    return
                }
            }
        } else if track(event, in: reader) {
            return
        }
        super.sendEvent(event)
    }

    private func handleEPUBEvent(_ event: NSEvent) {
        guard let epub = epubReaderView else {
            super.sendEvent(event)
            return
        }
        if event.type == .keyDown, event.keyCode == 53 {
            if let editor = firstResponder as? NSTextView, editor.hasMarkedText() {
                super.sendEvent(event)
                return
            }
            if epub.lookupPanel.editingQuery {
                returnToText()
                return
            }
            if hoverPending || epub.hasActiveLookup {
                returnToText()
                return
            }
            if !(firstResponder is NSTextView), closeAnswer?() == true { return }
            super.sendEvent(event)
            return
        }
        if event.type == .mouseMoved || event.type == .flagsChanged {
            hoverEPUB(event)
            super.sendEvent(event)
            return
        }
        if event.type == .scrollWheel {
            cancelHover()
            let hit = contentView?.hitTest(event.locationInWindow)
            if hit?.isDescendant(of: epub.lookupCard) != true {
                epub.webViewDidScroll()
            }
            super.sendEvent(event)
            return
        }
        if event.type == .leftMouseDown {
            cancelHover()
            let hit = contentView?.hitTest(event.locationInWindow)
            if hit?.isDescendant(of: epub.webView) == true,
               hit?.isDescendant(of: epub.lookupCard) != true,
               !(hit is NSScroller) {
                let pointInEPUB = epub.convert(event.locationInWindow, from: nil)
                epubMouseDown = (event.locationInWindow, pointInEPUB, event.clickCount)
                epub.dismissFloatingLookup()
            } else {
                epubMouseDown = nil
            }
            super.sendEvent(event)
            return
        }
        if event.type == .leftMouseUp {
            let down = epubMouseDown
            epubMouseDown = nil
            super.sendEvent(event)
            guard let down else { return }
            let up = event.locationInWindow
            let pointInEPUB = epub.convert(up, from: nil)
            let dragged = hypot(up.x - down.location.x, up.y - down.location.y) > Self.tolerance
            if down.clickCount == 2, !dragged,
               event.modifierFlags.intersection([.shift, .control, .command, .option]).isEmpty {
                epub.lookUpAfterDoubleClick(at: pointInEPUB)
            } else if gestures.lookUpAfterDrag, dragged {
                epub.lookUpCurrentSelectionIfWorthwhile(startedAt: down.pointInEPUB)
            }
            return
        }
        super.sendEvent(event)
    }
}
