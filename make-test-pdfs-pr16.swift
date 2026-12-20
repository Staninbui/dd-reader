import Cocoa
import CoreText
// PR16 acceptance PDFs: horizontal, 16pt system font, 24pt line pitch; one explicit line per entry.
func make(_ path: String, lines: [String], vertical: Bool = false) {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = CGContext(URL(fileURLWithPath: path) as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    if !vertical {
        var y: CGFloat = 700
        for l in lines {
            if l.isEmpty { y -= 24; continue }
            let attr = NSAttributedString(string: l, attributes: [.font: NSFont.systemFont(ofSize: 16)])
            ctx.textPosition = CGPoint(x: 60, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            y -= 24
        }
    } else {
        // vertical columns, right to left, glyphs drawn upright one by one
        var x: CGFloat = 520
        for l in lines {
            var y: CGFloat = 720
            for ch in l {
                let attr = NSAttributedString(string: String(ch), attributes: [.font: NSFont.systemFont(ofSize: 16)])
                ctx.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                y -= 18
            }
            x -= 28
        }
    }
    ctx.endPDFPage(); ctx.closePDF()
}
make("/tmp/ddr-lang/cjk16.pdf", lines: [
 "注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくい。", "",
 "自然言語処理の研究では注意機", "構が広く使われている。", "",
 "Transformer の self-attention は系列全体を見る。", "",
 "注意力机制让模型在长句里也能找到关键的词。", "",
 "Attention is all you need."])
make("/tmp/ddr-lang/vert16.pdf", lines: ["注意機構を用いた翻訳モデル", "自然言語処理の研究では広く使われている。"], vertical: true)
