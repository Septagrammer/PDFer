import Foundation

/// A paragraph after collapsing line wraps, flagged as formula and/or heading.
struct ResolvedPara: Equatable {
    var box: PxRect
    var text: String
    var formula: Bool
    var heading: Bool
    /// Median line height of the paragraph's own lines (px).
    var lineHeightPx: Int = 0
    /// Mean OCR confidence of the paragraph's lines.
    var confidence: Float = 1
    /// Page body line height used by the heading rule (px; 0 = unknown).
    var bodyLinePx: Int = 0
    var confirmedInline = false
}

/// Heading detection against page-wide medians (consistent across columns). A heading is
/// clearly taller than body text, or a short standalone line that is slightly taller.
/// Body = multi-line paragraphs (about 2+ lines), so single-line titles don't skew "normal".
enum HeadingDetector {
    static func resolve(_ paras: [TextPara]) -> [ResolvedPara] {
        let body = paras.filter { $0.lineHeightPx > 0 && Double($0.box.height) >= Double($0.lineHeightPx) * 1.8 }
        let pool = body.isEmpty ? paras.filter { $0.lineHeightPx > 0 } : body
        let median = ParagraphBuilder.median(pool.map { $0.lineHeightPx })
        let medianW = ParagraphBuilder.median(pool.map { $0.box.width })

        // Only the strong signal (clearly taller, 1.3x) may promote a formula-like line or a
        // line that ends a sentence; the weak short-line signal (1.05x) may not.
        func isHeading(_ p: TextPara, _ text: String) -> Bool {
            if median <= 0 || p.lineHeightPx <= 0 { return false }
            // A formula-like line needs a clearly larger size (1.6x): subscripts, parentheses and
            // integral signs inflate OCR line boxes, so 1.3x alone turned "x_1 + x_2" into a heading.
            let tallFactor = MathText.isFormulaLike(text) ? 1.6 : 1.3
            let tall = Double(p.lineHeightPx) >= Double(median) * tallFactor
            if tall { return true }
            let shortLine = medianW > 0 && Double(p.box.width) < Double(medianW) * 0.6
            let singleLine = Double(p.box.height) < Double(median) * 2
            let weak = shortLine && singleLine && Double(p.lineHeightPx) >= Double(median) * 1.05
            return weak && !MathText.isFormulaLike(text) && !endsSentence(text)
        }

        func endsSentence(_ t: String) -> Bool {
            guard let last = t.trimmingCharacters(in: .whitespaces).last else { return false }
            return ".!?…;,。！？、．।॥؟۔؛،".contains(last)
        }

        return paras.compactMap { p in
            let collapsed = Reflow.collapse(p.text)
            if collapsed.isEmpty { return nil }
            let equation = collapsed.count <= 36 && collapsed.contains("=")
                && collapsed.split(whereSeparator: { $0.isWhitespace }).allSatisfy { $0.count <= 5 }
                && !collapsed.contains { [.cjk, .hangul, .arabic, .devanagari].contains(ScriptGroup.ofChar($0)) }
            let heading = isHeading(p, collapsed) && !(equation && !MathText.isFormulaLike(collapsed))
            // Headings stay headings; only non-heading lines are tested for formula-ness.
            return ResolvedPara(box: p.box, text: collapsed,
                                formula: !heading && (equation || MathText.isFormulaLike(collapsed)), heading: heading,
                                lineHeightPx: p.lineHeightPx, confidence: p.confidence, bodyLinePx: median)
        }
    }
}

/// Builds the reflowed page (cache-first): paragraphs interleaved with figures.
/// The page is deskewed in COLOR so figure crops keep original colors but are aligned;
/// a binarized copy is used only for OCR.
struct PagePipeline {
    let docId: String
    let repo: LibraryRepository
    let source: PdfPageSource
    let ocr: OCREngine

