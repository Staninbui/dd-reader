import Foundation

struct ChapterReminder: Equatable, Sendable {
    let chapterIndex: Int
    let chapterTitle: String
    let unresolvedCount: Int
}

/// Tracks chapter progression within an open document session so the companion reminds
/// the reader about unresolved "稍后弄懂" items at most once per chapter.
struct LaterChapterReminder: Sendable {
    private(set) var currentChapter: (index: Int, title: String)?
    private(set) var lastPageIndex: Int?
    private(set) var remindedKeys: Set<String> = []

    mutating func reset() {
        currentChapter = nil
        lastPageIndex = nil
        remindedKeys.removeAll()
    }

    mutating func seed(chapter index: Int?, title: String?, pageIndex: Int?) {
        if let index {
            currentChapter = (index, title ?? "")
        } else {
            currentChapter = nil
        }
        lastPageIndex = pageIndex
    }

    mutating func checkTransition(
        toChapter index: Int?,
        title: String?,
        pageIndex: Int,
        unresolvedCountInPrevious: (Int, String) -> Int
    ) -> ChapterReminder? {
        defer {
            lastPageIndex = pageIndex
            if let index {
                currentChapter = (index, title ?? "")
            } else {
                currentChapter = nil
            }
        }
        guard let prev = currentChapter, let newIndex = index, newIndex > prev.index else {
            return nil
        }
        let key = "\(prev.index)|\(prev.title)"
        guard !remindedKeys.contains(key) else { return nil }
        let count = unresolvedCountInPrevious(prev.index, prev.title)
        guard count > 0 else { return nil }
        remindedKeys.insert(key)
        return ChapterReminder(chapterIndex: prev.index, chapterTitle: prev.title, unresolvedCount: count)
    }

    mutating func checkPageOrScroll(
        toChapter index: Int?,
        title: String?,
        pageIndex: Int,
        pageCount: Int,
        unresolvedCount: (Int, String) -> Int
    ) -> ChapterReminder? {
        let prevPage = lastPageIndex
        if let transition = checkTransition(
            toChapter: index,
            title: title,
            pageIndex: pageIndex,
            unresolvedCountInPrevious: unresolvedCount
        ) {
            return transition
        }
        return checkDocumentEnd(
            currentPageIndex: pageIndex,
            previousPageIndex: prevPage,
            pageCount: pageCount,
            unresolvedCountInCurrent: unresolvedCount
        )
    }

    mutating func checkDocumentEnd(
        currentPageIndex: Int,
        pageCount: Int,
        unresolvedCountInCurrent: (Int, String) -> Int
    ) -> ChapterReminder? {
        checkDocumentEnd(
            currentPageIndex: currentPageIndex,
            previousPageIndex: lastPageIndex,
            pageCount: pageCount,
            unresolvedCountInCurrent: unresolvedCountInCurrent
        )
    }

    private mutating func checkDocumentEnd(
        currentPageIndex: Int,
        previousPageIndex: Int?,
        pageCount: Int,
        unresolvedCountInCurrent: (Int, String) -> Int
    ) -> ChapterReminder? {
        guard pageCount > 1,
              currentPageIndex == pageCount - 1,
              let prevPage = previousPageIndex,
              prevPage < currentPageIndex else {
            return nil
        }
        lastPageIndex = currentPageIndex
        guard let current = currentChapter else { return nil }
        let key = "\(current.index)|\(current.title)"
        guard !remindedKeys.contains(key) else { return nil }
        let count = unresolvedCountInCurrent(current.index, current.title)
        guard count > 0 else { return nil }
        remindedKeys.insert(key)
        return ChapterReminder(chapterIndex: current.index, chapterTitle: current.title, unresolvedCount: count)
    }
}
