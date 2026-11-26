import Foundation

/// Turns raw OCR line text into clean, reflowable paragraphs: collapses hard line
/// wraps and repairs end-of-line hyphenation.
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
                      let before = current.dropLast().last, before.isLetter {
                // word split across lines: "infor-\nmation" -> "information"
                current.removeLast()
                current += t
            } else {
                current += " " + t
            }
        }
        flush()
        return paras
    }
}
