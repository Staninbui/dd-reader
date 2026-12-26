import Foundation
import Testing
@testable import DDReader

/// Sheets drawn dot by dot: “print” is letters of a few dots with blanks between them.
struct ScanCoverageTests {
    private struct Sheet {
        let width = 600, height = 780
        var gray: [UInt8]
        init(paper: UInt8 = 250) { gray = [UInt8](repeating: paper, count: 600 * 780) }

        /// `top` counts from the top of the page. Returns its box on the page.
        @discardableResult
        mutating func line(top: Int, left: Int = 60, right: Int = 540, tall: Int = 12, ink: UInt8 = 40) -> CGRect {
            for column in left..<right where column % 6 < 4 && column % 36 < 30 {
                for row in top..<(top + tall) where (row + column / 6) % 3 != 0 { gray[row * width + column] = ink }
            }
            return CGRect(x: left, y: height - top - tall, width: right - left, height: tall)
        }

        mutating func fill(_ rows: Range<Int>, _ columns: Range<Int>, _ shade: (Int, Int) -> UInt8) {
            for row in rows { for column in columns { gray[row * width + column] = shade(row, column) } }
        }

        var coverage: ScanCoverage? {
            ScanCoverage(box: CGRect(x: 0, y: 0, width: width, height: height), width: width, height: height, gray: gray)
        }
    }

    @Test(arguments: [16, 20, 30]) func linesNobodyReadAreCounted(_ step: Int) throws {
        var sheet = Sheet()
        let boxes = (0..<9).map { sheet.line(top: 80 + $0 * step) }
        let coverage = try #require(sheet.coverage)
        #expect(coverage.missed(lines: boxes) == 0)
        #expect(coverage.missed(lines: Array(boxes.dropFirst(4))) == 4)
        #expect(coverage.missed(lines: [boxes[0], boxes[1], boxes[3], boxes[5], boxes[6], boxes[7], boxes[8]]) == 2)
    }

    /// Set tight, or a little askew, lines grow together.
    @Test func linesGrownTogetherAreCountedOneByOne() throws {
        var sheet = Sheet()
        let read = (0..<5).map { sheet.line(top: 80 + $0 * 20) }
        for index in 0..<4 { sheet.line(top: 300 + index * 14) }
        sheet.fill(300..<354, 60..<63) { _, _ in 40 }
        #expect(try #require(sheet.coverage).missed(lines: read) == 4)
    }

    @Test func oldPaperIsStillPaper() throws {
        var sheet = Sheet(paper: 190)
        let boxes = (0..<8).map { sheet.line(top: 80 + $0 * 22, ink: 70) }
        #expect(try #require(sheet.coverage).missed(lines: Array(boxes.prefix(5))) == 3)
    }

    @Test func picturesRulesAndSpecksAreNoLines() throws {
        var sheet = Sheet()
        let boxes = (0..<6).map { sheet.line(top: 80 + $0 * 22) }
        sheet.fill(300..<301, 60..<540) { _, _ in 0 }
        sheet.fill(330..<560, 100..<500) { row, column in UInt8(60 + (row * 7 + column * 3) % 90) }
        for index in 0..<30 { sheet.fill((600 + index * 5)..<(602 + index * 5), (40 + index * 17)..<(42 + index * 17)) { _, _ in 30 } }
        #expect(try #require(sheet.coverage).missed(lines: boxes) == 0)
    }

    @Test func withNothingToCompareItSaysNothing() throws {
        var sheet = Sheet()
        for index in 0..<6 { sheet.line(top: 80 + index * 22) }
        let coverage = try #require(sheet.coverage)
        #expect(coverage.missed(lines: []) == 0)
        // Upright lines, as in Japanese books.
        #expect(coverage.missed(lines: [CGRect(x: 100, y: 100, width: 14, height: 500)]) == 0)
        #expect(Sheet(paper: 60).coverage == nil)
    }

    @Test func aStrayLineIsNotWorthAWord() {
        #expect(!ScanCoverage.isPartial(missed: 0, read: 9))
        #expect(!ScanCoverage.isPartial(missed: 1, read: 3))
        #expect(!ScanCoverage.isPartial(missed: 3, read: 40))
        #expect(ScanCoverage.isPartial(missed: 4, read: 5))
    }
}

struct ScanReadinessTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "DDReader-ready-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func anotherBuildPreparesAgain() throws {
        try withDefaults { defaults in
            let first = ScanReadiness(defaults: defaults, build: "1")
            #expect(!first.isReady)
            first.markReady()
            #expect(first.isReady && !ScanReadiness(defaults: defaults, build: "2").isReady)
        }
    }

    /// Once asked for, the next start removes what macOS prepared, only that, and only once for each build.
    @Test func whatWasPreparedIsMadeAnewOnce() throws {
        try withDefaults { defaults in
            let caches = FileManager.default.temporaryDirectory.appendingPathComponent("DD-caches-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: caches) }
            let model = caches.appendingPathComponent(ScanReadiness.modelFolder), other = caches.appendingPathComponent("other")
            func prepare() throws {
                for folder in [model, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            }
            func isThere(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
            let ready = ScanReadiness(defaults: defaults, build: "1")
            try prepare()
            ready.markReady()
            ready.repairIfAsked(caches: caches)
            #expect(isThere(model) && ready.isReady, "nobody asked")

            #expect(ready.askForRepair())
            ready.repairIfAsked(caches: caches)
            #expect(!isThere(model) && isThere(other) && !ready.isReady)

            try prepare()
            #expect(!ready.askForRepair(), "it did not help, so it is the page")
            ready.repairIfAsked(caches: caches)
            #expect(isThere(model))
            #expect(ScanReadiness(defaults: defaults, build: "2").askForRepair())
        }
    }
}
