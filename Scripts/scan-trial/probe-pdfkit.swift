// 用法：swift probe-pdfkit.swift 文件.pdf [页码] [答案.txt]
// 不经过 DD-reader，只看系统的 PDFView：文字什么时候出来，是显示就开始还是要动一下鼠标，界面停顿多久，错多少字。
import AppKit
import PDFKit

let arguments = CommandLine.arguments
let url = URL(fileURLWithPath: arguments[1])
let number = arguments.count > 2 ? Int(arguments[2]) ?? 1 : 1
let answer = arguments.count > 3 ? try? String(contentsOfFile: arguments[3], encoding: .utf8) : nil

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 800, height: 900), styleMask: [.titled, .closable], backing: .buffered, defer: false)
let view = PDFView(frame: window.contentView!.bounds)
view.autoresizingMask = [.width, .height]
view.autoScales = true
window.contentView!.addSubview(view)
let document = PDFDocument(url: url)!
if document.isLocked { print("有密码，解锁：\(document.unlock(withPassword: "sample-lantern-42"))") }
view.document = document
let page = document.page(at: number - 1)!
view.go(to: page)
window.makeKeyAndOrderFront(nil)
app.activate()
print("允许复制：\(document.allowsCopying)，一开始的字数：\(page.numberOfCharacters)")

func send(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) {
    let place = view.convert(view.convert(point, from: page), to: nil)
    guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                         clickCount: type == .mouseMoved ? 0 : clicks, pressure: 1) else { return }
    app.postEvent(event, atStart: false)
}

/// 去掉空白以后的编辑距离。
func mistakes(_ one: String, _ other: String) -> Int {
    let a = Array(one.filter { !$0.isWhitespace }), b = Array(other.filter { !$0.isWhitespace })
    var row = Array(0...b.count)
    for i in 0..<a.count {
        var last = row[0]
        row[0] = i + 1
        for j in 0..<b.count {
            let kept = row[j + 1]
            row[j + 1] = min(row[j + 1] + 1, row[j] + 1, last + (a[i] == b[j] ? 0 : 1))
            last = kept
        }
    }
    return row[b.count]
}

let start = Date()
var before = start, stall = 0.0, stage = "只显示，不碰鼠标", done = Set<String>()
func once(_ name: String, after seconds: Double, _ work: () -> Void) {
    guard Date().timeIntervalSince(start) >= seconds, !done.contains(name) else { return }
    done.insert(name)
    stage = name
    print(String(format: "%5.1f 秒  %@", Date().timeIntervalSince(start), name))
    work()
}
Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
    let now = Date()
    stall = max(stall, now.timeIntervalSince(before) - 0.05)
    before = now
    once("移动鼠标", after: 10) { send(.mouseMoved, CGPoint(x: 150, y: 650)); send(.mouseMoved, CGPoint(x: 160, y: 645)) }
    once("单击", after: 20) { send(.leftMouseDown, CGPoint(x: 150, y: 650)); send(.leftMouseUp, CGPoint(x: 150, y: 650)) }
    once("拖选", after: 30) {
        send(.leftMouseDown, CGPoint(x: 100, y: 650))
        for x in stride(from: 110, through: 400, by: 20) { send(.leftMouseDragged, CGPoint(x: x, y: 640)) }
        send(.leftMouseUp, CGPoint(x: 400, y: 640))
    }
    let asked = Date()
    let count = page.numberOfCharacters
    let cost = Date().timeIntervalSince(asked)
    guard count > 0 || now.timeIntervalSince(start) > 50 else { return }
    print(String(format: "%5.1f 秒  阶段「%@」，字数 %d，界面最长停顿 %.2f 秒，读字数用了 %.3f 秒", now.timeIntervalSince(start), stage, count, stall, cost))
    let words = page.string ?? ""
    print("page.string：\n\(words)\n")
    if let first = page.selectionForWord(at: CGPoint(x: 150, y: 650)) { print("(150, 650) 的词：\(first.string ?? "") \(first.bounds(for: page))") }
    if let line = page.selectionForLine(at: CGPoint(x: 150, y: 650)) { print("(150, 650) 的行：\(line.string ?? "") \(line.bounds(for: page))") }
    if count > 0 { print("第 1 个字的框：\(page.characterBounds(at: 0))，前 5 个字的选区框：\(page.selection(for: NSRange(location: 0, length: min(5, count)))?.bounds(for: page) ?? .null)") }
    print("没显示过的另一份，同一页的字数：\(PDFDocument(url: url)?.page(at: number - 1)?.numberOfCharacters ?? -1)")
    if let answer, count > 0 {
        let wrong = mistakes(words, answer), all = answer.filter { !$0.isWhitespace }.count
        print(String(format: "和答案差 %d 处，共 %d 字，错 %.1f%%", wrong, all, Double(wrong) * 100 / Double(all)))
    }
    exit(0)
}
app.run()
