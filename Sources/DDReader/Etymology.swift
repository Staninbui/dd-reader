import Foundation

struct EtymologyEntry: Equatable, Sendable {
    let text: String
    let source: String
    let link: URL?
}

enum EtymologyLookup: Equatable, Sendable {
    case found(EtymologyEntry)
    case missing
}

enum EtymologyError: Error, Equatable, Sendable {
    case http(Int)
    case malformed
}

protocol EtymologyService: Sendable {
    func etymology(for term: String) async throws -> EtymologyLookup
}

// MARK: - Local dictionary

/// English dictionaries such as the New Oxford American Dictionary end an entry
/// with an "ORIGIN" paragraph. Bilingual dictionaries usually have none.
enum LocalOrigin {
    static func extract(from definition: String) -> String? {
        // Uppercase marker only, so prose such as "of Latin origin" never matches.
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|\s)ORIGIN\s"#),
              let last = regex.matches(in: definition, range: NSRange(definition.startIndex..., in: definition)).last,
              let marker = Range(last.range, in: definition) else {
            return nil
        }
        let text = definition[marker.upperBound...]
            .prefix(900)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

// MARK: - Wiktionary

protocol WiktionaryTransport: Sendable {
    func get(_ url: URL) async throws -> Data
}

/// Ephemeral session: no disk cache, no cookies. Wikimedia asks API clients to
/// identify themselves, so send the app and project name and nothing personal.
struct URLSessionWiktionaryTransport: WiktionaryTransport {
    private let session: URLSession

    init(timeout: TimeInterval = 8) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
    }

    func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("DDReader/0.4 (https://github.com/Staninbui/dd-reader)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw EtymologyError.http(http.statusCode)
        }
        return data
    }
}

enum WiktionaryParser {
    struct Sections: Equatable, Sendable {
        let title: String
        /// Section indexes of the etymology headings inside the language section, in page order.
        let etymologies: [String]
    }

