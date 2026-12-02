import XCTest
@testable import PDFer
@testable import PDFerCore

final class ImagingTests: XCTestCase {
    func testOtsuBinarizeProducesOnlyBlackAndWhite() {
        var img = PixelImage(width: 50, height: 50, pixels: [UInt32](repeating: pxGray(230), count: 2500))
        // Ink with some tonal spread (the threshold falls on the darkest ink level of a
        // perfectly two-valued histogram, as in the Kotlin original's strict `<` compare).
        TestSupport.fill(&img, PxRect(left: 10, top: 10, right: 30, bottom: 30), pxGray(20))
        TestSupport.fill(&img, PxRect(left: 20, top: 10, right: 30, bottom: 30), pxGray(30))
        TestSupport.fill(&img, PxRect(left: 25, top: 10, right: 30, bottom: 30), pxGray(40))
        let b = ImagePrep.binarize(img)
        XCTAssertTrue(b.pixels.allSatisfy { $0 == 0xFF00_0000 || $0 == 0xFFFF_FFFF })
        XCTAssertEqual(b.pixels[15 * 50 + 15], 0xFF00_0000)
        XCTAssertEqual(b.pixels[2 * 50 + 2], 0xFFFF_FFFF)
    }

    func testDeskewAngleSignRoundTrip() {
        let rows = stride(from: 80, to: 520, by: 30).map { $0 }
        let straight = TestSupport.barsImage(width: 700, height: 600, rows: rows, x0: 60, x1: 640)
        XCTAssertEqual(ImagePrep.estimateSkewDegrees(straight), 0, accuracy: 0.51)
        for tilt in [3.0, -2.5] {
            let tilted = ImagePrep.rotate(straight, tilt)
            let est = ImagePrep.estimateSkewDegrees(tilted)
            XCTAssertEqual(est, -tilt, accuracy: 0.76, "tilt \(tilt)")
            // Applying the estimate straightens the page.
            XCTAssertEqual(ImagePrep.estimateSkewDegrees(ImagePrep.rotate(tilted, est)), 0, accuracy: 0.51)
        }
    }

    func testRotateKeepsSizeAndWhiteCorners() {
        let img = TestSupport.barsImage(width: 100, height: 80, rows: [30], x0: 0, x1: 100)
        let r = ImagePrep.rotate(img, 4)
        XCTAssertEqual(r.width, 100); XCTAssertEqual(r.height, 80)
        XCTAssertEqual(r.pixels[0], 0xFFFF_FFFF)
    }

