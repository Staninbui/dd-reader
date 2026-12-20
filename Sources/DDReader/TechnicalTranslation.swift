import NaturalLanguage

enum TechnicalTranslation {
    // Translate in context first. If the engine rewrites a protected span,
    // translate only the surrounding prose and interleave the original spans.
    private static let function = #"\b[A-Za-z_]\w*\((?:[^()\n]|\([^()\n]*\))*\)"#
    private static let operand = "(?:" + function + #"|[-+−]?\d+(?:\.\d+)?|\w+)"#

    // Consume quoted arguments atomically, stopping before a prose connector.
    private static let command: String = {
        let cue = #"(?i:(?<=\b(?:run|execute|invoke|type|enter|running|executing|command)\h{1,8}))"#
        let tool = #"(?:git|npm|npx|yarn|pnpm|pip3?|python3?|swift|cargo|go|docker|kubectl|brew|node|javac?|gradle|mvn|cmake|curl|grep|ls|tar|bash|zsh|ruby|rustc|gcc|clang)"#
        let path = #"(?:[.~]?/|[.][.]/)[\w./-]+"#
        let flagged = #"[\w.-]+(?=\h+--?[a-zA-Z])"#
        let executable = "(?:" + tool + "|" + path + "|" + flagged + #")(?=\h)"#
        let quoted = #""(?:\\.|[^"\\\n])*"|'[^'\n]*'|“[^”\n]*”|‘[^’\n]*’"#
        let stop = #"(?!(?i:commands?|to|and|or|then|in|on|for|from|with|before|after|when|while|if|until|so|as|at|using|is|will|can)\b)"#
        let bare = #"[\w./~:@%+=*-]*[\w/~@%+*-]"#
        let argument = "(?:--?[\\w-]+=)?(?:" + quoted + "|" + stop + bare + ")"
        let end = #"(?=$|[\s,;:.!?)])"#
        let arg = #"\h+"# + argument + end

        // Outside an execution cue, a recognized pair can stand on its own.
        // Only consume a bare operand where the subcommand calls for one.
        let pair = #"\b(?:"# + [
            #"git\h+(?:add|branch|checkout|clone|commit|diff|fetch|log|merge|pull|push|restore|show|stash|status|switch)"#,
            #"(?:npm|yarn|pnpm)\h+(?:build|install|run\h+[\w:-]+|start|test)"#,
            #"cargo\h+(?:build|check|run|test)"#, #"docker\h+(?:build|pull|run|ps)"#
        ].joined(separator: "|") + ")" + end
        let option = #"--?[A-Za-z][\w-]*(?:=(?:"# + quoted + "|" + bare + "))?"
        let file = #"(?:[\w.-]+/|[\w-]+\.)[\w./-]*\w"#
        let explicit = #"(?:\h+(?:"# + quoted + "|" + option + "|" + path + "|" + file + ")" + end + ")"

