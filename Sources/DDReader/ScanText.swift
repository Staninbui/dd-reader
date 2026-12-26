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

    static func isWideMark(_ unit: UInt16) -> Bool {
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
        if let twin = twins[unit] { return twin }
        guard isRadical(unit) || (0xFF61...0xFF9D).contains(unit), let scalar = Unicode.Scalar(unit) else { return unit }
        let same = Array(String(Character(scalar)).precomposedStringWithCompatibilityMapping.utf16)
        return same.count == 1 ? same[0] : unit
    }

    /// Signs for radicals that Unicode's compatibility forms leave alone, such as ⻓ for 长, ⻛ for 风 and ⻝ for 食.
    /// From EquivalentUnifiedIdeograph.txt of Unicode, without the few outside the first 65 536 characters.
    private static let twins: [UInt16: UInt16] = [
        0x2E81: 0x5382, 0x2E82: 0x4E5B, 0x2E83: 0x4E5A, 0x2E84: 0x4E59, 0x2E85: 0x4EBB, 0x2E86: 0x5182, 0x2E88: 0x5200, 0x2E89: 0x5202,
        0x2E8A: 0x535C, 0x2E8B: 0x353E, 0x2E8C: 0x5C0F, 0x2E8D: 0x5C0F, 0x2E8E: 0x5140, 0x2E8F: 0x5C23, 0x2E90: 0x5C22, 0x2E92: 0x5DF3,
        0x2E93: 0x5E7A, 0x2E94: 0x5F51, 0x2E96: 0x5FC4, 0x2E97: 0x5FC3, 0x2E98: 0x624C, 0x2E99: 0x6535, 0x2E9B: 0x65E1, 0x2E9C: 0x65E5,
        0x2E9D: 0x6708, 0x2E9E: 0x6B7A, 0x2E9F: 0x6BCD, 0x2EA0: 0x6C11, 0x2EA1: 0x6C35, 0x2EA2: 0x6C3A, 0x2EA3: 0x706C, 0x2EA4: 0x722B,
        0x2EA5: 0x722B, 0x2EA6: 0x4E2C, 0x2EA7: 0x725B, 0x2EA8: 0x72AD, 0x2EA9: 0x738B, 0x2EAB: 0x76EE, 0x2EAC: 0x793A, 0x2EAD: 0x793B,
        0x2EAF: 0x7CF9, 0x2EB0: 0x7E9F, 0x2EB1: 0x7F53, 0x2EB2: 0x7F52, 0x2EB3: 0x34C1, 0x2EB4: 0x5197, 0x2EB6: 0x7F8A, 0x2EB9: 0x8002,
        0x2EBA: 0x8080, 0x2EBB: 0x807F, 0x2EBC: 0x8089, 0x2EBE: 0x8279, 0x2EBF: 0x8279, 0x2EC0: 0x8279, 0x2EC1: 0x864E, 0x2EC2: 0x8864,
        0x2EC3: 0x8980, 0x2EC4: 0x897F, 0x2EC5: 0x89C1, 0x2EC6: 0x89D2, 0x2EC8: 0x8BA0, 0x2EC9: 0x8D1D, 0x2ECB: 0x8F66, 0x2ECC: 0x8FB6,
        0x2ECD: 0x8FB6, 0x2ECE: 0x8FB6, 0x2ECF: 0x9091, 0x2ED0: 0x9485, 0x2ED1: 0x9577, 0x2ED2: 0x9578, 0x2ED3: 0x957F, 0x2ED4: 0x95E8,
        0x2ED6: 0x961D, 0x2ED7: 0x96E8, 0x2ED8: 0x9752, 0x2ED9: 0x97E6, 0x2EDA: 0x9875, 0x2EDB: 0x98CE, 0x2EDC: 0x98DE, 0x2EDD: 0x98DF,
        0x2EDF: 0x98E0, 0x2EE0: 0x9963, 0x2EE2: 0x9A6C, 0x2EE3: 0x9AA8, 0x2EE4: 0x9B3C, 0x2EE5: 0x9C7C, 0x2EE6: 0x9E1F, 0x2EE7: 0x5364,
        0x2EE8: 0x9EA6, 0x2EE9: 0x9EC4, 0x2EEA: 0x9EFE, 0x2EEB: 0x6589, 0x2EEC: 0x9F50, 0x2EED: 0x6B6F, 0x2EEE: 0x9F7F, 0x2EEF: 0x7ADC,
        0x2EF0: 0x9F99, 0x2EF1: 0x9F9C, 0x2EF2: 0x4E80, 0x2EF3: 0x9F9F
    ]
}
