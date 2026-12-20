import Cocoa
import CoreText
func make(_ path: String, font: String, paras: [String], width: CGFloat) {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = CGContext(URL(fileURLWithPath: path) as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    let ps = NSMutableParagraphStyle(); ps.lineSpacing = 8; ps.paragraphSpacing = 18
    let attr = NSAttributedString(string: paras.joined(separator: "\n"), attributes: [.font: NSFont(name: font, size: 17)!, .paragraphStyle: ps])
    let fs = CTFramesetterCreateWithAttributedString(attr)
    let path = CGPath(rect: CGRect(x: (612 - width)/2, y: 60, width: width, height: 680), transform: nil)
    CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(), path, nil), ctx)
    ctx.endPDFPage(); ctx.closePDF()
}
make("/tmp/ddr-lang/ja.pdf", font: "HiraginoSans-W3", paras: [
 "注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくいことが知られており、近年の自然言語処理の研究では広く使われている。",
 "この論文では、注意機構だけで構成された新しいモデルを提案し、従来の再帰型ニューラルネットワークよりも高速に学習できることを示す。",
 "実験の結果、提案手法は英語からドイツ語への翻訳で最高の精度を達成した。"], width: 360)
make("/tmp/ddr-lang/zh.pdf", font: "PingFangSC-Regular", paras: [
 "注意力机制让模型在处理很长的句子时，也能够找到最关键的词语，因此被广泛应用于机器翻译和文本摘要等任务中。",
 "本文提出了一种完全基于注意力机制的新模型，与传统的循环神经网络相比，它的训练速度更快，效果也更好。",
 "实验结果表明，该方法在英语到德语的翻译任务上取得了最好的成绩。"], width: 360)
