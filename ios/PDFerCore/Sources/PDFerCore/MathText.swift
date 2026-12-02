import Foundation

public enum Script { case normal, sup, sub }

/// A run of formula text at a baseline level.
public struct MathSegment: Equatable {
    public var text: String
    public var script: Script
    public init(_ text: String, _ script: Script) { self.text = text; self.script = script }
}

/// Heuristic formula classifier plus super/subscript segmentation. Pure logic.
public enum MathText {
    private static let symbols = Set("=+−*×÷^√∫∑∏∂≈≅≤≥≠≡±∓·∞∝→←↔αβγδεζηθικλμνξπρστυφχψωΓΔΘΛΞΠΣΦΨΩ²³¹⁰⁴⁵⁶⁷⁸⁹ⁿₐₓ₀₁₂₃₄₅")
    private static let brackets = Set("()[]{}<>|/")
    // Apostrophes/primes that scanners commonly mistake a caret "^" for.
    private static let primes = Set("'’′´`")

    static func isFormulaLike(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count < 3 { return false }
        var letters = 0, digits = 0, sym = 0, prose = 0
        for c in t {
            if c.isLetter {
                letters += 1
                switch ScriptGroup.ofChar(c) { case .cjk, .hangul, .arabic, .devanagari: prose += 1; default: break }
            }
            else if c.isDigit { digits += 1 }
            else if symbols.contains(c) || brackets.contains(c) { sym += 1 }
        }
        // CJK, Hangul, Arabic and Devanagari letters never occur in formulas; such a line is prose
        // (e.g. "第3章 (概要)"), however many digits or brackets it has.
        if prose >= 2 { return false }
        if sym == 0 { return false }
        let total = letters + digits + sym
        if total == 0 { return false }
        let nonAlpha = Float(digits + sym) / Float(total)
        // Prose words = runs of 3+ letters; formulas have very few of these.
        let words = t.split(whereSeparator: { $0.isWhitespace })
            .filter { $0.count >= 3 && $0.allSatisfy { $0.isLetter } }.count
        return (nonAlpha >= 0.30 && words <= 5) || (t.contains("=") && nonAlpha >= 0.22 && words <= 6)
    }

    /// "a * b" / "a*b" -> "a·b" (tight middle dot).
    public static func withMultiplicationDots(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s*\\*\\s*", with: "·", options: .regularExpression)
    }

    /// Split a formula into baseline segments so `^`/`_` render as real super/subscripts.
    /// - Parameter primeAsSuper: in formula context a prime/apostrophe directly followed
    ///   by a digit is treated as a misread caret ("b'2" -> b²). Off for prose.
    public static func toSegments(_ str: String, primeAsSuper: Bool = false) -> [MathSegment] {
        let s = Array(str)
        var out: [MathSegment] = []
        var buf = ""
        func flush() { if !buf.isEmpty { out.append(MathSegment(buf, .normal)); buf = "" } }
        var i = 0
        while i < s.count {
            let c = s[i]
            let hasNext = i + 1 < s.count
            let misread = primeAsSuper && primes.contains(c) && hasNext && s[i + 1].isDigit
            let isMarker = c == "^" || c == "_" || misread
            if isMarker, hasNext, !s[i + 1].isWhitespace {
                if let token = readToken(s, i + 1) {
                    flush()
                    out.append(MathSegment(token.0, c == "_" ? .sub : .sup))
                    i = token.1
                    continue
                }
            }
            buf.append(c); i += 1
        }
        flush()
        return out
    }

    private static func readToken(_ s: [Character], _ start: Int) -> (String, Int)? {
        let c = s[start]
        if c == "{" {
            guard let end = s[(start + 1)...].firstIndex(of: "}") else { return nil }
            return (String(s[(start + 1)..<end]), end + 1)
        }
        if c == "(" {
            let m = matchParen(s, start)
            return m < 0 ? nil : (String(s[start...m]), m + 1)
        }
        if c.isDigit {
            var j = start
            while j < s.count && s[j].isDigit { j += 1 }
            return (String(s[start..<j]), j)
        }
        if c.isLetter { return (String(c), start + 1) }
        return nil
    }

    private static func matchParen(_ s: [Character], _ open: Int) -> Int {
        var depth = 0
        for j in open..<s.count {
            if s[j] == "(" { depth += 1 }
            else if s[j] == ")" { depth -= 1; if depth == 0 { return j } }
        }
        return -1
    }
}

private extension Character {
    /// Unicode decimal digit (matches Kotlin Char.isDigit).
    var isDigit: Bool { unicodeScalars.count == 1 && unicodeScalars.first!.properties.numericType == .decimal }
}
