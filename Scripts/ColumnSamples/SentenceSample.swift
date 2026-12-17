import PDFKit

enum SentenceSample {
    static let first = "See Fig. 4 for the O(n log n) case."
    static let second = "Set max_tokens to 128 [7]."

    static func pdf() -> Data {
        var box = CGRect(x: 0, y: 0, width: 720, height: 820)
        let data = NSMutableData()
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        func line(_ text: String, _ y: CGFloat) {
            let value = NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: 16)!])
            context.textPosition = CGPoint(x: 44, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(value), context)
        }
        context.beginPDFPage(nil)
        line(first + " " + second, 750)
        line("A compact representa-", 670)
        line("tion supports left-to-", 646)
        line("right reading. Another sentence follows.", 622)
        line("Smith et al. report 3.14 ms in Eq. (2), e.g. for x_i = 0.5 [8, 9]. Next trial.", 542)
        line("Use a small batch. Use a large batch.", 462)
        line("Let y = a + x. Compute f(x) = 3.5 [12]. Compare with J. Smith.", 382)
        line("Use the U.S. data from Fig. 2 and Refs. [3, 5]. Check again.", 302)
        line("This calculation continues on the next", 70)
        context.endPDFPage()
        context.beginPDFPage(nil)
        line("page without a new sentence. Start again.", 750)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
