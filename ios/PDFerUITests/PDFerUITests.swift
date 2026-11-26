import UIKit
import XCTest

/// Drives the real app on a simulator. The app is seeded through DEBUG-only launch hooks
/// (-uiTestReset / -uiTestImport / -uiTestInbox) that call the production import path.
final class PDFerUITests: XCTestCase {
    static let dir = "/tmp/pdfer-uitest"
    static let fixture = dir + "/Fixture.pdf"
    static let bad = dir + "/Broken.pdf"
    var app: XCUIApplication!

    // MARK: fixture

    override class func setUp() {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        writeFixture(to: fixture)
        try? "this is not a pdf".write(toFile: bad, atomically: true, encoding: .utf8)
    }

    /// 3 pages. Page 1: heading, two columns (EN | CS+UK+RU), a formula line, a gray figure.
    /// Page 2: plain text. Page 3: a unique search word.
    static func writeFixture(to path: String) {
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: rect)
        func draw(_ s: String, _ r: CGRect, size: CGFloat, bold: Bool = false, center: Bool = false) {
            let p = NSMutableParagraphStyle(); p.alignment = center ? .center : .left
            let f = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
            (s as NSString).draw(in: r, withAttributes: [.font: f, .foregroundColor: UIColor.black, .paragraphStyle: p])
        }
        try? renderer.writePDF(to: URL(fileURLWithPath: path)) { ctx in
            ctx.beginPage()
            draw("Reflow Reading Study", CGRect(x: 40, y: 50, width: 532, height: 44), size: 32, bold: true, center: true)
            let en = "The quick brown fox jumps over the lazy dog while reading scanned documents on a small screen is tiresome when the page must be pinched and panned. A reflowed view fixes this by rewrapping the recognized text."
            draw(en, CGRect(x: 50, y: 150, width: 240, height: 200), size: 14)
            draw("a^2 + b^2 = c^2", CGRect(x: 50, y: 360, width: 240, height: 24), size: 16)
            UIColor(white: 0.55, alpha: 1).setFill()
            UIBezierPath(rect: CGRect(x: 50, y: 440, width: 240, height: 200)).fill()
            let cs = "Příliš žluťoučký kůň úpěl ďábelské ódy a čtenář čte pomalu dál."
            let uk = "Все чудово у цьому місті, тому що тут тихо і спокійно щодня."
            let ru = "Съешь ещё этих мягких французских булок да выпей чаю."
            draw(cs, CGRect(x: 322, y: 150, width: 240, height: 70), size: 14)
            draw(uk, CGRect(x: 322, y: 250, width: 240, height: 70), size: 14)
            draw(ru, CGRect(x: 322, y: 350, width: 240, height: 70), size: 14)

            ctx.beginPage()
            draw("Second page", CGRect(x: 50, y: 60, width: 500, height: 40), size: 30, bold: true)
            draw("This page is about reading comfort. Larger type and calm spacing make long documents easier to follow, especially on a phone in dim light.",
                 CGRect(x: 50, y: 140, width: 500, height: 120), size: 18)

            ctx.beginPage()
            draw("Third section", CGRect(x: 50, y: 60, width: 500, height: 40), size: 30, bold: true)
            draw("The unique search word is marmalade and it appears only on this page of the document.",
                 CGRect(x: 50, y: 140, width: 500, height: 120), size: 18)
        }
    }

    // MARK: helpers

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    func launch(import path: String? = PDFerUITests.fixture, reset: Bool = true, extra: [String] = []) {
        var args = extra
        if reset { args.append("-uiTestReset") }
        if let path { args += ["-uiTestImport", path] }
        app.launchArguments = args
        app.launch()
    }

    var indicator: XCUIElement { app.staticTexts["pageIndicator"] }

    func text(_ s: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", s)).firstMatch
    }

    func waitForReader(_ page: String = "1/3", timeout: TimeInterval = 60) {
        XCTAssertTrue(indicator.waitForExistence(timeout: timeout), "reader did not open")
        XCTAssertTrue(waitFor(indicator, "label", page, timeout: 10), "indicator: \(indicator.label)")
    }

    @discardableResult
    func waitFor(_ el: XCUIElement, _ keyPath: String, _ value: String, timeout: TimeInterval) -> Bool {
        let p = NSPredicate(format: "%K == %@", keyPath, value)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: el)], timeout: timeout) == .completed
    }

    func expectText(_ s: String, timeout: TimeInterval = 60, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(text(s).waitForExistence(timeout: timeout), "missing text '\(s)'", file: file, line: line)
    }

    func goBack() {
        app.buttons["Back"].tap()
        XCTAssertTrue(app.navigationBars["PDFer"].waitForExistence(timeout: 10))
    }

    func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let d = ProcessInfo.processInfo.environment["PDFER_SHOTS_DIR"] {
            try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: d + "/\(name).png"))
        }
    }

    /// Form rows span the full width; the actual switch sits at the trailing edge.
    func tapSwitch(_ sw: XCUIElement) {
        XCTAssertTrue(sw.waitForExistence(timeout: 5))
        sw.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    func openSettings() {
        app.buttons["Text settings"].tap()
        XCTAssertTrue(app.navigationBars["Text settings"].waitForExistence(timeout: 5))
    }

    // MARK: scenarios

    func testEmptyLibrary() {
        launch(import: nil)
        XCTAssertTrue(text("No documents yet").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Open PDF"].exists)
    }

    func testImportShowsRecognizedTextAndNavigates() {
        launch()
        waitForReader()
        expectText("quick brown fox")            // left column
        expectText("Reflow Reading Study")       // heading
        shot("reader-light")
        XCTAssertTrue(text("Příliš").waitForExistence(timeout: 5) || text("Prilis").exists)
        XCTAssertTrue(text("чудово").exists || text("чудово").waitForExistence(timeout: 5))
        XCTAssertTrue(text("Съешь").exists || text("Съешь").waitForExistence(timeout: 5))
        // Ragged line ends of the right column must not be clipped by the column band.
        expectText("pomalu dál", timeout: 5)
        expectText("выпей чаю", timeout: 5)

        app.buttons["Next"].tap()
        waitForReader("2/3")
        expectText("reading comfort")
        app.buttons["Next"].tap()
        waitForReader("3/3")
        expectText("marmalade")
        XCTAssertFalse(app.buttons["Next"].isEnabled)
        app.buttons["Previous"].tap()
        waitForReader("2/3")
        expectText("reading comfort")

        // Slider commits on release.
        app.sliders["pageSlider"].adjust(toNormalizedSliderPosition: 1.0)
        waitForReader("3/3", timeout: 20)
        expectText("marmalade")
        app.sliders["pageSlider"].adjust(toNormalizedSliderPosition: 0.0)
        waitForReader("1/3", timeout: 20)
        expectText("quick brown fox")
    }

    func testSearchHighlightAndClearOnPaging() {
        launch()
        XCTAssertTrue(indicator.waitForExistence(timeout: 60))
        app.buttons["Search"].tap()
        let field = app.textFields["searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("marmalade\n")
        // Progress while pages are read, then results.
        let progress = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reading pages'")).firstMatch
        let hit = app.staticTexts["Page 3"]
        XCTAssertTrue(progress.waitForExistence(timeout: 3) || hit.waitForExistence(timeout: 60), "no progress or result")
        XCTAssertTrue(hit.waitForExistence(timeout: 90), "no hit on page 3")
        XCTAssertFalse(app.staticTexts["Page 1"].exists)
        shot("search-results")
        hit.tap()
        waitForReader("3/3")
        expectText("marmalade")
        XCTAssertTrue(app.staticTexts.matching(identifier: "paragraph.highlighted").firstMatch.waitForExistence(timeout: 10),
                      "match not highlighted")
        app.buttons["Previous"].tap()
        waitForReader("2/3")
        expectText("reading comfort")
        XCTAssertFalse(app.staticTexts.matching(identifier: "paragraph.highlighted").firstMatch.exists,
                       "highlight must clear on manual paging")
        // No matches case.
        app.buttons["Search"].tap()
        let f2 = app.textFields["searchField"]
        f2.tap(); f2.typeText("qqzzxx\n")
        XCTAssertTrue(text("No matches").waitForExistence(timeout: 60))
    }

    func testSettingsChangeTextAndPersistAcrossRelaunch() {
        launch()
        waitForReader()
        expectText("quick brown fox")
        let para = app.staticTexts.matching(identifier: "paragraph").firstMatch
        XCTAssertTrue(para.waitForExistence(timeout: 10))
        let before = para.frame.height

        openSettings()
        app.sliders["fontSizeSlider"].adjust(toNormalizedSliderPosition: 0.9)
        app.buttons["Dark"].tap()
        tapSwitch(app.switches["Serif font"])
        tapSwitch(app.switches["Justify text"])
        shot("settings-sheet")
        app.buttons["Done"].tap()
        let summary = { self.indicator.value as? String ?? "" }
        let s1 = summary()
        XCTAssertTrue(s1.contains("theme=dark"), s1)
        XCTAssertTrue(s1.contains("serif=false"), s1)
        XCTAssertTrue(s1.contains("justify=true"), s1)
        let font = Int(s1.components(separatedBy: "font=")[1].components(separatedBy: " ")[0]) ?? 0
        XCTAssertGreaterThan(font, 25, s1)
        let after = app.staticTexts.matching(identifier: "paragraph").firstMatch.frame.height
        XCTAssertGreaterThan(after, before, "text view did not grow with font size")
        shot("reader-dark")

        // Quality + enhance re-run OCR and still show text.
        openSettings()
        app.buttons["Best"].tap()
        tapSwitch(app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Enhance scan'")).firstMatch)
        app.buttons["Done"].tap()
        let s2 = summary()
        XCTAssertTrue(s2.contains("quality=best") && s2.contains("enhance=false"), s2)
        expectText("quick brown fox")

        // Persist across relaunch (no reset, no import).
        app.terminate()
        launch(import: nil, reset: false)
        XCTAssertTrue(app.buttons["Open PDF"].waitForExistence(timeout: 10))
        app.staticTexts["Fixture"].tap()
        XCTAssertTrue(indicator.waitForExistence(timeout: 60))
        XCTAssertEqual(indicator.value as? String, s2)
    }

    func testOriginalPageOverlay() {
        launch()
        waitForReader()
        app.buttons["View original"].tap()
        let img = app.images["Original page"]
        XCTAssertTrue(img.waitForExistence(timeout: 30))
        shot("original-view")
        img.doubleTap()
        img.pinch(withScale: 2.0, velocity: 1.0)
        XCTAssertTrue(img.exists)
        app.buttons["Close"].tap()
        XCTAssertTrue(indicator.waitForExistence(timeout: 5))
        XCTAssertFalse(app.images["Original page"].exists)
    }

    func testLastPagePersistsAndLibraryRow() {
        launch()
        waitForReader()
        app.buttons["Next"].tap()
        waitForReader("2/3")
        expectText("reading comfort")
        Thread.sleep(forTimeInterval: 1.5)    // let the progress write finish
        goBack()
        XCTAssertTrue(text("last read p.2").waitForExistence(timeout: 5))
        shot("library")
        app.terminate()
        launch(import: nil, reset: false)
        XCTAssertTrue(text("last read p.2").waitForExistence(timeout: 10))
        app.staticTexts["Fixture"].tap()
        waitForReader("2/3")
    }

    func testDeleteCancelThenConfirm() {
        launch()
        waitForReader()
        goBack()
        app.buttons["Delete"].tap()
        let alert = app.alerts["Delete PDF?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Fixture"].exists)
        app.buttons["Delete"].tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Delete"].tap()
        XCTAssertTrue(text("No documents yet").waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Fixture"].exists)
        // Stays deleted after relaunch.
        app.terminate()
        launch(import: nil, reset: false)
        XCTAssertTrue(text("No documents yet").waitForExistence(timeout: 10))
    }

    func testInvalidFileShowsErrorAndNoEntry() {
        launch(import: PDFerUITests.bad)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 20))
        XCTAssertTrue(alert.label.hasPrefix("Couldn"), alert.label)
        alert.buttons["OK"].tap()
        XCTAssertTrue(text("No documents yet").waitForExistence(timeout: 5))
        XCTAssertFalse(indicator.exists)
    }

    func testOpenInInboxIsImportedAndInboxCopyRemoved() {
        let status = PDFerUITests.dir + "/inbox-status.txt"
        try? FileManager.default.removeItem(atPath: status)
        launch(import: nil, extra: ["-uiTestInbox", PDFerUITests.fixture, "-uiTestStatus", status])
        waitForReader()
        expectText("quick brown fox")
        XCTAssertEqual(try? String(contentsOfFile: status, encoding: .utf8), "removed")
        // The same Inbox path also cleans up after a failed import.
        let badStatus = PDFerUITests.dir + "/inbox-bad-status.txt"
        try? FileManager.default.removeItem(atPath: badStatus)
        app.terminate()
        launch(import: nil, reset: false, extra: ["-uiTestInbox", PDFerUITests.bad, "-uiTestStatus", badStatus])
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(try? String(contentsOfFile: badStatus, encoding: .utf8), "removed")
    }

    func testLandscapeKeepsPageAndAccessibilityTypeWorks() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        waitForReader()
        expectText("quick brown fox")
        app.buttons["Next"].tap()
        waitForReader("2/3")
        expectText("reading comfort")
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(indicator.label, "2/3")
        expectText("reading comfort", timeout: 10)
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(indicator.label, "2/3")
        goBack()
        XCTAssertTrue(app.staticTexts["Fixture"].exists)
    }

    /// Justify must only widen word gaps (never letter gaps); inspect the screenshots.
    func testJustifyScreenshots() {
        for (name, serif, size) in [("reader-justify-serif", "YES", "32"), ("reader-justify-sans", "NO", "32"),
                                    ("reader-justify-14", "YES", "14")] {
            launch(extra: ["-font_size", size, "-justify", "YES", "-serif", serif])
            waitForReader()
            expectText("quick brown fox")
            XCTAssertTrue((indicator.value as? String ?? "").contains("justify=true font=\(size)".replacingOccurrences(of: "justify=true font=", with: "font=")) ||
                          (indicator.value as? String ?? "").contains("font=\(size)"))
            shot(name)
            app.terminate()
        }
    }
}
