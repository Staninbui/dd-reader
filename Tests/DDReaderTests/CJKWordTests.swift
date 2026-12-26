import PDFKit
import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct CJKWordTests {
    func sample(_ lines: [String]) throws -> PDFDocument {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (i, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 60, y: 700 - i * 24)
            let text = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 16)])
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        context.endPDFPage()
        context.closePDF()
        return try #require(PDFDocument(data: data as Data))
    }

    private func point(_ fragment: String, on page: PDFPage, in view: PDFView) throws -> CGPoint {
        let index = try #require(page.string as NSString?).range(of: fragment).location
        try #require(index != NSNotFound)
        let rect = try #require(page.selection(for: NSRange(location: index, length: 1))).bounds(for: page)
        return view.convert(CGPoint(x: rect.midX, y: rect.midY), from: page)
    }

    @Test func runCrossesOnlyAllowedLineBreaks() throws {
        let source = "注意機\n構を用いた" as NSString
        let joined = try #require(CJKWords.run(in: source, around: NSRange(location: 0, length: 1)) { _, _ in true })
        #expect(joined.text == "注意機構を用いた")
        #expect(joined.offsets[2] == 2 && joined.offsets[3] == 4)
        let kept = CJKWords.run(in: source, around: NSRange(location: 0, length: 1)) { _, _ in false }
        #expect(kept?.text == "注意機")
        // Latin text and punctuation end a run.
        let mixed = CJKWords.run(in: "Transformerの自己注意、続き" as NSString,
                                 around: NSRange(location: 11, length: 1)) { _, _ in true }
        #expect(mixed?.text == "の自己注意")
    }

    /// Recognized text once it was put in order: words run over the ends of its lines.
    @Test func wordsOfAPageInOrder() throws {
        let source = "気圧は下がり、風は北東から。\u{2029}剪齐灯芯,再" as NSString
        func word(_ place: Int, _ hint: String) -> String? {
            CJKWords.word(at: place, in: source, hint: hint).map { source.substring(with: $0) }
        }
        #expect(word(0, "ja") == "気圧" && word(1, "ja") == "気圧")
        #expect(word(6, "ja") == nil && word(source.length, "ja") == nil && word(-1, "ja") == nil)
        #expect(word(source.range(of: "芯").location, "zh-Hans")?.contains("芯") == true)
        #expect(word(source.range(of: "芯").location, "zh-Hans")?.contains(",") == false)
    }

    @Test func aSentenceEndsAtAWideFullStop() throws {
        let reader = Reader()
        let doc = try sample(["注意機構を使う。長い文でも精度が", "落ちにくい。次の節で述べる。"])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        reader.preview(at: try point("精", on: page, in: reader.view))
        try #require(reader.previewResult != nil)
        reader.expandSentence()
        #expect(reader.previewResult?.query == "長い文でも精度が落ちにくい。")
        #expect(!reader.needsConfirmation)
    }

    @Test func wordsMapBackAcrossLineBreaks() throws {
        let source = "自然言語処理では注意機\n構が使われる。" as NSString
        let run = try #require(CJKWords.run(in: source, around: NSRange(location: 0, length: 1)) { _, _ in true })
        let words = CJKWords.words(in: run, hint: "ja")
        #expect(words.count >= 4)
        let machine = source.range(of: "機").location, structure = source.range(of: "構").location
        let hit = try #require(words.first { NSLocationInRange(machine, $0) })
        #expect(NSLocationInRange(structure, hit))
        #expect(words.allSatisfy { NSMaxRange($0) <= source.length })
        #expect(!words.contains { source.substring(with: $0).contains("。") })
    }

    @Test nonisolated func wrappedLineGeometry() {
        let end = CGRect(x: 300, y: 700, width: 16, height: 18)
        #expect(CJKWords.continues(end, CGRect(x: 60, y: 676, width: 16, height: 18)))
        #expect(!CJKWords.continues(end, CGRect(x: 320, y: 700, width: 16, height: 18)))
        #expect(!CJKWords.continues(end, CGRect(x: 340, y: 760, width: 16, height: 18)))
        #expect(!CJKWords.continues(end, CGRect(x: 60, y: 560, width: 16, height: 18)))
        // A heading or footnote of another size is not the same text.
        #expect(!CJKWords.continues(end, CGRect(x: 60, y: 676, width: 26, height: 28)))
        // Vertical text goes on in the next column to the left, from the top.
        #expect(CJKWords.continues(CGRect(x: 500, y: 100, width: 18, height: 16),
                                   CGRect(x: 476, y: 700, width: 18, height: 16)))
    }

    @Test func clickSelectsOneJapaneseWord() throws {
        let reader = Reader()
        let doc = try sample(["注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくい。"])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        reader.preview(at: try point("翻", on: page, in: reader.view))
        let hit = try #require(reader.previewResult)
        #expect(hit.raw.contains("翻"))
        #expect((2...4).contains(hit.raw.count))
        #expect(!hit.raw.contains("、") && !hit.raw.contains("は"))
        // Punctuation is not a word.
        reader.preview(at: try point("、", on: page, in: reader.view))
        #expect(reader.previewResult == nil)
    }

    @Test func mixedLineKeepsLatinAndJapaneseWords() throws {
        let reader = Reader()
        let doc = try sample(["Transformer の self-attention は系列全体を見る。"])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        reader.preview(at: try point("ns", on: page, in: reader.view))
        #expect(reader.previewResult?.raw == "Transformer")
        reader.preview(at: try point("系", on: page, in: reader.view))
        let hit = try #require(reader.previewResult)
        #expect(hit.raw.contains("系"))
        #expect(!hit.raw.contains("attention") && hit.raw.count <= 4)
    }

    @Test func clickSelectsOneChineseWord() throws {
        let reader = Reader()
        let doc = try sample(["注意力机制让模型在长句里也能找到关键的词。"])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        reader.preview(at: try point("机", on: page, in: reader.view))
        let hit = try #require(reader.previewResult)
        #expect(hit.raw.contains("机"))
        #expect(hit.raw.count <= 4)
    }

    @Test nonisolated func longHanLineInJapaneseBookIsChinese() {
        #expect(CJKWords.language(of: "模型", context: "注意力机制让模型在长句里也能找到关键的词。", hint: "ja") == "zh-Hans")
        #expect(CJKWords.language(of: "機構", context: "注意機構を用いた翻訳モデル", hint: "zh-Hans") == "ja")
        // A few kanji alone follow the book.
        #expect(CJKWords.language(of: "機構", context: "機構", hint: "ja") == "ja")
    }

    @Test func chineseLineInJapaneseBookSplitsAsChinese() throws {
        let reader = Reader()
        let doc = try sample(["注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくい。",
                              "自然言語処理の研究では注意機構が広く使われている。",
                              "注意力机制让模型在长句里也能找到关键的词。"])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        reader.preview(at: try point("模型", on: page, in: reader.view))
        let hit = try #require(reader.previewResult)
        #expect(hit.raw.contains("模型") && !hit.raw.contains("让"))
    }

    @Test func chineseLineInJapaneseBookLooksUpAsChinese() throws {
        #expect(CJKWords.lineLanguage("注意力机制让模型在长句里也能找到关键的词。") == "zh-Hans")
        #expect(CJKWords.lineLanguage("注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくい。") == nil)
        #expect(CJKWords.lineLanguage("注意機構") == nil)
        let reader = Reader()
        let doc = try sample(["注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくい。",
                              "自然言語処理の研究では注意機構が広く使われている。",
                              "注意力机制让模型在长句里也能找到关键的词。"])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        let text = try #require(page.string as NSString?)
        #expect(reader.documentLanguage == "ja")
        reader.view.currentSelection = page.selection(for: text.range(of: "机制"))
        #expect(reader.selectionLanguageHint == "zh-Hans")
        #expect(LanguageDetector.detect("机制", hint: reader.selectionLanguageHint) == "zh-Hans")
        reader.view.currentSelection = page.selection(for: text.range(of: "翻訳"))
        #expect(reader.selectionLanguageHint == "ja")
    }

    @Test func wordWrappedAtLineEndJoinsBothHalves() throws {
        let reader = Reader()
        let doc = try sample(["自然言語処理の研究では注意機", "構が広く使われている。"])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        for fragment in ["機", "構"] {
            reader.preview(at: try point(fragment, on: page, in: reader.view))
            let hit = try #require(reader.previewResult)
            #expect(hit.raw.contains("機") && hit.raw.contains("構"))
            #expect(hit.query.contains("機構") && !hit.query.contains("\n"))
            #expect(hit.lines.count == 2)
        }
    }

    @Test func slideSnapsToJapaneseWords() throws {
        let line = "注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくい。"
        let doc = try sample([line])
        let page = try #require(doc.page(at: 0))
        let text = try #require(page.string as NSString?)
        let read = try #require(ColumnSelection.readLines(page, splitCJK: true).first)
        #expect(read.words.count >= 6)
        // The words cover the line in order, each with its slice of the line's box.
        #expect(read.words.map { text.substring(with: $0.range) }.joined() == line)
        for (a, b) in zip(read.words, read.words.dropFirst()) {
            #expect(NSMaxRange(a.range) == b.range.location)
            #expect(a.box.maxX <= b.box.minX + 0.5)
        }
        #expect(abs(read.words[0].box.minX - read.box.minX) < 0.5)
        // Column detection keeps whole tokens.
        #expect(ColumnSelection.readLines(page).first?.words.count == 1)

        let reader = Reader()
        reader.view.document = doc
        reader.preview(from: try point("翻", on: page, in: reader.view), to: try point("デ", on: page, in: reader.view))
        let hit = try #require(reader.previewResult)
        #expect(hit.raw.hasPrefix("翻") && hit.raw.contains("モデル"))
        #expect(!hit.raw.contains("用いた") && !hit.raw.contains("長い"))
    }

    @Test func englishClicksStayTheSame() throws {
        let reader = Reader()
        let doc = try sample(["Attention is all you need."])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        reader.preview(at: try point("ten", on: page, in: reader.view))
        #expect(reader.previewResult?.raw == "Attention")
        let read = try #require(ColumnSelection.readLines(page, splitCJK: true).first)
        #expect(read.words.count == 5)
    }
}
