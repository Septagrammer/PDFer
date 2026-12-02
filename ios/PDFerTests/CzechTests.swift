import XCTest
@testable import PDFer
@testable import PDFerCore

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

/// Deterministic spell checker for tests: a fixed set of valid words.
final class FakeChecker: WordChecker {
    let valid: Set<String>
    private(set) var asked: [String] = []
    init(_ valid: [String]) { self.valid = Set(valid) }
    func isMisspelled(_ word: String) -> Bool { asked.append(word); return !valid.contains(word) }
}

final class CzechCandidatesTests: XCTestCase {
    func testSingleChangeCandidates() {
        XCTAssertEqual(Set(CzechCandidates.generate("dum", maxChanges: 1)), ["ďum", "dům", "dúm"])
        XCTAssertEqual(Set(CzechCandidates.generate("ne", maxChanges: 1)), ["ňe", "ně", "né"])
    }
    func testTwoChangesAndNeverMoreThanTwo() {
        let c = CzechCandidates.generate("tisic")      // t i s i c
        XCTAssertTrue(c.contains("tísíc"))             // 2 changes
        XCTAssertTrue(c.contains("tisíc"))             // 1 change
        XCTAssertFalse(c.contains("tísíč"))            // 3 changes
        XCTAssertFalse(c.contains("tisic"))            // the word itself is excluded
        XCTAssertEqual(c.count, Set(c).count, "no duplicates")
    }
    func testOnlyAddsMarksToExistingLetters() {
        for cand in CzechCandidates.generate("dabelske") {
            XCTAssertEqual(CzechReread.fold(cand), "dabelske")
        }
        // letters that already carry a mark are never changed or re-marked
        XCTAssertTrue(CzechCandidates.generate("šťastný", maxChanges: 2).allSatisfy { $0.hasPrefix("šť") })
    }
    func testUppercase() {
        XCTAssertTrue(CzechCandidates.generate("SŤASTNY", maxChanges: 2).contains("ŠŤASTNÝ"))
        XCTAssertTrue(CzechCandidates.generate("DABEL", maxChanges: 1).contains("ĎABEL"))
    }
    func testWordWithoutMappableLettersHasNoCandidates() {
        XCTAssertTrue(CzechCandidates.generate("kmh").isEmpty)
        XCTAssertTrue(CzechCandidates.generate("x1x").isEmpty)
    }
}

final class CzechRepairRuleTests: XCTestCase {
    func testNamesInNumericTableRowsKeepTheirSpelling() {
        XCTAssertFalse(CzechRepair.isCzechParagraph("Eliska Ostrava 5 21.40"))
        XCTAssertFalse(CzechRepair.isCzechParagraph("Sarka Praha 3 12.00"))
    }
    func testReplacesWhenExactlyOneCandidateIsValid() {
        let r = CzechRepair(checker: FakeChecker(["ďábelské", "šťastný"]))
        XCTAssertEqual(r.decide("dábelské"), "ďábelské")
        XCTAssertEqual(r.decide("štastný"), "šťastný")
        XCTAssertEqual(r.repair("To je dábelské a štastný."), "To je ďábelské a šťastný.")
    }
    func testAmbiguousIsLeftAlone() {
        // "mame" -> máme / maměř... two valid candidates: no guess
        let r = CzechRepair(checker: FakeChecker(["máme", "mamě"]))
        XCTAssertNil(r.decide("mame"))
    }
    func testNoValidCandidateIsLeftAlone() {
        let r = CzechRepair(checker: FakeChecker([]))
        XCTAssertNil(r.decide("zzzxq"))
        XCTAssertNil(r.decide("dabel"))
    }
    func testCorrectWordsAreNeverTouched() {
        // "dum" is valid AND "dům" is valid: the valid word stays
        let c = FakeChecker(["dum", "dům"])
        let r = CzechRepair(checker: c)
        XCTAssertNil(r.decide("dum"))
        XCTAssertEqual(c.asked, ["dum"], "no candidates are checked for a correct word")
    }
    func testDigitsApostrophesAndShortWordsUntouched() {
        let r = CzechRepair(checker: FakeChecker(["ďábel", "tě"]))
        XCTAssertEqual(r.repair("dabel2 3dabel d'abel te dabel"), "dabel2 3dabel d'abel te ďábel")
        XCTAssertNil(r.decide("te"), "words shorter than 3 letters are skipped")
    }
    func testAllCapsWordsAreCheckedInLowercase() {
        let c = FakeChecker(["šťastný", "ďábel"])
        let r = CzechRepair(checker: c)
        XCTAssertEqual(r.decide("SŤASTNÝ"), "ŠŤASTNÝ")
        XCTAssertEqual(r.decide("DABEL"), "ĎÁBEL")
        XCTAssertNil(r.decide("USA"), "3-letter all-caps words are treated as acronyms")
        XCTAssertNil(r.decide("PDF"))
        XCTAssertTrue(c.asked.allSatisfy { $0 == $0.lowercased() })
    }
    func testDecisionsAreCached() {
        let c = FakeChecker(["ďábel"])
        let r = CzechRepair(checker: c)
        _ = r.decide("dabel"); let n = c.asked.count
        _ = r.decide("dabel"); _ = r.decide("dabel")
        XCTAssertEqual(c.asked.count, n)
        XCTAssertEqual(r.cachedDecisions, 1)
    }
    func testNonCzechParagraphsAreSkipped() {
        let r = CzechRepair(checker: FakeChecker(["ďábel", "dábel"].filter { $0 == "ďábel" }))
        let en = TextPara(box: PxRect(left: 0, top: 0, right: 10, bottom: 10),
                          text: "The reader sees this English paragraph about the dabel and nothing else here.")
        let cs = TextPara(box: en.box, text: "Čtenář řekl, že ten dabel byl velmi zlý a hrozný, ale také docela šťastný.")
        let out = r.repair([en, cs])
        XCTAssertEqual(out[0].text, en.text)
        XCTAssertTrue(out[1].text.contains("ďábel"))
    }
    func testSystemLanguageLookupAcceptsCommonIdentifiers() {
        XCTAssertEqual(SystemWordChecker.czechLanguage(in: ["en_US", "cs_CZ"]), "cs_CZ")
        XCTAssertEqual(SystemWordChecker.czechLanguage(in: ["cs", "cs_CZ"]), "cs")
        XCTAssertNil(SystemWordChecker.czechLanguage(in: ["en_US", "csb_PL"]))
    }
}

