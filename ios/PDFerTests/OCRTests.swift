import XCTest
@testable import PDFer
@testable import PDFerCore

final class OCRTests: XCTestCase {
    func testSupportedLanguagesCoverAll22() {
        let supported = Set(OCREngine.supportedLanguages())
        // en, ru, uk, cs are available on every supported OS; the rest are runtime-filtered.
        for v in ["en-US", "ru-RU", "uk-UA", "cs-CZ"] { XCTAssertTrue(supported.contains(v)) }
        print("OCR LANGUAGES supported=\(OCRLanguages.supportedCodes.count) missing=\(OCRLanguages.all.map { $0.code }.filter { !OCRLanguages.supportedCodes.contains($0) })")
        XCTAssertEqual(OCRLanguages.all.count, 22)
    }

    func testVisionRecognizesRenderedEnglishText() async throws {
        let img = TestSupport.textImage(lines: ["Hello reading world", "Second line of text"])
        let engine = OCREngine()
        for q in [OcrQuality.fast, .best] {
            let lines = try await engine.recognizeLines(img, quality: q)
            let all = lines.map { $0.text }.joined(separator: " ").lowercased()
            XCTAssertTrue(all.contains("hello"), "\(q): \(all)")
            XCTAssertTrue(all.contains("second"), "\(q): \(all)")
            // boxes are top-left based: first line sits above the second
            let sorted = lines.sorted { $0.box.top < $1.box.top }
            XCTAssertTrue(sorted.first!.text.lowercased().contains("hello"))
        }
    }

    func testVisionRecognizesCyrillic() async throws {
        let img = TestSupport.textImage(lines: ["Привіт світ"])
        let lines = try await OCREngine().recognizeLines(img, quality: .best)
        let all = lines.map { $0.text }.joined(separator: " ").lowercased()
        XCTAssertTrue(all.contains("прив") || all.contains("світ"), all)
    }

    func testPdfRenderSizeAndCap() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = TestSupport.makePDF(pages: [["x"]], at: dir)
        let src = try PdfPageSource(url: url)
        XCTAssertEqual(src.pageCount, 1)
        let img = try await src.render(0)
        // 792pt at 300dpi = 3300px -> capped to 3000 on the long side
        XCTAssertEqual(max(img.width, img.height), 3000)
        XCTAssertEqual(Double(img.width) / Double(img.height), 612.0 / 792.0, accuracy: 0.01)
        // Page is mostly white with some ink.
        XCTAssertTrue(img.pixels.contains { pxLuma($0) < 100 })
    }

    func testPipelineEndToEndAndCaching() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let support = dir.appendingPathComponent("s"), caches = dir.appendingPathComponent("c")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let repo = LibraryRepository(supportDir: support, cacheDir: caches)
        let pdf = TestSupport.makePDF(pages: [["Reading comfort matters", "for scanned documents today"],
                                              ["Another page about elephants"]], at: dir, fontSize: 24)
        let doc = try await repo.importPDF(from: pdf, now: 1)
        let pipe = PagePipeline(docId: doc.id, repo: repo, source: try PdfPageSource(url: repo.fileURL(doc)), ocr: OCREngine())
        var settings = ReaderSettings()
        XCTAssertNil(repo.cachedLayout(doc.id, 0, settings.ocrVariant))
        let els = try await pipe.layout(index: 0, settings: settings)
        let text = els.plainText.lowercased()
        XCTAssertTrue(text.contains("reading"), text)
        XCTAssertTrue(text.contains("scanned"), text)
        XCTAssertNotNil(repo.cachedLayout(doc.id, 0, settings.ocrVariant))
        // Second call is served from the cache and is identical.
        let again = try await pipe.layout(index: 0, settings: settings)
        XCTAssertEqual(els, again)
        // A different variant is a separate cache entry.
        settings.enhance = false
        XCTAssertNil(repo.cachedLayout(doc.id, 0, settings.ocrVariant))
        let other = try await pipe.layout(index: 1, settings: settings)
        XCTAssertTrue(other.plainText.lowercased().contains("elephants"))
    }

    func testPipelineHonorsCancellation() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LibraryRepository(supportDir: dir.appendingPathComponent("s"), cacheDir: dir.appendingPathComponent("c"))
        let pdf = TestSupport.makePDF(pages: [["cancel me"]], at: dir)
        let doc = try await repo.importPDF(from: pdf, now: 1)
        let pipe = PagePipeline(docId: doc.id, repo: repo, source: try PdfPageSource(url: repo.fileURL(doc)), ocr: OCREngine())
        let task = Task { try await pipe.layout(index: 0, settings: ReaderSettings()) }
        task.cancel()
        do { _ = try await task.value; XCTFail("expected cancellation") } catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertNil(repo.cachedLayout(doc.id, 0, ReaderSettings().ocrVariant))
    }

    func testSanitizeDropsNoncharactersAndJunk() {
        XCTAssertEqual(OCREngine.sanitize("k\u{16E}\u{148}\u{FFFE}\u{FFFE}\u{FFFE}"), "kŮň")
        XCTAssertEqual(OCREngine.sanitize("kůň\u{FFFE}úpěl"), "kůňúpěl")
        let nc = String(String.UnicodeScalarView([0xFDD0, 0xFDEF, 0x1FFFE].map { Unicode.Scalar($0)! }))
        XCTAssertEqual(OCREngine.sanitize("a\u{FFFF}b " + nc.prefix(2) + "c " + nc.suffix(1) + "d"), "ab c d")
        XCTAssertEqual(OCREngine.sanitize("x\u{FFFD}y\u{0}z\u{7}\u{9F}w\u{7F}"), "xyzw")
        XCTAssertEqual(OCREngine.sanitize("zero\u{200B}width\u{200D}\u{FEFF}\u{2060}\u{00AD}"), "zerowidth")
        XCTAssertEqual(OCREngine.sanitize("a \u{FFFE}  b"), "a b")
        XCTAssertEqual(OCREngine.sanitize("\u{FFFE}\u{FFFD}"), "")
        XCTAssertEqual(OCREngine.sanitize("Привіт, світ! Příliš 123 ∫ x²"), "Привіт, світ! Příliš 123 ∫ x²")
    }
}
