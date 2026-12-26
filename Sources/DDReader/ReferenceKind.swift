import Foundation

/// What a link inside a paper leads to.
enum ReferenceKind: String, CaseIterable, Sendable {
    case figure, table, algorithm, equation, citation, footnote
    /// A theorem, a lemma, a definition: a numbered passage.
    case passage

    /// Read from the name the file gives the place. LaTeX writes `figure.caption.4`, `cite.he2016`
    /// and `equation.2.1`; publishers have their own, such as `Fig3`, `CR12`, `bib7` and `Equ1`.
    /// Nil when the name says nothing, or says it is a section or a page.
    init?(destination name: String) {
        let name = name.lowercased()
        func matches(_ pattern: String) -> Bool { name.range(of: pattern, options: .regularExpression) != nil }
        if matches(#"^cite[.:@]|(^|[-_.])(bib|bibr|cr|cit|cite|enref|ref|b|r)[-_.]?\d+$"#) { self = .citation }
        else if matches(#"^(sub|wrap)?fig(ure)?s?([-_.:]|\d)|[-_.]fig(ure)?[-_.]?\d+$|^scheme[-_.\d]|^f\d+$"#) { self = .figure }
        else if matches(#"^(sub|long|wrap)?(table|tab|tbl)s?([-_.:]|\d)|[-_.](table|tab|tbl)[-_.]?\d+$|^t\d+$"#) { self = .table }
        else if matches(#"^(algorithm|algocf|alg|lstlisting|listing|lst)[-_.:\d]"#) { self = .algorithm }
        else if matches(#"^(sub|parent)?(equation|equ|eqn|eq|formula|ams|fd)[-_.:\d]"#) { self = .equation }
        else if matches(#"^(h?footnote|mpfootnote|fn|endnote|en)[-_.:\d]|^doc-start-mpfootnote"#) { self = .footnote }
        else if matches(#"^(thm|theorem|theo|lem|lemma|prop|proposition|cor|corollary|def|defn|definition|conj|conjecture"#
                            + #"|rem|remark|claim|fact|example|exa|ex|assumption|asm|obs|observation|axiom|problem|exercise|hypothesis)[a-z]*[-_.:\d]"#) {
            self = .passage
        } else { return nil }
    }

    /// Names of what is only a place to go on reading, with nothing there to look at beside the page.
    static func isPlace(destination name: String) -> Bool {
        ReferenceKind(destination: name) == nil && name.lowercased().range(of: #"^doc-start$|^(sub)*(section|paragraph)|^(chapter|part|page|appendix|app|sec|cha?p?|toc|hd|navigation|doc-start|titlepage)[-_.*:\d]|^sec\d"#,
                                options: .regularExpression) != nil
    }

    /// Read from what the page says: the words of the link, and those right before it, for links that
    /// cover the number alone.
    init?(link text: String, before: String) {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return nil }
        let whole = (before.suffix(24) + link).lowercased()
        func ends(_ words: String) -> Bool {
            // The word stands right before the number, or before the list of numbers it belongs to.
            whole.range(of: #"(^|[^\p{L}])(?:"# + words + #")\.?[\s\x{A0}~]*[(\[]?[a-z]?[.\d\-–]*[a-z]?[)\]]?$"#,
                        options: .regularExpression) != nil
        }
        func endsCJK(_ words: String) -> Bool {
            whole.range(of: "(?:" + words + #")\s*[(（]?\s*[a-z]?[.\d\-–]*[a-z]?\s*[)）]?$"#, options: .regularExpression) != nil
        }
        // kept: begin, what papers call these
        if ends("figures?|figs?|schemes?|abbildung|abb|figuras?") || endsCJK("图|圖|図") { self = .figure }
        else if ends("tables?|tabs?|tabelle|tableau|tablas?") || endsCJK("表") { self = .table }
        else if ends("algorithms?|alg|listings?") || endsCJK("算法|演算法|アルゴリズム") { self = .algorithm }
        else if ends("equations?|eqs?|eqns?|formulas?|formulae|gleichung") || endsCJK("公式|式|方程|方程式") { self = .equation }
        else if ends("theorems?|thms?|lemmas?|lemmata|propositions?|props?|corollary|corollaries|definitions?|defs?|remarks?")
                    || endsCJK("定理|引理|命题|命題|推论|推論|定义|定義|補題") { self = .passage }
        // kept: end
        else if link.range(of: #"^\(\d+(\.\d+)*[a-z]?\)$"#, options: .regularExpression) != nil { self = .equation }
        else if link.range(of: #"^\[[\w+,;\s\-–]+\]?$|^\d+\]$"#, options: .regularExpression) != nil
                    || whole.range(of: #"\[[\d,;\s\-–]*$"#, options: .regularExpression) != nil { self = .citation }
        else { return nil }
    }

    /// The number a link shows: `4` of “Fig. 4”, `2.1` of “(2.1)”, `12` of “[12]”, `A.3`, `IV`.
    static func number(in link: String) -> String? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"(?:[A-Z]{1,2}\.?)?\d+(?:[.\-–]\d+)*|\b[IVXL]+\b"#
        guard let found = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[found]).replacingOccurrences(of: "–", with: "-")
    }
}
