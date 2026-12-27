import Foundation

/// How one term of a book is translated: “attention” is 注意力 here, whatever a dictionary says first.
/// It is kept with the looked-up words, in `vocabulary.json`.
struct GlossaryTerm: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let documentFingerprint: String
    /// The book's name without its extension.
    let bookTitle: String
    /// Small letters and single spaces; one term per key, book and language.
    let key: String
    /// As it was written, with its capitals.
    let term: String
    var translation: String
    /// The language it is translated into, as in `TranslationLanguages`.
    let target: String
    let createdAt: Date
    var updatedAt: Date
}

/// 术语表: the terms whose translation the reader has fixed, for one book each.
enum Glossary {
    static let maxLength = 80
    static let maxWords = 8
    static let maxPromptTerms = 30

    private struct PromptEntry: Encodable {
        let term: String
        let translation: String
    }

    private struct PromptTermKey: Hashable {
        let key: String
        let target: String
    }

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Strips framing XML tags and collapses newlines/control whitespace to a single space.
    static func safePromptField(_ text: String) -> String {
        var result = oneLine(text)
        while true {
            let next = result.replacingOccurrences(
                of: #"<\s*/?\s*(?:glossary|selection|before|after|library|book|item|page|note|memory|system)\b[^>]*>"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            if next == result { break }
            result = next
        }
        return oneLine(result)
    }

    /// Returns up to `limit` unique terms from `terms` that appear in `texts` (searched in priority order),
    /// preserving first-seen order across `texts` (and order of first appearance within each text).
    static func matching(
        _ terms: [GlossaryTerm],
        in texts: [String],
        limit: Int = maxPromptTerms,
        dictionary: OfflineDictionary? = OfflineDictionary.shared
    ) -> [GlossaryTerm] {
        guard !terms.isEmpty, limit > 0,
              texts.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return []
        }
        var forms = WordForms(dictionary: dictionary)
        let matcher = WordMatcher(items: terms.map { WordMatcher.Item(words: oneLine($0.term), kind: .term) }, forms: &forms)
        var result: [GlossaryTerm] = []
        var seenIDs: Set<UUID> = []
        var seenKeys: Set<PromptTermKey> = []
        for text in texts where !text.isEmpty {
            let matches = matcher.matches(in: text, limit: Int.max)
            for match in matches {
                let term = terms[match.item]
                let key = PromptTermKey(key: term.key, target: term.target)
                guard seenIDs.insert(term.id).inserted && seenKeys.insert(key).inserted else { continue }
                result.append(term)
                if result.count == limit { return result }
            }
        }
        return result
    }

    /// Formats matched terms as a `<glossary>...</glossary>` block where each entry is a JSON-encoded
    /// `{"term":...,"translation":...}` line.
    static func promptBlock(_ terms: [GlossaryTerm]) -> String {
        guard !terms.isEmpty else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lines = terms.compactMap { term -> String? in
            let entry = PromptEntry(term: safePromptField(term.term), translation: safePromptField(term.translation))
            guard let data = try? encoder.encode(entry) else { return nil }
            return "- " + String(decoding: data, as: UTF8.self)
        }
        return (["<glossary>"] + lines + ["</glossary>"]).joined(separator: "\n")
    }

    /// Formats matched terms for UI tooltips/previews: `term1 → trans1、term2 → trans2`.
    static func previewList(_ terms: [GlossaryTerm]) -> String {
        terms.map { "\(safePromptField($0.term)) → \(safePromptField($0.translation))" }
            .joined(separator: tr("、"))
    }

    /// Content character count (sum of single-line term + translation lengths) for send-size previews.
    static func promptCharacterCount(_ terms: [GlossaryTerm]) -> Int {
        terms.reduce(0) { $0 + safePromptField($1.term).count + safePromptField($1.translation).count }
    }

    /// Without the marks around it, on one line.
    static func clean(_ term: String) -> String { oneLine(PhraseCandidates.cleaned(term)) }

    /// Nil for what is no term: a whole paragraph, a number, a formula without any letter.
    static func key(_ term: String) -> String? {
        let text = clean(term)
        guard text.count <= maxLength, text.split(separator: " ").count <= maxWords,
              text.contains(where: { $0.isLetter }) else { return nil }
        return text.lowercased()
    }

    /// The term that is meant by a looked-up word: written the same, or another form of it, as
    /// “attention heads” for “attention head”.
    static func term(for names: [String], among terms: [GlossaryTerm],
                     dictionary: OfflineDictionary? = OfflineDictionary.shared) -> GlossaryTerm? {
        guard !terms.isEmpty else { return nil }
        let keys = names.compactMap(key)
        for name in keys {
            if let same = terms.first(where: { $0.key == name }) { return same }
        }
        for name in keys {
            // Forms of a word nearly always begin alike; this keeps a long glossary quick.
            let near = terms.filter { $0.key.prefix(2) == name.prefix(2) }
            guard !near.isEmpty else { continue }
            var forms = WordForms(dictionary: dictionary)
            let matcher = WordMatcher(items: near.map { WordMatcher.Item(words: $0.key, kind: .term) }, forms: &forms)
            let whole = NSRange(location: 0, length: name.utf16.count)
            if let match = matcher.matches(in: name).first, match.range == whole { return near[match.item] }
        }
        return nil
    }

    /// Translates with the fixed words put in place first, as is done for phrasal verbs. When the
    /// engine does not keep them, the sentence is translated as it is, and `missed` says what is
    /// translated in another way there.
    @MainActor
    static func translate(_ source: String, terms: [GlossaryTerm], dictionary: OfflineDictionary? = OfflineDictionary.shared,
                          with engine: @MainActor (String) async throws -> String) async throws -> (text: String, missed: [GlossaryTerm]) {
        guard !terms.isEmpty else { return (try await engine(source), []) }
        var forms = WordForms(dictionary: dictionary)
        let matches = WordMatcher(items: terms.map { WordMatcher.Item(words: $0.term, kind: .term) }, forms: &forms).matches(in: source)
        guard !matches.isEmpty else { return (try await engine(source), []) }
        let text = NSMutableString(string: source)
        if matches.count == 1, text.substring(with: matches[0].range) == PhraseCandidates.cleaned(source) {
            return (terms[matches[0].item].translation, [])
        }
        for match in matches.reversed() { text.replaceCharacters(in: match.range, with: terms[match.item].translation) }
        let used = Set(matches.map(\.item)).sorted().map { terms[$0] }
        func missing(from result: String) -> [GlossaryTerm] {
            used.filter { result.range(of: $0.translation, options: [.caseInsensitive, .widthInsensitive]) == nil }
        }
        let result = try await engine(text as String)
        if missing(from: result).isEmpty { return (result, []) }
        try Task.checkCancellation()
        let plain = try await engine(source)
        return (plain, missing(from: plain))
    }
}

extension Reader {
    /// The books whose terms hold for the open file: itself, and earlier versions of it.
    var glossaryBooks: [String] {
        guard let fingerprint = currentFingerprint else { return [] }
        return [fingerprint] + (notes?.linkedSourceFingerprints(for: fingerprint).sorted() ?? [])
    }

    /// The open book's name without its extension.
    var bookTitle: String {
        let name = currentFingerprint.flatMap { notes?.documents[$0]?.displayName } ?? currentDisplayName
        return NotionNoteSendPayload.strippedBookName(from: name)
    }
}
