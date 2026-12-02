import Foundation

/// Decides whether a formula element is "complex" and must be shown as an image crop of the page
/// instead of recognized text. SHARED SPEC (Android must match): complex = ANY of
///  1. mean OCR confidence of the formula's lines < 0.80;
///  2. the source region (union box) is taller than 1.6x the body line height (the same body
///     median the heading rule uses): stacked fractions, big operators, multi-level scripts;
///  3. the text contains one of `√ ∫ ∑ ∏ ∂ ∞ ≤ ≥ ≠ ≈ ± →`, a Greek letter (U+0370-03FF, U+1F00-1FFF),
///     U+FFFD, or at least one "?";
///  4. the region has a horizontal fraction bar: a dark horizontal run >= 40% of the box width,
///     thin (<= 25% of the box height + 2 px), with dark ink both above and below it inside the box.
struct FormulaComplexity: OptionSet, Equatable {
    let rawValue: Int
    static let lowConfidence = FormulaComplexity(rawValue: 1)
    static let tall = FormulaComplexity(rawValue: 2)
    static let symbols = FormulaComplexity(rawValue: 4)
    static let fractionBar = FormulaComplexity(rawValue: 8)

    static let minConfidence: Float = 0.80
    static let tallFactor = 1.6
    static let barMinWidthFraction = 0.40
    /// Padding of the crop, in body line heights.
    static let cropPadding = 0.25

    /// Vision may return the numerator and denominator as two independent text blocks.
    /// Require a continuous ink bar between overlapping blocks before joining them.
    static func mergeFractions(_ paragraphs: [ResolvedPara], in image: PixelImage) -> [ResolvedPara] {
        var result = [ResolvedPara]()
        for row in paragraphs {
            if var upper = result.last {
                let a = upper.box, b = row.box
                let line = max(1, upper.bodyLinePx)
                let left = min(a.left, b.left), right = max(a.right, b.right)
                let gap = b.top - a.bottom
                if gap >= 1, gap <= 2 * line, min(a.right, b.right) > max(a.left, b.left),
                   right - left <= line * 12, upper.text.count < 48, row.text.count < 48 {
                    for y in max(0, a.bottom)..<min(image.height, b.top) {
                        let center = (max(a.left, b.left) + min(a.right, b.right)) / 2
                        func ink(_ x: Int) -> Bool { pxLuma(image.pixels[y * image.width + x]) < 128 }
                        guard center >= 0, center < image.width, ink(center) else { continue }
                        var l = center, r = center
                        while l > 0 && ink(l - 1) { l -= 1 }
                        while r + 1 < image.width && ink(r + 1) { r += 1 }
                        guard r - l >= max(line, (right - left) * 2 / 3), r - l <= max(right - left, line) * 4 else { continue }
                        upper.box = PxRect(left: min(left, l), top: a.top, right: max(right, r + 1), bottom: b.bottom)
                        upper.formula = true
                        upper.heading = false
                        upper.text += " / " + row.text
                        result.removeLast()
                        break
                    }
                    if upper.box.bottom == b.bottom {
                        result.append(upper)
                        continue
                    }
                }
            }
            result.append(row)
        }
        return result
    }

    private static let symbolChars = Set("√∫∑∏∂∞≤≥≠≈±→\u{FFFD}?")

    static func hasComplexSymbol(_ text: String) -> Bool {
        for u in text.unicodeScalars {
            let v = u.value
            if (0x370...0x3FF).contains(v) || (0x1F00...0x1FFF).contains(v) { return true }
            if symbolChars.contains(Character(u)) { return true }
        }
        return false
    }

    /// `bar` is evaluated lazily (it scans pixels) and only when the cheap triggers did not fire.
    static func evaluate(text: String, confidence: Float, regionHeightPx: Int, bodyLinePx: Int,
                         bar: () -> Bool) -> FormulaComplexity {
        var r: FormulaComplexity = []
        if confidence < minConfidence { r.insert(.lowConfidence) }
        if bodyLinePx > 0, Double(regionHeightPx) > Double(bodyLinePx) * tallFactor { r.insert(.tall) }
        if hasComplexSymbol(text) { r.insert(.symbols) }
        if r.isEmpty, bar() { r.insert(.fractionBar) }
        return r
    }

