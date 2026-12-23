import Foundation

/// Puts right how PDFKit writes check boxes and radio buttons it has switched.
///
/// Such a button should carry a picture for "on" and one for "off" and say which one counts. PDFKit
/// writes a single picture without a state, and "off" for all of them. 预览 guesses right on some
/// forms; Chrome shows the buttons without their mark. Both pictures have to be there: a button that
/// has only its "off" one is drawn as a circle by 预览. So the written file gets them, as an update
/// appended to its end: nothing PDFKit wrote is changed, and strings are copied as they are, which
/// keeps encrypted files valid.
///
/// Anything that doesn't look as expected is left alone.
enum FormButtonRepair {
    struct Button: Equatable, Sendable {
        let isOn: Bool
        /// The name of the "on" state, as far as PDFKit still knows it.
        let name: String
    }

    /// `buttons` lists every form field of every page in order, nil for fields that are no such button.
    static func repair(_ file: URL, buttons: [[Button?]]) throws {
        guard buttons.contains(where: { page in page.contains { $0 != nil } }) else { return }
        let data = try Data(contentsOf: file)
        guard let update = addition(to: data, buttons: buttons) else { return }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: update)
    }

    /// What has to follow `data`, or nil when there is nothing to add.
    static func addition(to data: Data, buttons: [[Button?]]) -> Data? {
        guard let file = PDFObjects(data), let pages = file.pages(), pages.count == buttons.count else { return nil }
        let widgets = pages.map(file.widgets)
        let groups = groupPictures(widgets.joined().compactMap { $0 }, in: file)
        var changed: [Int: [UInt8]] = [:]
        var nextNumber = file.nextNumber
        for (numbers, expected) in zip(widgets, buttons) where numbers.count == expected.count {
            for (number, button) in zip(numbers, expected) {
                guard let button, let number,
                      let repaired = withBothStates(number, button: button, groups: groups, spare: nextNumber, in: file) else { continue }
                changed[number] = repaired.widget
                if let mark = repaired.newPicture {
                    changed[nextNumber] = mark
                    nextNumber += 1
                }
            }
        }
        return changed.isEmpty ? nil : file.appending(changed)
    }

    /// Object numbers of the pictures for "on" and "off".
    private struct Pictures {
        var on: Int?
        var off: Int?
    }

    /// The form's own pictures, from the buttons of each group that PDFKit left alone.
    private static func groupPictures(_ widgets: [Int], in file: PDFObjects) -> [Int: Pictures] {
        var result: [Int: Pictures] = [:]
        for number in widgets {
            guard let widget = file.valueStart(of: number).flatMap(file.entries),
                  let group = widget["/Parent"].flatMap(file.reference),
                  let looks = widget["/AP"].flatMap(file.resolve).flatMap(file.entries),
                  let normal = looks["/N"] else { continue }
            if let picture = file.reference(normal), file.isStream(picture) { continue }
            guard let states = file.resolve(normal).flatMap(file.entries) else { continue }
            var pictures = result[group] ?? Pictures()
            for (state, range) in states {
                if state == "/Off" {
                    pictures.off = pictures.off ?? file.reference(range)
                } else {
                    pictures.on = pictures.on ?? file.reference(range)
                }
            }
            result[group] = pictures
        }
        return result
    }

    /// The button with both states, and an extra picture under the number `spare` where the file
    /// has none for "on".
    private static func withBothStates(_ number: Int, button: Button, groups: [Int: Pictures], spare: Int,
                                       in file: PDFObjects) -> (widget: [UInt8], newPicture: [UInt8]?)? {
        guard let start = file.valueStart(of: number), let end = file.valueEnd(at: start),
              let widget = file.entries(at: start),
              let looks = widget["/AP"].flatMap(file.resolve).flatMap(file.entries),
              let normal = looks["/N"], let own = file.reference(normal), file.isStream(own) else { return nil }
        // The pressed look still has the form's own spelling of the name.
        let pressed = looks["/D"].flatMap(file.resolve).flatMap(file.entries) ?? [:]
        let spelled = pressed.keys.first { $0 != "/Off" }
        guard let name = spelled ?? plainName(button.name) ?? (button.isOn ? nil : "/Yes") else { return nil }
        let group = widget["/Parent"].flatMap(file.reference).flatMap { groups[$0] }

        var newPicture: [UInt8]?
        let on: Int, off: Int?
        if button.isOn {
            on = own
            off = group?.off ?? pressed["/Off"].flatMap(file.reference)
        } else {
            off = own
            if let known = group?.on ?? pressed[name].flatMap(file.reference) {
                on = known
            } else {
                let isDot = widget["/MK"].flatMap(file.resolve).flatMap(file.entries)?["/CA"].map(file.text) == "(l)"
                newPicture = marked(own, isDot: isDot, in: file)
                on = newPicture == nil ? own : spare
            }
        }
        let states = "<< \(name) \(on) 0 R" + (off.map { " /Off \($0) 0 R" } ?? "") + " >>"
        var edits = [(range: normal, text: states)]
        if let current = widget["/AS"] { edits.append((range: current, text: button.isOn ? name : "/Off")) }
        // The appearances may sit in an object of their own.
        guard edits.allSatisfy({ $0.range.lowerBound >= start && $0.range.upperBound <= end }) else { return nil }
        var body = Array(file.bytes[start..<end])
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            body.replaceSubrange((edit.range.lowerBound - start)..<(edit.range.upperBound - start), with: Array(edit.text.utf8))
        }
        return (body, newPicture)
    }

    /// The button's "off" picture with a mark on it, for whoever switches it on in another reader.
    /// Not possible in an encrypted file, where every picture has to be encrypted as well.
    private static func marked(_ picture: Int, isDot: Bool, in file: PDFObjects) -> [UInt8]? {
        guard !file.isEncrypted, let box = file.valueStart(of: picture).flatMap(file.entries)?["/BBox"],
              let sides = file.numbers(box), sides.count == 4 else { return nil }
        let width = sides[2] - sides[0], height = sides[3] - sides[1], side = min(width, height)
        guard side > 0 else { return nil }
        func at(_ x: Double, _ y: Double) -> String {
            String(format: "%.3f %.3f", sides[0] + (width - side) / 2 + x * side, sides[1] + (height - side) / 2 + y * side)
        }
        // The same shapes as `FormFieldAnnotation` draws.
        let mark: String
        if isDot {
            let curves = [
                "\(at(0.75, 0.638)) \(at(0.638, 0.75)) \(at(0.5, 0.75)) c",
                "\(at(0.362, 0.75)) \(at(0.25, 0.638)) \(at(0.25, 0.5)) c",
                "\(at(0.25, 0.362)) \(at(0.362, 0.25)) \(at(0.5, 0.25)) c",
                "\(at(0.638, 0.25)) \(at(0.75, 0.362)) \(at(0.75, 0.5)) c"
            ]
            mark = "0 g \(at(0.75, 0.5)) m " + curves.joined(separator: " ") + " f"
        } else {
            let line = "\(at(0.18, 0.5)) m \(at(0.42, 0.24)) l \(at(0.82, 0.78)) l S"
            mark = "0 G 1 J 1 j " + String(format: "%.3f", side * 0.14) + " w " + line
        }
        let content = "q /Box Do Q " + mark
        let head = "<< /Type /XObject /Subtype /Form /BBox \(file.text(box)) "
            + "/Resources << /XObject << /Box \(picture) 0 R >> >> /Length \(content.utf8.count) >>"
        return Array("\(head)\nstream\n\(content)\nendstream".utf8)
    }

    /// Only names that need no escaping.
    private static func plainName(_ text: String) -> String? {
        let isPlain = !text.isEmpty && text != "Off" && text.utf8.allSatisfy { byte in
            (0x21...0x7E).contains(byte) && byte != 0x23 && !PDFObjects.delimiters.contains(byte)
        }
        return isPlain ? "/" + text : nil
    }
}

