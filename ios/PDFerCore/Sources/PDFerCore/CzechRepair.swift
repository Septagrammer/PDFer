import Foundation
import UIKit

// MARK: - Options (test hooks; production defaults are the adopted variants)

/// Czech-only recognition aids. Production uses the defaults; the benchmark flips them to compare.
enum CzechOptions {
    /// Re-read of Czech pages from an upscaled image (see `CzechReread`).
    nonisolated(unsafe) static var upscale: CzechUpscale = .off
    /// Dictionary repair of dropped carons/acutes (see `CzechRepair`).
    nonisolated(unsafe) static var dictionary = true
}

/// Resampling variants tried for the Czech re-read.
enum CzechUpscale: String, CaseIterable {
    case off, x15, x2, x15sharp, x2sharp
    var factor: Double {
        switch self { case .off: return 1; case .x15, .x15sharp: return 1.5; case .x2, .x2sharp: return 2 }
    }
    var sharpen: Bool { self == .x15sharp || self == .x2sharp }
}

// MARK: - A1: upscaled re-read

/// Czech carons (especially on ť ď ň) are only a few pixels wide on a normal-resolution page; Vision
/// often drops them. For Czech documents each band can be recognized a second time from an upscaled
/// copy and the two reads merged line by line.
///
/// MEASURED (iOS 27 simulator, 12-page Czech benchmark, total diacritic recall): off 0.814,
/// 1.5x 0.814, 2x 0.814, 1.5x+unsharp 0.817, 2x+unsharp 0.816, at +0.5 s/page (plain) to
/// +5..8 s/page (unsharp). Vision already resamples internally, so this gives no real gain and
/// is NOT adopted: `CzechOptions.upscale` defaults to `.off`. The code stays as a tested option.
///
/// EXACT merge rule (`merge`), per base line:
///  1. Pair it with the upscaled line (boxes mapped back to page pixels) whose box overlaps it most,
///     requiring vertical overlap >= 50% of the shorter height and horizontal overlap >= 50% of the
///     narrower width. Unpaired base lines are kept; unpaired upscaled lines are dropped.
///  2. Fold both texts (lowercase, diacritics removed, whitespace removed). If the folded texts are
///     EQUAL, the line with more Czech diacritic letters (`ěščřžůťďňáéíóúý`, either case) wins;
///     on a tie the higher confidence wins; on a tie the base read wins.
///  3. If the folded texts differ, the upscaled read wins only if its confidence is higher than the
///     base confidence by at least `confidenceMargin`.
enum CzechReread {
    static let confidenceMargin: Float = 0.10
    /// Upscaled side is capped so a 3000 px page does not turn into a 6000+ px bitmap per band.
    static let maxSide = 6000

    static let czechLetters = Set("ěščřžůťďňáéíóúýĚŠČŘŽŮŤĎŇÁÉÍÓÚÝ")

