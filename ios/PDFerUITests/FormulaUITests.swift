import UIKit
import XCTest

/// A page with a simple formula (stays text) and a stacked fraction (becomes an image), in the
/// Light, Dark and Sepia themes. Screenshots go to PDFER_SHOTS_DIR when set.
final class FormulaUITests: XCTestCase {
    static let dir = "/tmp/pdfer-uitest-formula"
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        app = XCUIApplication()
    }

    static func writePDF() -> String {
        let path = dir + "/formulas.pdf"
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        let serif = UIFont(name: "TimesNewRomanPSMT", size: 16) ?? .systemFont(ofSize: 16)
        let body = UIFont(name: "TimesNewRomanPSMT", size: 13) ?? .systemFont(ofSize: 13)
        func draw(_ s: String, _ r: CGRect, _ f: UIFont) {
            (s as NSString).draw(in: r, withAttributes: [.font: f, .foregroundColor: UIColor.black])
        }
        try? renderer.writePDF(to: URL(fileURLWithPath: path)) { ctx in
            ctx.beginPage()
            draw("The following expressions appear in the text of this chapter and are discussed in turn below, one after the other, in the order given.",
                 CGRect(x: 72, y: 90, width: 468, height: 60), body)
            draw("E = mc^2", CGRect(x: 72, y: 170, width: 300, height: 24), serif)
            // stacked fraction: (a + b) over 2
            draw("a + b", CGRect(x: 80, y: 230, width: 80, height: 24), serif)
            UIColor.black.setStroke()
            let bar = UIBezierPath(); bar.move(to: CGPoint(x: 72, y: 254)); bar.addLine(to: CGPoint(x: 150, y: 254))
            bar.lineWidth = 0.8; bar.stroke()
            draw("2", CGRect(x: 106, y: 257, width: 30, height: 24), serif)
            draw("Both are used again in the closing section, where the stacked form is easier to read than the inline one.",
                 CGRect(x: 72, y: 310, width: 468, height: 60), body)
        }
        return path
    }

    func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let d = ProcessInfo.processInfo.environment["PDFER_SHOTS_DIR"] {
            try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: d + "/\(name).png"))
        }
    }

    func run(theme: String) {
        app.launchArguments = ["-uiTestReset", "-uiTestImport", Self.writePDF(), "-theme", theme]
        app.launch()
        XCTAssertTrue(app.staticTexts["pageIndicator"].waitForExistence(timeout: 90), "reader did not open")
        // the stacked fraction is an image labelled with its recognized text
        let image = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "formula.image", "/ 2"
        )).firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 90), "formula image missing")
        XCTAssertFalse(image.label.isEmpty, "alt text is the accessibility label")
        // The inline equation is accessible even when low OCR confidence calls for a crop.
        let simple = app.descendants(matching: .any).matching(NSPredicate(
            format: "(identifier == %@ OR identifier == %@) AND label CONTAINS %@",
            "formula.text", "formula.image", "="
        )).firstMatch
        XCTAssertTrue(simple.waitForExistence(timeout: 10), "inline equation missing")
        XCTAssertGreaterThan(image.frame.height, 10)
        XCTAssertLessThan(image.frame.height, 120, "image is scaled to the text size, not full size")
        shot("formula-\(theme)")
        app.terminate()
    }

    func testLight() { run(theme: "light") }
    func testDark() { run(theme: "dark") }
    func testSepia() { run(theme: "sepia") }
}