    /// The API returns level and index as strings; accept numbers too.
    fileprivate struct Loose: Decodable {
        let value: String
        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                value = text
            } else {
                value = String(try container.decode(Int.self))
            }
        }
    }

    fileprivate struct SectionsReply: Decodable {
        struct Parse: Decodable {
            let title: String
            let sections: [Section]
        }
        struct Section: Decodable {
            let level: Loose
            let line: String
            let index: Loose
        }
        struct Failure: Decodable { let code: String }
        let parse: Parse?
        let error: Failure?
    }

    fileprivate struct TextReply: Decodable {
        struct Parse: Decodable { let text: String }
        let parse: Parse?
    }

    /// nil when the page does not exist.
    static func sections(from data: Data, language: String = "English") throws -> Sections? {
        let reply: SectionsReply
        do {
            reply = try JSONDecoder().decode(SectionsReply.self, from: data)
        } catch {
            throw EtymologyError.malformed
        }
        if reply.error?.code == "missingtitle" { return nil }
        guard let parse = reply.parse else { throw EtymologyError.malformed }
        var inside = false
        var found: [String] = []
        for section in parse.sections {
            let level = Int(section.level.value) ?? 0
            let line = plain(section.line)
            if level == 2 {
                if inside { break }
                inside = line == language
                continue
            }
            // Indexes of transcluded sections look like "T-1"; they cannot be fetched by number.
            if inside, line.hasPrefix("Etymology"), Int(section.index.value) != nil {
                found.append(section.index.value)
            }
        }
        return Sections(title: parse.title, etymologies: found)
    }

    static func sectionText(from data: Data) throws -> String? {
        guard let parse = (try? JSONDecoder().decode(TextReply.self, from: data))?.parse else {
            throw EtymologyError.malformed
        }
        return text(fromSectionHTML: parse.text)
    }

    /// The HTML of one section, without its heading and without any subsection
    /// (part of speech, definitions) that follows the etymology paragraph.
    static func text(fromSectionHTML html: String) -> String? {
        var body = html
        for pattern in [#"<!--.*?-->"#, #"<style\b[^>]*>.*?</style>"#,
                        #"<sup\b[^>]*class="[^"]*reference[^"]*"[^>]*>.*?</sup>"#,
                        #"<span\b[^>]*class="[^"]*mw-editsection[^"]*"[^>]*>.*?</span>\s*</span>"#] {
            body = replacing(pattern, with: "", in: body)
        }
        if let heading = body.range(of: #"</h[2-6]>"#, options: [.regularExpression, .caseInsensitive]) {
            body = String(body[heading.upperBound...])
        }
        // The collapsible "Etymology tree" box flattens into a pile of fragments.
        body = removingDivs(withClassMatching: #"\b(?:etytree|NavFrame)\b"#, in: body)
        let next = #"<h[2-6][\s>]|<div\b[^>]*class="[^"]*mw-heading"#
        if let boundary = body.range(of: next, options: [.regularExpression, .caseInsensitive]) {
            body = String(body[..<boundary.lowerBound])
        }
        body = replacing(#"<li\b[^>]*>"#, with: "\n• ", in: body)
        body = replacing(#"<br\s*/?>|</(?:p|li|div|dd|dt|tr)>"#, with: "\n", in: body)
        body = replacing(#"<[^>]+>"#, with: "", in: body)
        body = decodeEntities(body)
            .replacingOccurrences(of: "\u{200E}", with: "")
            .replacingOccurrences(of: "\u{200F}", with: "")
        let lines = body.components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: #"[ \t\x{00A0}]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces) }
        var result: [String] = []
        for line in lines where !(line.isEmpty && (result.last?.isEmpty ?? true)) {
            result.append(line)
        }
        let joined = result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return nil }
        return joined.count > 1200 ? String(joined.prefix(1200)) + "…" : joined
    }

    /// Removes each `<div>` whose class matches `classPattern`, with everything nested in it.
    static func removingDivs(withClassMatching classPattern: String, in html: String) -> String {
        guard let opener = try? NSRegularExpression(
                pattern: #"<div\b[^>]*\bclass\s*=\s*"[^"]*"# + classPattern + #"[^"]*"[^>]*>"#,
                options: [.caseInsensitive]),
              let tag = try? NSRegularExpression(pattern: #"<(/?)div\b[^>]*>"#, options: [.caseInsensitive]) else { return html }
        var text = html as NSString
        while let start = opener.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) {
            var depth = 0
            var end = text.length
            let rest = NSRange(location: start.range.location, length: text.length - start.range.location)
            for match in tag.matches(in: text as String, range: rest) {
                depth += match.range(at: 1).length == 0 ? 1 : -1
                if depth == 0 {
                    end = NSMaxRange(match.range)
                    break
                }
            }
            text = text.replacingCharacters(in: NSRange(location: start.range.location, length: end - start.range.location),
                                            with: "") as NSString
        }
        return text as String
    }

    static func pageURL(title: String, language: String = "English") -> URL? {
        let path = title.replacingOccurrences(of: " ", with: "_")
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) else {
            return nil
        }
        return URL(string: "https://en.wiktionary.org/wiki/\(encoded)#\(language)")
    }

    static func plain(_ html: String) -> String {
        decodeEntities(replacing(#"<[^>]+>"#, with: "", in: html)).trimmingCharacters(in: .whitespaces)
    }

    private static func replacing(_ pattern: String, with template: String, in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                   options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
                     "ndash": "–", "mdash": "—", "hellip": "…", "lrm": "", "rlm": ""]
        guard let regex = try? NSRegularExpression(pattern: #"&(#[xX][0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);"#) else { return text }
        var result = ""
        var cursor = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let name = Range(match.range(at: 1), in: text) else { continue }
            result += text[cursor..<whole.lowerBound]
            let key = String(text[name])
            var replacement: String?
            if key.hasPrefix("#x") || key.hasPrefix("#X") {
                replacement = UInt32(key.dropFirst(2), radix: 16).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
            } else if key.hasPrefix("#") {
                replacement = UInt32(key.dropFirst()).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
            } else {
                replacement = named[key]
            }
            result += replacement ?? String(text[whole])
            cursor = whole.upperBound
        }
        result += text[cursor...]
        return result
    }
}

/// English etymology from the English Wiktionary. Two small API calls: the
/// page's section list, then the HTML of each etymology section.
actor WiktionaryEtymology: EtymologyService {
    static var sourceLabel: String { tr("维基词典 · CC BY-SA 4.0") }

    private let transport: any WiktionaryTransport
    private var cache: [String: EtymologyLookup] = [:]

    init(transport: any WiktionaryTransport = URLSessionWiktionaryTransport()) {
        self.transport = transport
    }

    /// Words, hyphenated words and short phrases only. Identifiers such as
    /// `max_tokens` or formulas never leave the Mac.
    static func isQueryable(_ term: String) -> Bool {
        guard !term.isEmpty, term.count <= 64 else { return false }
        return term.range(of: #"^[\p{L}][\p{L}\p{M}'’\- ]*$"#, options: .regularExpression) != nil
    }

    func etymology(for term: String) async throws -> EtymologyLookup {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isQueryable(term) else { return .missing }
        if let cached = cache[term] { return cached }
        var result = try await fetch(term)
        let lower = term.lowercased()
        if result == .missing, lower != term {
            result = try await fetch(lower)
        }
        try Task.checkCancellation()
        if cache.count >= 256 { cache.removeAll() }
        cache[term] = result
        return result
    }

    private func fetch(_ page: String) async throws -> EtymologyLookup {
        let listing = try await transport.get(Self.apiURL([
            "page": page, "prop": "sections", "redirects": "1"
        ]))
        guard let sections = try WiktionaryParser.sections(from: listing), !sections.etymologies.isEmpty else {
            return .missing
        }
        var parts: [String] = []
        let indexes = Array(sections.etymologies.prefix(3))
        for (position, index) in indexes.enumerated() {
            try Task.checkCancellation()
            let data = try await transport.get(Self.apiURL([
                "page": sections.title, "prop": "text", "section": index,
                "disableeditsection": "1", "disablelimitreport": "1", "disabletoc": "1"
            ]))
            guard let text = try WiktionaryParser.sectionText(from: data) else { continue }
            parts.append(indexes.count > 1 ? tr("词源 \(position + 1)：\(text)") : text)
        }
        guard !parts.isEmpty else { return .missing }
        return .found(EtymologyEntry(text: parts.joined(separator: "\n\n"),
                                     source: Self.sourceLabel,
                                     link: WiktionaryParser.pageURL(title: sections.title)))
    }

    static func apiURL(_ parameters: [String: String]) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "en.wiktionary.org"
        components.path = "/w/api.php"
        let fixed = ["action": "parse", "format": "json", "formatversion": "2"]
        components.queryItems = fixed.merging(parameters) { _, new in new }
            .sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        // Force unwrap is safe: every component above is fixed or percent-encoded by URLComponents.
        return components.url!
    }
}
