import UIKit
import XCTest
@testable import PDFer
@testable import PDFerCore

final class FormulaComplexityTests: XCTestCase {
    typealias C = FormulaComplexity
    func eval(_ text: String = "E = mc^2", conf: Float = 0.95, region: Int = 20, body: Int = 20,
              bar: Bool = false) -> C {
        C.evaluate(text: text, confidence: conf, regionHeightPx: region, bodyLinePx: body) { bar }
    }

    // MARK: trigger 1: confidence

    func testLowConfidenceTrigger() {
        XCTAssertTrue(eval(conf: 0.79).contains(.lowConfidence))
        XCTAssertFalse(eval(conf: 0.80).contains(.lowConfidence))
        XCTAssertTrue(eval(conf: 0.5).contains(.lowConfidence))
    }

    // MARK: trigger 2: height

    func testTallRegionTrigger() {
        XCTAssertFalse(eval(region: 32, body: 20).contains(.tall), "exactly 1.6x is not taller")
        XCTAssertTrue(eval(region: 33, body: 20).contains(.tall))
        XCTAssertFalse(eval(region: 500, body: 0).contains(.tall), "unknown body height never triggers")
    }

    // MARK: trigger 3: symbols

    func testSymbolTrigger() {
        for s in ["√", "∫", "∑", "∏", "∂", "∞", "≤", "≥", "≠", "≈", "±", "→", "α", "β", "π", "Σ", "Ω", "ω", "?", "\u{FFFD}"] {
            XCTAssertTrue(eval("x \(s) y = 2").contains(.symbols), s)
        }
    }

    func testSimpleFormulasStayText() {
        for f in ["E = mc^2", "a^2 + b^2 = c^2", "x_1 + x_2", "f(x) = 3x^2 - 2x + 1", "(a+b)/2", "x² + y² = r²", "a * b = 12"] {
            XCTAssertEqual(eval(f), [], f)
        }
    }

    func testTriggersAreIndependent() {
        XCTAssertEqual(eval("a = b", conf: 0.3), [.lowConfidence])
        XCTAssertEqual(eval("a = b", region: 60, body: 20), [.tall])
        XCTAssertEqual(eval("a ≤ b"), [.symbols])
        XCTAssertEqual(eval("a = b", bar: true), [.fractionBar])
    }

    func testBarIsOnlyEvaluatedWhenNeeded() {
        var calls = 0
        _ = C.evaluate(text: "a ≤ b", confidence: 1, regionHeightPx: 20, bodyLinePx: 20) { calls += 1; return false }
        XCTAssertEqual(calls, 0)
        _ = C.evaluate(text: "a = b", confidence: 1, regionHeightPx: 20, bodyLinePx: 20) { calls += 1; return false }
        XCTAssertEqual(calls, 1)
    }

    // MARK: trigger 4: fraction bar on synthetic images

