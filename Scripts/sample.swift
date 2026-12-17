import AppKit
import PDFKit

let root = FileManager.default.temporaryDirectory.appendingPathComponent("DD-F01-\(UUID().uuidString)")
let other = root.appendingPathComponent("Other")
try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

func makePage(_ lines: [String], raster: Bool = false) -> PDFPage {
    let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
    func draw() {
        NSColor.white.setFill()
        rect.fill()
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 50, y: 710 - index * 50),
                withAttributes: [.font: NSFont.systemFont(ofSize: index == 0 ? 24 : 16),
                                 .foregroundColor: NSColor.black])
        }
    }
    if raster {
        let image = NSImage(size: rect.size)
        image.lockFocus()
        draw()
        image.unlockFocus()
        return PDFPage(image: image)!
    }
    let data = NSMutableData()
    var box = rect
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    context.endPDFPage()
    context.closePDF()
    return PDFDocument(data: data as Data)!.page(at: 0)!
}

let book = PDFDocument()
let repeatLine = "Throughput levels off before memory runs out."
let pages = [
    makePage(["D   /   Contents", repeatLine, "Table 1  ..................................................  2", "Scan  ......................................................  4", "", "See Table 1 for rates."]),
    makePage(["D   /   Table 1", repeatLine, "Batch       Rate", "16              128", "32              256", "See footnote 1 for details."]),
    makePage(["D   /   Table 1 continued", "Batch       Rate", "64              300", "128            300", "Equation (7)      y = x + 1", "", "", "", "1. Rates are measured in samples per second."]),
    makePage(["D   /   4   /   SCAN", "Image only. End of document."], raster: true)
]
let outline = PDFOutline()
book.outlineRoot = outline
for (index, page) in pages.enumerated() {
    book.insert(page, at: index)
    let item = PDFOutline()
    item.label = ["Contents", "Table", "Continuation", "Scan"][index]
    item.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: 792))
    outline.insertChild(item, at: index)
}
let link = PDFAnnotation(bounds: CGRect(x: 50, y: 608, width: 360, height: 24), forType: .link, withProperties: nil)
link.action = PDFActionGoTo(destination: outline.child(at: 1)!.destination!)
pages[0].addAnnotation(link)
let citation = PDFAnnotation(bounds: CGRect(x: 81, y: 458, width: 55, height: 24), forType: .link, withProperties: nil)
citation.action = PDFActionGoTo(destination: outline.child(at: 1)!.destination!)
pages[0].addAnnotation(citation)
let note = PDFDestination(page: pages[2], at: CGPoint(x: 50, y: 362))
let reference = PDFAnnotation(bounds: CGRect(x: 50, y: 458, width: 215, height: 24), forType: .link, withProperties: nil)
reference.action = PDFActionGoTo(destination: note)
pages[1].addAnnotation(reference)
let child = PDFOutline()
child.label = "Footnote 1"
child.destination = note
outline.child(at: 2)!.insertChild(child, at: 0)
let url = root.appendingPathComponent("D.pdf")
precondition(book.write(to: url))
let saved = PDFDocument(url: url)!
precondition(saved.pageCount == 4 && saved.page(at: 3)!.numberOfCharacters == 0)
precondition(saved.page(at: 0)!.string!.contains(repeatLine))
let replacement = PDFDocument()
replacement.insert(makePage(["Replacement   /   1 of 1"]), at: 0)
precondition(replacement.write(to: other.appendingPathComponent("D.pdf")))
try Data("broken".utf8).write(to: root.appendingPathComponent("Broken.pdf"))
precondition(replacement.write(to: root.appendingPathComponent("Locked.pdf"),
    withOptions: [.ownerPasswordOption: "owner", .userPasswordOption: "sample"]))

let words = PDFDocument()
words.insert(makePage(["Word preview", "As the batch size increases, throughput", "levels off before memory runs out.",
                       "A representa-", "tion of the input.", "Read left-to-", "right.", "Uncertain blor-", "vex."]), at: 0)
words.insert(makePage(["Scan", "No text layer"], raster: true), at: 1)
words.insert(makePage(["Another page", "Throughput matters.", "An end-", "to-end system uses self-regula-", "tion."]), at: 2)
precondition(words.write(to: root.appendingPathComponent("Words.pdf")))
let compound = PDFDocument()
compound.insert(makePage(["Compound words", "An encoder uses self-atten-", "tion to weight the input.",
                          "A cross-plat-", "form tool for long-term use.",
                          "A representa-", "tion is read left-to-", "right."]), at: 0)
precondition(compound.write(to: root.appendingPathComponent("B01.pdf")))
// PDFKit cannot write custom page labels. Use a small PDF number tree and
// a deliberately unresolved named destination to exercise both fallbacks.
var objects = [
    "<< /Type /Catalog /Pages 2 0 R /PageLabels << /Nums [0 << /S /r >> 2 << /S /D /St 1 >>] >> >>",
    "<< /Type /Pages /Count 3 /Kids [4 0 R 6 0 R 8 0 R] >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
]
for (i, label) in ["i", "ii", "1"].enumerated() {
    let link = i == 0 ? "/Annots [10 0 R]" : ""
    let title = i == 0 ? "Missing destination" : "Printed page " + label
    let stream = "BT /F1 18 Tf 50 700 Td (\(title)) Tj 240 -660 Td (\(label)) Tj ET"
    objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents \(5 + 2*i) 0 R \(link) >>")
    objects.append("<< /Length \(stream.utf8.count) >>\nstream\n" + stream + "\nendstream")
}
objects.append("<< /Type /Annot /Subtype /Link /Rect [50 696 220 720] /Dest /Absent >>")
var pdf = "%PDF-1.7\n"
var xref = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
for (i, object) in objects.enumerated() {
    xref += String(format: "%010d 00000 n \n", pdf.utf8.count)
    pdf += "\(i+1) 0 obj\n\(object)\nendobj\n"
}
pdf += xref + "trailer\n<< /Size \(objects.count+1) /Root 1 0 R >>\nstartxref\n\(pdf.utf8.count)\n%%EOF\n"
try Data(pdf.utf8).write(to: root.appendingPathComponent("Labels.pdf"))
print(root.path)
