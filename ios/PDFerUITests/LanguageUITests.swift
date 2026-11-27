import UIKit
import XCTest

/// Arabic (RTL), Japanese and Hindi pages through the real app: the reader renders them and the
/// settings sheet shows the detected language. Screenshots go to PDFER_SHOTS_DIR when set.
final class LanguageUITests: XCTestCase {
    static let dir = "/tmp/pdfer-uitest-lang"
    var app: XCUIApplication!

    struct Case { let code: String; let name: String; let font: String; let rtl: Bool; let text: [String]; let probe: String }
    static let cases = [
        Case(code: "ar", name: "Arabic", font: "GeezaPro", rtl: true,
             text: ["القراءة المريحة مهمة جدا للوثائق الطويلة على شاشة الهاتف الصغيرة.", "يتعلم الطلاب في المكتبة كل يوم بهدوء وصبر."], probe: "القراءة"),
        Case(code: "ja", name: "Japanese", font: "HiraginoSans-W3", rtl: false,
             text: ["小さな画面で長い文書を読むのは疲れます。", "学生たちは毎日図書館で静かに勉強しています。"], probe: "文書"),
        Case(code: "hi", name: "Hindi", font: "KohinoorDevanagari-Regular", rtl: false,
             text: ["छोटी स्क्रीन पर लंबे दस्तावेज़ पढ़ना थकाऊ होता है।", "पुस्तकालय में छात्र हर दिन शांति से सीखते हैं।"], probe: "स्क्रीन"),
    ]

    override func setUp() {
        continueAfterFailure = false
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        app = XCUIApplication()
    }

    static func writePDF(_ c: Case) -> String {
        let path = dir + "/\(c.code).pdf"
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        try? renderer.writePDF(to: URL(fileURLWithPath: path)) { ctx in
            ctx.beginPage()
            var y: CGFloat = 110
            for s in c.text {
                let p = NSMutableParagraphStyle()
                if c.rtl { p.baseWritingDirection = .rightToLeft; p.alignment = .right }
                let f = UIFont(name: c.font, size: 22) ?? .systemFont(ofSize: 22)
                let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.black, .paragraphStyle: p]
                let h = ceil((s as NSString).boundingRect(with: CGSize(width: 460, height: 1000), options: .usesLineFragmentOrigin, attributes: a, context: nil).height)
                (s as NSString).draw(in: CGRect(x: 76, y: y, width: 460, height: h + 2), withAttributes: a)
                y += h + 36
            }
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

    func run(_ c: Case, justify: Bool) {
        app.launchArguments = ["-uiTestReset", "-uiTestImport", Self.writePDF(c)] + (justify ? ["-justify", "YES"] : [])
        app.launch()
        let indicator = app.staticTexts["pageIndicator"]
        XCTAssertTrue(indicator.waitForExistence(timeout: 90))
        let para = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", c.probe)).firstMatch
        XCTAssertTrue(para.waitForExistence(timeout: 90), "\(c.name) text missing")
        let suffix = justify ? "-justify" : ""
        shot("lang-\(c.code)-reader\(suffix)")

        app.buttons["Text settings"].tap()
        let detected = app.staticTexts["detectedLanguage"]
        XCTAssertTrue(detected.waitForExistence(timeout: 10) || { app.swipeUp(); return detected.waitForExistence(timeout: 5) }())
        app.swipeUp()
        XCTAssertEqual(detected.label, "Detected language: \(c.name)")
        shot("lang-\(c.code)-settings\(suffix)")
        app.buttons["Done"].tap()
        app.terminate()
    }

    func testArabicRTL() { run(Self.cases[0], justify: false); run(Self.cases[0], justify: true) }
    func testJapanese() { run(Self.cases[1], justify: false) }
    func testHindi() { run(Self.cases[2], justify: false) }
}