    /// White page 400x200; `draw` paints black rectangles in top-left pixel coordinates.
    func page(_ draw: (_ rect: (Int, Int, Int, Int) -> Void) -> Void) -> PixelImage {
        var img = PixelImage(width: 400, height: 200, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: 400 * 200))
        draw { x, y, w, h in
            for yy in y..<(y + h) { for xx in x..<(x + w) { img.pixels[yy * 400 + xx] = 0xFF00_0000 } }
        }
        return img
    }
    let box = PxRect(left: 50, top: 40, right: 250, bottom: 120)   // 200 wide

    func testFractionBarWithInkAboveAndBelow() {
        let img = page { r in
            r(120, 45, 40, 20)        // numerator
            r(60, 80, 180, 2)         // bar, 180 wide = 90% of the box
            r(130, 90, 20, 20)        // denominator
        }
        XCTAssertTrue(FormulaComplexity.hasFractionBar(in: img, box: box))
    }

    func testBarWithoutInkBelowIsNotAFraction() {          // e.g. an underline
        let img = page { r in r(120, 45, 40, 20); r(60, 80, 180, 2) }
        XCTAssertFalse(FormulaComplexity.hasFractionBar(in: img, box: box))
    }

    func testBarWithoutInkAboveIsNotAFraction() {          // e.g. an overline
        let img = page { r in r(60, 50, 180, 2); r(130, 60, 20, 20) }
        XCTAssertFalse(FormulaComplexity.hasFractionBar(in: img, box: box))
    }

    func testShortBarIsNotAFraction() {
        // 70 px = 35% of the 200 px box
        let img = page { r in r(120, 45, 40, 20); r(115, 80, 70, 2); r(130, 90, 20, 20) }
        XCTAssertFalse(FormulaComplexity.hasFractionBar(in: img, box: box))
        // 80 px = exactly 40% qualifies
        let ok = page { r in r(120, 45, 40, 20); r(115, 80, 80, 2); r(130, 90, 20, 20) }
        XCTAssertTrue(FormulaComplexity.hasFractionBar(in: ok, box: box))
    }

    func testPlainTextBlocksAreNotAFraction() {
        // two lines of "text" made of short glyph-like blocks, no long run
        let img = page { r in
            for i in 0..<8 { r(60 + i * 22, 50, 14, 16) }
            for i in 0..<8 { r(60 + i * 22, 90, 14, 16) }
        }
        XCTAssertFalse(FormulaComplexity.hasFractionBar(in: img, box: box))
    }

    func testThickBlockIsNotAFraction() {
        let img = page { r in r(60, 55, 180, 30); r(130, 95, 20, 15) }
        XCTAssertFalse(FormulaComplexity.hasFractionBar(in: img, box: box))
    }

    func testBarBridgesTinyGaps() {                           // a scan-broken bar (1 px gaps)
        let img = page { r in
            r(120, 45, 40, 20); r(130, 90, 20, 20)
            r(60, 80, 60, 2); r(121, 80, 60, 2); r(182, 80, 58, 2)
        }
        XCTAssertTrue(FormulaComplexity.hasFractionBar(in: img, box: box))
    }

    func testBoxOutsideImageIsSafe() {
        let img = page { _ in }
        XCTAssertFalse(FormulaComplexity.hasFractionBar(in: img, box: PxRect(left: -50, top: -50, right: 900, bottom: 900)))
        XCTAssertFalse(FormulaComplexity.hasFractionBar(in: img, box: PxRect(left: 5, top: 5, right: 9, bottom: 8)))
    }

    // MARK: crop

    func testCropPaddingIsQuarterLineAndClamped() {
        let r = FormulaComplexity.cropRect(box: PxRect(left: 100, top: 100, right: 300, bottom: 160), linePx: 40,
                                           pageWidth: 1000, pageHeight: 1000)
        XCTAssertEqual(r, PxRect(left: 90, top: 90, right: 310, bottom: 170))
        let c = FormulaComplexity.cropRect(box: PxRect(left: 4, top: 2, right: 996, bottom: 998), linePx: 40,
                                           pageWidth: 1000, pageHeight: 1000)
        XCTAssertEqual(c, PxRect(left: 0, top: 0, right: 1000, bottom: 1000))
    }

    // MARK: paragraphs carry confidence + heights through the heading detector

    func testResolvedParaCarriesConfidenceAndBodyLine() {
        let body = TextPara(box: PxRect(left: 0, top: 0, right: 600, bottom: 100), text: "Some prose that wraps over several lines of text here.",
                            lineHeightPx: 20, confidence: 0.99)
        let f = TextPara(box: PxRect(left: 0, top: 200, right: 200, bottom: 224), text: "a^2 + b^2 = c^2", lineHeightPx: 24, confidence: 0.6)
        let r = HeadingDetector.resolve([body, f])
        XCTAssertTrue(r[1].formula)
        XCTAssertEqual(r[1].confidence, 0.6, accuracy: 0.001)
        XCTAssertEqual(r[1].bodyLinePx, 20)
    }

    func testParagraphBuilderAveragesConfidence() {
        let l1 = OCRLine(box: PxRect(left: 0, top: 0, right: 100, bottom: 20), text: "first line", confidence: 1.0)
        let l2 = OCRLine(box: PxRect(left: 0, top: 22, right: 100, bottom: 42), text: "second line", confidence: 0.5)
        let p = ParagraphBuilder.group([l1, l2])
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p[0].confidence, 0.75, accuracy: 0.001)
    }
}

final class FormulaImageStorageTests: XCTestCase {
    func testOldCacheEntriesStillDecode() throws {
        // written by the previous pipeline: no alt / lh keys
        let json = #"{"elements":[{"text":"E = mc^2","formula":true},{"image":"0_fast_e1_img0.png","w":640,"h":480},{"text":"P"}]}"#
        let page = try JSONDecoder().decode(StoredPage.self, from: Data(json.utf8))
        XCTAssertNil(page.elements[0].alt)
        XCTAssertEqual(page.elements[1].lh, 0)
        let dir = URL(fileURLWithPath: "/tmp/x")
        XCTAssertEqual(page.toElements(dir: dir), [
            .formula("E = mc^2"),
            .figure(url: dir.appendingPathComponent("0_fast_e1_img0.png"), width: 640, height: 480),
            .paragraph("P"),
        ])
    }

