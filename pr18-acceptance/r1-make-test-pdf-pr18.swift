import AppKit
let text = """
Line one: the quick brown fox jumps over the lazy dog.
Line two: reading slowly helps people remember details.
Line three: every good dictionary explains rare words.
Line four: markup should keep its own colour in the dark.
Line five: notes and highlights travel with the copy.
Line six: nothing here changes the original file.
"""
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
let ctx = CGContext(URL(fileURLWithPath: "/tmp/ddr-markup/book.pdf") as CFURL, mediaBox: &box, nil)!
ctx.beginPDFPage(nil)
let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = ns
let para = NSMutableParagraphStyle(); para.lineSpacing = 8
(text as NSString).draw(in: CGRect(x: 72, y: 72, width: 468, height: 640), withAttributes: [.font: NSFont.systemFont(ofSize: 20), .paragraphStyle: para])
ctx.endPDFPage(); ctx.closePDF()