/// Just enough of a PDF reader to find form fields in a file PDFKit wrote: one plain table of
/// contents, objects as text. Keys and names include their slash.
struct PDFObjects {
    static let delimiters: Set<UInt8> = Set("()<>[]{}/%".utf8)
    private static let spaces: Set<UInt8> = [0, 9, 10, 12, 13, 32]

    let bytes: [UInt8]
    private var offsets: [Int: Int] = [:]
    private var trailer = 0..<0
    private var tableStart = 0

    init?(_ data: Data) {
        bytes = [UInt8](data)
        let tail = data.suffix(1024)
        guard let marker = tail.range(of: Data("startxref".utf8), options: .backwards) else { return nil }
        let numberAt = skipSpaces(marker.upperBound - data.startIndex)
        guard let table = integer(at: numberAt)?.value, matches("xref", at: skipSpaces(table)) else { return nil }
        tableStart = table
        var index = skipSpaces(skipSpaces(table) + 4)
        while !matches("trailer", at: index) {
            guard let first = integer(at: index), let count = integer(at: skipSpaces(first.end)),
                  count.value <= bytes.count / 18 else { return nil }
            index = skipSpaces(count.end)
            for entry in 0..<count.value {
                guard index + 18 <= bytes.count, let offset = integer(at: index)?.value else { return nil }
                if bytes[index + 17] == UInt8(ascii: "n") { offsets[first.value + entry] = offset }
                index = skipSpaces(index + 18)
            }
        }
        let start = skipSpaces(index + 7)
        guard matches("<<", at: start), let end = valueEnd(at: start) else { return nil }
        trailer = start..<end
        // A file that was already added to is not what PDFKit writes.
        guard let keys = entries(at: start), keys["/Root"] != nil, keys["/Prev"] == nil, keys["/XRefStm"] == nil else { return nil }
    }

