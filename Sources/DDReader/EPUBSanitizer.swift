import Foundation

struct EPUBSanitizedHTML: Equatable, Sendable {
    let html: String
    let strippedScripts: Int
    let blockedExternalURLs: Int
}

struct EPUBSanitizedCSS: Equatable, Sendable {
    let css: String
    let blockedExternalURLs: Int
}

enum EPUBSanitizer {
    static let strictCSPContent =
        "default-src 'none'; img-src ddepub: data:; style-src ddepub: 'unsafe-inline'; font-src ddepub:; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; media-src 'none';"

    private static var strictCSPMetaTag: String {
        "<meta http-equiv=\"Content-Security-Policy\" content=\"\(strictCSPContent)\"/>"
    }

    private static let colorSchemeHeader =
        "<meta name=\"color-scheme\" content=\"light dark\"/><style id=\"dd-epub-color-scheme\">:root{color-scheme:light dark;}html{background-color:Canvas;color:CanvasText;}</style>"

    private static var headInjection: String {
        strictCSPMetaTag + colorSchemeHeader
    }

    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]

    private static let dangerousContainerTags: Set<String> = [
        "script", "iframe", "object", "applet", "form"
    ]

    private static let dangerousVoidTags: Set<String> = [
        "base", "embed"
    ]

    private static let urlAttributes: Set<String> = [
        "src", "href", "xlink:href", "poster", "data", "action", "formaction",
        "cite", "background", "lowsrc", "dynsrc", "manifest"
    ]

    // MARK: - Public API

    static func sanitizeHTML(_ raw: String) -> EPUBSanitizedHTML {
        var out = ""
        out.reserveCapacity(raw.count + 256)

        var strippedScripts = 0
        var blockedExternalURLs = 0
        var injectedCSP = false

        var skippingTag: String?
        var skippingDepth = 0
        var svgDepth = 0
        var mathDepth = 0
        var inStyleTag = false
        var styleBuffer = ""

        var idx = raw.startIndex

        while idx < raw.endIndex {
            if raw[idx] != "<" {
                let nextLT = raw[idx...].firstIndex(of: "<") ?? raw.endIndex
                let chunk = String(raw[idx..<nextLT])
                if skippingTag != nil {
                    // Drop content inside stripped subtree.
                } else if inStyleTag {
                    styleBuffer += chunk
                } else {
                    out += chunk
                }
                idx = nextLT
                continue
            }

            // Comment <!-- ... -->
            if raw[idx...].hasPrefix("<!--") {
                let searchStart = raw.index(idx, offsetBy: 4)
                let endRange = raw.range(of: "-->", range: searchStart..<raw.endIndex)
                let end = endRange?.upperBound ?? raw.endIndex
                if skippingTag == nil && !inStyleTag {
                    out += raw[idx..<end]
                }
                idx = end
                continue
            }

            // CDATA <![CDATA[ ... ]]>
            if raw[idx...].hasPrefix("<![CDATA[") {
                let searchStart = raw.index(idx, offsetBy: 9)
                let endRange = raw.range(of: "]]>", range: searchStart..<raw.endIndex)
                let end = endRange?.upperBound ?? raw.endIndex
                if skippingTag != nil {
                    // drop
                } else if inStyleTag {
                    let innerEnd = endRange?.lowerBound ?? raw.endIndex
                    styleBuffer += raw[searchStart..<innerEnd]
                } else {
                    out += raw[idx..<end]
                }
                idx = end
                continue
            }

            // Processing instruction <?...?> or DOCTYPE <!DOCTYPE ...>
            if raw[idx...].hasPrefix("<?") {
                let searchStart = raw.index(idx, offsetBy: 2)
                let endRange = raw.range(of: "?>", range: searchStart..<raw.endIndex)
                let end = endRange?.upperBound ?? raw.endIndex
                if skippingTag == nil && !inStyleTag {
                    out += raw[idx..<end]
                }
                idx = end
                continue
            }
            if raw[idx...].hasPrefix("<!") {
                let end = findTagEnd(in: raw, from: idx)
                if skippingTag == nil && !inStyleTag {
                    out += raw[idx..<end]
                }
                idx = end
                continue
            }

            // Inside <style>: only </style> terminates it.
            if inStyleTag {
                let tagEnd = findTagEnd(in: raw, from: idx)
                let token = String(raw[idx..<tagEnd])
                if let parsed = parseClosingTagName(token), parsed == "style" {
                    let cleanedCSS = sanitizeCSS(styleBuffer)
                    blockedExternalURLs += cleanedCSS.blockedExternalURLs
                    out += cleanedCSS.css
                    out += "</style>"
                    inStyleTag = false
                    styleBuffer = ""
                    idx = tagEnd
                } else {
                    styleBuffer += token
                    idx = tagEnd
                }
                continue
            }

            let tagEnd = findTagEnd(in: raw, from: idx)
            let token = String(raw[idx..<tagEnd])
            idx = tagEnd

            if let closeName = parseClosingTagName(token) {
                if let activeSkip = skippingTag {
                    if closeName == activeSkip {
                        skippingDepth -= 1
                        if skippingDepth <= 0 {
                            skippingTag = nil
                            skippingDepth = 0
                        }
                    }
                    continue
                }
                if dangerousVoidTags.contains(closeName) || dangerousContainerTags.contains(closeName) {
                    continue
                }
                if closeName == "svg" {
                    svgDepth = max(0, svgDepth - 1)
                } else if closeName == "math" {
                    mathDepth = max(0, mathDepth - 1)
                }
                if closeName == "body", !injectedCSP {
                    out += "<head>\(headInjection)</head>"
                    injectedCSP = true
                }
                out += token
                continue
            }

            guard let parsedTag = parseOpeningTag(token) else {
                if skippingTag == nil { out += token }
                continue
            }

            let lowerName = parsedTag.name.lowercased()

            if let activeSkip = skippingTag {
                if lowerName == activeSkip && !parsedTag.isSelfClosing {
                    skippingDepth += 1
                }
                continue
            }

            // Strip dangerous container tags (<script>, <iframe>, <object>, <applet>, <form>)
            if dangerousContainerTags.contains(lowerName) {
                if lowerName == "script" { strippedScripts += 1 }
                if !parsedTag.isSelfClosing {
                    skippingTag = lowerName
                    skippingDepth = 1
                }
                continue
            }

            // Strip dangerous void tags (<base>, <embed>)
            if dangerousVoidTags.contains(lowerName) {
                continue
            }

            // Strip book-supplied CSP or refresh meta tags
            if lowerName == "meta" {
                let httpEquiv = parsedTag.attributes
                    .first { $0.name.lowercased() == "http-equiv" }?
                    .value?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if httpEquiv == "content-security-policy" || httpEquiv == "refresh" {
                    if httpEquiv == "refresh" { blockedExternalURLs += 1 }
                    continue
                }
            }

            // Sanitize attributes
            var keptAttrs: [(name: String, value: String?)] = []
            var dropWholeTag = false

            for attr in parsedTag.attributes {
                let attrLower = attr.name.lowercased()

                // Strip all on* event handlers (HTML & SVG)
                if attrLower.hasPrefix("on"), attrLower.count >= 3 {
                    strippedScripts += 1
                    continue
                }

                // Strip <a ping="...">
                if attrLower == "ping" {
                    blockedExternalURLs += 1
                    continue
                }

                // Inline style="..."
                if attrLower == "style", let val = attr.value {
                    let decoded = decodeHTMLEntities(val)
                    let cleaned = sanitizeCSS(decoded)
                    blockedExternalURLs += cleaned.blockedExternalURLs
                    keptAttrs.append((attr.name, cleaned.css))
                    continue
                }

                // srcset="..."
                if attrLower == "srcset", let val = attr.value {
                    let (cleanedSrcset, blocked) = sanitizeSrcset(val)
                    blockedExternalURLs += blocked
                    if !cleanedSrcset.isEmpty {
                        keptAttrs.append((attr.name, cleanedSrcset))
                    }
                    continue
                }

                // URL-bearing attributes
                if urlAttributes.contains(attrLower), let val = attr.value {
                    let verdict = inspectURL(val)
                    switch verdict {
                    case .safe:
                        keptAttrs.append(attr)
                    case .external:
                        blockedExternalURLs += 1
                        if lowerName == "link" && attrLower == "href" {
                            dropWholeTag = true
                        }
                    case .script:
                        strippedScripts += 1
                        blockedExternalURLs += 1
                        if lowerName == "link" && attrLower == "href" {
                            dropWholeTag = true
                        }
                    }
                    continue
                }

                keptAttrs.append(attr)
            }

            if dropWholeTag {
                continue
            }

            if lowerName == "body", !injectedCSP {
                out += "<head>\(headInjection)</head>"
                injectedCSP = true
            }

            let inForeignContent = svgDepth > 0 || mathDepth > 0
            let expandSelfClosing = parsedTag.isSelfClosing && !voidTags.contains(lowerName) && !inForeignContent

            if expandSelfClosing {
                out += renderTag(name: parsedTag.name, attributes: keptAttrs, isSelfClosing: false)
                if lowerName == "head" && !injectedCSP {
                    out += headInjection
                    injectedCSP = true
                }
                out += "</\(parsedTag.name)>"
            } else {
                out += renderTag(name: parsedTag.name, attributes: keptAttrs, isSelfClosing: parsedTag.isSelfClosing)
                if !parsedTag.isSelfClosing {
                    if lowerName == "svg" {
                        svgDepth += 1
                    } else if lowerName == "math" {
                        mathDepth += 1
                    }
                    if lowerName == "head" && !injectedCSP {
                        out += headInjection
                        injectedCSP = true
                    }
                    if lowerName == "style" {
                        inStyleTag = true
                        styleBuffer = ""
                    }
                }
            }
        }

        if inStyleTag {
            let cleanedCSS = sanitizeCSS(styleBuffer)
            blockedExternalURLs += cleanedCSS.blockedExternalURLs
            out += cleanedCSS.css
            out += "</style>"
        }

        if !injectedCSP {
            out = headInjection + out
        }

        return EPUBSanitizedHTML(
            html: out,
            strippedScripts: strippedScripts,
            blockedExternalURLs: blockedExternalURLs
        )
    }

    static func sanitizeCSS(_ css: String) -> EPUBSanitizedCSS {
        var result = ""
        result.reserveCapacity(css.count)
        var blocked = 0
        var i = css.startIndex

        while i < css.endIndex {
            // Preserve CSS comments /* ... */
            if css[i...].hasPrefix("/*") {
                let search = css.index(i, offsetBy: 2)
                let end = css.range(of: "*/", range: search..<css.endIndex)?.upperBound ?? css.endIndex
                result += css[i..<end]
                i = end
                continue
            }

            // Preserve string literals outside @import / url()
            if css[i] == "\"" || css[i] == "'" {
                let end = scanQuotedString(in: css, from: i)
                result += css[i..<end]
                i = end
                continue
            }

            // @import ... ;
            if let importEnd = matchCSSAtImport(in: css, at: i) {
                let ruleEnd = scanCSSRuleEnd(in: css, from: i)
                let rule = String(css[i..<ruleEnd])
                let offset = css.distance(from: i, to: importEnd)
                if let target = extractImportTarget(rule, afterKeywordOffset: offset), inspectURL(target) != .safe {
                    blocked += 1
                    i = ruleEnd
                    continue
                }
            }

            // url(...) or expression(...) with optional CSS backslash escapes
            if i == css.startIndex || !isCSSIdentChar(css[css.index(before: i)]) {
                if let openParen = matchCSSFunction(in: css, at: i, name: "url") {
                    let closeParen = scanParenthesizedEnd(in: css, openParen: openParen)
                    let innerStart = css.index(after: openParen)
                    let innerEnd = (closeParen > innerStart && css[css.index(before: closeParen)] == ")")
                        ? css.index(before: closeParen) : closeParen
                    let rawInner = String(css[innerStart..<innerEnd])
                    let unescaped = decodeCSSURLArgument(rawInner)
                    if inspectURL(unescaped) != .safe {
                        blocked += 1
                        result += "none"
                        i = closeParen
                        continue
                    }
                }
                if let openParen = matchCSSFunction(in: css, at: i, name: "expression") {
                    let closeParen = scanParenthesizedEnd(in: css, openParen: openParen)
                    blocked += 1
                    result += "none"
                    i = closeParen
                    continue
                }
            }

            result.append(css[i])
            i = css.index(after: i)
        }

        return EPUBSanitizedCSS(css: result, blockedExternalURLs: blocked)
    }

    // MARK: - URL Inspection

    private enum URLVerdict {
        case safe
        case external
        case script
    }

    private static func inspectURL(_ rawValue: String) -> URLVerdict {
        let decoded = decodeHTMLEntities(rawValue)
        // Strip ASCII control characters and whitespace for scheme inspection (browsers ignore tabs/newlines inside schemes).
        let stripped = String(decoded.unicodeScalars.filter { scalar in
            !(scalar.value <= 0x20 || scalar.value == 0x7F)
        })
        if stripped.isEmpty || stripped.hasPrefix("#") {
            return .safe
        }
        let lower = stripped.lowercased()
        if lower.hasPrefix("//") {
            return .external
        }

        // Check RFC 3986 scheme before first '/', '?', '#'
        let boundary = lower.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? lower.endIndex
        let prefix = lower[..<boundary]
        if let colon = prefix.firstIndex(of: ":") {
            let scheme = String(prefix[..<colon])
            if scheme == "javascript" || scheme == "vbscript" {
                return .script
            }
            if scheme == "ddepub" {
                return .safe
            }
            if scheme == "data" {
                if isSafeRasterDataURI(lower) {
                    return .safe
                }
                return .external
            }
            return .external
        }

        return .safe
    }

    private static func isSafeRasterDataURI(_ lower: String) -> Bool {
        let allowedPrefixes = [
            "data:image/png;base64,",
            "data:image/jpeg;base64,",
            "data:image/jpg;base64,",
            "data:image/gif;base64,",
            "data:image/webp;base64,"
        ]
        guard allowedPrefixes.contains(where: { lower.hasPrefix($0) }) else {
            return false
        }
        return !lower.contains("<") && !lower.contains("script")
    }

    private static func sanitizeSrcset(_ value: String) -> (String, Int) {
        let candidates = value.split(separator: ",", omittingEmptySubsequences: true)
        var kept: [String] = []
        var blocked = 0
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let urlPart = String(trimmed.prefix(while: { !$0.isWhitespace }))
            if inspectURL(urlPart) == .safe {
                kept.append(trimmed)
            } else {
                blocked += 1
            }
        }
        return (kept.joined(separator: ", "), blocked)
    }

    // MARK: - Tag Parsing Helpers

    private struct ParsedTag {
        let name: String
        let attributes: [(name: String, value: String?)]
        let isSelfClosing: Bool
    }

    private static func findTagEnd(in text: String, from start: String.Index) -> String.Index {
        var i = text.index(after: start)
        var quote: Character?
        while i < text.endIndex {
            let ch = text[i]
            if let q = quote {
                if ch == q { quote = nil }
            } else {
                if ch == "\"" || ch == "'" {
                    quote = ch
                } else if ch == ">" {
                    return text.index(after: i)
                }
            }
            i = text.index(after: i)
        }
        return text.endIndex
    }

    private static func parseClosingTagName(_ token: String) -> String? {
        guard token.hasPrefix("</") else { return nil }
        var inner = token.dropFirst(2)
        if inner.last == ">" { inner = inner.dropLast() }
        let name = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(while: { !$0.isWhitespace && $0 != "/" })
        return name.isEmpty ? nil : name.lowercased()
    }

    private static func parseOpeningTag(_ token: String) -> ParsedTag? {
        guard token.hasPrefix("<"), !token.hasPrefix("</"), !token.hasPrefix("<!"), !token.hasPrefix("<?") else {
            return nil
        }
        var inner = token.dropFirst()
        if inner.last == ">" { inner = inner.dropLast() }
        var selfClosing = false
        while let last = inner.last, last.isWhitespace { inner = inner.dropLast() }
        if inner.last == "/" {
            selfClosing = true
            inner = inner.dropLast()
        }

        let str = String(inner)
        var i = str.startIndex
        while i < str.endIndex, str[i].isWhitespace { i = str.index(after: i) }
        let nameStart = i
        while i < str.endIndex, !str[i].isWhitespace && str[i] != "/" { i = str.index(after: i) }
        let tagName = String(str[nameStart..<i])
        guard !tagName.isEmpty else { return nil }

        var attrs: [(name: String, value: String?)] = []
        while i < str.endIndex {
            while i < str.endIndex, str[i].isWhitespace { i = str.index(after: i) }
            guard i < str.endIndex else { break }

            let attrNameStart = i
            while i < str.endIndex, !str[i].isWhitespace && str[i] != "=" { i = str.index(after: i) }
            let attrName = String(str[attrNameStart..<i])
            guard !attrName.isEmpty else {
                i = str.index(after: i)
                continue
            }

            while i < str.endIndex, str[i].isWhitespace { i = str.index(after: i) }
            if i < str.endIndex, str[i] == "=" {
                i = str.index(after: i)
                while i < str.endIndex, str[i].isWhitespace { i = str.index(after: i) }
                if i < str.endIndex, str[i] == "\"" || str[i] == "'" {
                    let q = str[i]
                    i = str.index(after: i)
                    let valStart = i
                    while i < str.endIndex, str[i] != q { i = str.index(after: i) }
                    let val = String(str[valStart..<i])
                    if i < str.endIndex { i = str.index(after: i) }
                    attrs.append((attrName, val))
                } else {
                    let valStart = i
                    while i < str.endIndex, !str[i].isWhitespace { i = str.index(after: i) }
                    attrs.append((attrName, String(str[valStart..<i])))
                }
            } else {
                attrs.append((attrName, nil))
            }
        }

        if voidTags.contains(tagName.lowercased()) {
            selfClosing = true
        }
        return ParsedTag(name: tagName, attributes: attrs, isSelfClosing: selfClosing)
    }

    private static func renderTag(name: String, attributes: [(name: String, value: String?)], isSelfClosing: Bool) -> String {
        var out = "<\(name)"
        for attr in attributes {
            if let value = attr.value {
                let escaped = value.replacingOccurrences(of: "\"", with: "&quot;")
                out += " \(attr.name)=\"\(escaped)\""
            } else {
                out += " \(attr.name)"
            }
        }
        out += isSelfClosing ? "/>" : ">"
        return out
    }

    // MARK: - Entity & CSS Escapes

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "colon": ":", "tab": "\t", "newline": "\n", "nbsp": "\u{00A0}",
        "sol": "/", "bsol": "\\", "num": "#",
        "lpar": "(", "rpar": ")", "comma": ",", "semi": ";", "period": "."
    ]

    private static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var out = ""
        out.reserveCapacity(input.count)
        var i = input.startIndex
        while i < input.endIndex {
            if input[i] == "&", let semi = input[i...].firstIndex(of: ";") {
                let body = String(input[input.index(after: i)..<semi])
                if body.hasPrefix("#x") || body.hasPrefix("#X"),
                   let code = UInt32(body.dropFirst(2), radix: 16),
                   let scalar = Unicode.Scalar(code) {
                    out.unicodeScalars.append(scalar)
                    i = input.index(after: semi)
                    continue
                } else if body.hasPrefix("#"),
                          let code = UInt32(body.dropFirst(), radix: 10),
                          let scalar = Unicode.Scalar(code) {
                    out.unicodeScalars.append(scalar)
                    i = input.index(after: semi)
                    continue
                } else if let mapped = namedEntities[body.lowercased()] {
                    out += mapped
                    i = input.index(after: semi)
                    continue
                }
            }
            out.append(input[i])
            i = input.index(after: i)
        }
        return out
    }

    private static func matchesCaseInsensitive(_ text: String, at index: String.Index, keyword: String) -> Bool {
        guard let end = text.index(index, offsetBy: keyword.count, limitedBy: text.endIndex) else {
            return false
        }
        return text[index..<end].lowercased() == keyword
    }

    private static func isCSSIdentChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "\\"
    }

    private static func decodeCSSEscape(in text: String, at backslashIndex: String.Index) -> (char: Character, nextIndex: String.Index)? {
        guard backslashIndex < text.endIndex, text[backslashIndex] == "\\" else { return nil }
        let next = text.index(after: backslashIndex)
        guard next < text.endIndex else { return nil }
        var hexEnd = next
        var count = 0
        while hexEnd < text.endIndex && count < 6 && text[hexEnd].isHexDigit {
            hexEnd = text.index(after: hexEnd)
            count += 1
        }
        if count > 0,
           let code = UInt32(text[next..<hexEnd], radix: 16),
           let scalar = Unicode.Scalar(code) {
            var after = hexEnd
            if after < text.endIndex && (text[after] == " " || text[after] == "\t" || text[after] == "\n" || text[after] == "\r") {
                after = text.index(after: after)
            }
            return (Character(scalar), after)
        }
        return (text[next], text.index(after: next))
    }

    private static func matchCSSIdent(in text: String, at start: String.Index, expectedLower: String) -> String.Index? {
        var idx = start
        var decoded = ""
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "\\" {
                guard let esc = decodeCSSEscape(in: text, at: idx) else { break }
                decoded.append(esc.char)
                idx = esc.nextIndex
            } else if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" {
                decoded.append(ch)
                idx = text.index(after: idx)
            } else {
                break
            }
            if decoded.count > expectedLower.count + 2 {
                return nil
            }
        }
        return decoded.lowercased() == expectedLower ? idx : nil
    }

    private static func matchCSSAtImport(in text: String, at start: String.Index) -> String.Index? {
        guard start < text.endIndex, text[start] == "@" else { return nil }
        let afterAt = text.index(after: start)
        return matchCSSIdent(in: text, at: afterAt, expectedLower: "import")
    }

    private static func matchCSSFunction(in text: String, at start: String.Index, name: String) -> String.Index? {
        guard let endOfIdent = matchCSSIdent(in: text, at: start, expectedLower: name),
              endOfIdent < text.endIndex,
              text[endOfIdent] == "(" else {
            return nil
        }
        return endOfIdent
    }

    private static func skipCSSWhitespaceAndComments(in text: String, from start: String.Index) -> String.Index {
        var i = start
        while i < text.endIndex {
            if text[i].isWhitespace {
                i = text.index(after: i)
                continue
            }
            if text[i...].hasPrefix("/*") {
                let search = text.index(i, offsetBy: 2)
                i = text.range(of: "*/", range: search..<text.endIndex)?.upperBound ?? text.endIndex
                continue
            }
            break
        }
        return i
    }

    private static func scanQuotedString(in text: String, from start: String.Index) -> String.Index {
        let quote = text[start]
        var i = text.index(after: start)
        while i < text.endIndex {
            if text[i] == "\\" {
                i = text.index(after: i)
                if i < text.endIndex { i = text.index(after: i) }
                continue
            }
            if text[i] == quote {
                return text.index(after: i)
            }
            i = text.index(after: i)
        }
        return text.endIndex
    }

    private static func scanCSSRuleEnd(in css: String, from start: String.Index) -> String.Index {
        var i = start
        while i < css.endIndex {
            if css[i...].hasPrefix("/*") {
                let search = css.index(i, offsetBy: 2)
                i = css.range(of: "*/", range: search..<css.endIndex)?.upperBound ?? css.endIndex
                continue
            }
            if css[i] == "\"" || css[i] == "'" {
                i = scanQuotedString(in: css, from: i)
                continue
            }
            if css[i] == "(" {
                i = scanParenthesizedEnd(in: css, openParen: i)
                continue
            }
            if css[i] == ";" {
                return css.index(after: i)
            }
            if css[i] == "{" {
                return i
            }
            i = css.index(after: i)
        }
        return css.endIndex
    }

    private static func scanParenthesizedEnd(in css: String, openParen: String.Index) -> String.Index {
        var i = css.index(after: openParen)
        var depth = 1
        while i < css.endIndex && depth > 0 {
            if css[i] == "\"" || css[i] == "'" {
                i = scanQuotedString(in: css, from: i)
                continue
            }
            if css[i] == "(" { depth += 1 }
            else if css[i] == ")" { depth -= 1 }
            i = css.index(after: i)
        }
        return i
    }

    private static func extractImportTarget(_ rule: String, afterKeywordOffset: Int = 7) -> String? {
        let start = rule.index(rule.startIndex, offsetBy: min(afterKeywordOffset, rule.count))
        let idx = skipCSSWhitespaceAndComments(in: rule, from: start)
        guard idx < rule.endIndex else { return nil }
        if let openParen = matchCSSFunction(in: rule, at: idx, name: "url") {
            let close = scanParenthesizedEnd(in: rule, openParen: openParen)
            let innerStart = rule.index(after: openParen)
            let innerEnd = (close > innerStart && rule[rule.index(before: close)] == ")")
                ? rule.index(before: close) : close
            return decodeCSSURLArgument(String(rule[innerStart..<innerEnd]))
        }
        if rule[idx] == "\"" || rule[idx] == "'" {
            let end = scanQuotedString(in: rule, from: idx)
            let innerStart = rule.index(after: idx)
            let innerEnd = (end > innerStart && rule[rule.index(before: end)] == rule[idx])
                ? rule.index(before: end) : end
            if innerEnd >= innerStart {
                return decodeCSSURLArgument(String(rule[innerStart..<innerEnd]))
            }
        }
        return nil
    }

    private static func decodeCSSURLArgument(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) ||
           (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")), trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        guard trimmed.contains("\\") else { return trimmed }
        var out = ""
        var i = trimmed.startIndex
        while i < trimmed.endIndex {
            if trimmed[i] == "\\" {
                let next = trimmed.index(after: i)
                if next < trimmed.endIndex {
                    var hexEnd = next
                    var count = 0
                    while hexEnd < trimmed.endIndex && count < 6 && trimmed[hexEnd].isHexDigit {
                        hexEnd = trimmed.index(after: hexEnd)
                        count += 1
                    }
                    if count > 0, let code = UInt32(trimmed[next..<hexEnd], radix: 16),
                       let scalar = Unicode.Scalar(code) {
                        out.unicodeScalars.append(scalar)
                        i = (hexEnd < trimmed.endIndex && trimmed[hexEnd].isWhitespace)
                            ? trimmed.index(after: hexEnd) : hexEnd
                        continue
                    } else {
                        out.append(trimmed[next])
                        i = trimmed.index(after: next)
                        continue
                    }
                }
            }
            out.append(trimmed[i])
            i = trimmed.index(after: i)
        }
        return out
    }
}