        // “Use” alone is weak evidence. Require a tool/path and a structured
        // argument. A trailing “command” can confirm an unfamiliar subcommand.
        let subcommand = #"\h+"# + stop + #"[a-z][\w-]*"#
        let use = #"(?i:(?<=\buse\h{1,8}))(?:"# + tool + "|" + path + ")" +
            "(?:" + subcommand + #"(?=\h+--?[A-Za-z]))?"# + explicit + "+"
        let named = #"\b"# + tool + subcommand + explicit + #"*(?=\h+(?i:commands?)\b)"#
        let introduced = cue + executable + "(?:" + arg + ")+"
        return "(?:" + [introduced, use, named, pair + explicit + "*"].joined(separator: "|") + ")"
    }()

    private static let protected = try! NSRegularExpression(pattern: [
        #"`[^`\n]+`|\$[^$\n]+\$|\[[\d,–\s-]+\]"#,
        "(" + command + ")",
        #"\b"# + operand + #"(?:\s*(?:((?:<<|>>|\*\*|//|[+*/%&|^-])=)|[=+*/×≤≥<>^−]|\s-)\s*"# + operand + ")+",
        function,
        #"(?<=[a-z] )\bA\b|\bA(?=\s+(?:and|or|to)\s+[A-Z]\b)"#,
        #"\b\w*_\w+\b|\b[a-z]+[A-Z]\w*\b|\b[A-Za-z]+\d+\b"#,
        #"[-+−]?\d+(?:[.,]\d+)*(?:[eE][+-]?\d+)?%?|\b[b-zB-HJ-Zα-ωΑ-Ω]\b"#
    ].joined(separator: "|"))

    static func translate(_ source: String, using engine: (String) async throws -> String) async throws -> String {
        let text = source as NSString
        let matches = protected.matches(in: source, range: NSRange(location: 0, length: text.length))
        let spans = matches.map(\.range)
        if spans.count == 1 && spans[0].length == text.length { return source }
        // Keep the sentence intact around commands and compound assignments.
        // Any damaged marker fails the same literal check as a rewritten formula.
        let masked = NSMutableString(string: source)
        var replacements: [(String, String)] = []
        if !source.contains("⟦") {
            for match in matches.reversed() where match.range(at: 1).location != NSNotFound ||
                match.range(at: 2).location != NSNotFound {
                let marker = "⟦\(replacements.count)⟧"
                replacements.append((marker, text.substring(with: match.range)))
                masked.replaceCharacters(in: match.range, with: marker)
            }
        }
        var result = try await engine(masked as String)
        for (marker, literal) in replacements {
            let parts = result.components(separatedBy: marker)
            guard parts.count == 2 else { result = ""; break }
            result = parts.joined(separator: literal)
        }
        var rest = result[...]
        for span in spans {
            let literal = text.substring(with: span)
            let exact = #"(?<![A-Za-z0-9_])"# + NSRegularExpression.escapedPattern(for: literal) + #"(?![A-Za-z0-9_])"#
            guard let found = rest.range(of: exact, options: .regularExpression) else {
                var output = "", start = 0
                for token in spans + [NSRange(location: text.length, length: 0)] {
                    try Task.checkCancellation()
                    let part = text.substring(with: NSRange(location: start, length: token.location - start))
                    let prose = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    if prose.contains(where: \.isLetter) {
                        if part.first?.isWhitespace == true { output += " " }
                        output += try await engine(prose)
                        if part.last?.isWhitespace == true { output += " " }
                    } else { output += part }
                    output += text.substring(with: token)
                    start = NSMaxRange(token)
                }
                return output
            }
            rest = rest[found.upperBound...]
        }
        return result
    }

    // A plural noun followed by a verb particle can be a mis-tagged phrasal
    // verb. Only disambiguate when the local dictionary confirms its lemma.
    static func ambiguousVerbs(_ text: String) async -> [(Range<String.Index>, String)] {
        let tagger = NLTagger(tagSchemes: [.lemma, .lexicalClass])
        tagger.string = text
        let range = text.startIndex..<text.endIndex
        tagger.setLanguage(.english, range: range)
        let words = tagger.tags(in: range, unit: .word, scheme: .lexicalClass, options: .omitWhitespace)
        let dictionary = LocalDictionary.shared
        let tokens = protected.matches(in: text, range: NSRange(range, in: text))
        var matches: [(Range<String.Index>, String)] = []
        for ((tag, head), (next, tail)) in zip(words, words.dropFirst()) {
            guard tag == .noun, next == .particle, text[head.upperBound..<tail.lowerBound] == " ",
                  let base = tagger.tag(at: head.lowerBound, unit: .word, scheme: .lemma).0?.rawValue,
                  base != text[head] else { continue }
            let span = head.lowerBound..<tail.upperBound
            let match = NSRange(span, in: text)
            guard !tokens.contains(where: { NSIntersectionRange($0.range, match).length > 0 }) else { continue }
            let phrase = base + " " + text[tail]
            guard case let .found(entry, _) = await dictionary.lookup(phrase),
                  await dictionary.definition(for: phrase, in: entry, parent: false) != nil else { continue }
            matches.append((span, phrase))
        }
        return matches
    }
}
