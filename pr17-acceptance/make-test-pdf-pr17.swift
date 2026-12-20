import AppKit
let text = """
Many people read slowly when the text is unfamiliar, and most people never notice how much a good dictionary helps. When people gather to read together, they often stop at the same words.

Reading a long book is easier when the people around you share what they have learned. The best readers keep notes, look up every strange word, and review them later.
"""
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
let ctx = CGContext(URL(fileURLWithPath: "/tmp/ddr-panel/en.pdf") as CFURL, mediaBox: &box, nil)!
ctx.beginPDFPage(nil)
let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = ns
let para = NSMutableParagraphStyle(); para.lineSpacing = 8
(text as NSString).draw(in: CGRect(x: 72, y: 72, width: 468, height: 640), withAttributes: [.font: NSFont.systemFont(ofSize: 20), .paragraphStyle: para])
ctx.endPDFPage(); ctx.closePDF()
