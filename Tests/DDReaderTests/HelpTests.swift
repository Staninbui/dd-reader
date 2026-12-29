import Testing
import Foundation
import PDFKit
@testable import DDReader

@MainActor
@Suite
struct HelpTests {
    @Test func sampleDocumentIsFoundAndHasText() throws {
        let url = try #require(HelpCenter.sampleURL(bundle: Bundle(for: NSObject.self)))
        let doc = try #require(PDFDocument(url: url))
        #expect(doc.pageCount == 2)
        #expect(doc.page(at: 0)?.string?.contains("honeybee") == true)
    }

    @Test func quickStartIsShownOnceAndCanBeSkipped() throws {
        let suite = "DDReader.HelpTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(HelpCenter.shouldShowQuickStart(defaults: defaults, environment: [:]))
        HelpCenter.markQuickStartSeen(defaults: defaults)
        #expect(!HelpCenter.shouldShowQuickStart(defaults: defaults, environment: [:]))
        let fresh = try #require(UserDefaults(suiteName: suite + ".2"))
        defer { fresh.removePersistentDomain(forName: suite + ".2") }
        #expect(!HelpCenter.shouldShowQuickStart(defaults: fresh, environment: ["DDREADER_SKIP_QUICK_START": "1"]))
    }

    @Test func quickStartCoversTheFourFirstSteps() {
        let text = HelpCenter.quickStartText
        for word in ["双击", "拖选", "高亮", "Obsidian", "Anki"] { #expect(text.contains(word)) }
        #expect(HelpCenter.shortcutText.contains("⇧⌘H"))
    }

    @Test func sideBySideShortcutsAreListedWithoutCollisions() {
        let text = HelpCenter.shortcutText
        #expect(text.contains("⌘\\"))
        #expect(text.contains("⌥⌘\\"))
        #expect(HelpCenter.shortcuts.contains { $0.0 == "左右并排阅读" && $0.1 == "⌘\\" })
        #expect(HelpCenter.shortcuts.contains { $0.0 == "切换到另一边" && $0.1 == "⌥⌘\\" })

        let tokens = HelpCenter.shortcuts
            .flatMap { $0.1.components(separatedBy: " / ") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        #expect(Set(tokens).count == tokens.count, "duplicate shortcut tokens found in HelpCenter.shortcuts: \(tokens)")
    }
}
