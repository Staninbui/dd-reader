import Foundation

/// Text that PDFKit recognized on a scan, read as a person would. It gives every Chinese or Japanese
/// character a place of its own with a space after it (“灯 塔”), writes some as the sign for a radical
/// (⽓ for 气), and punctuation in half width (｡). Nothing here changes the page: the places of the
/// characters are kept, so a word that was found can be marked where it stands.
///
/// It goes by the text and not by where it came from, because some files with text of their own are
/// written the same way. Ordinary text comes back as it is.
enum ScanText {
    /// Every other character in between is a blank.
    static func isSpaced(_ text: String) -> Bool {
        var close = 0, apart = 0
        var last = false, blanks = 0
        for unit in text.utf16 {
            if unit == 0x20 {
                blanks += 1
                continue
            }
            let letter = isLetter(unit)
            if letter, last {
                if blanks == 0 { close += 1 } else if blanks == 1 { apart += 1 }
            }
            last = letter
            blanks = 0
        }
        return apart > 0 && apart > close * 2
    }

    /// The text without those blanks, and where each UTF-16 unit of it stands in `text`.
    /// - Parameters:
    ///   - acrossLines: also joins what a line break parts.
    ///   - spaced: known from the page around it; by itself “灯 塔” says little.
    static func joined(_ text: String, acrossLines: Bool = false, spaced: Bool? = nil) -> (text: String, offsets: [Int]) {
        let units = Array(text.utf16)
        guard spaced ?? isSpaced(text) else { return (unified(text), Array(units.indices)) }
        var kept: [UInt16] = [], offsets: [Int] = []
        kept.reserveCapacity(units.count)
        offsets.reserveCapacity(units.count)
        var index = 0
        while index < units.count {
            guard isBlank(units[index], breaks: acrossLines) else {
                kept.append(plain(units[index]))
                offsets.append(index)
                index += 1
                continue
            }
            var end = index
            while end < units.count, isBlank(units[end], breaks: acrossLines) { end += 1 }
            let before = kept.last, after = end < units.count ? units[end] : nil
            if let before, let after, touches(before, after) || touches(after, before) {
                index = end
                continue
            }
            for place in index..<end {
                kept.append(units[place])
                offsets.append(place)
            }
            index = end
        }
        return (String(utf16CodeUnits: kept, count: kept.count), offsets)
    }

    static func cleaned(_ text: String) -> String { joined(text).text }

    /// Signs for radicals as the characters they look like. Every unit keeps its place.
    static func unified(_ text: String) -> String {
        guard text.utf16.contains(where: isRadical) else { return text }
        let units = text.utf16.map { isRadical($0) ? plain($0) : $0 }
        return String(utf16CodeUnits: units, count: units.count)
    }

    /// Whether the lines run down the page. PDFKit puts such a page together as if they ran across, so its
    /// characters are right and their order is not, and a press on one can bring up another.
    static func isUpright(lines: [CGRect], text: String) -> Bool {
        guard text.utf16.filter(isLetter).count >= 10 else { return false }
        let lines = lines.filter { $0.width > 0 && $0.height > 0 }
        let tall = lines.filter { $0.height > $0.width * 2.2 && $0.height > 30 }.count
        if tall >= 2, tall * 2 > lines.count { return true }
        // Cut into scraps of two or three characters, with a tall one among them.
        let counts = text.split(whereSeparator: \.isNewline).map { $0.utf16.filter(isLetter).count }.filter { $0 > 0 }.sorted()
        return tall >= 1 && counts.count >= 8 && counts[counts.count / 2] <= 3
    }

    // MARK: Characters

    /// Han, kana, full-width letters and digits, and signs for radicals.
    static func isLetter(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x2E80...0x2FD5, 0x3005...0x3007, 0x3040...0x30FA, 0x30FC...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A, 0xFF66...0xFF9D: true
        default: false
        }
    }

    static func isRadical(_ unit: UInt16) -> Bool { (0x2E80...0x2FD5).contains(unit) }

    private static func isBlank(_ unit: UInt16, breaks: Bool) -> Bool {
        unit == 0x20 || unit == 0x3000 || breaks && (unit == 0x0A || unit == 0x0D)
    }

    /// A blank between these is none: a character, and another one or a mark that belongs to it.
    private static func touches(_ letter: UInt16, _ other: UInt16) -> Bool {
        isLetter(letter) && (isLetter(other) || isMark(other)) || isWideMark(letter) && isMark(other)
    }

    private static func isWideMark(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x3001...0x3004, 0x3008...0x303F, 0x30FB, 0xFF01...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65: true
        default: false
        }
    }

    private static func isMark(_ unit: UInt16) -> Bool {
        if isWideMark(unit) { return true }
        // , . ! ? : ; ( ) and the curly quotes
        return [0x2C, 0x2E, 0x21, 0x3F, 0x3A, 0x3B, 0x28, 0x29, 0x2018, 0x2019, 0x201C, 0x201D, 0xB7].contains(unit)
    }

    private static func plain(_ unit: UInt16) -> UInt16 {
        guard isRadical(unit) || (0xFF61...0xFF9D).contains(unit), let scalar = Unicode.Scalar(unit) else { return unit }
        let same = Array(String(Character(scalar)).precomposedStringWithCompatibilityMapping.utf16)
        return same.count == 1 ? same[0] : unit
    }
}