    func testFormulaImageRoundTripAndMapping() throws {
        let page = StoredPage(elements: [StoredElement(text: "a+b / 2", image: "0_v_img1.png", formula: true,
                                                       w: 300, h: 120, alt: "a+b / 2", lh: 24)])
        let decoded = try JSONDecoder().decode(StoredPage.self, from: JSONEncoder().encode(page))
        XCTAssertEqual(decoded, page)
        let dir = URL(fileURLWithPath: "/tmp/x")
        XCTAssertEqual(decoded.toElements(dir: dir), [
            .formulaImage(url: dir.appendingPathComponent("0_v_img1.png"), width: 300, height: 120, alt: "a+b / 2", srcLine: 24)])
    }

    func testAltIsSearchableAndOldVariantMisses() {
        let u = URL(fileURLWithPath: "/tmp/x/a.png")
        let els: [PageElement] = [.paragraph("Intro"), .formulaImage(url: u, width: 1, height: 1, alt: "x = (a+b)/2", srcLine: 20)]
        XCTAssertTrue(els.plainText.contains("(a+b)/2"))
        XCTAssertTrue(ReaderSettings().ocrVariant.hasSuffix("_p2"))
        XCTAssertFalse("fast_e1_l22-1a2b3c4d".hasSuffix("_p2"))
    }

    func testCachedFormulaImageMissingCropIsAMiss() {
        let root = TestSupport.tempDir("fimg"); defer { try? FileManager.default.removeItem(at: root) }
        let repo = LibraryRepository(supportDir: root.appendingPathComponent("s"), cacheDir: root.appendingPathComponent("c"))
        let page = StoredPage(elements: [StoredElement(text: "f", image: "gone.png", formula: true, w: 4, h: 4, alt: "f", lh: 10)])
        repo.saveLayout("d", 0, "v", page)
        XCTAssertNil(repo.cachedLayout("d", 0, "v"))
        let dir = repo.ensureLayoutDir("d")
        try? Data([0]).write(to: dir.appendingPathComponent("gone.png"))
        XCTAssertNotNil(repo.cachedLayout("d", 0, "v"))
    }
}

final class FormulaImageThemeTests: XCTestCase {
    /// White 60x30 crop with a black bar in the middle (like a fraction bar).
    func crop() -> UIImage {
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 60, height: 30), format: fmt).image { c in
            UIColor.white.setFill(); c.fill(CGRect(x: 0, y: 0, width: 60, height: 30))
            UIColor.black.setFill(); c.fill(CGRect(x: 10, y: 14, width: 40, height: 2))
        }
    }

    func pixel(_ img: UIImage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        let p = PixelImage(cgImage: img.cgImage!)
        let v = p.pixels[y * p.width + x]
        return (Int(v & 0xFF), Int((v >> 8) & 0xFF), Int((v >> 16) & 0xFF))
    }

    func near(_ a: (Int, Int, Int), _ c: UIColor, tol: Int = 3, _ msg: String = "") {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: nil)
        XCTAssertLessThanOrEqual(abs(a.0 - Int((r * 255).rounded())), tol, msg)
        XCTAssertLessThanOrEqual(abs(a.1 - Int((g * 255).rounded())), tol, msg)
        XCTAssertLessThanOrEqual(abs(a.2 - Int((b * 255).rounded())), tol, msg)
    }

    func testLightIsUnchanged() {
        let c = crop()
        XCTAssertTrue(FormulaImageRenderer.themed(c, theme: .light) === c)
    }

    func testSepiaBlendsWhiteIntoTheBackground() {
        let out = FormulaImageRenderer.themed(crop(), theme: .sepia)
        near(pixel(out, 1, 1), ReaderTheme.sepia.palette.background, "corner must equal the sepia background (no white box)")
        let ink = pixel(out, 30, 15)
        XCTAssertLessThan(ink.0 + ink.1 + ink.2, 30, "ink stays dark")
    }

    func testDarkInvertsAndHasNoBox() {
        let out = FormulaImageRenderer.themed(crop(), theme: .dark)
        near(pixel(out, 1, 1), ReaderTheme.dark.palette.background, "corner must equal the dark background (no white box)")
        let ink = pixel(out, 30, 15)
        XCTAssertGreaterThan(ink.0 + ink.1 + ink.2, 600, "ink becomes light")
        XCTAssertEqual(out.size, crop().size)
    }

    func testScaleMatchesBodyLineHeight() {
        var s = ReaderSettings(); s.fontSize = 20
        let f = ReaderText.font(size: 20, serif: s.serif)
        let ppp = FormulaImageRenderer.pointsPerPixel(srcLine: 40, settings: s)
        XCTAssertEqual(ppp * 40, f.lineHeight, accuracy: 0.001)
        s.fontSize = 40
        XCTAssertEqual(FormulaImageRenderer.pointsPerPixel(srcLine: 40, settings: s) / ppp, 2, accuracy: 0.05)
        XCTAssertEqual(FormulaImageRenderer.pointsPerPixel(srcLine: 0, settings: s), 0.24, accuracy: 0.0001)
    }
}
