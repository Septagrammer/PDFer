import UIKit
import XCTest
@testable import PDFer
@testable import PDFerCore

/// OCR with automatic language detection through the production PagePipeline.
final class LanguageOCRTests: XCTestCase {
    // Thresholds: measured CER (iOS 27 simulator) plus a small margin; see the LANG output.
    // Measured clean/scan: cs .038/.051, fi .028/.065, sv .020/.020, de 0/.023, es .016/.008, ro 0/.009,
    // ar .009/.009, fr .008/0; every other language 0/0. All 22 languages are detected, clean and scan.
    static let maxCER: [String: (clean: Double, scan: Double)] = {
        var m: [String: (clean: Double, scan: Double)] = [:]
        for c in ["ar","cs","da","de","en","es","fi","fr","hi","id","it","ja","ko","nl","pl","pt","ro","ru","sv","tr","uk","vi"] { m[c] = (0.02, 0.02) }
        m["cs"] = (0.06, 0.08); m["fi"] = (0.05, 0.09); m["sv"] = (0.04, 0.04); m["de"] = (0.02, 0.05); m["es"] = (0.04, 0.03)
        m["ro"] = (0.02, 0.03); m["ar"] = (0.03, 0.03); m["fr"] = (0.03, 0.02)
        return m
    }()
    static let mustDetectClean: Set<String> = Set(OCRLanguages.all.map { $0.code })
    static let mustDetectScan: Set<String> = Set(OCRLanguages.all.map { $0.code })

