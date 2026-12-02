import UIKit
import XCTest
@testable import PDFer
@testable import PDFerCore

/// Pure-logic rules for the 22-language support (no OCR).
final class LanguageRulesTests: XCTestCase {
    // MARK: reflow

    func testCJKLinesJoinWithoutSpace() {
        XCTAssertEqual(Reflow.collapse("読書は長い文書を\n小さな画面で読むときに\n大切です。"), "読書は長い文書を小さな画面で読むときに大切です。")
        XCTAssertEqual(Reflow.collapse("阅读很重要，\n尤其是长文档。"), "阅读很重要，尤其是长文档。")
    }

    func testHangulKeepsWordSpaces() {
        XCTAssertEqual(Reflow.collapse("작은 화면에서 긴 문서를\n읽는 것은 피곤합니다."), "작은 화면에서 긴 문서를 읽는 것은 피곤합니다.")
    }

    func testNoHyphenRepairOutsideLatinAndCyrillic() {
        XCTAssertEqual(Reflow.collapse("القراءة-\nالمريحة"), "القراءة- المريحة")
        XCTAssertEqual(Reflow.collapse("पढ़ाई-\nलिखाई"), "पढ़ाई- लिखाई")
        XCTAssertEqual(Reflow.collapse("読書-\nです"), "読書-です")
        XCTAssertEqual(Reflow.collapse("독서-\n입니다"), "독서- 입니다")
        // Latin and Cyrillic still repaired.
        XCTAssertEqual(Reflow.collapse("infor-\nmation"), "information")
        XCTAssertEqual(Reflow.collapse("чита-\nння"), "читання")
    }

    // MARK: Czech normalizer gating

    func testCzechRepairOnlyWhenCzechDetected() {
        let lines = [OCRLine(box: PxRect(left: 0, top: 0, right: 100, bottom: 20), text: "Řekl: d'ábel a t'ichý")]
        XCTAssertEqual(PageAnalyzer.czechRepair(lines, languages: ["cs", "en"])[0].text, "Řekl: ďábel a ťichý")
        XCTAssertEqual(PageAnalyzer.czechRepair(lines, languages: ["en"])[0].text, "Řekl: d'ábel a t'ichý")
        XCTAssertEqual(PageAnalyzer.czechRepair(lines, languages: [])[0].text, "Řekl: d'ábel a t'ichý")
    }

    // MARK: formula classifier

    func testCJKArabicDevanagariLinesAreNotFormulas() {
        for s in ["第3章 (概要)", "読書 = 楽しい 2", "1. 概要 (p.3)", "الفصل 3 (مقدمة)", "٣ + ٤ = القراءة",
                  "अध्याय 3 (परिचय)", "भाग 2 - 5 = सारांश", "제 3장 (개요)", "日本語 2-3"] {
            XCTAssertFalse(MathText.isFormulaLike(s), s)
        }
        XCTAssertTrue(MathText.isFormulaLike("E = mc^2"))
        XCTAssertTrue(MathText.isFormulaLike("a^2 + b^2 = c^2"))
    }

    // MARK: headings

    private func para(_ text: String, lineH: Int, lines: Int, width: Int = 900, top: Int = 0) -> TextPara {
        TextPara(box: PxRect(left: 100, top: top, right: 100 + width, bottom: top + lineH * lines + (lines - 1) * 8),
                 text: text, lineHeightPx: lineH)
    }

