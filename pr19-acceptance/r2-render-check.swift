import AppKit; import PDFKit
let a = CommandLine.arguments
let page = CGPDFDocument(URL(fileURLWithPath: a[1]) as CFURL)!.page(at: 1)!
let r = page.getBoxRect(.mediaBox); let s: CGFloat = 2
let c = CGContext(data: nil, width: Int(r.width*s), height: Int(r.height*s), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.setFillColor(CGColor(red:1,green:1,blue:1,alpha:1)); c.fill(CGRect(x:0,y:0,width:r.width*s,height:r.height*s)); c.scaleBy(x:s,y:s)
let doc = PDFDocument(url: URL(fileURLWithPath: a[1]))!
if a[3] == "pdfkit" { doc.page(at: 0)!.draw(with: .mediaBox, to: c) } else { c.drawPDFPage(page) }
let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
