import XCTest
@testable import PDFer

final class CzechNormalizerTests: XCTestCase {
    func n(_ s: String) -> String { OCREngine.normalizeCzech([s])[0] }

    func testPositive() {
        XCTAssertEqual(n("ťuk na dveře, d'ábel a l'ahký"), "ťuk na dveře, ďábel a ľahký")
        XCTAssertEqual(n("kuťátko č t'ukot"), "kuťátko č ťukot")
        XCTAssertEqual(n("ř d´ábel"), "ř ďábel")
        XCTAssertEqual(n("ř d`ábel d\u{2019}ábel d\u{02BC}ábel"), "ř ďábel ďábel ďábel")
    }

    func testNegativeEnglishUntouched() {
        for s in ["don't stop", "that'll do", "I'd say it'll work", "let's go", "he's here", "it's the 90's"] {
            XCTAssertEqual(n(s), s)
        }
    }

    func testEnglishLinesUntouchedEvenWithApostropheVowel() {
        // no Czech evidence in the batch -> nothing changes
        XCTAssertEqual(n("d'Artagnan and t'a"), "d'Artagnan and t'a")
    }

    func testMixedParagraph() {
        let out = OCREngine.normalizeCzech(["He said: don't worry, that'll pass.", "Řekl: t'ichý d'ům, we'll see."])
        XCTAssertEqual(out[0], "He said: don't worry, that'll pass.")
        XCTAssertEqual(out[1], "Řekl: ťichý ďům, we'll see.")
    }

    func testUppercase() {
        XCTAssertEqual(n("ŘEKA D'ÁBEL T'ÍCHO L'AHKÝ"), "ŘEKA ĎÁBEL ŤÍCHO ĽAHKÝ")
        XCTAssertEqual(n("Šla T'ina a D'ora"), "Šla Ťina a Ďora")
    }
}

/// All Czech diacritics through the production pipeline at 11/14/18pt, serif and sans,
/// clean and scan-degraded. Prints per-character recall and total CER.
final class CzechDiacriticsPipelineTests: XCTestCase {
    typealias S = ScanSim
    static let lower = "á é í ó ú ý č ď ě ň ř š ť ž ů"
    static let truthLines = [
        "Příliš žluťoučký kůň úpěl ďábelské ódy, ňader ředitel šťastný.",
        "Čtenář řekl: žádný ďábel, ťukot, ňuňat, všude úžas a ýmě.",
        "ŠŤASTNÝ ČLOVĚK ŘEKL: ŽÁDNÝ ĎÁBEL, ŇADRA, ŮDOLÍ, ÚŽAS, ÉRA, ÓDA, ÍŘE.",
    ]
    static let letters = Array("áéíóúýčďěňřšťžůÁÉÍÓÚÝČĎĚŇŘŠŤŽŮ")
    // Regression floors (measured minus margin), see the BENCH output.
    static let minTotalRecall = 0.72
    static let maxCer = 0.11

    func testAllDiacriticsAcrossSizesAndFonts() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        var hit = [Character: Int](), tot = [Character: Int]()
        var cerSum = 0.0, n = 0
        for (fontName, mk) in [("serif", { S.serif($0) }), ("sans", { S.sans($0) })] as [(String, (CGFloat) -> UIFont)] {
            for size in [11.0, 14.0, 18.0] as [CGFloat] {
                let clean = S.pdf(in: dir, name: "cz-\(fontName)-\(Int(size)).pdf") {
                    var y: CGFloat = 80
                    for l in Self.truthLines { y = S.para(l, x: 50, y: y, w: 520, font: mk(size)) + 14 }
                }
                let scan = try await S.scan(clean, in: dir, name: "cz-\(fontName)-\(Int(size))-scan.pdf")
                for (variant, url) in [("clean", clean), ("scan", scan)] {
                    let text = S.texts(try await S.layout(url, in: dir)).joined(separator: " ")
                    let truth = Self.truthLines.joined(separator: " ")
                    let cer = S.cer(truth, text)
                    cerSum += cer; n += 1
                    let flags = S.matchedFlags(truth, text)
                    for (i, ch) in Array(S.norm(truth)).enumerated() where Self.letters.contains(ch) {
                        tot[ch, default: 0] += 1; if flags[i] { hit[ch, default: 0] += 1 }
                    }
                    print(String(format: "BENCH czech %@-%d-%@ cer=%.3f", fontName, Int(size), variant, cer))
                }
            }
        }
        var th = 0, tt = 0
        for ch in Self.letters {
            let h = hit[ch] ?? 0, t = tot[ch] ?? 0; th += h; tt += t
            print(String(format: "BENCH czech recall %@=%.3f (%d/%d)", String(ch), t == 0 ? 0 : Double(h) / Double(t), h, t))
        }
        let recall = Double(th) / Double(max(tt, 1)), cer = cerSum / Double(max(n, 1))
        print(String(format: "BENCH czech total recall=%.3f cer=%.3f", recall, cer))
        XCTAssertGreaterThanOrEqual(recall, Self.minTotalRecall)
        XCTAssertLessThanOrEqual(cer, Self.maxCer)
    }
}