    /// Fraction-bar detection on a binarized (or gray) page. See the type doc, trigger 4.
    static func hasFractionBar(in img: PixelImage, box: PxRect, darkBelow: Int = 128) -> Bool {
        let l = max(box.left, 0), t = max(box.top, 0)
        let r = min(box.right, img.width), b = min(box.bottom, img.height)
        let w = r - l, h = b - t
        guard w >= 12, h >= 6 else { return false }
        let minRun = Int(Double(w) * barMinWidthFraction)
        let maxThick = Int(Double(h) * 0.25) + 2

        @inline(__always) func dark(_ x: Int, _ y: Int) -> Bool { pxLuma(img.pixels[y * img.width + x]) < darkBelow }

        // Longest dark run of a row (gaps of up to 2 px bridged); returns its x-range if long enough.
        func longestRun(_ y: Int) -> (Int, Int)? {
            var best: (Int, Int)? = nil
            var start = -1, last = -1
            for x in l..<r {
                if dark(x, y) {
                    if start < 0 { start = x }
                    last = x
                } else if start >= 0, x - last > 2 {
                    if best == nil || last - start > best!.1 - best!.0 { best = (start, last) }
                    start = -1
                }
            }
            if start >= 0, best == nil || last - start > best!.1 - best!.0 { best = (start, last) }
            if let bst = best, bst.1 - bst.0 + 1 >= minRun { return bst }
            return nil
        }

        func inkExists(rows: Range<Int>, xs: (Int, Int)) -> Bool {
            if rows.isEmpty { return false }
            for y in rows { for x in xs.0...xs.1 where dark(x, y) { return true } }
            return false
        }

        var y = t
        while y < b {
            guard let run = longestRun(y) else { y += 1; continue }
            // Band of consecutive qualifying rows.
            var end = y + 1
            var xs = run
            while end < b, let nr = longestRun(end) { xs = (min(xs.0, nr.0), max(xs.1, nr.1)); end += 1 }
            if end - y <= maxThick,
               inkExists(rows: t..<max(y - 1, t), xs: xs),
               inkExists(rows: min(end + 1, b)..<b, xs: xs) { return true }
            y = end
        }
        return false
    }

    /// Crop rectangle: the formula box padded by 0.25 x the line height, clamped to the page.
    static func cropRect(box: PxRect, linePx: Int, pageWidth: Int, pageHeight: Int) -> PxRect {
        let pad = Int((Double(linePx) * cropPadding).rounded())
        return PxRect(left: max(box.left - pad, 0), top: max(box.top - pad, 0),
                      right: min(box.right + pad, pageWidth), bottom: min(box.bottom + pad, pageHeight))
    }

    /// Recover nearby marks Vision omitted, such as an integral sign and its limits.
    /// Recognized neighbours bound the search so a crop cannot absorb the adjacent line.
    static func includingNearbyInk(_ box: PxRect, line: Int, image: PixelImage, neighbours: [PxRect]) -> PxRect {
        var x0 = max(0, box.left - 3 * line), x1 = min(image.width, box.right + line)
        var y0 = max(0, box.top - line), y1 = min(image.height, box.bottom + line)
        for n in neighbours {
            if n.right > x0 && n.left < x1 {
                if n.bottom <= box.top { y0 = max(y0, n.bottom) }
                if n.top >= box.bottom { y1 = min(y1, n.top) }
            }
            if n.bottom > y0 && n.top < y1 {
                if n.right <= box.left { x0 = max(x0, n.right) }
                if n.left >= box.right { x1 = min(x1, n.left) }
            }
        }
        var ink = box
        for y in y0..<y1 {
            var run = 0
            for x in x0..<x1 {
                run = pxLuma(image.pixels[y * image.width + x]) < 128 ? run + 1 : 0
                if run >= 3 {
                    ink.left = min(ink.left, x + 1 - run); ink.right = max(ink.right, x + 1)
                    ink.top = min(ink.top, y); ink.bottom = max(ink.bottom, y + 1)
                }
            }
        }
        return ink
    }
}