    func testColumnSplitterFindsTwoColumnsInOrder() {
        let w = 1000, h = 1200
        var img = PixelImage(width: w, height: h, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: w * h))
        // dense text-like blocks in two columns, gutter 480..<540
        for y in stride(from: 250, to: 1100, by: 24) {
            TestSupport.fill(&img, PxRect(left: 80, top: y, right: 470, bottom: y + 10), 0xFF00_0000)
            TestSupport.fill(&img, PxRect(left: 550, top: y, right: 940, bottom: y + 10), 0xFF00_0000)
        }
        // full-width title
        TestSupport.fill(&img, PxRect(left: 80, top: 80, right: 920, bottom: 130), 0xFF00_0000)
        let a = ColumnSplitter.analyze(img)
        XCTAssertEqual(a.columns.count, 2)
        XCTAssertTrue(a.columns[0].upperBound < a.columns[1].lowerBound)
        XCTAssertTrue(a.columns[0].contains(200)); XCTAssertTrue(a.columns[1].contains(700))
        XCTAssertGreaterThan(a.headerBottomPx, 120)
        XCTAssertLessThan(a.headerBottomPx, 260)
    }

    /// Regression: a table (short cells, rows aligned across wide gutters) was split into
    /// columns and read column by column; it must stay whole so rows come out as lines.
    func testTableIsNotSplitIntoColumns() {
        let w = 1000, h = 1200
        var img = PixelImage(width: w, height: h, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: w * h))
        for (i, y) in stride(from: 250, to: 1000, by: 70).enumerated() {
            for x in [80, 320, 560, 800] {
                TestSupport.fill(&img, PxRect(left: x, top: y, right: x + (i == 0 ? 200 : 40 + (i % 3) * 25), bottom: y + 16), 0xFF00_0000)
            }
        }
        XCTAssertEqual(ColumnSplitter.analyze(img).columns.count, 1)
    }

    /// Regression: ragged line ends (a few long lines in a mostly short column) were cut off
    /// because a band ended where ink fell below the relative threshold.
    func testColumnBandsIncludeRaggedLineEnds() {
        let w = 1000, h = 1200
        var img = PixelImage(width: w, height: h, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: w * h))
        for (i, y) in stride(from: 250, to: 1100, by: 24).enumerated() {
            TestSupport.fill(&img, PxRect(left: 80, top: y, right: 470, bottom: y + 10), 0xFF00_0000)
            let right = i % 8 == 0 ? 940 : 800          // 1 in 8 lines reaches the far edge
            TestSupport.fill(&img, PxRect(left: 550, top: y, right: right, bottom: y + 10), 0xFF00_0000)
        }
        let cols = ColumnSplitter.analyze(img).columns
        XCTAssertEqual(cols.count, 2)
        XCTAssertGreaterThanOrEqual(cols[1].upperBound, 930)
        XCTAssertLessThan(cols[0].upperBound, cols[1].lowerBound)
    }

    func testColumnSplitterLeavesSingleColumnWhole() {
        let w = 1000, h = 1200
        var img = PixelImage(width: w, height: h, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: w * h))
        for y in stride(from: 250, to: 1100, by: 24) {
            TestSupport.fill(&img, PxRect(left: 80, top: y, right: 920, bottom: y + 10), 0xFF00_0000)
        }
        XCTAssertEqual(ColumnSplitter.analyze(img).columns.count, 1)
    }

    func testFigureFinderDetectsToneBlockAndIgnoresText() {
        let w = 800, h = 1000
        var img = PixelImage(width: w, height: h, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: w * h))
        TestSupport.fill(&img, PxRect(left: 200, top: 400, right: 600, bottom: 700), pxGray(128))   // photo
        var textBoxes: [PxRect] = []
        for y in stride(from: 60, to: 300, by: 30) {
            let r = PxRect(left: 60, top: y, right: 740, bottom: y + 14)
            TestSupport.fill(&img, r, 0xFF00_0000)
            textBoxes.append(r)
        }
        let figs = FigureFinder.find(img, textBoxes: textBoxes)
        XCTAssertEqual(figs.count, 1)
        let f = figs[0]
        XCTAssertTrue(f.left <= 220 && f.right >= 580 && f.top <= 420 && f.bottom >= 680)
        // Text only: nothing detected when text boxes cover the ink.
        var textOnly = PixelImage(width: w, height: h, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: w * h))
        for r in textBoxes { TestSupport.fill(&textOnly, r, 0xFF00_0000) }
        XCTAssertTrue(FigureFinder.find(textOnly, textBoxes: textBoxes).isEmpty)
    }

    func testCropAndPNG() {
        var img = PixelImage(width: 20, height: 20, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: 400))
        TestSupport.fill(&img, PxRect(left: 5, top: 5, right: 10, bottom: 10), 0xFF00_0000)
        let c = img.cropped(PxRect(left: 5, top: 5, right: 10, bottom: 10))
        XCTAssertEqual(c.width, 5)
        XCTAssertTrue(c.pixels.allSatisfy { $0 == 0xFF00_0000 })
        XCTAssertNotNil(c.pngData())
    }
}

final class ParagraphAndHeadingTests: XCTestCase {
    private func line(_ text: String, _ l: Int, _ t: Int, _ r: Int, _ h: Int = 20) -> OCRLine {
        OCRLine(box: PxRect(left: l, top: t, right: r, bottom: t + h), text: text)
    }

