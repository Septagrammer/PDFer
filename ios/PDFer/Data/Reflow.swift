import Foundation

/// Turns raw OCR line text into clean, reflowable paragraphs: collapses hard line
/// wraps and repairs end-of-line hyphenation. Rules are decided per line boundary from the
/// scripts involved, so they need no language argument:
///  - a boundary next to a CJK character (Han, kana, CJK punctuation) joins without a space;
///    Hangul (Korean) keeps word spaces;
///  - hyphenation repair applies only between Latin/Cyrillic letters, never to Arabic,
///    Devanagari or CJK.
enum Reflow {
    /// Collapse one block (with hard line wraps) into a single flowing string.
    static func collapse(_ block: String) -> String { paragraphs(block).joined(separator: " ") }

    static func paragraphs(_ raw: String) -> [String] {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var paras: [String] = []
        var current = ""

        func flush() {
            let p = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty { paras.append(p) }
            current = ""
        }

        for line in lines {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { flush(); continue }
            if current.isEmpty {
                current = t
            } else if current.hasSuffix("-"), current.count >= 2,
                      let before = current.dropLast().last, before.isLetter, hyphenates(before),
                      let next = t.first, next.isLetter, hyphenates(next) {
                // word split across lines: "infor-\nmation" -> "information"
                current.removeLast()
                current += t
            } else if let a = current.last, let b = t.first, ScriptGroup.isCJKJoin(a) || ScriptGroup.isCJKJoin(b) {
                current += t   // CJK has no inter-word spaces
            } else {
                current += " " + t
            }
        }
        flush()
        return paras
    }

    private static func hyphenates(_ c: Character) -> Bool {
        let g = ScriptGroup.ofChar(c)
        return g == .latin || g == .cyrillic
    }
}
