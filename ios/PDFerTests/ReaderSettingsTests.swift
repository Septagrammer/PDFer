import XCTest
@testable import PDFer
@testable import PDFerCore

final class ReaderSettingsTests: XCTestCase {
    private func variant(_ q: OcrQuality, _ e: Bool) -> String { ReaderSettings(quality: q, enhance: e).ocrVariant }

    private var tag: String { OCRLanguages.cacheTag }

    func testExactFormat() {
        XCTAssertEqual(variant(.fast, true), "fast_e1_\(tag)_p2")
        XCTAssertEqual(variant(.fast, false), "fast_e0_\(tag)_p2")
        XCTAssertEqual(variant(.best, true), "best_e1_\(tag)_p2")
        XCTAssertEqual(variant(.best, false), "best_e0_\(tag)_p2")
    }
    func testLanguageSetIsPartOfTheKey() {
        let s = ReaderSettings()
        let old4 = s.ocrVariant(languages: ["en", "ru", "uk", "cs"])
        XCTAssertNotEqual(old4, s.ocrVariant(languages: OCRLanguages.all.map { $0.code }))
        XCTAssertNotEqual(old4, "fast_e1")   // key written before language sets existed
        XCTAssertEqual(s.ocrVariant(languages: ["cs", "en"]), s.ocrVariant(languages: ["en", "cs"]))
        XCTAssertNotEqual(s.ocrVariant(languages: ["en"]), s.ocrVariant(languages: ["en", "cs"]))
    }
    func testAllFourDistinct() {
        let set: Set<String> = [variant(.fast, true), variant(.fast, false), variant(.best, true), variant(.best, false)]
        XCTAssertEqual(set.count, 4)
    }
    func testIgnoresUnrelatedSettings() {
        let base = ReaderSettings(quality: .fast, enhance: true)
        var tweaked = base
        tweaked.fontSize = 42; tweaked.lineHeightMult = 2.0; tweaked.serif = false
        tweaked.theme = .dark; tweaked.justify = true
        XCTAssertEqual(base.ocrVariant, tweaked.ocrVariant)
    }
    func testDefaults() {
        let s = ReaderSettings()
        XCTAssertEqual(s.ocrVariant, "fast_e1_\(tag)_p2")
        XCTAssertEqual(s.theme, .light)
        XCTAssertFalse(s.justify)
    }
    @MainActor func testStoreRoundTripAndDefaults() {
        let suite = "pdfer.test.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SettingsStore(defaults: d).settings, ReaderSettings())
        let store = SettingsStore(defaults: d)
        var s = ReaderSettings()
        s.fontSize = 27; s.lineHeightMult = 1.8; s.serif = false; s.theme = .sepia
        s.quality = .best; s.enhance = false; s.justify = true
        store.update(s)
        XCTAssertEqual(SettingsStore(defaults: d).settings, s)
    }
}
