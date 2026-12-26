// 用法：swift make-scan-samples.swift /tmp/dd-scan
// 把字画成图再放进 PDF，像扫描件一样没有文字层。文字都是现写的。旁边的 答案-*.txt 用来算错字率。
import AppKit
import CoreText
import PDFKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
let dots: CGFloat = 200.0 / 72.0

let english = """
The lantern keeper walked down to the harbour before dawn. Every evening for thirty years he had \
measured the oil, trimmed the wick and written the weather in a narrow ledger. Tonight the entry \
was longer than usual, because the instrument on the wall had begun to disagree with the sea.

"Pressure falling, wind from the north-east," he wrote. "Visibility 3.5 miles at 04:20." He \
hesitated over the last figure, then underlined it twice. A representation of the coast, drawn by \
his grandmother, hung above the desk and showed a reef that no official chart had ever mentioned.
"""
let left = """
Accuracy depends on the scan. Clean pages at 300 dots per inch are easy; faded photocopies are \
not. We compared twelve books printed between 1890 and 1975 and counted every misread letter.
"""
let right = """
Small type caused most of the mistakes. The letters rn were taken for m in 41 places, and the \
figure 1 for a lower-case l in 17. Headings and page numbers were almost always correct.
"""
let japanese = """
港の灯台守は、夜が明ける前に坂を下りていった。三十年のあいだ、彼は毎晩かならず油の量をはかり、\
芯を切りそろえ、細長い帳面に天気を書きつけてきた。今夜の記録はいつもより長い。壁の計器が、海の\
ようすと食いちがいはじめたからである。

「気圧は下がり、風は北東から」と彼は書いた。「午前四時二十分、見通しは五・六キロ」。最後の数字の\
ところで少し迷い、それから二度、下線を引いた。
"""
let chinese = """
守灯塔的人天没亮就下山去了港口。三十年来，他每天晚上都量一遍灯油，剪齐灯芯，再把天气写进一本窄窄\
的账簿。今晚的记录比平时长，因为墙上的仪器开始和海面的情形对不上了。

“气压在降，东北风。”他写道，“凌晨四点二十分，能见度五点六公里。”写到最后一个数字，他犹豫了一下，\
又在下面画了两道线。书桌上方挂着祖母画的海岸图，图上有一处暗礁，官方的海图从来没有标过。
"""

func text(_ words: String, _ font: String, _ size: CGFloat, vertical: Bool = false) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.lineSpacing = size * 0.45
    style.lineBreakMode = .byWordWrapping
    var look: [NSAttributedString.Key: Any] = [
        .font: NSFont(name: font, size: size) ?? NSFont.systemFont(ofSize: size), .paragraphStyle: style, .foregroundColor: NSColor(white: 0.1, alpha: 1)]
    if vertical { look[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true }
    return NSAttributedString(string: words, attributes: look)
}

func lay(_ words: NSAttributedString, in box: CGRect, vertical: Bool = false, on context: CGContext) {
    let setter = CTFramesetterCreateWithAttributedString(words)
    let looks: [CFString: Any] = vertical ? [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] : [:]
    CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box, transform: nil), looks as CFDictionary), context)
}

/// 一张 200 dpi 的灰纸：歪 0.4 度，带一点噪点。
func scan(_ draw: (CGContext) -> Void) -> CGImage {
    let width = Int(paper.width * dots), height = Int(paper.height * dots)
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    context.setFillColor(gray: 0.95, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.saveGState()
    context.scaleBy(x: dots, y: dots)
    context.translateBy(x: paper.midX, y: paper.midY)
    context.rotate(by: 0.4 * .pi / 180)
    context.translateBy(x: -paper.midX, y: -paper.midY)
    draw(context)
    context.restoreGState()
    var seed: UInt64 = 42
    let bytes = context.data!.bindMemory(to: UInt8.self, capacity: width * height)
    for index in 0..<(width * height) {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let noise = Int((seed >> 56) & 31) - 16
        bytes[index] = UInt8(min(255, max(0, Int(bytes[index]) + noise)))
    }
    return context.makeImage()!
}

enum Sheet { case scan(CGImage), text(String), blank }

func save(_ name: String, _ sheets: [Sheet], keys: [CFString: Any]? = nil) {
    var box = paper
    let context = CGContext(folder.appendingPathComponent(name) as CFURL, mediaBox: &box, keys as CFDictionary?)!
    for sheet in sheets {
        context.beginPDFPage(nil)
        switch sheet {
        case let .scan(image): context.draw(image, in: paper)
        case let .text(words): lay(text(words, "Times New Roman", 14), in: paper.insetBy(dx: 72, dy: 80), on: context)
        case .blank: break
        }
        context.endPDFPage()
    }
    context.closePDF()
}

func answer(_ name: String, _ words: String) {
    try! words.write(to: folder.appendingPathComponent("答案-\(name).txt"), atomically: true, encoding: .utf8)
}

let body = paper.insetBy(dx: 72, dy: 90)
let en = scan { lay(text(english, "Times New Roman", 13), in: body, on: $0) }
let columns = scan {
    lay(text(left, "Times New Roman", 11), in: CGRect(x: 60, y: 400, width: 230, height: 320), on: $0)
    lay(text(right, "Times New Roman", 11), in: CGRect(x: 322, y: 400, width: 230, height: 320), on: $0)
}
let ja = scan { lay(text(japanese, "Hiragino Mincho ProN", 13), in: body, on: $0) }
let tate = scan { lay(text(japanese, "Hiragino Mincho ProN", 14, vertical: true), in: body, vertical: true, on: $0) }
let zh = scan { lay(text(chinese, "Songti SC", 13), in: body, on: $0) }
let photo = scan { context in
    for row in 0..<40 {
        context.setFillColor(gray: 0.3 + CGFloat(row) / 80, alpha: 1)
        context.fill(CGRect(x: 60, y: 120 + CGFloat(row) * 14, width: 490, height: 14))
    }
}

save("英文.pdf", [.scan(en), .scan(columns)]); answer("英文", english); answer("英文双栏", left + "\n" + right)
save("日文横排.pdf", [.scan(ja)]); save("日文竖排.pdf", [.scan(tate)]); answer("日文", japanese)
save("中文.pdf", [.scan(zh)]); answer("中文", chinese)
save("混合.pdf", [.text(english), .scan(en), .blank, .scan(photo), .scan(zh), .text(english)])
save("不许复制.pdf", [.scan(en), .text(english)], keys: [kCGPDFContextOwnerPassword: "sample-owner-77", kCGPDFContextAllowsCopying: false])
save("带密码.pdf", [.scan(en)], keys: [kCGPDFContextUserPassword: "sample-lantern-42", kCGPDFContextOwnerPassword: "sample-owner-77"])
save("厚书.pdf", (0..<200).map { .scan([en, ja, zh][$0 % 3]) })
print("写好了：\(folder.path)")
