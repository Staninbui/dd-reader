import Foundation

/// A paragraph in pieces that a sentence can begin or end with, and where its sentences end.
/// All ranges are UTF-16.
enum SentenceUnits {
    // Treat balanced formulas and citation groups as one adjustable unit. A bracket whose partner
    // was lost in a formula stands alone, or it would swallow every sentence after it.
    static func split(_ text: String) -> [NSRange] {
        let source = text as NSString
        let pattern = try! NSRegularExpression(pattern: #"\S+"#)
        let tokens = pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).map(\.range)
        var result: [NSRange] = []
        var index = 0
        while index < tokens.count {
            var depth = 0
            var last = index
            for next in index..<min(tokens.count, index + 40) {
                for character in source.substring(with: tokens[next]) {
                    if "([{（［〔".contains(character) { depth += 1 }
                    if ")]}）］〕".contains(character) { depth = max(0, depth - 1) }
                }
                last = next
                if depth == 0 { break }
            }
            if depth > 0 { last = index }
            result += sentences(in: NSUnionRange(tokens[index], tokens[last]), of: source)
            index = last + 1
        }
        return withClosers(result, of: source)
    }

    /// Chinese and Japanese put no space after a full stop, so one token may hold many sentences.
    private static func sentences(in token: NSRange, of source: NSString) -> [NSRange] {
        var result: [NSRange] = []
        var start = token.location, depth = 0, index = token.location
        let end = NSMaxRange(token)
        while index < end {
            let unit = source.character(at: index)
            if openers.contains(unit) { depth += 1 }
            if depth > 0, brackets.contains(unit) { depth -= 1 }
            index += 1
            guard depth == 0, isStop(unit, next: index < end ? source.character(at: index) : nil) else { continue }
            while index < end, closers.contains(source.character(at: index)) || isStop(source.character(at: index), next: nil) { index += 1 }
            result.append(NSRange(location: start, length: index - start))
            start = index
        }
        if start < end { result.append(NSRange(location: start, length: end - start)) }
        return result
    }

    /// Recognized text has every mark by itself: the ｣ after a ｡ belongs to that sentence.
    private static func withClosers(_ units: [NSRange], of source: NSString) -> [NSRange] {
        var result: [NSRange] = []
        for unit in units {
            if let last = result.last, endsInCJK(source.substring(with: last)),
               source.substring(with: unit).utf16.allSatisfy(closers.contains) {
                result[result.count - 1] = NSUnionRange(last, unit)
            } else {
                result.append(unit)
            }
        }
        return result
    }

    /// 。｡！？ and the ．of some Japanese papers, which is a decimal point between digits.
    private static func isStop(_ unit: unichar, next: unichar?) -> Bool {
        switch unit {
        case 0x3002, 0xFF61, 0xFF01, 0xFF1F: true
        case 0xFF0E: !(next.map { (0x30...0x39).contains($0) || (0xFF10...0xFF19).contains($0) } ?? false)
        default: false
        }
    }

    // ( （ [ ［ 〔 and their partners. A sentence inside them does not end the one around them.
    private static let openers: Set<unichar> = [0x28, 0xFF08, 0x5B, 0xFF3B, 0x3014]
    private static let brackets: Set<unichar> = [0x29, 0xFF09, 0x5D, 0xFF3D, 0x3015]
    // 」 』 ｣ ” ’ 》 〉 】 and the brackets.
    private static let closers: Set<unichar> = brackets.union([0x300D, 0x300F, 0xFF63, 0x201D, 0x2019, 0x300B, 0x3009, 0x3011])

    private static func endsInCJK(_ unit: String) -> Bool {
        var units = Array(unit.utf16)
        while let last = units.last, closers.contains(last) || last == 0x20 { units.removeLast() }
        return units.last.map { isStop($0, next: nil) } == true
    }

    enum Boundary { case inside, stop, uncertain }

    static func boundary(after index: Int, in words: [String]) -> Boundary {
        let unit = words[index]
        if endsInCJK(unit) {
            // 「…だ。」と言った goes on after the quote.
            let isQuote = unit.last.map { "」』｣”’".contains($0) } == true
            let goesOn = isQuote && index + 1 < words.count && ["と", "っ"].contains(words[index + 1].prefix(1)) // kept: matched against the page
            return goesOn ? .inside : .stop
        }
        var word = unit.lowercased()
        while let last = word.last, "\"'”’)]}".contains(last) { word.removeLast() }
        if word.hasSuffix("!") || word.hasSuffix("?") { return .stop }
        guard word.hasSuffix(".") else { return .inside }

        let previous = index > 0 ? words[index - 1].lowercased() : ""
        let initial = word.count == 2 && unit.first?.isUppercase == true
        let acronym = word.range(of: #"^(?:[a-z]\.){2,}$"#, options: .regularExpression) != nil
        let citation = previous == "et" && word == "al."
        let measurement = word == "ms." && previous.last?.isNumber == true
        let abbreviations = ["fig.", "figs.", "eq.", "eqs.", "ref.", "refs.", "sec.", "secs.",
                             "ch.", "vol.", "pp.", "no.", "nos.", "dr.", "prof.", "mr.", "mrs.",
                             "ms.", "al.", "vs.", "cf.", "approx.", "dept.", "rev.", "tab."]
        guard initial || acronym || citation || measurement else {
            return abbreviations.contains(word) ? .inside : .stop
        }
        guard index + 1 < words.count else { return .uncertain }
        let next = words[index + 1].drop(while: { "“‘\"'".contains($0) })
        guard next.first?.isUppercase == true else { return .inside }

        // An undotted symbol on the other side of a connector distinguishes
        // a pair or range from a sequence of dotted personal initials.
        if initial, index >= 2, ["and", "or", "to", "with", "through"].contains(previous) {
            let other = words[index - 2]
            if other.count == 1 && other.first?.isUppercase == true { return .stop }
        }
        // A symbol following a mathematical noun or operator can end a sentence.
        if initial && ["matrix", "vector", "variable", "tensor", "parameter", "set", "function",
                       "scalar", "constant", "=", "+", "-", "×", "/"].contains(previous) {
            return .stop
        }
        if ["e.g.", "i.e."].contains(word) || (initial && next.count == 2 && next.last == ".") {
            return .inside
        }
        let starters = ["A", "An", "The", "This", "These", "That", "Those", "We", "They",
                        "It", "He", "She", "I", "You", "Our", "Their", "In", "If", "When",
                        "However", "Therefore", "Then", "Next", "Finally"]
        if starters.contains(String(next.prefix(while: { $0.isLetter }))) { return .stop }
        // A capitalized word alone could be a surname or a new imperative.
        if initial && next.dropFirst().first?.isLowercase == true {
            if index == 0 || previous.hasSuffix(".") { return .inside }
            // A preposition alone is weak evidence. Look for punctuation or
            // a following modifier supporting the surname interpretation.
            let nameContext = ["with", "by", "from", "see", "to", "and"]
            if nameContext.contains(previous) {
                if let last = next.last, ".,;:)".contains(last) { return .inside }
                let modifiers = ["on", "in", "for", "at", "of", "from", "and", "et"]
                if index + 2 < words.count && modifiers.contains(words[index + 2]) { return .inside }
            }
        }
        return .uncertain
    }
}