    var isEncrypted: Bool { entries(at: trailer.lowerBound)?["/Encrypt"] != nil }

    /// The first number no object has yet.
    var nextNumber: Int {
        let size = entries(at: trailer.lowerBound)?["/Size"].flatMap { integer(at: $0.lowerBound)?.value } ?? 0
        return max(size, (offsets.keys.max() ?? 0) + 1)
    }

    // MARK: Objects

    /// Where the object's value begins, after "12 0 obj".
    func valueStart(of number: Int) -> Int? {
        guard let offset = offsets[number], let own = integer(at: skipSpaces(offset)), own.value == number,
              let generation = integer(at: skipSpaces(own.end)), generation.value == 0 else { return nil }
        let word = skipSpaces(generation.end)
        return matches("obj", at: word) ? skipSpaces(word + 3) : nil
    }

    func isStream(_ number: Int) -> Bool {
        guard let start = valueStart(of: number), let end = valueEnd(at: start) else { return false }
        return matches("stream", at: skipSpaces(end))
    }

    /// The object number in "12 0 R".
    func reference(_ range: Range<Int>) -> Int? {
        guard range.count > 4, bytes[range.upperBound - 1] == UInt8(ascii: "R") else { return nil }
        return integer(at: range.lowerBound)?.value
    }

    /// Where a value begins, following a reference.
    func resolve(_ range: Range<Int>) -> Int? {
        guard let number = reference(range) else { return range.lowerBound }
        return valueStart(of: number)
    }

    func entries(at start: Int) -> [String: Range<Int>]? {
        guard matches("<<", at: start) else { return nil }
        var result: [String: Range<Int>] = [:]
        var index = skipSpaces(start + 2)
        while !matches(">>", at: index) {
            guard index < bytes.count, bytes[index] == UInt8(ascii: "/"), let keyEnd = valueEnd(at: index) else { return nil }
            let value = skipSpaces(keyEnd)
            guard let end = valueEnd(at: value) else { return nil }
            result[text(index..<keyEnd)] = value..<end
            index = skipSpaces(end)
        }
        return result
    }

    private func listItems(at start: Int) -> [Range<Int>]? {
        guard matches("[", at: start) else { return nil }
        var result: [Range<Int>] = []
        var index = skipSpaces(start + 1)
        while !matches("]", at: index) {
            guard let end = valueEnd(at: index) else { return nil }
            result.append(index..<end)
            index = skipSpaces(end)
        }
        return result
    }

    /// The numbers in "[ 0 0 14 14 ]".
    func numbers(_ range: Range<Int>) -> [Double]? {
        resolve(range).flatMap(listItems)?.compactMap { Double(text($0)) }
    }

    // MARK: Pages

    /// Every page's entries, in reading order.
    func pages() -> [[String: Range<Int>]]? {
        guard let root = entries(at: trailer.lowerBound)?["/Root"].flatMap(resolve).flatMap(entries),
              let top = root["/Pages"].flatMap(reference) else { return nil }
        var result: [[String: Range<Int>]] = [], waiting = [top], seen: Set<Int> = []
        while let number = waiting.popLast() {
            guard seen.insert(number).inserted, let node = valueStart(of: number).flatMap(entries) else { return nil }
            if let kids = node["/Kids"] {
                guard let items = resolve(kids).flatMap(listItems) else { return nil }
                waiting += items.compactMap(reference).reversed()
            } else {
                result.append(node)
            }
        }
        return result
    }

    /// Object numbers of the page's form fields; nil for one written inside the page itself.
    func widgets(on page: [String: Range<Int>]) -> [Int?] {
        let annotations = page["/Annots"].flatMap(resolve).flatMap(listItems) ?? []
        return annotations.compactMap { annotation -> Int?? in
            guard let entry = resolve(annotation).flatMap(entries), let kind = entry["/Subtype"],
                  text(kind) == "/Widget" else { return nil }
            return .some(reference(annotation))
        }
    }