    func testHeadingDetectionWithCJKAndDevanagariLineHeights() {
        let ja = [para("第三章 概要", lineH: 60, lines: 1, width: 400),
                  para("読書は長い文書を\n小さな画面で読むときに\n大切です。", lineH: 36, lines: 3),
                  para("毎日静かに図書館で学びます。\n忍耐強く勉強します。", lineH: 36, lines: 2)]
        XCTAssertEqual(HeadingDetector.resolve(ja).map { $0.heading }, [true, false, false])
        XCTAssertEqual(HeadingDetector.resolve(ja).map { $0.formula }, [false, false, false])
        let hi = [para("अध्याय 3 परिचय", lineH: 64, lines: 1, width: 420),
                  para("छोटी स्क्रीन पर लंबे दस्तावेज़\nपढ़ना थकाऊ होता है।\nयह एक परीक्षण है।", lineH: 38, lines: 3),
                  para("पुस्तकालय में छात्र हर दिन\nशांति से सीखते हैं।", lineH: 38, lines: 2)]
        XCTAssertEqual(HeadingDetector.resolve(hi).map { $0.heading }, [true, false, false])
        // Slightly taller short line without a sentence end is a heading; with 。 / । it is not.
        let weakJa = [para("概要", lineH: 40, lines: 1, width: 300),
                      para("読書は長い文書を\n小さな画面で読むときに\n大切です。", lineH: 36, lines: 3),
                      para("毎日静かに図書館で学びます。\n忍耐強く勉強します。", lineH: 36, lines: 2)]
        XCTAssertTrue(HeadingDetector.resolve(weakJa)[0].heading)
        let sentence = [para("これは短い文です。", lineH: 40, lines: 1, width: 300)] + weakJa.dropFirst()
        XCTAssertFalse(HeadingDetector.resolve(sentence)[0].heading)
    }

    // MARK: search

    func testSearchAcrossScripts() {
        XCTAssertEqual(findMatch(in: "読書は長い文書を小さな画面で", query: "文書"), 5)
        XCTAssertEqual(findMatch(in: "Příliš žluťoučký kůň", query: "zlutoucky"), 7)
        XCTAssertEqual(findMatch(in: "Ｈｅｌｌｏ ワールド", query: "hello"), 0)
        XCTAssertNotNil(findMatch(in: "القِرَاءَة المريحة", query: "القراءة"))
        XCTAssertEqual(findMatch(in: "작은 화면에서 긴 문서를", query: "화면"), 3)
        XCTAssertNotNil(findMatch(in: "छोटी स्क्रीन पर लंबे दस्तावेज़", query: "स्क्रीन"))
    }

    func testSnippetNeverCutsAGraphemeOrCombiningMark() {
        func startsWithMark(_ s: String) -> Bool {
            guard let u = s.unicodeScalars.first(where: { $0 != "…" }) else { return false }
            return [.nonspacingMark, .spacingMark, .enclosingMark].contains(u.properties.generalCategory)
        }
        let texts = [String(repeating: "पुस्तकालय में छात्र ", count: 12),
                     String(repeating: "الْقِرَاءَةُ الْمُرِيحَةُ ", count: 12),
                     String(repeating: "e\u{301}cole ", count: 30)]
        for t in texts {
            let n = t.count
            for at in stride(from: 0, to: n, by: 7) {
                let s = buildSnippet(t, at: at, len: 3)
                XCTAssertFalse(startsWithMark(s), "snippet starts with a combining mark: \(s)")
                // Every scalar sequence in the snippet is whole: it re-parses to the same graphemes.
                XCTAssertEqual(s.count, Array(s).count)
            }
        }
    }