    static func diacriticCount(_ s: String) -> Int { s.reduce(0) { $0 + (czechLetters.contains($1) ? 1 : 0) } }

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "cs"))
            .filter { !$0.isWhitespace }
    }

    static func merge(base: [OCRLine], upscaled: [OCRLine]) -> [OCRLine] {
        var used = Set<Int>()
        return base.map { b in
            var bestIdx = -1, bestScore = 0.0
            for (i, u) in upscaled.enumerated() where !used.contains(i) {
                let s = overlapScore(b.box, u.box)
                if s > bestScore { bestScore = s; bestIdx = i }
            }
            guard bestIdx >= 0 else { return b }
            used.insert(bestIdx)
            let u = upscaled[bestIdx]
            if fold(b.text) == fold(u.text) {
                let cb = diacriticCount(b.text), cu = diacriticCount(u.text)
                if cu > cb { return replaced(b, with: u) }
                if cu == cb, u.confidence > b.confidence { return replaced(b, with: u) }
                return b
            }
            return u.confidence >= b.confidence + confidenceMargin ? replaced(b, with: u) : b
        }
    }

    /// Keeps the base box (stable geometry for paragraph grouping); takes the upscaled text + confidence.
    private static func replaced(_ b: OCRLine, with u: OCRLine) -> OCRLine {
        var o = b; o.text = u.text; o.confidence = u.confidence; return o
    }

    /// Overlap quality in 0...1 (0 = not a match): geometric mean of the two overlap ratios.
    static func overlapScore(_ a: PxRect, _ b: PxRect) -> Double {
        let vo = min(a.bottom, b.bottom) - max(a.top, b.top)
        let ho = min(a.right, b.right) - max(a.left, b.left)
        guard vo > 0, ho > 0 else { return 0 }
        let v = Double(vo) / Double(max(min(a.height, b.height), 1))
        let h = Double(ho) / Double(max(min(a.width, b.width), 1))
        return v >= 0.5 && h >= 0.5 ? (v * h).squareRoot() : 0
    }

    /// Upscaled copy of `img` for recognition (CoreGraphics high-quality resample, optional unsharp mask).
    static func prepare(_ img: PixelImage, _ mode: CzechUpscale) -> (PixelImage, Double) {
        var f = mode.factor
        let longest = Double(max(img.width, img.height))
        if longest * f > Double(maxSide) { f = max(Double(maxSide) / longest, 1) }
        guard f > 1.001 else { return (img, 1) }
        var up = img.scaled(width: Int((Double(img.width) * f).rounded()), height: Int((Double(img.height) * f).rounded()))
        if mode.sharpen { up = unsharp(up, radius: 2, amount: 0.8) }
        return (up, f)
    }

    /// Unsharp mask on gray: out = src + amount * (src - boxBlur(src)), separable box blur.
    static func unsharp(_ img: PixelImage, radius r: Int, amount: Double) -> PixelImage {
        let w = img.width, h = img.height
        guard w > 2 * r, h > 2 * r else { return img }
        let n = 2 * r + 1
        var gray = [Int](repeating: 0, count: w * h)
        for i in 0..<(w * h) { gray[i] = pxLuma(img.pixels[i]) }
        var tmp = [Int](repeating: 0, count: w * h)
        for y in 0..<h {
            var sum = 0
            for k in -r...r { sum += gray[y * w + min(max(k, 0), w - 1)] }
            for x in 0..<w {
                tmp[y * w + x] = sum / n
                sum += gray[y * w + min(x + r + 1, w - 1)] - gray[y * w + max(x - r, 0)]
            }
        }
        var blur = [Int](repeating: 0, count: w * h)
        for x in 0..<w {
            var sum = 0
            for k in -r...r { sum += tmp[min(max(k, 0), h - 1) * w + x] }
            for y in 0..<h {
                blur[y * w + x] = sum / n
                sum += tmp[min(y + r + 1, h - 1) * w + x] - tmp[max(y - r, 0) * w + x]
            }
        }
        var out = img
        for i in 0..<(w * h) {
            let v = Double(gray[i]) + amount * Double(gray[i] - blur[i])
            out.pixels[i] = pxGray(min(255, max(0, Int(v.rounded()))))
        }
        return out
    }
}

// MARK: - A2: dictionary repair

/// Spell-check boundary, injected so the repair rules are testable without UITextChecker.
protocol WordChecker: AnyObject {
    /// True when the checker flags `word` as misspelled.
    func isMisspelled(_ word: String) -> Bool
}

/// `UITextChecker` for Czech. `make()` returns nil when the OS has no Czech dictionary.
final class SystemWordChecker: WordChecker {
    private let checker = UITextChecker()
    private let language: String

    private init(language: String) { self.language = language }

    /// The identifier of the Czech dictionary in `UITextChecker.availableLanguages`
    /// ("cs", "cs_CZ" or "cs-CZ"), or nil if there is none.
    static func czechLanguage(in available: [String] = UITextChecker.availableLanguages) -> String? {
        available.first { $0 == "cs" } ?? available.first { $0.lowercased().hasPrefix("cs_") || $0.lowercased().hasPrefix("cs-") }
    }

    static func make() -> SystemWordChecker? { czechLanguage().map { SystemWordChecker(language: $0) } }

    func isMisspelled(_ word: String) -> Bool {
        let ns = word as NSString
        let r = checker.rangeOfMisspelledWord(in: word, range: NSRange(location: 0, length: ns.length),
                                              startingAt: 0, wrap: false, language: language)
        return r.location != NSNotFound
    }
}

/// Candidates that differ from a word only by carons/acutes added to existing letters.
enum CzechCandidates {
    /// Base letter -> accented replacements (caron or acute); same for uppercase.
    static let marks: [Character: [Character]] = {
        let lower: [Character: [Character]] = [
            "a": ["á"], "c": ["č"], "d": ["ď"], "e": ["ě", "é"], "i": ["í"], "n": ["ň"], "o": ["ó"],
            "r": ["ř"], "s": ["š"], "t": ["ť"], "u": ["ů", "ú"], "y": ["ý"], "z": ["ž"],
        ]
        var all = lower
        for (k, v) in lower {
            all[Character(String(k).uppercased())] = v.map { Character(String($0).uppercased()) }
        }
        return all
    }()

