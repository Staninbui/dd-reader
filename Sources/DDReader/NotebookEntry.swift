import Foundation

/// One thing the reader wrote in a book: a note hung on its words, or a sticky note or text box
/// placed on a page. The notes sidebar lists them together.
enum NotebookEntry: Equatable, Identifiable, Sendable {
    case note(ReadingNote)
    case item(PageItem)

    var id: UUID {
        switch self {
        case let .note(note): note.id
        case let .item(item): item.id
        }
    }

    var readingNote: ReadingNote? {
        guard case let .note(note) = self else { return nil }
        return note
    }

    var pageIndex: Int {
        switch self {
        case let .note(note): note.source.pageIndex
        case let .item(item): item.pageIndex
        }
    }

    /// Where it starts on its page, for the reading order.
    var firstLine: CGRect {
        switch self {
        case let .note(note): note.source.allPageRegions.first?.lineRects.first?.cgRect ?? .zero
        case let .item(item): item.frame.cgRect
        }
    }

    var createdAt: Date {
        switch self {
        case let .note(note): note.createdAt
        case let .item(item): item.createdAt
        }
    }

    func matches(_ query: String) -> Bool {
        switch self {
        case let .note(note):
            NoteOrdering.matchesQuery(note, query: query)
        case let .item(item):
            NoteOrdering.matches([item.text, item.kind.title, tr("第 \(item.pageIndex + 1) 页"), String(item.pageIndex + 1)],
                                 query: query)
        }
    }
}

extension PageItem {
    /// It holds words. An empty one is only a mark on the page and is listed nowhere.
    var isWritten: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension NoteStore {
    /// Sticky notes and text boxes with words in them.
    var writtenPageItems: [PageItem] { pageItems.filter(\.isWritten) }
}
