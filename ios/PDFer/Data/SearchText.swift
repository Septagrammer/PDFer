import Foundation

/// Builds a search-result snippet around a match: up to 40 characters of context on
/// each side, whitespace runs collapsed, trimmed, with ellipses where cut off.
/// `at` / `len` are in Character units.
func buildSnippet(_ text: String, at: Int, len: Int) -> String {
    let chars = Array(text)
    let start = max(at - 40, 0)
    let end = min(at + len + 40, chars.count)
    guard start < end else { return "" }
    let raw = String(chars[start..<end])
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return (start > 0 ? "…" : "") + raw + (end < chars.count ? "…" : "")
}

/// Search folding shared by match finding and highlighting: case, diacritics and character
/// width (fullwidth Latin/katakana). CJK has no word spaces, so a plain substring match is used.
let searchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

/// Folded search returning the match start (Character offset) or nil.
func findMatch(in text: String, query: String) -> Int? {
    guard let r = text.range(of: query, options: searchOptions) else { return nil }
    return text.distance(from: text.startIndex, to: r.lowerBound)
}