    /// All words with 1...`maxChanges` letters replaced by an accented variant, in deterministic order.
    /// The word itself is not included. Letters that already carry a mark are never changed.
    static func generate(_ word: String, maxChanges: Int = 2) -> [String] {
        let chars = Array(word)
        let positions = chars.indices.filter { marks[chars[$0]] != nil }
        var out: [String] = []
        func rec(_ start: Int, _ left: Int, _ cur: [Character]) {
            for pi in start..<positions.count {
                let i = positions[pi]
                for m in marks[chars[i]]! {
                    var next = cur; next[i] = m
                    out.append(String(next))
                    if left > 1 { rec(pi + 1, left - 1, next) }
                }
            }
        }
        if maxChanges > 0 { rec(0, maxChanges, chars) }
        return out
    }
}

/// Repairs words whose carons/acutes were dropped, using a spell checker.
///
/// EXACT rule (`decide`): only for a word of >= 3 letters (>= 4 if ALL CAPS, which is checked in
/// lowercase because UITextChecker ignores all-caps words), all letters, no digits; the checker must flag
/// it as misspelled; candidates (`CzechCandidates`, <= 2 changed letters) are filtered to those the
/// checker accepts; the word is replaced only if EXACTLY ONE candidate is valid. A correctly spelled
/// word is never touched. Decisions are cached per word. Paragraphs that are not Czech are skipped.
final class CzechRepair: @unchecked Sendable {
    private let checker: WordChecker
    private let lock = NSLock()
    private var cache: [String: String?] = [:]

    init(checker: WordChecker) { self.checker = checker }

    /// The shared system-backed instance, or nil (silently) when no Czech dictionary exists.
    static let system: CzechRepair? = SystemWordChecker.make().map { CzechRepair(checker: $0) }

    var cachedDecisions: Int { lock.lock(); defer { lock.unlock() }; return cache.count }

    /// The replacement for `word`, or nil to leave it.
    func decide(_ word: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[word] { return hit }
        let result = compute(word)
        cache[word] = .some(result)
        return result
    }

    private func compute(_ word: String) -> String? {
        let chars = Array(word)
        guard chars.count >= 3, chars.count <= 24, chars.allSatisfy({ $0.isLetter }) else { return nil }
        // UITextChecker accepts ALL-CAPS words as acronyms, so an all-caps word (4+ letters) is
        // decided on its lowercase form and the answer is upper-cased again.
        if word == word.uppercased(), word != word.lowercased() {
            guard chars.count >= 4 else { return nil }
            return decideLowercased(word)
        }
        return resolve(word)
    }

    private func decideLowercased(_ word: String) -> String? {
        resolve(word.lowercased(with: Locale(identifier: "cs"))).map { $0.uppercased(with: Locale(identifier: "cs")) }
    }

    private func resolve(_ word: String) -> String? {
        guard checker.isMisspelled(word) else { return nil }
        let valid = CzechCandidates.generate(word).filter { !checker.isMisspelled($0) }
        return valid.count == 1 ? valid[0] : nil
    }

    /// Repairs every word of `text` (letters runs; a run touching a digit or apostrophe is left alone).
    func repair(_ text: String) -> String {
        var out = ""
        var run = ""
        var runTouched = false      // run is attached to a digit / apostrophe / underscore
        func flush() {
            if run.isEmpty { return }
            out += runTouched ? run : (decide(run) ?? run)
            run = ""; runTouched = false
        }
        for ch in text {
            if ch.isLetter { run.append(ch) }
            else if ch.isNumber || ch == "'" || ch == "’" || ch == "_" {
                run.append(ch); runTouched = true      // glue to the token so it is skipped whole
            } else { flush(); out.append(ch) }
        }
        flush()
        return out
    }

    /// True when a paragraph should be repaired as Czech: the language recognizer says Czech, or the
    /// paragraph is too short for a guess but contains a Czech-specific letter.
    static func isCzechParagraph(_ text: String) -> Bool {
        // Names and numbers in a table row do not provide evidence of Czech spelling.
        let words = text.split(whereSeparator: { !$0.isLetter })
        if text.contains(where: { $0.isNumber }), !words.isEmpty,
           words.allSatisfy({ $0.first?.isUppercase == true }) { return false }
        let g = LanguageDetector.guesses(text)
        if let top = g.first { return top.code == "cs" && top.prob >= 0.5 }
        return text.contains { "ěščřžůťďňĚŠČŘŽŮŤĎŇ".contains($0) }
    }

    func repair(_ paras: [TextPara]) -> [TextPara] {
        paras.map { p in
            guard Self.isCzechParagraph(p.text) else { return p }
            var q = p; q.text = repair(p.text); return q
        }
    }
}