    func layout(index: Int, settings s: ReaderSettings) async throws -> [PageElement] {
        let v = s.ocrVariant
        if let cached = repo.cachedLayout(docId, index, v) {
            return cached.toElements(dir: repo.layoutDir(docId))
        }
        try Task.checkCancellation()

        let rendered = try await source.render(index)
        try Task.checkCancellation()
        var aligned = rendered
        var deskewed = false
        if s.enhance {
            let angle = ImagePrep.estimateSkewDegrees(rendered)
            if abs(angle) >= ImagePrep.minSkew {
                aligned = ImagePrep.rotate(rendered, angle)
                deskewed = true
            }
        }
        // Vision gets the deskewed, lighting-flattened grayscale page: binarizing before Vision measurably lowered
        // accuracy on small diacritics (Czech caron letters). The binarized copy is only used
        // to find columns.
        let ocrImg = s.enhance ? ImagePrep.flatten(aligned) : aligned
        let analysisImg = ImagePrep.binarize(aligned)
        try Task.checkCancellation()

        // Split into columns ourselves and OCR each band so reading order is guaranteed; a
        // full-width header (spanning title) is OCR'd whole above them.
        let cols = ColumnSplitter.analyze(analysisImg)
        let layoutBands = bandRects(ocrImg, cols)

        // Language: the first page of a document is recognized with Vision's automatic language
        // detection; the detected languages are stored on the document and later pages use them
        // as recognition hints (English kept as a secondary language). A page whose text strongly
        // disagrees with the document languages is re-run with auto-detect and the better result wins.
        let docLangs = await repo.byId(docId)?.languages ?? []
        var bands = try await recognize(ocrImg, layoutBands, s.quality,
                                        docLangs.isEmpty ? .auto : .hints(OCRLanguages.hints(for: docLangs)))
        var guesses = LanguageDetector.guesses(chunks: Self.chunks(of: bands))
        if !docLangs.isEmpty {
            let t = Self.text(of: bands)
            // Disagreement: text in another script/language, or hints that read nothing or
            // only low-confidence text (foreign text read with the wrong language).
            let hasText = !bands.allSatisfy { $0.lines.isEmpty }
            let poor = !hasText || Self.score(bands) < 0.5
            if poor || LanguageDetector.disagrees(text: t, guesses: guesses, docLanguages: docLangs) {
                let auto = try await recognize(ocrImg, layoutBands, s.quality, .auto)
                if Self.better(auto, than: bands) {
                    bands = auto
                    guesses = LanguageDetector.guesses(chunks: Self.chunks(of: bands))
                }
            }
        }
        let pageLangs = LanguageDetector.select(guesses)
        if docLangs.isEmpty, !pageLangs.isEmpty {
            try? await repo.setLanguages(docId, pageLangs, onlyIfEmpty: true)
        }
        let known = Set(docLangs + pageLangs)
        let rtl = OCRLanguages.isRTL(pageLangs.isEmpty ? docLangs : pageLangs)
        try Task.checkCancellation()

        // Czech only: normalize carons, then re-read each band from an upscaled copy and merge per line.
        let isCzech = known.contains("cs")
        bands = bands.map { Band(lines: Self.czechRepair($0.lines, languages: known), isHeader: $0.isHeader) }
        if isCzech, CzechOptions.upscale != .off {
            let ordered = (docLangs + pageLangs).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            let mode: OCRLanguageMode = .hints(OCRLanguages.hints(for: ordered.isEmpty ? ["cs"] : ordered))
            let up = try await recognize(ocrImg, layoutBands, s.quality, mode, upscale: CzechOptions.upscale)
            bands = zip(bands, up).map { b, u in
                Band(lines: CzechReread.merge(base: b.lines, upscaled: Self.czechRepair(u.lines, languages: known)),
                     isHeader: b.isHeader)
            }
        }
        try Task.checkCancellation()
        if rtl {
            bands = bands.filter { $0.isHeader } + bands.filter { !$0.isHeader }.reversed()
        }
        var paras = bands.flatMap { ParagraphBuilder.group($0.lines, rtl: rtl) }
        if isCzech, CzechOptions.dictionary, let fixer = CzechRepair.system {
            paras = fixer.repair(paras)        // word decisions are cached; cheap after the first pages
        }
        try Task.checkCancellation()

        var resolved = FormulaComplexity.mergeFractions(HeadingDetector.resolve(paras), in: analysisImg)
        for i in resolved.indices {
            let p = resolved[i]
            guard p.formula, p.confidence < FormulaComplexity.minConfidence,
                  p.box.height <= Int(1.6 * Double(p.bodyLinePx)) else { continue }
            let box = FormulaComplexity.cropRect(box: p.box, linePx: p.bodyLinePx * 3,
                                                  pageWidth: aligned.width, pageHeight: aligned.height)
            let extent = FormulaComplexity.includingNearbyInk(p.box, line: p.bodyLinePx, image: analysisImg,
                                                              neighbours: resolved.map { $0.box })
            guard p.box.left - extent.left < p.bodyLinePx else { continue }
            if !deskewed, let native = await source.embeddedLine(index, at: box, width: rendered.width, height: rendered.height),
               Self.isLinearExpression(native),
               native.filter({ !$0.isWhitespace }).lowercased() == p.text.precomposedStringWithCompatibilityMapping.filter({ !$0.isWhitespace }).lowercased() {
                resolved[i].text = native
                resolved[i].confirmedInline = true
                continue
            }
            guard Self.isLinearExpression(p.text) else { continue }
            let second = try await ocr.recognizeLines(ocrImg.cropped(box), quality: .fast, mode: .hints(["en-US"]))
            if second.count == 1 {
                resolved[i].confirmedInline = second[0].text.filter { !$0.isWhitespace } == p.text.filter { !$0.isWhitespace }
            }
        }
        let figures = FigureFinder.find(aligned, textBoxes: resolved.map { $0.box })
        let stored = buildStored(index: index, variant: v, paras: resolved, figures: figures, aligned: aligned,
                                 barImage: analysisImg)
        try Task.checkCancellation()
        repo.saveLayout(docId, index, v, stored)
        return stored.toElements(dir: repo.layoutDir(docId))
    }