final class CzechRereadMergeTests: XCTestCase {
    func line(_ t: String, _ c: Float, x: Int = 10, y: Int = 10) -> OCRLine {
        OCRLine(box: PxRect(left: x, top: y, right: x + 200, bottom: y + 20), text: t, confidence: c)
    }
    func testMoreDiacriticsWinWhenTextsAgreeAfterFolding() {
        let m = CzechReread.merge(base: [line("dabelské štastný", 0.9)], upscaled: [line("ďábelské šťastný", 0.5)])
        XCTAssertEqual(m[0].text, "ďábelské šťastný")
    }
    func testBaseKeptWhenItHasMoreDiacritics() {
        let m = CzechReread.merge(base: [line("ďábelské", 0.5)], upscaled: [line("dabelske", 0.99)])
        XCTAssertEqual(m[0].text, "ďábelské")
    }
    func testEqualDiacriticsHigherConfidenceThenBase() {
        XCTAssertEqual(CzechReread.merge(base: [line("tukot", 0.5)], upscaled: [line("tukot", 0.9)])[0].confidence, 0.9)
        XCTAssertEqual(CzechReread.merge(base: [line("Tukot", 0.8)], upscaled: [line("tukot", 0.8)])[0].text, "Tukot")
    }
    func testDifferentTextNeedsConfidenceMargin() {
        XCTAssertEqual(CzechReread.merge(base: [line("alpha", 0.60)], upscaled: [line("alpba", 0.65)])[0].text, "alpha")
        XCTAssertEqual(CzechReread.merge(base: [line("alpba", 0.60)], upscaled: [line("alpha", 0.75)])[0].text, "alpha")
    }
    func testUnpairedLinesAndOrder() {
        let base = [line("one", 0.9, y: 10), line("two", 0.9, y: 100)]
        let up = [line("zzz", 1, y: 500)]
        XCTAssertEqual(CzechReread.merge(base: base, upscaled: up).map { $0.text }, ["one", "two"])
    }
    func testPairsByGeometryNotIndex() {
        let base = [line("a1", 0.9, y: 10), line("b2", 0.9, y: 100)]
        let up = [line("b2", 0.9, y: 101), line("ď1", 0.9, y: 11)]
        let m = CzechReread.merge(base: base, upscaled: up)
        XCTAssertEqual(m.map { $0.text }, ["a1", "b2"])      // "a1" vs "ď1": fold equal, more marks wins
        XCTAssertEqual(CzechReread.merge(base: [line("d1", 0.9, y: 10)], upscaled: [line("ď1", 0.9, y: 11)])[0].text, "ď1")
    }
    func testUnsharpAndPrepareKeepGeometry() {
        let img = PixelImage.render(width: 40, height: 30) { _ in }
        let (up, f) = CzechReread.prepare(img, .x2sharp)
        XCTAssertEqual(f, 2); XCTAssertEqual(up.width, 80); XCTAssertEqual(up.height, 60)
        XCTAssertEqual(CzechReread.prepare(img, .off).1, 1)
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

    struct Result {
        var recall: Double, cer: Double, secPerPage: Double
        var perLetter: [Character: Double]
    }

    /// Runs all 12 pages (2 fonts x 3 sizes x clean/scan) with the given Czech options.
    func measure(_ upscale: CzechUpscale, dictionary: Bool, dir: URL, pdfs: [(String, URL)]) async throws -> Result {
        let (savedU, savedD) = (CzechOptions.upscale, CzechOptions.dictionary)
        CzechOptions.upscale = upscale; CzechOptions.dictionary = dictionary
        defer { CzechOptions.upscale = savedU; CzechOptions.dictionary = savedD }
        var hit = [Character: Int](), tot = [Character: Int]()
        var cerSum = 0.0, n = 0
        let truth = Self.truthLines.joined(separator: " ")
        let t0 = Date()
        for (name, url) in pdfs {
            let text = S.texts(try await S.layout(url, in: dir)).joined(separator: " ")
            let cer = S.cer(truth, text)
            cerSum += cer; n += 1
            let flags = S.matchedFlags(truth, text)
            for (i, ch) in Array(S.norm(truth)).enumerated() where Self.letters.contains(ch) {
                tot[ch, default: 0] += 1; if flags[i] { hit[ch, default: 0] += 1 }
            }
            print(String(format: "BENCH czech %@ %@+%@ cer=%.3f", name, upscale.rawValue, dictionary ? "dict" : "nodict", cer))
        }
        let secs = Date().timeIntervalSince(t0) / Double(max(n, 1))
        var perLetter = [Character: Double]()
        var th = 0, tt = 0
        for ch in Self.letters { th += hit[ch] ?? 0; tt += tot[ch] ?? 0; perLetter[ch] = Double(hit[ch] ?? 0) / Double(max(tot[ch] ?? 0, 1)) }
        return Result(recall: Double(th) / Double(max(tt, 1)), cer: cerSum / Double(max(n, 1)), secPerPage: secs, perLetter: perLetter)
    }

    func buildPDFs(_ dir: URL) async throws -> [(String, URL)] {
        var out: [(String, URL)] = []
        for (fontName, mk) in [("serif", { S.serif($0) }), ("sans", { S.sans($0) })] as [(String, (CGFloat) -> UIFont)] {
            for size in [11.0, 14.0, 18.0] as [CGFloat] {
                let clean = S.pdf(in: dir, name: "cz-\(fontName)-\(Int(size)).pdf") {
                    var y: CGFloat = 80
                    for l in Self.truthLines { y = S.para(l, x: 50, y: y, w: 520, font: mk(size)) + 14 }
                }
                let scan = try await S.scan(clean, in: dir, name: "cz-\(fontName)-\(Int(size))-scan.pdf")
                out += [("\(fontName)-\(Int(size))-clean", clean), ("\(fontName)-\(Int(size))-scan", scan)]
            }
        }
        return out
    }

    func report(_ label: String, _ r: Result) {
        print(String(format: "BENCH czech %@ total recall=%.3f cer=%.4f sec/page=%.2f", label, r.recall, r.cer, r.secPerPage))
        print("BENCH czech \(label) perLetter " + Self.letters.map { "\($0)=" + String(format: "%.2f", r.perLetter[$0] ?? 0) }.joined(separator: " "))
    }

    /// Production configuration: must stay above the floors.
    func testAllDiacriticsAcrossSizesAndFonts() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let pdfs = try await buildPDFs(dir)
        let r = try await measure(CzechOptions.upscale, dictionary: CzechOptions.dictionary, dir: dir, pdfs: pdfs)
        report("production", r)
        XCTAssertGreaterThanOrEqual(r.recall, Self.minTotalRecall)
        XCTAssertLessThanOrEqual(r.cer, Self.maxCer)
    }

    /// Comparison of every variant (A1 alone, A2 alone, combined) against the baseline.
    func testVariantComparison() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let pdfs = try await buildPDFs(dir)
        print("BENCH czech spell cs available=\(SystemWordChecker.make() != nil) languages=\(UITextChecker.availableLanguages.filter { $0.hasPrefix("cs") })")
        for (label, up, dict) in [("baseline", CzechUpscale.off, false), ("dict-only", .off, true),
                                  ("x2", .x2, false), ("x15sharp", .x15sharp, false),
                                  ("x2+dict", .x2, true), ("x15sharp+dict", .x15sharp, true)] {
            report(label, try await measure(up, dictionary: dict, dir: dir, pdfs: pdfs))
        }
    }
}
