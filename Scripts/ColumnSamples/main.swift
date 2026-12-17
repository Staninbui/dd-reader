import PDFKit

enum ColumnSample: String, CaseIterable {
    case columns = "A-columns"
    case rows = "A-rows"
    case textbook = "Single"
    case heading = "Wide-title"

    static let left = ["As the batch size increases, throughput",
                       "levels off long before the device runs out of memory."]
    static let right = ["RIGHT_COLUMN_ONLY marks this passage.",
                        "Read the second line in the same column."]
    static let single = ["The textbook follows one continuous line of text from the left margin to the far right.",
                         "The explanation continues across the middle of the page without changing columns."]

    func pdf() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 720, height: 900)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 12) {
            let line = NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: size)!])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        draw("Performance and memory in modern computing systems", 44, 830, 23)
        if self == .textbook {
            for i in 0..<2 { draw(Self.single[i], 44, CGFloat(710 - 24*i), 15) }
        } else {
            if self == .heading {
                draw("1    Reading experimental results across different workloads", 44, 760, 18)
                draw("A shared introduction to the two experiments and the complete set of observations.", 44, 732)
            }
            let rightX: CGFloat = self == .heading ? 350 : 399
            let body = [(Self.left[0], 44.0, 710.0), (Self.left[1], 44.0, 688.0),
                        (Self.right[0], rightX, 710.0), (Self.right[1], rightX, 688.0)]
            let extra = [("An encoder uses self-atten-", 44.0, 610.0),
                         ("tion to weight the input.", 44.0, 588.0),
                         ("The control group remains unchanged.", rightX, 610.0),
                         ("The model is evaluated separately.", rightX, 588.0)]
            let blocks = body + extra
            for i in self == .columns ? [0, 1, 4, 5, 2, 3, 6, 7] : [0, 2, 1, 3, 4, 6, 5, 7] {
                let (text, x, y) = blocks[i]
                draw(text, x, y)
            }
        }
        draw("Figure 1. Throughput measured with fixed memory capacity.", 44, 540, 10)
        draw("1. Footnote: results depend on hardware.", 44, 90, 9)
        draw("Technical reading     /     1", 44, 38, 10)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

let directory = URL(fileURLWithPath: ".build/F03", isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for sample in ColumnSample.allCases {
    let url = directory.appendingPathComponent(sample.rawValue + ".pdf")
    try sample.pdf().write(to: url, options: .atomic)
    print(url.path)
}

let technical = URL(fileURLWithPath: ".build/F06", isDirectory: true)
try FileManager.default.createDirectory(at: technical, withIntermediateDirectories: true)
let sampleURL = technical.appendingPathComponent("Technical.pdf")
try SentenceSample.pdf().write(to: sampleURL, options: .atomic)
print(sampleURL.path)
