import CoreGraphics
import Foundation
import Vision

/// One recognized text line with its pixel-space box (top-left origin).
struct OCRLine: Equatable {
    var box: PxRect
    var text: String
    /// Vision's confidence for the line, 0...1 (1 when unknown).
    var confidence: Float = 1
}

/// How Vision picks the recognition language for one call.
enum OCRLanguageMode: Equatable {
    /// Vision detects the language itself (`automaticallyDetectsLanguage`).
    case auto
    /// Vision recognizes with these Vision language codes, most likely first.
    case hints([String])
}

enum OCRError: LocalizedError {
    case badImage
    var errorDescription: String? { "Could not prepare the page image for recognition." }
}

/// Wraps Apple Vision text recognition. Recognition is serialized through the actor.
///
/// Quality mapping (iOS has no downloadable models):
///  - BEST: accurate level, language correction on.
///  - FAST: accurate level, language correction off (fewer passes, no dictionary rewrite).
/// Vision's own `.fast` level only supports Latin-script languages (no ru/uk/cs), so it is
/// not used: it would make Cyrillic and Czech unreadable.
public actor OCREngine {
    public init() {}

    /// Vision codes of the supported subset of the 22 OCR languages (runtime-filtered).
    static func supportedLanguages() -> [String] { OCRLanguages.supportedVision }

    /// Czech caron repair. Vision reads the carons of ď ť ľ (which look like an apostrophe) as
    /// "d'" "t'" "l'". EXACT RULE (the Android port must be identical):
    ///  1. Evidence: the batch of lines from ONE recognition call (a page, band or header)
    ///     must contain at least one Czech-specific letter from `ěščřžůťďňĚŠČŘŽŮŤĎŇ`
    ///     (ď ť and Ď Ť count too). Without evidence nothing changes, so English is never touched.
    ///  2. Pattern, applied to every line of such a batch: one of `d t l D T L`, then exactly one
    ///     apostrophe-like character from `' ’ ` ´ ʼ`, then a vowel from `aáeéěiíoóuúůyýAÁEÉĚIÍOÓUÚŮYÝ`.
    ///  3. The three characters become one: d to ď, t to ť, l to ľ (D Ď, T Ť, L Ľ) and the
    ///     apostrophe is dropped; the vowel is kept.
    ///  4. (added 2026-11, iOS Vision) Foreign look-alikes of Czech carons are mapped in every line of
    ///     an evidence batch, because Czech has no such letters: Ñ to Ň, ñ to ň, Ş to Š, ş to š,
    ///     Ț to Ť, ț to ť, İ to Í. (Nothing else: ü, ö, ł, a dropped caron etc. are ambiguous.)
    /// English contractions never match: "don't", "that'll", "it'll", "I'd", "let's" have the
    /// apostrophe after n/I/s or before a consonant; only "d'a" style forms such as "d'Artagnan"
    /// would be altered, and only on a page that also contains Czech letters.
    static func normalizeCzech(_ lines: [String]) -> [String] {
        let evidence = Set("ěščřžůťďňĚŠČŘŽŮŤĎŇ")
        guard lines.contains(where: { $0.contains(where: { evidence.contains($0) }) }) else { return lines }
        let map: [Character: Character] = ["d": "ď", "t": "ť", "l": "ľ", "D": "Ď", "T": "Ť", "L": "Ľ"]
        let apos: Set<Character> = ["'", "\u{2019}", "`", "\u{00B4}", "\u{02BC}"]
        let vowels = Set("aáeéěiíoóuúůyýAÁEÉĚIÍOÓUÚŮYÝ")
        let lookalike: [Character: Character] = ["Ñ": "Ň", "ñ": "ň", "Ş": "Š", "ş": "š", "Ț": "Ť", "ț": "ť", "İ": "Í"]
        return lines.map { raw in
            let line = String(raw.map { lookalike[$0] ?? $0 })
            let c = Array(line)
            guard c.count >= 3 else { return line }
            var out: [Character] = []
            var i = 0
            while i < c.count {
                if i + 2 < c.count, let m = map[c[i]], apos.contains(c[i + 1]), vowels.contains(c[i + 2]) {
                    out.append(m); i += 2
                } else { out.append(c[i]); i += 1 }
            }
            return String(out)
        }
    }

    /// Vision's automatic language mode sometimes emits fullwidth forms for plain Latin lines
    /// (fullwidth parentheses in a formula). A line with no CJK/Hangul character at all is mapped
    /// back to ASCII (U+FF01...FF5E to U+0021...007E, U+3000 to a space); lines with CJK are left alone.
    static func foldFullwidthInLatinLine(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { (0xFF01...0xFF5E).contains($0.value) || $0.value == 0x3000 }) else { return s }
        let cjk = s.unicodeScalars.contains { u in
            let g = ScriptGroup.of(u)
            return g == .cjk || g == .hangul || (0x3001...0x303F).contains(u.value)
        }
        if cjk { return s }
        return String(String.UnicodeScalarView(s.unicodeScalars.map { u in
            if (0xFF01...0xFF5E).contains(u.value) { return Unicode.Scalar(u.value - 0xFEE0)! }
            return u.value == 0x3000 ? " " : u
        }))
    }

    /// Removes garbage Vision can emit on noisy scans: Unicode noncharacters (U+FFFE/FFFF in
    /// any plane, U+FDD0-FDEF), controls, U+FFFD, soft hyphens and zero-width/bidi marks.
    /// Resulting runs of spaces are collapsed and the text trimmed.
    static func sanitize(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            let v = u.value
            if (v & 0xFFFE) == 0xFFFE { continue }                 // xFFFE / xFFFF, every plane
            if v >= 0xFDD0 && v <= 0xFDEF { continue }
            if v == 0xFFFD || v == 0xFEFF || v == 0x00AD || v == 0x2060 || v == 0x180E { continue }
            if v >= 0x200B && v <= 0x200F { continue }              // zero-width + LRM/RLM
            if v >= 0x202A && v <= 0x202E { continue }              // bidi embeddings
            if v >= 0x2066 && v <= 0x2069 { continue }              // bidi isolates
            if u.properties.generalCategory == .control {           // C0, DEL, C1
                if v == 0x09 || v == 0x0A || v == 0x0D { out.append(" ") }
                continue
            }
            out.append(u)
        }
        return String(out)
            .replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Recognizes one image and returns sanitized lines. No language-specific repair is applied
    /// here: the Czech normalizer runs in the pipeline, only when Czech was detected.
    func recognizeLines(_ image: PixelImage, quality: OcrQuality, mode: OCRLanguageMode = .auto) throws -> [OCRLine] {
        try Task.checkCancellation()
        guard let cg = image.makeCGImage() else { throw OCRError.badImage }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.revision = VNRecognizeTextRequestRevision3
        switch mode {
        case .auto:
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = OCRLanguages.supportedVision
        case .hints(let langs):
            request.automaticallyDetectsLanguage = false
            let supported = Set(OCRLanguages.supportedVision)
            let use = langs.filter { supported.contains($0) }
            request.recognitionLanguages = use.isEmpty ? ["en-US"] : use
        }
        request.usesLanguageCorrection = quality == .best
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        try handler.perform([request])
        try Task.checkCancellation()

        let w = Double(image.width), h = Double(image.height)
        var lines: [OCRLine] = []
        var cleaned: [(VNRecognizedTextObservation, String, Float)] = []
        for obs in request.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            let t = OCREngine.foldFullwidthInLatinLine(OCREngine.sanitize(cand.string))
            if !t.isEmpty { cleaned.append((obs, t, cand.confidence)) }
        }
        for (obs, text, conf) in cleaned {
            let bb = obs.boundingBox   // normalized, origin bottom-left
            let box = PxRect(
                left: max(Int((bb.minX * w).rounded(.down)), 0),
                top: max(Int(((1 - bb.maxY) * h).rounded(.down)), 0),
                right: min(Int((bb.maxX * w).rounded(.up)), image.width),
                bottom: min(Int(((1 - bb.minY) * h).rounded(.up)), image.height))
            if box.width > 0 && box.height > 0 { lines.append(OCRLine(box: box, text: text, confidence: conf)) }
        }
        return lines
    }

    /// Recognize and group into paragraphs in reading order for one image (band).
    func recognizeParas(_ image: PixelImage, quality: OcrQuality, mode: OCRLanguageMode = .auto) throws -> [TextPara] {
        ParagraphBuilder.group(try recognizeLines(image, quality: quality, mode: mode))
    }
}

