import Foundation
import NaturalLanguage
import Vision

/// Coarse writing-system groups used for reflow rules and script-mismatch checks.
enum ScriptGroup: Equatable {
    case latin, cyrillic, arabic, devanagari, cjk, hangul, other

    static func of(_ u: Unicode.Scalar) -> ScriptGroup {
        switch u.value {
        case 0x41...0x5A, 0x61...0x7A, 0xAA, 0xBA, 0xC0...0x24F, 0x1E00...0x1EFF, 0x2C60...0x2C7F, 0xA720...0xA7FF:
            return u.value == 0xD7 || u.value == 0xF7 ? .other : .latin
        case 0x400...0x52F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F: return .cyrillic
        case 0x600...0x6FF, 0x750...0x77F, 0x8A0...0x8FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: return .arabic
        case 0x900...0x97F, 0xA8E0...0xA8FF: return .devanagari
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F,
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return .cjk
        case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: return .hangul
        default: return .other
        }
    }

    /// Script of the first scalar of a character.
    static func ofChar(_ c: Character) -> ScriptGroup { c.unicodeScalars.first.map(of) ?? .other }

    /// CJK ideographs, kana and CJK/fullwidth punctuation: lines of these join without a space.
    static func isCJKJoin(_ c: Character) -> Bool {
        guard let u = c.unicodeScalars.first else { return false }
        if of(u) == .cjk { return true }
        return (0x3000...0x303F).contains(u.value) || (0xFF00...0xFF65).contains(u.value)
    }
}

struct OCRLanguage: Equatable {
    let code: String      // ISO 639-1
    let vision: String    // Vision recognition language
    let rtl: Bool
    let script: ScriptGroup
}

/// The 22 OCR languages (same set as the Android app; ground truth in testdata/ocr-languages.json),
/// filtered at runtime by what `VNRecognizeTextRequest.supportedRecognitionLanguages()` reports.
public enum OCRLanguages {
    static let all: [OCRLanguage] = [
        OCRLanguage(code: "ar", vision: "ar-SA", rtl: true, script: .arabic),
        OCRLanguage(code: "cs", vision: "cs-CZ", rtl: false, script: .latin),
        OCRLanguage(code: "da", vision: "da-DK", rtl: false, script: .latin),
        OCRLanguage(code: "de", vision: "de-DE", rtl: false, script: .latin),
        OCRLanguage(code: "en", vision: "en-US", rtl: false, script: .latin),
        OCRLanguage(code: "es", vision: "es-ES", rtl: false, script: .latin),
        OCRLanguage(code: "fi", vision: "fi-FI", rtl: false, script: .latin),
        OCRLanguage(code: "fr", vision: "fr-FR", rtl: false, script: .latin),
        OCRLanguage(code: "hi", vision: "hi-IN", rtl: false, script: .devanagari),
        OCRLanguage(code: "id", vision: "id-ID", rtl: false, script: .latin),
        OCRLanguage(code: "it", vision: "it-IT", rtl: false, script: .latin),
        OCRLanguage(code: "ja", vision: "ja-JP", rtl: false, script: .cjk),
        OCRLanguage(code: "ko", vision: "ko-KR", rtl: false, script: .hangul),
        OCRLanguage(code: "nl", vision: "nl-NL", rtl: false, script: .latin),
        OCRLanguage(code: "pl", vision: "pl-PL", rtl: false, script: .latin),
        OCRLanguage(code: "pt", vision: "pt-BR", rtl: false, script: .latin),
        OCRLanguage(code: "ro", vision: "ro-RO", rtl: false, script: .latin),
        OCRLanguage(code: "ru", vision: "ru-RU", rtl: false, script: .cyrillic),
        OCRLanguage(code: "sv", vision: "sv-SE", rtl: false, script: .latin),
        OCRLanguage(code: "tr", vision: "tr-TR", rtl: false, script: .latin),
        OCRLanguage(code: "uk", vision: "uk-UA", rtl: false, script: .cyrillic),
        OCRLanguage(code: "vi", vision: "vi-VT", rtl: false, script: .latin),
    ]

    /// Languages this OS can recognize (computed once; some, such as fi and hi, need newer OS versions).
    static let supported: [OCRLanguage] = {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.revision = VNRecognizeTextRequestRevision3
        let ok = Set((try? req.supportedRecognitionLanguages()) ?? [])
        let list = all.filter { ok.contains($0.vision) }
        return list.isEmpty ? all.filter { $0.code == "en" } : list
    }()

    public static var supportedCodes: [String] { supported.map { $0.code } }
    static var supportedVision: [String] { supported.map { $0.vision } }

    static func language(_ code: String) -> OCRLanguage? { all.first { $0.code == code } }