    func testGroupsLinesByGapAndIndent() {
        let lines = [
            line("First paragraph line one", 100, 100, 500), line("continues here", 100, 124, 400),
            line("Second paragraph starts after a gap", 100, 190, 500),
            line("Indented start of third", 140, 214, 500),
        ]
        let paras = ParagraphBuilder.group(lines)
        XCTAssertEqual(paras.map { $0.text }, [
            "First paragraph line one\ncontinues here",
            "Second paragraph starts after a gap",
            "Indented start of third",
        ])
        XCTAssertEqual(paras[0].lineHeightPx, 20)
        XCTAssertEqual(paras[0].box, PxRect(left: 100, top: 100, right: 500, bottom: 144))
    }

    func testMergesFragmentsOnSameRowLeftToRight() {
        let paras = ParagraphBuilder.group([line("world", 300, 100, 400), line("Hello", 100, 101, 200)])
        XCTAssertEqual(paras.map { $0.text }, ["Hello world"])
    }

    func testTallerLineSplitsOffAsHeading() {
        var paras: [TextPara] = []
        paras.append(TextPara(box: PxRect(left: 100, top: 50, right: 400, bottom: 100), text: "Big Title", lineHeightPx: 44))
        for i in 0..<3 {
            paras.append(TextPara(box: PxRect(left: 100, top: 150 + i * 200, right: 900, bottom: 300 + i * 200),
                                  text: "Body text line one\nline two\nline three", lineHeightPx: 30))
        }
        let r = HeadingDetector.resolve(paras)
        XCTAssertTrue(r[0].heading)
        XCTAssertFalse(r[1].heading)
        XCTAssertEqual(r[1].text, "Body text line one line two line three")
    }

    func testFormulaFlaggedOnlyForNonHeadings() {
        let paras = [
            TextPara(box: PxRect(left: 0, top: 0, right: 800, bottom: 100), text: "Prose line one\nprose line two\nthree", lineHeightPx: 30),
            TextPara(box: PxRect(left: 0, top: 120, right: 300, bottom: 150), text: "a^2 + b^2 = c^2", lineHeightPx: 30),
        ]
        let r = HeadingDetector.resolve(paras)
        XCTAssertFalse(r[0].formula)
        XCTAssertTrue(r[1].formula)
    }
}

final class HeadingRuleTests: XCTestCase {
    private func body() -> [TextPara] {
        (0..<3).map { i in
            TextPara(box: PxRect(left: 100, top: 150 + i * 200, right: 900, bottom: 300 + i * 200),
                     text: "Body text line one\nline two\nline three", lineHeightPx: 30)
        }
    }
    private func short(_ text: String, lh: Int) -> TextPara {
        TextPara(box: PxRect(left: 100, top: 20, right: 400, bottom: 20 + lh), text: text, lineHeightPx: lh)
    }

    func testWeakSignalDoesNotPromoteFormulaLine() {
        let r = HeadingDetector.resolve([short("Energy: E = mc^2", lh: 33)] + body())
        XCTAssertFalse(r[0].heading)
        XCTAssertTrue(r[0].formula)
    }
    func testWeakSignalDoesNotPromoteSentence() {
        XCTAssertFalse(HeadingDetector.resolve([short("This ends a sentence.", lh: 33)] + body())[0].heading)
    }
    func testWeakSignalStillPromotesPlainShortTitle() {
        XCTAssertTrue(HeadingDetector.resolve([short("Short Title", lh: 33)] + body())[0].heading)
    }
    func testEqualsInShortJapaneseLabelStaysText() {
        let result = HeadingDetector.resolve([short("合計 = 三", lh: 30)] + body())
        XCTAssertFalse(result[0].formula)
    }
    func testStrongSignalOverridesFormulaAndSentence() {
        XCTAssertTrue(HeadingDetector.resolve([short("E = mc^2", lh: 50)] + body())[0].heading)
        XCTAssertTrue(HeadingDetector.resolve([short("Big sentence.", lh: 45)] + body())[0].heading)
    }
}