/// Groups OCR lines into paragraphs using vertical gaps, indentation, and glyph-size changes.
enum ParagraphBuilder {
    static func median(_ v: [Int]) -> Int {
        if v.isEmpty { return 0 }
        return v.sorted()[v.count / 2]
    }

    static func group(_ input: [OCRLine], rtl: Bool = false) -> [TextPara] {
        let lines = input.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if lines.isEmpty { return [] }

        // 1. Merge fragments that sit on the same visual row (side-by-side boxes).
        let sorted = lines.sorted { $0.box.centerY < $1.box.centerY }
        var rows: [[OCRLine]] = []
        for l in sorted {
            if var last = rows.last, let ref = last.first {
                let tol = Double(min(ref.box.height, l.box.height)) * 0.5
                if Double(abs(ref.box.centerY - l.box.centerY)) < tol {
                    last.append(l); rows[rows.count - 1] = last
                    continue
                }
            }
            rows.append([l])
        }
        let merged: [OCRLine] = rows.map { r in
            let parts = r.sorted { rtl ? $0.box.right > $1.box.right : $0.box.left < $1.box.left }
            return OCRLine(box: parts.dropFirst().reduce(parts[0].box) { $0.union($1.box) },
                           text: parts.map { $0.text }.joined(separator: " "),
                           confidence: parts.map { $0.confidence }.reduce(0, +) / Float(parts.count))
        }

        // 2. Split rows into paragraphs.
        let medH = max(median(merged.map { $0.box.height }), 1)
        var paras: [[OCRLine]] = []
        for row in merged {
            guard let prev = paras.last?.last else { paras.append([row]); continue }
            let gap = row.box.top - prev.box.bottom
            // RTL text is flush right: an indent is measured from the right edge (a short last line
            // of a right-aligned paragraph has a far-right left edge but no indent).
            let indent = rtl ? prev.box.right - row.box.right : row.box.left - prev.box.left
            let ratio = Double(row.box.height) / Double(max(prev.box.height, 1))
            let newPara = Double(gap) > Double(medH) * 0.75
                || Double(indent) > Double(medH) * 1.2
                || ratio > 1.3 || ratio < 0.75
            if newPara { paras.append([row]) } else { paras[paras.count - 1].append(row) }
        }

        return paras.map { p in
            let box = p.dropFirst().reduce(p[0].box) { $0.union($1.box) }
            return TextPara(box: box,
                            text: p.map { $0.text }.joined(separator: "\n"),
                            lineHeightPx: median(p.map { $0.box.height }),
                            confidence: p.map { $0.confidence }.reduce(0, +) / Float(p.count))
        }
    }
}
