import Foundation

/// Models write formulas as LaTeX even when asked not to, and a reply shows plain text: `$\simeq 30M_\odot$`
/// is read as `≃ 30M⊙`. Only marked formulas change; code, prices such as $5 and paths stay as they are.
enum PlainMath {
    private static let formulas = try! NSRegularExpression(pattern: [
        #"`[^`\n]*`"#,
        #"\$\$([^$]{1,600})\$\$"#,
        #"\\\[([^\n]{1,600}?)\\\]"#,
        #"\\\(([^\n]{1,300}?)\\\)"#,
        #"\$(?![\s$])([^$\n]{1,300}?)(?<![\s\\])\$(?![0-9])"#
    ].joined(separator: "|"))

    static func plain(_ text: String) -> String {
        guard text.contains("$") || text.contains("\\") else { return text }
        let source = text as NSString
        var out = ""
        var end = 0
        for match in formulas.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += source.substring(with: NSRange(location: end, length: match.range.location - end))
            end = NSMaxRange(match.range)
            let inner = (1...4).first { match.range(at: $0).location != NSNotFound }
            let formula = inner.map { source.substring(with: match.range(at: $0)) }
            if let formula, inner != 4 || isFormula(formula) {
                out += convert(formula)
            } else {
                out += source.substring(with: match.range)
            }
        }
        return out + source.substring(from: end)
    }

    /// `$n-1$` is one, `$HOME/$` and the words between two prices are not.
    private static func isFormula(_ text: String) -> Bool {
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        if has(#"[\\^_{}=<>]"#) { return true }
        return has(#"^[A-Za-z0-9+\-−*/().,′' ]{1,16}$"#) && has("[A-Za-z]") && !has("[A-Za-z]{3}")
    }

    static func convert(_ formula: String) -> String {
        var parser = Parser(formula)
        return parser.run(inBraces: false)
            .replacingOccurrences(of: " +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func table(_ text: String) -> [String: String] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var out: [String: String] = [:]
        for index in stride(from: 0, to: words.count - 1, by: 2) { out[words[index]] = words[index + 1] }
        return out
    }

    private static func letters(_ from: String, _ to: String) -> [Character: Character] {
        Dictionary(zip(from, to), uniquingKeysWith: { first, _ in first })
    }

    private static let symbols = table(#"""
        alpha α beta β gamma γ delta δ epsilon ε varepsilon ε zeta ζ eta η theta θ vartheta ϑ iota ι kappa κ
        lambda λ mu μ nu ν xi ξ pi π rho ρ sigma σ tau τ upsilon υ phi φ varphi φ chi χ psi ψ omega ω
        Gamma Γ Delta Δ Theta Θ Lambda Λ Xi Ξ Pi Π Sigma Σ Phi Φ Psi Ψ Omega Ω
        odot ⊙ oplus ⊕ otimes ⊗ times × cdot · div ÷ pm ± mp ∓ ast * star ⋆ circ ° bullet • degree °
        leq ≤ le ≤ geq ≥ ge ≥ neq ≠ ne ≠ approx ≈ simeq ≃ sim ∼ equiv ≡ cong ≅ propto ∝ ll ≪ gg ≫
        lesssim ≲ gtrsim ≳ sum ∑ prod ∏ int ∫ partial ∂ nabla ∇ infty ∞ in ∈ notin ∉ subset ⊂ subseteq ⊆
        cup ∪ cap ∩ emptyset ∅ forall ∀ exists ∃ neg ¬ land ∧ lor ∨ to → rightarrow → leftarrow ←
        Rightarrow ⇒ Leftarrow ⇐ leftrightarrow ↔ iff ⇔ mapsto ↦ ldots … dots … cdots ⋯ prime ′ hbar ℏ
        ell ℓ langle ⟨ rangle ⟩ mid | vert | Vert ‖ top ⊤ dagger †
        """#)
    private static let raised = letters("0123456789+-=()ni", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ")
    private static let lowered = letters("0123456789+-=()aehijklmnoprstuvx", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ")
    /// Commands that only dress the letters after them.
    private static let dress: Set<String> = ["text", "textrm", "textbf", "textit", "mathrm", "mathbf", "mathit", "mathcal", "mathbb",
                                             "mathsf", "operatorname", "boldsymbol", "bm", "hat", "bar", "tilde", "vec", "overline"]
    private static let layout: Set<String> = ["left", "right", "big", "Big", "bigl", "bigr", "displaystyle", "limits"]

    private struct Parser {
        private let text: [Character]
        private var index = 0

        init(_ text: String) { self.text = Array(text) }

        /// Up to the closing brace, or to the end.
        mutating func run(inBraces: Bool) -> String {
            var out = ""
            while index < text.count {
                let letter = text[index]
                switch letter {
                case "\\":
                    out += command()
                case "{":
                    index += 1
                    out += run(inBraces: true)
                case "}":
                    index += 1
                    if inBraces { return out }
                case "~":
                    index += 1
                    out += " "
                case "^", "_":
                    index += 1
                    out += script(letter)
                default:
                    index += 1
                    out.append(letter)
                }
            }
            return out
        }

        /// What a command or a script applies to: {…}, another command, or one letter.
        private mutating func argument() -> String {
            while index < text.count, text[index] == " " { index += 1 }
            guard index < text.count else { return "" }
            if text[index] == "\\" { return command() }
            index += 1
            return text[index - 1] == "{" ? run(inBraces: true) : String(text[index - 1])
        }

        private mutating func script(_ mark: Character) -> String {
            let value = argument().trimmingCharacters(in: .whitespaces)
            if ["°", "′", "*", "†", "⊙", "⊤"].contains(value) { return value }
            let small = mark == "^" ? PlainMath.raised : PlainMath.lowered
            // A word in small letters is hard to read: p_gen, but x₂ and 10⁻²¹.
            if value.count == 1 || !value.contains(where: \.isLetter) {
                let letters = value.compactMap { small[$0] }
                if letters.count == value.count { return String(letters) }
            }
            return value.allSatisfy { $0.isLetter || $0.isNumber } ? String(mark) + value : String(mark) + "(" + value + ")"
        }

        private mutating func command() -> String {
            index += 1
            guard index < text.count else { return "" }
            let first = text[index]
            guard first.isASCII, first.isLetter else {
                index += 1
                return ",;: \\".contains(first) ? " " : first == "!" ? "" : String(first)
            }
            var name = ""
            while index < text.count, text[index].isASCII, text[index].isLetter {
                name.append(text[index])
                index += 1
            }
            if ["frac", "dfrac", "tfrac"].contains(name) {
                let over = grouped(argument())
                return over + "/" + grouped(argument())
            }
            if name == "sqrt" { return "√" + grouped(argument()) }
            if PlainMath.dress.contains(name) { return argument() }
            if PlainMath.layout.contains(name) {
                if index < text.count, text[index] == ".", name == "left" || name == "right" { index += 1 }
                return ""
            }
            if name == "quad" || name == "qquad" { return " " }
            return PlainMath.symbols[name] ?? name
        }

        private func grouped(_ value: String) -> String {
            let value = value.trimmingCharacters(in: .whitespaces)
            let simple = value.count < 2 || value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" }
            return simple ? value : "(" + value + ")"
        }
    }
}
