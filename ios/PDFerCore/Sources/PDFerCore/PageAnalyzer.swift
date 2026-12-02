import Foundation

/// A paragraph after collapsing line wraps, flagged as formula and/or heading.
public struct ResolvedPara: Equatable {
    public var box: PxRect
    public var text: String
    public var formula: Bool
    public var heading: Bool
    /// Median line height of the paragraph's own lines (px).
    public var lineHeightPx: Int = 0
    /// Mean OCR confidence of the paragraph's lines.
    public var confidence: Float = 1
    /// Page body line height used by the heading rule (px; 0 = unknown).
    public var bodyLinePx: Int = 0
    /// A low-confidence formula line confirmed as a plain linear expression (by the PDF's embedded
    /// text or a second OCR pass); PDFer keeps such a line as text when low confidence was its
    /// only complexity signal and it has no fraction bar.
    public var confirmedInline = false

    public init(box: PxRect, text: String, formula: Bool, heading: Bool, lineHeightPx: Int = 0,
                confidence: Float = 1, bodyLinePx: Int = 0, confirmedInline: Bool = false) {
        self.box = box; self.text = text; self.formula = formula; self.heading = heading
        self.lineHeightPx = lineHeightPx; self.confidence = confidence; self.bodyLinePx = bodyLinePx
        self.confirmedInline = confirmedInline
    }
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

/// Result of analyzing one PDF page. All boxes are in the pixel space of `aligned`.
public struct PageAnalysis {
    /// Paragraphs in reading order, after all repairs and formula confirmation.
    public var paras: [ResolvedPara]
    /// Figure rectangles (not clamped to the page; clamp before cropping).
    public var figures: [PxRect]
    /// The rendered page in colour, deskewed when `enhance` found a skew (source for crops).
    public var aligned: PixelImage
    /// Binarized copy of `aligned` (column analysis and fraction-bar checks).
    public var analysisImage: PixelImage
    /// Languages selected for this page (ISO 639-1, most likely first); may be empty.
    public var languages: [String]

    public init(paras: [ResolvedPara], figures: [PxRect], aligned: PixelImage, analysisImage: PixelImage,
                languages: [String]) {
        self.paras = paras; self.figures = figures; self.aligned = aligned
        self.analysisImage = analysisImage; self.languages = languages
    }

    /// Crop of `aligned` that shows formula paragraph `p` as an image, or nil when it stays text:
    /// not complex (see `FormulaComplexity`), a confirmed inline expression whose only signal is
    /// low confidence and that has no fraction bar, or a crop smaller than 4 px. The crop takes in
    /// nearby ink that does not belong to another paragraph or a figure. Call only for formula,
    /// non-heading paragraphs of this page.
    public func formulaImageRect(for p: ResolvedPara) -> PxRect? {
        let barImage = analysisImage
        let c = FormulaComplexity.evaluate(text: p.text, confidence: p.confidence, regionHeightPx: p.box.height,
                                           bodyLinePx: p.bodyLinePx) {
            FormulaComplexity.hasFractionBar(in: barImage, box: p.box)
        }
        if c == .lowConfidence, p.confirmedInline,
           !FormulaComplexity.hasFractionBar(in: barImage, box: p.box) { return nil }
        if c.isEmpty { return nil }
        let line = p.bodyLinePx > 0 ? p.bodyLinePx : max(p.lineHeightPx, 1)
        let ink = FormulaComplexity.includingNearbyInk(p.box, line: line, image: barImage,
                                                       neighbours: paras.map { $0.box } + figures)
        let rect = FormulaComplexity.cropRect(box: ink, linePx: line, pageWidth: aligned.width, pageHeight: aligned.height)
        guard rect.width >= 4, rect.height >= 4 else { return nil }
        return rect
    }
}

/// Turns one PDF page into ordered recognized paragraphs and figure rectangles: render, deskew the
/// COLOR page (so figure crops keep original colors but are aligned), flatten for OCR, binarize for
/// column analysis, OCR per band with language detection, Czech repair, paragraphs, headings,
/// formula confirmation and figures. No file or repository I/O.
public struct PageAnalyzer {
    public let source: PdfPageSource
    public let ocr: OCREngine

    public init(source: PdfPageSource, ocr: OCREngine) {
        self.source = source; self.ocr = ocr
    }

    /// Analyze page `index`. `documentLanguages` are the document's previously detected languages
    /// (ISO 639-1, most likely first); empty means unknown and the page is recognized with Vision's
    /// automatic language detection. Throws `CancellationError` when the task is cancelled.
    public func analyze(index: Int, quality: OcrQuality, enhance: Bool,
                        documentLanguages: [String]) async throws -> PageAnalysis {
        try await analyze(index: index, quality: quality, enhance: enhance,
                          loadDocumentLanguages: { documentLanguages }, documentLanguagesDetected: { _ in })
    }

    /// Same as `analyze(index:quality:enhance:documentLanguages:)`, with the document languages read
    /// by `loadDocumentLanguages` after the page is rendered and prepared, and
    /// `documentLanguagesDetected` called as soon as languages are selected for a document that had
    /// none (before the remaining repair and formula passes). A caller that stores the languages
    /// there makes them visible to pages analyzed concurrently, as early as possible.
    public func analyze(index: Int, quality: OcrQuality, enhance: Bool,
                        loadDocumentLanguages: () async -> [String],
                        documentLanguagesDetected: ([String]) async -> Void) async throws -> PageAnalysis {
        let rendered = try await source.render(index)
        try Task.checkCancellation()
        var aligned = rendered
        var deskewed = false
        if enhance {
            let angle = ImagePrep.estimateSkewDegrees(rendered)
            if abs(angle) >= ImagePrep.minSkew {
                aligned = ImagePrep.rotate(rendered, angle)
                deskewed = true
            }
        }
        // Vision gets the deskewed, lighting-flattened grayscale page: binarizing before Vision measurably lowered
        // accuracy on small diacritics (Czech caron letters). The binarized copy is only used
        // to find columns.
        let ocrImg = enhance ? ImagePrep.flatten(aligned) : aligned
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
        let docLangs = await loadDocumentLanguages()
        var bands = try await recognize(ocrImg, layoutBands, quality,
                                        docLangs.isEmpty ? .auto : .hints(OCRLanguages.hints(for: docLangs)))
        var guesses = LanguageDetector.guesses(chunks: Self.chunks(of: bands))
        if !docLangs.isEmpty {
            let t = Self.text(of: bands)
            // Disagreement: text in another script/language, or hints that read nothing or
            // only low-confidence text (foreign text read with the wrong language).
            let hasText = !bands.allSatisfy { $0.lines.isEmpty }
            let poor = !hasText || Self.score(bands) < 0.5
            if poor || LanguageDetector.disagrees(text: t, guesses: guesses, docLanguages: docLangs) {
                let auto = try await recognize(ocrImg, layoutBands, quality, .auto)
                if Self.better(auto, than: bands) {
                    bands = auto
                    guesses = LanguageDetector.guesses(chunks: Self.chunks(of: bands))
                }
            }
        }
        let pageLangs = LanguageDetector.select(guesses)
        if docLangs.isEmpty, !pageLangs.isEmpty {
            await documentLanguagesDetected(pageLangs)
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
            let up = try await recognize(ocrImg, layoutBands, quality, mode, upscale: CzechOptions.upscale)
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
        return PageAnalysis(paras: resolved, figures: figures, aligned: aligned, analysisImage: analysisImg,
                            languages: pageLangs)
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
}
