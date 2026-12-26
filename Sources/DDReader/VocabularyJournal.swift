import Foundation

/// One change to the word book or a glossary, as a line in the journal.
struct VocabularyChange: Codable, Equatable, Sendable {
    /// The word as it is after the change.
    var word: VocabularyEntry?
    /// The key of a word that was removed.
    var removedWord: String?
    /// All words were removed.
    var removedAllWords: Bool?
    var term: GlossaryTerm?
    var removedTerm: UUID?

    /// Going over the same changes twice ends the same, as each says how things are, not what was added.
    static func replay(_ changes: [VocabularyChange], entries: inout [VocabularyEntry], terms: inout [GlossaryTerm]) {
        var places = Dictionary(entries.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
        for change in changes {
            if change.removedAllWords == true {
                entries = []
                places = [:]
            }
            if let key = change.removedWord, places[key] != nil {
                entries.removeAll { $0.key == key }
                places = Dictionary(entries.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
            }
            if let word = change.word {
                if let place = places[word.key] {
                    entries[place] = word
                } else {
                    places[word.key] = entries.count
                    entries.append(word)
                }
            }
            if let id = change.removedTerm { terms.removeAll { $0.id == id } }
            if let term = change.term {
                if let place = terms.firstIndex(where: { $0.id == term.id }) {
                    terms[place] = term
                } else {
                    terms.append(term)
                }
            }
        }
    }
}

/// The changes since the word book was last written whole, a line each, in a file beside it. Adding a
/// line takes the same short time however many words there are, and what is in the file is safe when
/// the app crashes. All of this happens on the main thread, one step at a time.
struct VocabularyJournal: Sendable {
    let url: URL

    /// `vocabulary-recent.jsonl` for `vocabulary.json`.
    init(beside storageURL: URL) {
        url = storageURL.deletingLastPathComponent()
            .appendingPathComponent(storageURL.deletingPathExtension().lastPathComponent + "-recent.jsonl")
    }

    var length: Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    func append(_ change: VocabularyChange) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        var line = try encoder.encode(change)
        line.append(0x0A)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        let end = try file.seekToEnd()
        do {
            try file.write(contentsOf: line)
        } catch {
            // A half-written line would swallow the next one.
            try? file.truncate(atOffset: end)
            throw error
        }
    }

    /// The changes in order. A line that a crash cut short is passed over.
    func changes() -> [VocabularyChange] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(VocabularyChange.self, from: Data($0)) }
    }

    /// Ends a line that a crash cut short, so that the next change gets a line of its own.
    func mend() {
        guard let file = try? FileHandle(forUpdating: url) else { return }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd(), end > 0, (try? file.seek(toOffset: end - 1)) != nil,
              let last = try? file.read(upToCount: 1), last != Data([0x0A]) else { return }
        try? file.write(contentsOf: Data([0x0A]))
    }

    /// Takes away the first `length` bytes, which the whole file has by now. When this fails they are
    /// gone over once more at the next start, which changes nothing.
    func drop(first length: Int) {
        guard let data = try? Data(contentsOf: url) else { return }
        if data.count <= length {
            try? FileManager.default.removeItem(at: url)
        } else {
            try? Data(data.dropFirst(length)).write(to: url, options: .atomic)
        }
    }
}