    // MARK: language-aware recognition

    private static func isLinearExpression(_ text: String) -> Bool {
        guard text.contains(where: { "=+*/^_".contains($0) }) else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic ||
            CharacterSet.decimalDigits.contains($0) || " =+-*/^_().".unicodeScalars.contains($0)) }
    }

    /// Runs the Czech caron normalizer (`OCREngine.normalizeCzech`, unchanged rule) over one
    /// recognized band, but only when Czech is among the detected languages.
    static func czechRepair(_ lines: [OCRLine], languages: Set<String>) -> [OCRLine] {
        guard languages.contains("cs") else { return lines }
        let fixed = OCREngine.normalizeCzech(lines.map { $0.text })
        return zip(lines, fixed).map { var l = $0.0; l.text = $0.1; return l }
    }

    private struct Band {
        var lines: [OCRLine]      // page pixel coordinates
        var isHeader: Bool
    }

    /// Rectangles to recognize: the whole page, or the header band then columns left to right.
    private func bandRects(_ img: PixelImage, _ cols: PageColumns) -> [(PxRect, Bool)] {
        if cols.columns.count <= 1 { return [(PxRect(left: 0, top: 0, right: img.width, bottom: img.height), false)] }
        var out: [(PxRect, Bool)] = []
        let top = min(max(cols.headerBottomPx, 0), img.height - 1)
        if top > 8 { out.append((PxRect(left: 0, top: 0, right: img.width, bottom: top), true)) }
        for band in cols.columns {
            out.append((PxRect(left: band.lowerBound, top: top, right: band.upperBound + 1, bottom: img.height), false))
        }
        return out
    }

    private func recognize(_ img: PixelImage, _ rects: [(PxRect, Bool)], _ q: OcrQuality,
                           _ mode: OCRLanguageMode, upscale: CzechUpscale = .off) async throws -> [Band] {
        var out: [Band] = []
        for (rect, header) in rects {
            var sub = rects.count == 1 ? img : img.cropped(rect)
            var f = 1.0
            if upscale != .off { (sub, f) = CzechReread.prepare(sub, upscale) }
            let lines = try await ocr.recognizeLines(sub, quality: q, mode: mode).map { l -> OCRLine in
                var m = l
                if f != 1 {
                    // Back to page pixels (conservative rounding keeps the box around the glyphs).
                    m.box = PxRect(left: Int((Double(l.box.left) / f).rounded(.down)), top: Int((Double(l.box.top) / f).rounded(.down)),
                                   right: Int((Double(l.box.right) / f).rounded(.up)), bottom: Int((Double(l.box.bottom) / f).rounded(.up)))
                }
                m.box = m.box.offset(dx: rect.left, dy: rect.top); return m
            }
            out.append(Band(lines: lines, isHeader: header))
        }
        return out
    }

    /// Paragraph texts of the page: language is identified per paragraph so mixed pages keep both languages.
    private static func chunks(of bands: [Band]) -> [String] {
        bands.flatMap { ParagraphBuilder.group($0.lines).map { Reflow.collapse($0.text) } }
    }

    private static func text(of bands: [Band]) -> String {
        bands.flatMap { $0.lines.map { $0.text } }.joined(separator: "\n")
    }

    /// Mean line confidence weighted by length.
    private static func score(_ bands: [Band]) -> Double {
        var w = 0.0, sum = 0.0
        for l in bands.flatMap({ $0.lines }) { let n = Double(l.text.count); w += n; sum += n * Double(l.confidence) }
        return w > 0 ? sum / w : 0
    }

    /// The auto-detected result wins when it is more confident or recovered clearly more text.
    private static func better(_ auto: [Band], than hinted: [Band]) -> Bool {
        let a = LanguageDetector.letterCount(text(of: auto)), h = LanguageDetector.letterCount(text(of: hinted))
        if Double(a) >= Double(h) * 1.3 { return true }
        return score(auto) >= score(hinted) - 0.01 && Double(a) >= Double(h) * 0.8
    }

    /// A complex formula becomes an image element (crop of the aligned color page + `alt` text);
    /// nil keeps it as text (simple formula, or the crop could not be written).
    private func formulaImageElement(_ p: ResolvedPara, index: Int, variant: String, number: Int,
                                     aligned: PixelImage, barImage: PixelImage?, neighbours: [PxRect], dir: URL) -> StoredElement? {
        let c = FormulaComplexity.evaluate(text: p.text, confidence: p.confidence, regionHeightPx: p.box.height,
                                           bodyLinePx: p.bodyLinePx) {
            guard let barImage else { return false }
            return FormulaComplexity.hasFractionBar(in: barImage, box: p.box)
        }
        if c == .lowConfidence, p.confirmedInline,
           let barImage, !FormulaComplexity.hasFractionBar(in: barImage, box: p.box) { return nil }
        if c.isEmpty { return nil }
        let line = p.bodyLinePx > 0 ? p.bodyLinePx : max(p.lineHeightPx, 1)
        let ink = FormulaComplexity.includingNearbyInk(p.box, line: line, image: barImage ?? aligned, neighbours: neighbours)
        let rect = FormulaComplexity.cropRect(box: ink, linePx: line, pageWidth: aligned.width, pageHeight: aligned.height)
        guard rect.width >= 4, rect.height >= 4 else { return nil }
        let name = repo.figureName(index, variant, number)
        guard let png = aligned.cropped(rect).pngData(),
              (try? png.write(to: dir.appendingPathComponent(name), options: .atomic)) != nil else { return nil }
        return StoredElement(text: p.text, image: name, formula: true, w: rect.width, h: rect.height,
                             alt: p.text, lh: p.bodyLinePx > 0 ? p.bodyLinePx : p.lineHeightPx)
    }

    /// Crop figures from the aligned color page and interleave them with paragraphs by position.
    private func buildStored(index: Int, variant: String, paras: [ResolvedPara],
                             figures: [PxRect], aligned: PixelImage, barImage: PixelImage? = nil) -> StoredPage {
        var keyed: [(Double, StoredElement)] = []
        let dir = repo.ensureLayoutDir(docId)
        var formulaImages = 0
        for (i, p) in paras.enumerated() {
            if p.formula, !p.heading,
               let el = formulaImageElement(p, index: index, variant: variant, number: figures.count + formulaImages,
                                            aligned: aligned, barImage: barImage, neighbours: paras.map { $0.box } + figures, dir: dir) {
                formulaImages += 1
                keyed.append((Double(i), el))
            } else {
                keyed.append((Double(i), StoredElement(text: p.text, formula: p.formula, heading: p.heading)))
            }
        }
        for (idx, box) in figures.enumerated() {
            let safe = PxRect(left: min(max(box.left, 0), aligned.width - 1),
                              top: min(max(box.top, 0), aligned.height - 1),
                              right: min(max(box.right, 1), aligned.width),
                              bottom: min(max(box.bottom, 1), aligned.height))
            if safe.width < 8 || safe.height < 8 { continue }
            let name = repo.figureName(index, variant, idx)
            guard let png = aligned.cropped(safe).pngData(),
                  (try? png.write(to: dir.appendingPathComponent(name), options: .atomic)) != nil else { continue }
            // Place the figure after every paragraph whose vertical center sits above it.
            let above = paras.filter { $0.box.centerY < safe.centerY }.count
            keyed.append((Double(above) - 0.5, StoredElement(image: name, w: safe.width, h: safe.height)))
        }
        // Stable sort by reading position.
        let sorted = keyed.enumerated().sorted {
            $0.element.0 != $1.element.0 ? $0.element.0 < $1.element.0 : $0.offset < $1.offset
        }
        return StoredPage(elements: sorted.map { $0.element.1 })
    }
}

extension Array where Element == PageElement {
    /// Plain text of a page (headings + paragraphs + formulas), for search.
    var plainText: String {
        compactMap { e -> String? in
            switch e {
            case .paragraph(let t), .heading(let t), .formula(let t): return t
            case .formulaImage(_, _, _, let alt, _): return alt
            case .figure: return nil
            }
        }.joined(separator: "\n\n")
    }
}
