import XCTest
@testable import PDFer

final class ReaderSettingsTests: XCTestCase {
    private func variant(_ q: OcrQuality, _ e: Bool) -> String { ReaderSettings(quality: q, enhance: e).ocrVariant }

    func testExactFormat() {
        XCTAssertEqual(variant(.fast, true), "fast_e1")
        XCTAssertEqual(variant(.fast, false), "fast_e0")
        XCTAssertEqual(variant(.best, true), "best_e1")
        XCTAssertEqual(variant(.best, false), "best_e0")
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
        XCTAssertEqual(s.ocrVariant, "fast_e1")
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