    private func measure(scan: Bool) async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        for e in LangFixtures.entries {
            guard OCRLanguages.supportedCodes.contains(e.code) else {
                print("LANG \(e.code) skipped (unsupported by Vision on this OS)"); continue
            }
            var pdf = LangFixtures.page(e.code, sentences: e.text, in: dir, name: "\(e.code).pdf")
            if scan { pdf = try await ScanSim.scan(pdf, in: dir, name: "\(e.code)-scan.pdf") }
            let r = try await LangFixtures.run(pdf, in: dir)
            var truth = e.text.joined(separator: " "), got = r.elements.plainText
            if e.code == "ja" { truth = truth.filter { !$0.isWhitespace }; got = got.filter { !$0.isWhitespace } }
            let cer = ScanSim.cer(truth, got)
            let det = r.languages.first ?? "none"
            let mode = scan ? "scan" : "clean"
            print(String(format: "LANG %@ %@ detected=%@ ok=%d cer=%.3f all=%@", e.code, mode, det,
                         det == e.code ? 1 : 0, cer, r.languages.joined(separator: "+")))
            if let max = Self.maxCER[e.code] {
                XCTAssertLessThanOrEqual(cer, scan ? max.scan : max.clean, "\(e.code) \(mode) cer; text: \(got)")
            }
            if (scan ? Self.mustDetectScan : Self.mustDetectClean).contains(e.code) {
                XCTAssertEqual(det, e.code, "\(e.code) \(mode) detection")
            }
        }
    }

    func testAllLanguagesClean() async throws { try await measure(scan: false) }
    func testAllLanguagesScan() async throws { try await measure(scan: true) }

    // MARK: mixed pages

    private func mixed(_ a: String, _ b: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let ea = LangFixtures.entry(a), eb = LangFixtures.entry(b)
        let pdf = ScanSim.pdf(in: dir, name: "mixed.pdf") {
            let y = ScanSim.para(ea.text.joined(separator: " "), x: 76, y: 110, w: 460, font: .systemFont(ofSize: 22)) + 40
            ScanSim.para(eb.text.joined(separator: " "), x: 76, y: y, w: 460, font: .systemFont(ofSize: 22))
        }
        let r = try await LangFixtures.run(pdf, in: dir)
        let text = r.elements.plainText
        print("LANG mixed \(a)+\(b) detected=\(r.languages.joined(separator: "+"))")
        XCTAssertTrue(r.languages.contains(a) && r.languages.contains(b), "detected \(r.languages)", file: file, line: line)
        for s in ea.text + eb.text {
            let sim = ScanSim.sim(LangFixtures.fold(s), in: LangFixtures.fold(text))
            XCTAssertGreaterThan(sim, 0.85, "'\(s)' not preserved (\(sim)) in: \(text)", file: file, line: line)
        }
    }

    func testMixedEnglishCzech() async throws { try await mixed("en", "cs") }
    func testMixedEnglishUkrainian() async throws { try await mixed("en", "uk") }

    // MARK: RTL columns

    func testArabicTwoColumnsReadRightToLeft() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let ar = LangFixtures.entry("ar")
        let right = [String](repeating: ar.text[0], count: 3).joined(separator: " ")
        let left = [String](repeating: ar.text[1], count: 4).joined(separator: " ")
        let pdf = ScanSim.pdf(in: dir, name: "ar2.pdf") {
            ScanSim.para(right, x: 330, y: 140, w: 232, font: LangFixtures.font("ar", 20), rtl: true)
            ScanSim.para(left, x: 50, y: 140, w: 232, font: LangFixtures.font("ar", 20), rtl: true)
        }
        let r = try await LangFixtures.run(pdf, in: dir)
        let t = ScanSim.texts(r.elements)
        print("LANG arabic-columns detected=\(r.languages) paras=\(t.count)")
        XCTAssertEqual(r.languages.first, "ar")
        let iRight = t.firstIndex { $0.contains("القراءة") || $0.contains("المريحة") }
        let iLeft = t.firstIndex { $0.contains("يتعلم") || $0.contains("الطلاب") }
        XCTAssertNotNil(iRight, "\(t)"); XCTAssertNotNil(iLeft, "\(t)")
        if let a = iRight, let b = iLeft { XCTAssertLessThan(a, b, "right column must come first: \(t)") }
    }

    // MARK: per-page check

    /// Page 1 is English (document language en); page 2 is Japanese and must be recognized anyway.
    func testForeignScriptPageRerunsWithAutoDetect() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let en = LangFixtures.entry("en"), ja = LangFixtures.entry("ja")
        let url = dir.appendingPathComponent("two.pdf")
        try UIGraphicsPDFRenderer(bounds: ScanSim.page).writePDF(to: url) { ctx in
            ctx.beginPage()
            var y: CGFloat = 110
            for s in en.text { y = ScanSim.para(s, x: 76, y: y, w: 460, font: .systemFont(ofSize: 22)) + 36 }
            ctx.beginPage()
            y = 110
            for s in ja.text { y = ScanSim.para(s, x: 76, y: y, w: 460, font: LangFixtures.font("ja", 22)) + 36 }
        }
        let r = try await LangFixtures.run(url, in: dir, pages: [0, 1])
        XCTAssertEqual(r.languages.first, "en")
        let got = r.elements.plainText.filter { !$0.isWhitespace }
        let truth = ja.text.joined().filter { !$0.isWhitespace }
        let cer = ScanSim.cer(truth, got)
        print(String(format: "LANG rerun en-doc/ja-page cer=%.3f got=%@ langs=%@", cer, got, r.languages.joined(separator: "+")))
        XCTAssertLessThan(cer, 0.3, got)
    }

    // MARK: headings

    private func headingPage(_ code: String, title: String, body: String, in dir: URL) -> URL {
        ScanSim.pdf(in: dir, name: "h-\(code).pdf") {
            let y = ScanSim.para(title, x: 76, y: 100, w: 460, font: LangFixtures.font(code, 34)) + 40
            ScanSim.para(body, x: 76, y: y, w: 460, font: LangFixtures.font(code, 18))
        }
    }

    func testJapaneseAndHindiTitlesAreHeadings() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        for (code, title) in [("ja", "第三章 概要"), ("hi", "अध्याय तीन परिचय")] {
            let e = LangFixtures.entry(code)
            let body = (e.text + e.text).joined(separator: code == "ja" ? "" : " ")
            let r = try await LangFixtures.run(headingPage(code, title: title, body: body, in: dir), in: dir)
            let headings = r.elements.compactMap { el -> String? in if case .heading(let t) = el { return t } else { return nil } }
            print("LANG heading \(code) headings=\(headings)")
            XCTAssertEqual(headings.count, 1, "\(code): \(r.elements)")
        }
    }
}
