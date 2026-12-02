import Foundation
import PDFerCore

/// Builds the reflowed page (cache-first): paragraphs interleaved with figures. Analysis is done by
/// `PDFerCore.PageAnalyzer`; this type adds the layout cache, the document language record and the
/// figure / formula-image crops (written from the aligned color page).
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

        // The document languages are read after rendering and stored as soon as the first page
        // detects them (not after the whole analysis), so concurrently analyzed pages see them.
        let a = try await PageAnalyzer(source: source, ocr: ocr).analyze(
            index: index, quality: s.quality, enhance: s.enhance,
            loadDocumentLanguages: { await repo.byId(docId)?.languages ?? [] },
            documentLanguagesDetected: { try? await repo.setLanguages(docId, $0, onlyIfEmpty: true) })
        let stored = buildStored(index: index, variant: v, analysis: a)
        try Task.checkCancellation()
        repo.saveLayout(docId, index, v, stored)
        return stored.toElements(dir: repo.layoutDir(docId))
    }

    /// A complex formula becomes an image element (crop of the aligned color page + `alt` text);
    /// nil keeps it as text (simple formula, or the crop could not be written).
    private func formulaImageElement(_ p: ResolvedPara, index: Int, variant: String, number: Int,
                                     analysis: PageAnalysis, dir: URL) -> StoredElement? {
        guard let rect = analysis.formulaImageRect(for: p) else { return nil }
        let name = repo.figureName(index, variant, number)
        guard let png = analysis.aligned.cropped(rect).pngData(),
              (try? png.write(to: dir.appendingPathComponent(name), options: .atomic)) != nil else { return nil }
        return StoredElement(text: p.text, image: name, formula: true, w: rect.width, h: rect.height,
                             alt: p.text, lh: p.bodyLinePx > 0 ? p.bodyLinePx : p.lineHeightPx)
    }

    /// Crop figures from the aligned color page and interleave them with paragraphs by position.
    private func buildStored(index: Int, variant: String, analysis: PageAnalysis) -> StoredPage {
        let paras = analysis.paras, figures = analysis.figures, aligned = analysis.aligned
        var keyed: [(Double, StoredElement)] = []
        let dir = repo.ensureLayoutDir(docId)
        var formulaImages = 0
        for (i, p) in paras.enumerated() {
            if p.formula, !p.heading,
               let el = formulaImageElement(p, index: index, variant: variant, number: figures.count + formulaImages,
                                            analysis: analysis, dir: dir) {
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