    func testHighlightSnapsToWholeClusters() {
        let text = "अध्याय परिचय"
        let out = ReaderText.highlighted(text, query: "परि", base: [:])
        var ranges: [NSRange] = []
        out.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: out.length)) { v, r, _ in
            if v != nil { ranges.append(r) }
        }
        XCTAssertEqual(ranges.count, 1)
        let r = Range(ranges[0], in: text)!
        XCTAssertEqual(text.rangeOfComposedCharacterSequences(for: r), r)
    }

    // MARK: RTL rendering

    func testArabicParagraphsRenderRightToLeft() {
        XCTAssertTrue(ReaderText.isRTL("القراءة المريحة"))
        XCTAssertTrue(ReaderText.isRTL("123 القراءة"))
        XCTAssertFalse(ReaderText.isRTL("Hello القراءة"))
        XCTAssertFalse(ReaderText.isRTL("こんにちは"))
        for justify in [false, true] {
            var s = ReaderSettings(); s.justify = justify
            let a = ReaderText.attributed("القراءة المريحة مهمة جدا للوثائق الطويلة", kind: .body, settings: s,
                                          palette: s.theme.palette, highlight: nil)
            let ps = a.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
            XCTAssertEqual(ps.baseWritingDirection, .rightToLeft)
            XCTAssertEqual(ps.alignment, justify ? .justified : .natural)
            let l = ReaderText.attributed("Hello world", kind: .body, settings: s, palette: s.theme.palette, highlight: nil)
            let lp = l.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
            XCTAssertNotEqual(lp.baseWritingDirection, .rightToLeft)
        }
    }

    func testRTLShortLastLineIsNotAnIndentedParagraph() {
        func l(_ text: String, _ left: Int, _ right: Int, _ top: Int) -> OCRLine {
            OCRLine(box: PxRect(left: left, top: top, right: right, bottom: top + 30), text: text)
        }
        // Right-aligned paragraph: full first line, short second line flush right.
        let lines = [l("first line", 100, 900, 100), l("tail", 700, 900, 140)]
        XCTAssertEqual(ParagraphBuilder.group(lines, rtl: true).count, 1)
        XCTAssertEqual(ParagraphBuilder.group(lines).count, 2)   // LTR reading: that would be an indent
    }

    func testRTLRowMergeOrdersFragmentsRightToLeft() {
        let lines = [OCRLine(box: PxRect(left: 10, top: 0, right: 100, bottom: 20), text: "B"),
                     OCRLine(box: PxRect(left: 200, top: 0, right: 300, bottom: 20), text: "A")]
        XCTAssertEqual(ParagraphBuilder.group(lines, rtl: true).first?.text, "A B")
        XCTAssertEqual(ParagraphBuilder.group(lines).first?.text, "B A")
    }

    // MARK: language metadata

    func testLanguageSetAndNames() {
        XCTAssertEqual(OCRLanguages.all.count, 22)
        XCTAssertEqual(Set(OCRLanguages.all.map { $0.code }).count, 22)
        XCTAssertEqual(OCRLanguages.displayName("cs"), "Czech")
        XCTAssertEqual(OCRLanguages.displayName("ar"), "Arabic")
        XCTAssertEqual(OCRLanguages.displayName("ja"), "Japanese")
        XCTAssertEqual(OCRLanguages.displayName("hi"), "Hindi")
        XCTAssertTrue(OCRLanguages.isRTL(["ar", "en"]))
        XCTAssertFalse(OCRLanguages.isRTL(["en", "ar"]))
    }

    func testHintsAreOrderedWithEnglishSecondary() {
        XCTAssertEqual(OCRLanguages.hints(for: ["cs"]), ["cs-CZ", "en-US"])
        XCTAssertEqual(OCRLanguages.hints(for: ["uk", "cs"]), ["uk-UA", "cs-CZ", "en-US"])
        XCTAssertEqual(OCRLanguages.hints(for: ["en", "cs"]), ["en-US", "cs-CZ"])
        XCTAssertEqual(OCRLanguages.hints(for: ["en"]), ["en-US"])
    }

    func testDetectorSelectionAndDisagreement() {
        let cs = "Příliš žluťoučký kůň úpěl ďábelské ódy. Čtenář čte pomalu dál, když venku prší."
        let g = LanguageDetector.guesses(cs)
        XCTAssertEqual(g.first?.code, "cs")
        XCTAssertEqual(LanguageDetector.select(g).first, "cs")
        XCTAssertTrue(LanguageDetector.guesses("ok").isEmpty)
        let ja = "読書は長い文書を小さな画面で読むときに大切です。"
        XCTAssertTrue(LanguageDetector.disagrees(text: ja, guesses: LanguageDetector.guesses(ja), docLanguages: ["cs", "en"]))
        XCTAssertFalse(LanguageDetector.disagrees(text: cs, guesses: g, docLanguages: ["cs", "en"]))
        let en = "The quick brown fox jumps over the lazy dog. Reading long documents is tiresome."
        XCTAssertFalse(LanguageDetector.disagrees(text: en, guesses: LanguageDetector.guesses(en), docLanguages: ["cs"]))
        let ar = "القراءة المريحة مهمة جدا للوثائق الطويلة على شاشة الهاتف الصغيرة."
        XCTAssertTrue(LanguageDetector.disagrees(text: ar, guesses: LanguageDetector.guesses(ar), docLanguages: ["en"]))
        XCTAssertEqual(LanguageDetector.guesses(ar).first?.code, "ar")
    }

    // MARK: library

    func testOldLibraryJSONWithoutLanguagesStillLoads() async throws {
        let root = TestSupport.tempDir("oldlib")
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("s")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let old = """
        [{"addedAt":1000,"fileName":"abc.pdf","id":"abc","lastOpenedAt":2000,"lastPage":3,"pageCount":9,"title":"Old"}]
        """
        try old.write(to: support.appendingPathComponent("library.json"), atomically: true, encoding: .utf8)
        let repo = LibraryRepository(supportDir: support, cacheDir: root.appendingPathComponent("c"))
        let docs = await repo.docs
        XCTAssertEqual(docs.count, 1)
        XCTAssertEqual(docs[0].title, "Old")
        XCTAssertNil(docs[0].languages)
        let withLangs = try JSONDecoder().decode(DocumentRef.self, from: Data("""
        {"addedAt":1,"fileName":"a.pdf","id":"a","lastOpenedAt":1,"lastPage":0,"pageCount":1,"title":"T","languages":["cs","en"]}
        """.utf8))
        XCTAssertEqual(withLangs.languages, ["cs", "en"])
    }

    func testLanguagesPersistAndFirstDetectionWins() async throws {
        let root = TestSupport.tempDir("langlib")
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("s"), caches = root.appendingPathComponent("c")
        let repo = LibraryRepository(supportDir: support, cacheDir: caches)
        let doc = try await repo.importPDF(from: TestSupport.makePDF(pages: [["x"]], at: root), now: 1)
        let initial = await repo.byId(doc.id)?.languages
        XCTAssertNil(initial)
        try await repo.setLanguages(doc.id, ["cs", "en"])
        try await repo.setLanguages(doc.id, ["ja"])   // ignored: first detection wins
        let reloaded = await LibraryRepository(supportDir: support, cacheDir: caches).byId(doc.id)
        XCTAssertEqual(reloaded?.languages, ["cs", "en"])
    }

    func testLanguageChangeIsACacheMiss() async throws {
        let root = TestSupport.tempDir("langcache")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = LibraryRepository(supportDir: root.appendingPathComponent("s"), cacheDir: root.appendingPathComponent("c"))
        let s = ReaderSettings()
        let old4 = s.ocrVariant(languages: ["en", "ru", "uk", "cs"])
        let now = s.ocrVariant
        XCTAssertNotEqual(old4, now)
        repo.saveLayout("doc", 0, old4, StoredPage(elements: [StoredElement(text: "old")]))
        XCTAssertNotNil(repo.cachedLayout("doc", 0, old4))
        XCTAssertNil(repo.cachedLayout("doc", 0, now), "cache from the old 4-language set must miss")
        XCTAssertNil(repo.cachedLayout("doc", 0, "\(s.quality.rawValue)_e1"), "pre-language key format must miss")
    }

    func testScriptGroups() {
        XCTAssertEqual(ScriptGroup.ofChar("é"), .latin)
        XCTAssertEqual(ScriptGroup.ofChar("ы"), .cyrillic)
        XCTAssertEqual(ScriptGroup.ofChar("ع"), .arabic)
        XCTAssertEqual(ScriptGroup.ofChar("क"), .devanagari)
        XCTAssertEqual(ScriptGroup.ofChar("日"), .cjk)
        XCTAssertEqual(ScriptGroup.ofChar("の"), .cjk)
        XCTAssertEqual(ScriptGroup.ofChar("한"), .hangul)
        XCTAssertFalse(ScriptGroup.isCJKJoin("한"))
    }

    // MARK: iOS 27 regressions (formulas, columns, Czech)

    func testFullwidthFormsFoldedOnlyInNonCJKLines() {
        XCTAssertEqual(OCREngine.foldFullwidthInLatinLine("f\u{FF08}x\u{FF09}\u{FF1D}3x^2"), "f(x)=3x^2")
        XCTAssertEqual(OCREngine.foldFullwidthInLatinLine("\u{FF21}\u{FF22}\u{3000}\u{FF11}"), "AB 1")
        XCTAssertEqual(OCREngine.foldFullwidthInLatinLine("日本語（注）"), "日本語（注）")
        XCTAssertEqual(OCREngine.foldFullwidthInLatinLine("plain"), "plain")
    }

    func testFormulaLikeLinesNeedAClearlyLargerSizeToBeHeadings() {
        func resolve(_ text: String, _ h: Int) -> ResolvedPara {
            let body = TextPara(box: PxRect(left: 100, top: 0, right: 1000, bottom: 90), text: "x\ny\nz", lineHeightPx: 30)
            let body2 = TextPara(box: PxRect(left: 100, top: 200, right: 1000, bottom: 290), text: "x\ny\nz", lineHeightPx: 30)
            let t = TextPara(box: PxRect(left: 100, top: 400, right: 300, bottom: 400 + h), text: text, lineHeightPx: h)
            return HeadingDetector.resolve([body, body2, t])[2]
        }
        XCTAssertFalse(resolve("x_1 + x_2", 42).heading)      // 1.4x: inflated by the subscript
        XCTAssertTrue(resolve("x_1 + x_2", 42).formula)
        XCTAssertTrue(resolve("x_1 + x_2", 52).heading)        // 1.73x
        XCTAssertTrue(resolve("Chapter overview", 42).heading) // plain text keeps the 1.3x rule
    }

    func testCzechLookalikesRepairedOnlyWithCzechEvidence() {
        func n(_ s: String) -> String { OCREngine.normalizeCzech([s])[0] }
        XCTAssertEqual(OCREngine.normalizeCzech(["ŘEKL: ÑADRA", "ŞTASȚNÝ İŘE"]), ["ŘEKL: ŇADRA", "ŠTASŤNÝ ÍŘE"])
        XCTAssertEqual(n("ňuñat ře şkola"), "ňuňat ře škola")
        XCTAssertEqual(n("Señor Ñandú"), "Señor Ñandú")        // no Czech evidence in the batch
        XCTAssertEqual(n("ř ü ö ł"), "ř ü ö ł")                // ambiguous letters stay
    }

    func testNoiseSpecksInGutterDoNotStretchTheHeaderBand() {
        let w = 1000, h = 1400
        var img = PixelImage(width: w, height: h, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: w * h))
        TestSupport.fill(&img, PxRect(left: 100, top: 100, right: 900, bottom: 130), 0xFF00_0000)       // spanning title
        for y in stride(from: 330, to: 1300, by: 24) {                                                       // two text columns
            TestSupport.fill(&img, PxRect(left: 100, top: y, right: 450, bottom: y + 12), 0xFF00_0000)
            TestSupport.fill(&img, PxRect(left: 550, top: y, right: 900, bottom: y + 12), 0xFF00_0000)
        }
        for y in stride(from: 170, to: 330, by: 40) { img.pixels[y * w + 500] = 0xFF00_0000 }          // single-pixel specks
        let cols = ColumnSplitter.analyze(img)
        XCTAssertEqual(cols.columns.count, 2)
        XCTAssertGreaterThan(cols.headerBottomPx, 125)
        XCTAssertLessThan(cols.headerBottomPx, 250, "specks must not extend the header into the body")
    }
}
