import XCTest
@testable import PDFer
@testable import PDFerCore

final class MultilingualPipelineTests: XCTestCase {
    private let en = ["The quick brown fox jumps", "over the lazy dog today"]
    private let cs = ["Příliš žluťoučký kůň úpěl", "ďábelské ódy dnes"]
    private let uk = ["Все чудово у цьому місті", "тому що тут тихо"]
    private let ru = ["Съешь ещё этих мягких", "французских булок"]

    private func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    private func run(_ blocks: [(CGFloat, CGFloat, [String])], enhance: Bool = true) async throws -> [PageElement] {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LibraryRepository(supportDir: dir.appendingPathComponent("s"), cacheDir: dir.appendingPathComponent("c"))
        let pdf = TestSupport.makePositionedPDF(blocks: blocks, at: dir)
        let doc = try await repo.importPDF(from: pdf, now: 1)
        let pipe = PagePipeline(docId: doc.id, repo: repo, source: try PdfPageSource(url: repo.fileURL(doc)), ocr: OCREngine())
        var s = ReaderSettings(); s.enhance = enhance
        return try await pipe.layout(index: 0, settings: s)
    }

    private func texts(_ els: [PageElement]) -> [String] {
        els.compactMap { e -> String? in
            switch e { case .paragraph(let t), .heading(let t), .formula(let t), .formulaImage(_, _, _, let t, _): return t; case .figure: return nil }
        }
    }

    private func assertAll(_ els: [PageElement], file: StaticString = #filePath, line: UInt = #line) {
        let all = fold(els.plainText)
        let keys = ["quick brown fox", "lazy dog", "zlutoucky kun", "abelske ody", "чудово", "тихо", "съешь", "булок"]
        for k in keys { XCTAssertTrue(all.contains(fold(k)), "missing '\(k)' in: \(all)", file: file, line: line) }
        // Paragraphs stay separate: no element mixes languages.
        let markers = [["fox", "dog"], ["kun", "ody"], ["чудово", "тихо"], ["съешь", "булок"]]
        for t in texts(els).map(fold) {
            let hit = markers.filter { m in m.contains { t.contains(fold($0)) } }.count
            XCTAssertLessThanOrEqual(hit, 1, "mixed paragraph: \(t)", file: file, line: line)
        }
        XCTAssertGreaterThanOrEqual(texts(els).count, 4, "\(texts(els))", file: file, line: line)
    }

    func testSingleColumnMixedLanguages() async throws {
        let els = try await run([(72, 72, en), (72, 150, cs), (72, 228, uk), (72, 306, ru)])
        assertAll(els)
    }

    func testTwoColumnMixedLanguages() async throws {
        let els = try await run([(50, 150, en), (50, 250, cs), (330, 150, uk), (330, 250, ru)])
        assertAll(els)
        // Left column is read before the right one.
        let t = texts(els).map(fold)
        let iFox = t.firstIndex { $0.contains("fox") }!, iUk = t.firstIndex { $0.contains("чудово") }!
        XCTAssertLessThan(iFox, iUk)
    }

    func testSingleColumnWithoutEnhance() async throws {
        assertAll(try await run([(72, 72, en), (72, 150, cs), (72, 228, uk), (72, 306, ru)], enhance: false))
    }

    // MARK: Czech diacritics

    private func similarity(_ truth: String, in text: String) -> Double {
        let a = Array(truth), b = Array(text)
        var prev = [Int](repeating: 0, count: b.count + 1)   // free start/end inside `text`
        for i in 1...a.count {
            var cur = [Int](repeating: 0, count: b.count + 1); cur[0] = i
            for j in 1...max(b.count, 1) where j <= b.count {
                cur[j] = min(prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1), prev[j] + 1, cur[j - 1] + 1)
            }
            prev = cur
        }
        return 1 - Double(prev.min()!) / Double(a.count)
    }

    /// Regression: binarizing the OCR input made Vision drop caron letters (ť, ď, ř, č ...).
    /// Vision now gets deskewed grayscale. Character-level accuracy is measured against the
    /// sentence that was drawn into the PDF.
    func testCzechDiacriticsSurviveThroughPipeline() async throws {
        let cs = "Příliš žluťoučký kůň úpěl ďábelské ódy a čtenář čte pomalu dál. Řeřicha, žízeň, šťastný člověk, ředitel."
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("cs.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).writePDF(to: url) { ctx in
            ctx.beginPage()
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
            (cs as NSString).draw(in: CGRect(x: 322, y: 60, width: 240, height: 120), withAttributes: a)
            ("The quick brown fox jumps over the lazy dog." as NSString).draw(in: CGRect(x: 322, y: 190, width: 240, height: 60), withAttributes: a)
        }
        let repo = LibraryRepository(supportDir: dir.appendingPathComponent("s"), cacheDir: dir.appendingPathComponent("c"))
        let doc = try await repo.importPDF(from: url, now: 1)
        let pipe = PagePipeline(docId: doc.id, repo: repo, source: try PdfPageSource(url: repo.fileURL(doc)), ocr: OCREngine())
        for quality in [OcrQuality.fast, .best] {
            var s = ReaderSettings(); s.quality = quality
            let text = try await pipe.layout(index: 0, settings: s).plainText
            let sim = similarity(cs, in: text)
            XCTAssertGreaterThanOrEqual(sim, 0.9, "\(quality) accuracy \(sim): \(text)")
            for ch in ["č", "ř", "ů", "ě"] { XCTAssertTrue(text.contains(ch), "\(quality) lost \(ch): \(text)") }
        }
    }
}