    // MARK: Writing

    /// An update that replaces or adds the objects in `changed`, to be added to the end of the file.
    func appending(_ changed: [Int: [UInt8]]) -> Data {
        var out: [UInt8] = bytes.last == UInt8(ascii: "\n") ? [] : [UInt8(ascii: "\n")]
        var table = "xref\n"
        for (number, body) in changed.sorted(by: { $0.key < $1.key }) {
            table += "\(number) 1\n" + String(format: "%010d", bytes.count + out.count) + " 00000 n \n"
            out += Array("\(number) 0 obj\n".utf8)
            out += body
            out += Array("\nendobj\n".utf8)
        }
        let position = bytes.count + out.count
        out += Array((table + "trailer\n").utf8)
        var ending = Array(bytes[trailer.lowerBound..<(trailer.upperBound - 2)])
        if let size = entries(at: trailer.lowerBound)?["/Size"], let last = changed.keys.max(), last >= nextNumber {
            ending.replaceSubrange((size.lowerBound - trailer.lowerBound)..<(size.upperBound - trailer.lowerBound),
                                   with: Array("\(last + 1)".utf8))
        }
        out += ending
        out += Array(" /Prev \(tableStart) >>\nstartxref\n\(position)\n%%EOF\n".utf8)
        return Data(out)
    }

    // MARK: Text

    func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    private func matches(_ word: String, at index: Int) -> Bool {
        let word = Array(word.utf8)
        return index >= 0 && index + word.count <= bytes.count && bytes[index..<(index + word.count)].elementsEqual(word)
    }

    private func integer(at index: Int) -> (value: Int, end: Int)? {
        guard index >= 0 else { return nil }
        var end = index, value = 0
        while end < bytes.count, (0x30...0x39).contains(bytes[end]), end - index < 15 {
            value = value * 10 + Int(bytes[end] - 0x30)
            end += 1
        }
        return end > index ? (value, end) : nil
    }

    private func skipSpaces(_ start: Int) -> Int {
        var index = max(start, 0)
        while index < bytes.count {
            if Self.spaces.contains(bytes[index]) {
                index += 1
            } else if bytes[index] == UInt8(ascii: "%") {
                while index < bytes.count, bytes[index] != 10, bytes[index] != 13 { index += 1 }
            } else {
                break
            }
        }
        return index
    }

    /// The first position after the value that begins at `start`.
    func valueEnd(at start: Int, depth: Int = 0) -> Int? {
        guard start >= 0, start < bytes.count, depth < 100 else { return nil }
        if matches("<<", at: start) { return listEnd(from: start + 2, closing: ">>", depth: depth) }
        switch bytes[start] {
        case UInt8(ascii: "["): return listEnd(from: start + 1, closing: "]", depth: depth)
        case UInt8(ascii: "<"): return bytes[start...].firstIndex(of: UInt8(ascii: ">")).map { $0 + 1 }
        case UInt8(ascii: "("): return stringEnd(from: start)
        case UInt8(ascii: ")"), UInt8(ascii: ">"), UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"): return nil
        default: break
        }
        // "12 0 R" is one value.
        if let number = integer(at: start), let generation = integer(at: skipSpaces(number.end)),
           skipSpaces(number.end) > number.end {
            let mark = skipSpaces(generation.end)
            if mark > generation.end, matches("R", at: mark), endOfWord(at: mark) == mark + 1 { return mark + 1 }
        }
        return endOfWord(at: start)
    }

    private func endOfWord(at start: Int) -> Int {
        var index = start + 1
        while index < bytes.count, !Self.spaces.contains(bytes[index]), !Self.delimiters.contains(bytes[index]) { index += 1 }
        return index
    }

    private func listEnd(from start: Int, closing: String, depth: Int) -> Int? {
        var index = skipSpaces(start)
        while !matches(closing, at: index) {
            guard let next = valueEnd(at: index, depth: depth + 1) else { return nil }
            index = skipSpaces(next)
        }
        return index + closing.utf8.count
    }

    private func stringEnd(from start: Int) -> Int? {
        var index = start, open = 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\\"): index += 1
            case UInt8(ascii: "("): open += 1
            case UInt8(ascii: ")"): open -= 1
            default: break
            }
            index += 1
            if open == 0 { return index }
        }
        return nil
    }
}
