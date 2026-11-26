import Foundation

/// A paragraph after collapsing line wraps, flagged as formula and/or heading.
struct ResolvedPara: Equatable {
    var box: PxRect
    var text: String
    var formula: Bool
    var heading: Bool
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
            let tall = Double(p.lineHeightPx) >= Double(median) * 1.3
            if tall { return true }
            let shortLine = medianW > 0 && Double(p.box.width) < Double(medianW) * 0.6
            let singleLine = Double(p.box.height) < Double(median) * 2
            let weak = shortLine && singleLine && Double(p.lineHeightPx) >= Double(median) * 1.05
            return weak && !MathText.isFormulaLike(text) && !endsSentence(text)
        }

        func endsSentence(_ t: String) -> Bool {
            guard let last = t.trimmingCharacters(in: .whitespaces).last else { return false }
            return ".!?…;,".contains(last)
        }

        return paras.compactMap { p in
            let collapsed = Reflow.collapse(p.text)
            if collapsed.isEmpty { return nil }
            let heading = isHeading(p, collapsed)
            // Headings stay headings; only non-heading lines are tested for formula-ness.
            return ResolvedPara(box: p.box, text: collapsed,
                                formula: !heading && MathText.isFormulaLike(collapsed), heading: heading)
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
        if s.enhance {
            let angle = ImagePrep.estimateSkewDegrees(rendered)
            if abs(angle) >= ImagePrep.minSkew { aligned = ImagePrep.rotate(rendered, angle) }
        }
        // Vision gets the deskewed, lighting-flattened grayscale page: binarizing before Vision measurably lowered
        // accuracy on small diacritics (Czech caron letters). The binarized copy is only used
        // to find columns.
        let ocrImg = s.enhance ? ImagePrep.flatten(aligned) : aligned
        let analysisImg = ImagePrep.binarize(aligned)
        try Task.checkCancellation()

        // Split into columns ourselves and OCR each left-to-right so reading order is
        // guaranteed; a full-width header (spanning title) is OCR'd whole above them.
        let cols = ColumnSplitter.analyze(analysisImg)
        var paras: [TextPara] = []
        if cols.columns.count <= 1 {
            paras = try await ocr.recognizeParas(ocrImg, quality: s.quality)
        } else {
            let top = min(max(cols.headerBottomPx, 0), ocrImg.height - 1)
            if top > 8 {
                let header = ocrImg.cropped(PxRect(left: 0, top: 0, right: ocrImg.width, bottom: top))
                paras += try await ocr.recognizeParas(header, quality: s.quality)
            }
            for band in cols.columns {
                let rect = PxRect(left: band.lowerBound, top: top, right: band.upperBound + 1, bottom: ocrImg.height)
                let sub = ocrImg.cropped(rect)
                for p in try await ocr.recognizeParas(sub, quality: s.quality) {
                    paras.append(TextPara(box: p.box.offset(dx: rect.left, dy: rect.top),
                                          text: p.text, lineHeightPx: p.lineHeightPx))
                }
            }
        }
        try Task.checkCancellation()

        let resolved = HeadingDetector.resolve(paras)
        let figures = FigureFinder.find(aligned, textBoxes: resolved.map { $0.box })
        let stored = buildStored(index: index, variant: v, paras: resolved, figures: figures, aligned: aligned)
        try Task.checkCancellation()
        repo.saveLayout(docId, index, v, stored)
        return stored.toElements(dir: repo.layoutDir(docId))
    }

    /// Crop figures from the aligned color page and interleave them with paragraphs by position.
    private func buildStored(index: Int, variant: String, paras: [ResolvedPara],
                             figures: [PxRect], aligned: PixelImage) -> StoredPage {
        var keyed: [(Double, StoredElement)] = []
        for (i, p) in paras.enumerated() {
            keyed.append((Double(i), StoredElement(text: p.text, formula: p.formula, heading: p.heading)))
        }
        let dir = repo.ensureLayoutDir(docId)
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
            case .figure: return nil
            }
        }.joined(separator: "\n\n")
    }
}
