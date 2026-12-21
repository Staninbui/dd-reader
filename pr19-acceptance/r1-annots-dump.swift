import PDFKit
let d = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))!
for a in d.page(at: 0)!.annotations { print(a.type ?? "?", a.bounds, "contents=", a.contents ?? "nil", "font=", a.font?.fontName ?? "nil", "color=", a.color) }
