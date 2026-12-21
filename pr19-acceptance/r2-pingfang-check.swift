import AppKit
func make(_ name: String, _ path: String) {
  var box = CGRect(x:0,y:0,width:300,height:80)
  let c = CGContext(URL(fileURLWithPath: path) as CFURL, mediaBox: &box, nil)!
  c.beginPDFPage(nil)
  NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
  ("Hello box 中文文本框" as NSString).draw(at: NSPoint(x:10,y:30), withAttributes: [.font: NSFont(name: name, size: 18)!, .foregroundColor: NSColor.black])
  c.endPDFPage(); c.closePDF()
  let page = CGPDFDocument(URL(fileURLWithPath: path) as CFURL)!.page(at: 1)!
  let b = CGContext(data:nil,width:600,height:160,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
  b.setFillColor(CGColor(red:1,green:1,blue:1,alpha:1)); b.fill(CGRect(x:0,y:0,width:600,height:160)); b.scaleBy(x:2,y:2); b.drawPDFPage(page)
  try! NSBitmapImageRep(cgImage:b.makeImage()!).representation(using:.png,properties:[:])!.write(to: URL(fileURLWithPath: path + ".png"))
}
make("PingFangSC-Regular", CommandLine.arguments[1])