    static func isRTL(_ codes: [String]) -> Bool {
        guard let first = codes.first else { return false }
        return language(first)?.rtl ?? false
    }

    /// English name of a language ("Czech").
    public static func displayName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    /// Cache tag of a language set: count plus an FNV-1a hash of the sorted codes.
    public static func cacheTag(for codes: [String]) -> String {
        let sorted = Array(Set(codes)).sorted()
        var h: UInt32 = 2166136261
        for b in sorted.joined(separator: ",").utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return "l\(sorted.count)-" + String(format: "%08x", h)
    }
    static var cacheTag: String { cacheTag(for: supportedCodes) }

    /// Recognition hints for a document: its languages in detected-probability order, with English
    /// kept as a secondary language. Only supported languages are returned.
    static func hints(for codes: [String]) -> [String] {
        var out: [String] = []
        for c in codes + ["en"] where !out.contains(c) { out.append(c) }
        let supported = Set(supportedCodes)
        let v = out.filter { supported.contains($0) }.compactMap { language($0)?.vision }
        return v.isEmpty ? ["en-US"] : v
    }
}

struct LanguageGuess: Equatable {
    var code: String
    var prob: Double
}

/// Language identification of recognized text (NLLanguageRecognizer limited to the OCR set).
enum LanguageDetector {
    /// Minimum number of letters for a trustworthy decision.
    static let minLetters = 12
    static let secondaryMinProb = 0.25
    static let disagreeMinProb = 0.70

    static func letterCount(_ s: String) -> Int { s.reduce(0) { $0 + ($1.isLetter ? 1 : 0) } }

    static func guesses(_ text: String, among codes: [String] = OCRLanguages.supportedCodes) -> [LanguageGuess] {
        guard letterCount(text) >= minLetters else { return [] }
        let r = NLLanguageRecognizer()
        r.languageConstraints = codes.map { NLLanguage(rawValue: $0) }
        r.processString(text)
        return r.languageHypotheses(withMaximum: 5)
            .compactMap { codes.contains($0.key.rawValue) ? LanguageGuess(code: $0.key.rawValue, prob: $0.value) : nil }
            .sorted { $0.prob > $1.prob }
    }

    /// Letter-weighted average of per-chunk guesses (chunks shorter than `minLetters` are skipped),
    /// so a page with an English and a Czech paragraph reports both languages.
    static func guesses(chunks: [String], among codes: [String] = OCRLanguages.supportedCodes) -> [LanguageGuess] {
        var acc: [String: Double] = [:]
        var total = 0.0
        for c in chunks {
            let g = guesses(c, among: codes)
            if g.isEmpty { continue }
            let w = Double(letterCount(c))
            total += w
            for x in g { acc[x.code, default: 0] += w * x.prob }
        }
        guard total > 0 else { return [] }
        return acc.map { LanguageGuess(code: $0.key, prob: $0.value / total) }.sorted { $0.prob > $1.prob }
    }

    /// Dominant language plus an optional secondary one (probability >= `secondaryMinProb`).
    static func select(_ g: [LanguageGuess]) -> [String] {
        guard let top = g.first else { return [] }
        var out = [top.code]
        if g.count > 1, g[1].prob >= secondaryMinProb { out.append(g[1].code) }
        return out
    }

    /// Majority writing system of the letters, if one holds at least 60%.
    static func dominantScript(_ text: String) -> ScriptGroup? {
        var counts: [ScriptGroup: Int] = [:]
        var total = 0
        for c in text where c.isLetter {
            let g = ScriptGroup.ofChar(c)
            if g == .other { continue }
            counts[g, default: 0] += 1; total += 1
        }
        guard total >= minLetters, let best = counts.max(by: { $0.value < $1.value }),
              Double(best.value) >= Double(total) * 0.6 else { return nil }
        return best.key
    }

    /// True when `text` strongly disagrees with the document languages: its dominant script is
    /// one no document language (nor English) uses, or the recognizer is confident it is another language.
    static func disagrees(text: String, guesses g: [LanguageGuess], docLanguages: [String]) -> Bool {
        guard !docLanguages.isEmpty, letterCount(text) >= minLetters else { return false }
        var allowed = Set(docLanguages + ["en"])
        if let s = dominantScript(text) {
            var scripts: Set<ScriptGroup> = [.latin]
            for c in docLanguages { if let l = OCRLanguages.language(c) { scripts.insert(l.script) } }
            if docLanguages.contains("ko") { scripts.insert(.cjk) }
            if !scripts.contains(s) { return true }
        }
        allowed.insert("en")
        if let top = g.first, top.prob >= disagreeMinProb, !allowed.contains(top.code) { return true }
        return false
    }
}

extension ScriptGroup: Hashable {}
