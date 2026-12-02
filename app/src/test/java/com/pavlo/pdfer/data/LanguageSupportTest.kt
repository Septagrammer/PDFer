package com.pavlo.pdfer.data

import android.graphics.Rect
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Pure-JVM tests for the multi-language support: reflow rules, ids, cache key, folding, old index. */
class LanguageSupportTest {

    // --- the language table matches the shared ground truth ---

    @Test fun languageTableMatchesSharedTestData() {
        val f = listOf(File("../testdata/ocr-languages.json"), File("testdata/ocr-languages.json")).first { it.exists() }
        val langs = Json.parseToJsonElement(f.readText()).jsonObject.getValue("languages").jsonObject
        assertEquals(22, langs.size)
        assertEquals(langs.keys, Languages.all.map { it.code }.toSet())
        for ((code, v) in langs) {
            val o = v.jsonObject
            val l = Languages.get(code)!!
            assertEquals("tesseract code of $code", o.getValue("tesseract").jsonPrimitive.content, l.tess)
            assertEquals("script of $code", o.getValue("script").jsonPrimitive.content.uppercase(), l.script.name)
            assertEquals("rtl of $code", o.getValue("rtl").jsonPrimitive.content.toBoolean(), l.rtl)
        }
    }

    @Test fun displayNamesAreEnglish() {
        assertEquals("Czech", Languages.displayName("cs"))
        assertEquals("Arabic", Languages.displayName("ar"))
        assertEquals("Ukrainian", Languages.displayName("uk"))
        assertEquals("Czech, English", Languages.describe(listOf("cs", "en")))
    }

    // --- cache key ---

    @Test fun variantKeyIncludesSortedLanguageSet() {
        val s = ReaderSettings()
        assertEquals("fast_e1_cs-en_p2", s.ocrVariant(listOf("en", "cs")))
        assertEquals(s.ocrVariant(listOf("cs", "en")), s.ocrVariant(listOf("en", "cs")))
        assertNotEquals(s.ocrVariant(listOf("cs")), s.ocrVariant(listOf("cs", "en")))
        assertNotEquals(s.ocrVariant(listOf("de")), s.ocrVariant(listOf("fr")))
        assertEquals("fast_e1_auto_p2", s.ocrVariant(emptyList()))
        assertEquals("best_e0_ar_p2", ReaderSettings(quality = OcrQuality.BEST, enhance = false).ocrVariant(listOf("ar")))
    }

    @Test fun oldFourLanguageCacheKeysNeverMatch() {
        // The pre-detection engine cached under "fast_e1" / "best_e0"; every new key carries a language suffix.
        for (q in OcrQuality.entries) for (e in listOf(true, false)) {
            val s = ReaderSettings(quality = q, enhance = e)
            for (langs in listOf(emptyList(), listOf("cs"), listOf("en", "ru", "uk", "cs"))) {
                assertNotEquals(s.ocrVariant, s.ocrVariant(langs))
            }
        }
    }

    @Test fun englishOnlyDocumentsKeepTheBundledEngine() {
        assertEquals(Languages.bundled, Languages.engineLanguages(listOf("en")))
        assertEquals(Languages.bundled, Languages.engineLanguages(emptyList()))
        assertEquals(listOf("de"), Languages.engineLanguages(listOf("de")))
        assertEquals(listOf("en", "cs"), Languages.engineLanguages(listOf("en", "cs")))
    }

    @Test fun formulaPageWithFewLettersCannotWinANonLatinScript() {
        val junk = DetectionPass("E = mc а b c X1 X2 f(x)", 72)
        assertEquals(0.0, LanguageDetector.score(LangScript.CYRILLIC, junk), 0.0)
    }

    @Test fun tessCodesAlwaysIncludeEnglishLast() {
        assertEquals(listOf("ces", "eng"), Languages.tessCodes(listOf("cs")))
        assertEquals(listOf("eng"), Languages.tessCodes(listOf("en")))
        // English is implicit for Latin/Cyrillic documents only; for Arabic/Devanagari/CJK it must be listed.
        assertEquals(listOf("ara"), Languages.tessCodes(listOf("ar", "xx")))
        assertEquals(listOf("hin"), Languages.tessCodes(listOf("hi")))
        assertEquals(listOf("hin", "eng"), Languages.tessCodes(listOf("hi", "en")))
        assertEquals(listOf("ukr", "eng"), Languages.tessCodes(listOf("uk")))
        assertEquals(listOf("jpn"), Languages.tessCodes(listOf("ja")))
    }

    // --- old library.json ---

    @Test fun oldIndexWithoutLanguagesStillLoads() {
        val old = """[{"id":"abc","title":"T","fileName":"abc.pdf","pageCount":3,"addedAt":1,"lastPage":2,"lastOpenedAt":5}]"""
        val json = Json { ignoreUnknownKeys = true; prettyPrint = true }
        val docs = json.decodeFromString<List<DocumentRef>>(old)
        assertEquals(1, docs.size)
        assertEquals(emptyList<String>(), docs[0].languages)
        assertEquals(2, docs[0].lastPage)
        val back = json.decodeFromString<List<DocumentRef>>(json.encodeToString(docs.map { it.copy(languages = listOf("cs", "en")) }))
        assertEquals(listOf("cs", "en"), back[0].languages)
    }

    // --- Czech rule 4 ---

    @Test fun czechConfusionsAreMappedOnlyWithCzechEvidence() {
        assertEquals("Ňuf ňuf Šaš Ťuk šťastný Íko ž", CzechText.normalize("Ñuf ñuf Şaş Țuk şțastný İko ž"))
        // ü ö ł stay.
        assertEquals("kůň über Köln łódź", CzechText.normalize("kůň über Köln łódź"))
        // No Czech evidence: untouched, even full of the confusable letters.
        assertEquals("Ñandú İstanbul Şişli Țara", CzechText.normalize("Ñandú İstanbul Şişli Țara"))
        // Rule 3 and rule 4 together.
        assertEquals("ďábel Ňuf ž", CzechText.normalize("d'ábel Ñuf ž"))
    }

    // --- heading rule ---

    @Test fun formulaLikeLinesNeedOnePointSixTimesBodyToBeHeadings() {
        // 1.4x body: a heading for prose, not for a formula.
        assertTrue(HeadingRule.isHeading(28, 20, 800, 800, 28, formulaLike = false))
        assertFalse(HeadingRule.isHeading(28, 20, 800, 800, 28, formulaLike = true))
        assertFalse(HeadingRule.isHeading(31, 20, 400, 800, 31, formulaLike = true))   // short-line path is off for formulas
        assertTrue(HeadingRule.isHeading(32, 20, 800, 800, 32, formulaLike = true))
        // Non-formula behaviour unchanged: short standalone slightly-taller line.
        assertTrue(HeadingRule.isHeading(22, 20, 300, 800, 22, formulaLike = false))
        assertFalse(HeadingRule.isHeading(20, 20, 300, 800, 20, formulaLike = false))
        assertFalse(HeadingRule.isHeading(40, 0, 300, 800, 40, formulaLike = false))
    }

    // --- fullwidth fold ---

    @Test fun fullwidthAsciiFoldsOnlyOutsideCjkAndHangul() {
        assertEquals("Hello, World 123 (ok)!", ScriptText.foldFullwidth("Ｈｅｌｌｏ， Ｗｏｒｌｄ １２３ （ｏｋ）！"))
        assertEquals("Привет ABC", ScriptText.foldFullwidth("Привет ＡＢＣ"))
        assertEquals("日本語 ＡＢＣ １２３", ScriptText.foldFullwidth("日本語 ＡＢＣ １２３"))
        assertEquals("한국어 ＡＢＣ", ScriptText.foldFullwidth("한국어 ＡＢＣ"))
        assertEquals("plain", ScriptText.foldFullwidth("plain"))
        // U+FF5E (~) is the last folded char, U+FF5F is not.
        assertEquals("~\uFF5F", ScriptText.foldFullwidth("\uFF5E\uFF5F"))
        assertEquals("a b", Reflow.collapse("ａ\nｂ"))
    }

    // --- reflow ---

    @Test fun japaneseLinesJoinWithoutSpaces() {
        assertEquals("小さな画面で長い文書を読むのは疲れます。", Reflow.collapse("小さな画面で\n長い文書を\n読むのは疲れます。", "ja"))
        // Tesseract's invented glyph spacing is removed, spaces next to Latin are kept.
        assertEquals("小さな画面で長い Windows 文書", Reflow.collapse("小 さ な 画 面 で 長 い Windows 文 書", "ja"))
    }

    @Test fun koreanKeepsWordSpaces() {
        assertEquals("작은 화면에서 긴 문서를 읽는 것은 피곤합니다.", Reflow.collapse("작은 화면에서 긴\n문서를 읽는 것은 피곤합니다.", "ko"))
        // Hanja inside Korean still join without a space across a line break.
        assertEquals("漢字語", Reflow.collapse("漢字\n語", "ko"))
    }

    @Test fun hyphenRepairOnlyForLatinAndCyrillic() {
        assertEquals("information", Reflow.collapse("infor-\nmation", "en"))
        assertEquals("information", Reflow.collapse("infor-\nmation"))
        assertEquals("інформація", Reflow.collapse("інфор-\nмація", "uk"))
        assertEquals("Informationen", Reflow.collapse("Informa-\ntionen", "de"))
        // Arabic, Devanagari, CJK: a trailing hyphen is kept and the lines are joined with a space.
        assertEquals("كلمة- أخرى", Reflow.collapse("كلمة-\nأخرى", "ar"))
        assertEquals("शब्द- दूसरा", Reflow.collapse("शब्द-\nदूसरा", "hi"))
        assertEquals("テスト- 続き", Reflow.collapse("テスト-\n続き", "ja"))
        assertEquals("테스트- 계속", Reflow.collapse("테스트-\n계속", "ko"))
    }

    @Test fun latinReflowUnchangedWithoutLanguage() {
        assertEquals("one two", Reflow.collapse("one\ntwo"))
        assertEquals(listOf("a b", "c"), Reflow.paragraphs("a\nb\n\nc"))
    }

    // --- formulas ---

    @Test fun oneNonLatinLetterDoesNotMakeProseOutOfAFormula() {
        assertTrue(MathText.isFormulaLike("x = 2^2 + 3 + x"))
        assertTrue(MathText.isFormulaLike("a^2 + b^2 = c^2 \u0627"))          // one Arabic letter: still a formula
        assertFalse(MathText.isFormulaLike("a^2 + b^2 = c^2 \u0627\u0628"))   // two: prose
    }

    @Test fun shortNonLatinLinesAreNotFormulas() {
        for (s in listOf("日本語", "第1章 (概要)", "小さな画面 = 疲れ", "مرحبا بالعالم", "हिंदी पाठ", "한국어 (1)", "फ़ॉर्मूला 2+2", "الفصل 2/3"))
            assertFalse("'$s' must not be a formula", MathText.isFormulaLike(s))
        assertTrue(MathText.isFormulaLike("E = mc^2"))
    }

    // --- language id ---

    @Test fun nonLatinDocumentsGetEnglishOnlyWhenLatinWordsAreThere() {
        val hindiOnly = "छोटी स्क्रीन पर लंबे दस्तावेज़ पढ़ना थकाने वाला होता है"
        assertEquals(listOf("hi"), LanguageDetector.languagesFor(LangScript.DEVANAGARI, hindiOnly, emptyList()))
        val withLatin = "छोटी स्क्रीन पर लंबे दस्तावेज़ Google Docs पढ़ना थकाने वाला होता है OCR"
        assertEquals(listOf("hi", "en"), LanguageDetector.languagesFor(LangScript.DEVANAGARI, withLatin, emptyList()))
        assertEquals(listOf("ar"), LanguageDetector.languagesFor(LangScript.ARABIC, "القراءة المريحة مهمة جدا للوثائق الطويلة", emptyList()))
    }

    @Test fun scriptsMapToTheirLanguage() {
        assertEquals("ar", LanguageId.forScript(LangScript.ARABIC))
        assertEquals("hi", LanguageId.forScript(LangScript.DEVANAGARI))
        assertEquals("ja", LanguageId.forScript(LangScript.JAPANESE))
        assertEquals("ko", LanguageId.forScript(LangScript.HANGUL))
        assertNull(LanguageId.forScript(LangScript.LATIN))
    }

    @Test fun cyrillicSeparatesUkrainianFromRussian() {
        assertEquals("uk", LanguageId.cyrillic("Чуєш їх, доцю, га? Кумедна ж ти, прощайся без ґольфів!"))
        assertEquals("ru", LanguageId.cyrillic("Съешь ещё этих мягких французских булок да выпей чаю."))
        assertEquals("uk", LanguageId.cyrillic("Читач відкриває документ і бачить текст"))
    }

    @Test fun latinHeuristicRecognizesDiacriticsAndStopwords() {
        fun top(t: String) = LanguageId.latinHeuristic(t).first().code
        assertEquals("cs", top("Příliš žluťoučký kůň úpěl ďábelské ódy."))
        assertEquals("pl", top("Pchnąć w tę łódź jeża lub ośm skrzyń fig."))
        assertEquals("da", top("Høj bølge på søen får både båd og fører til at gynge."))
        assertEquals("de", top("Das Lesen langer Dokumente auf einem kleinen Bildschirm ist mühsam."))
        assertEquals("en", top("The quick brown fox jumps over the lazy dog and the cat."))
        assertEquals("vi", top("Đọc tài liệu dài trên màn hình nhỏ rất mệt mỏi."))
        assertTrue(LanguageId.latinHeuristic("12345 6789").isEmpty())
    }

    // --- detection scoring ---

    @Test fun scriptScoreRequiresOwnLettersAndTreatsLatinAsCompatible() {
        val ar = DetectionPass("القراءة المريحة مهمة جدا للوثائق الطويلة", 80)
        assertTrue(LanguageDetector.score(LangScript.ARABIC, ar) > 70)
        assertEquals(0.0, LanguageDetector.score(LangScript.CYRILLIC, ar), 0.0)
        // A Cyrillic model reading a pure Latin page has no own letters: it cannot win.
        val latin = DetectionPass("The quick brown fox jumps over the lazy dog", 90)
        assertEquals(0.0, LanguageDetector.score(LangScript.CYRILLIC, latin), 0.0)
        assertTrue(LanguageDetector.score(LangScript.LATIN, latin) > 80)
        // Mixed English + Ukrainian: the Cyrillic read keeps its Latin letters compatible.
        val mixed = DetectionPass("The quick brown fox Читач відкриває документ на екрані", 85)
        assertTrue(LanguageDetector.score(LangScript.CYRILLIC, mixed) > 80)
        // Too little text scores zero.
        assertEquals(0.0, LanguageDetector.score(LangScript.LATIN, DetectionPass("ab", 99)), 0.0)
    }

    @Test fun languagesForPicksTopGuessAndScriptLanguage() {
        assertEquals(listOf("cs"), LanguageDetector.languagesFor(LangScript.LATIN, "x", listOf(LangGuess("cs", 0.9), LangGuess("en", 0.05))))
        assertEquals(listOf("en"), LanguageDetector.languagesFor(LangScript.LATIN, "x", emptyList()))
        assertEquals(listOf("uk"), LanguageDetector.languagesFor(LangScript.CYRILLIC, "Чуєш їх", emptyList()))
        assertEquals(listOf("ja"), LanguageDetector.languagesFor(LangScript.JAPANESE, "日本語", emptyList()))
    }

    @Test fun mixedPagesGetASecondLanguageOnlyWhenItCoversAQuarter() {
        val en = LangGuess("en", 0.95); val cs = LangGuess("cs", 0.9)
        // Half English, half Czech sentences: main language first, Czech added.
        assertEquals(listOf("en", "cs"), LanguageDetector.latinSet(listOf(LangGuess("en", 0.6)), listOf(en to 80, en to 60, cs to 90, cs to 70)))
        assertEquals(listOf("cs", "en"), LanguageDetector.latinSet(listOf(LangGuess("cs", 0.6)), listOf(en to 80, cs to 90)))
        // A single odd sentence (10%) or an unsure guess does not add a language.
        assertEquals(listOf("en"), LanguageDetector.latinSet(listOf(en), listOf(en to 90, en to 90, en to 90, cs to 30)))
        assertEquals(listOf("en"), LanguageDetector.latinSet(listOf(en), listOf(en to 90, LangGuess("cs", 0.4) to 90)))
        assertEquals(listOf("de"), LanguageDetector.latinSet(listOf(LangGuess("de", 0.99)), emptyList()))
    }

    @Test fun segmentsSplitSentencesAndMergeFragments() {
        val segs = LanguageDetector.segments("Every page is recognized on the device. Short. Then another long sentence follows here!\nNew line paragraph that is long enough.")
        assertEquals(3, segs.size)
        assertTrue(segs[1].startsWith("Short. Then"))
        assertTrue(segs[2].startsWith("New line"))
    }

    @Test fun pageScriptDisagreementNeedsMostlyForeignLetters() {
        fun p(t: String) = TextPara(Rect(0, 0, 1, 1), t)
        val cyr = "Читач відкриває документ на невеликому екрані й бачить дрібний нахилений текст"
        assertTrue(PagePipeline.scriptDisagrees(listOf(p(cyr)), listOf("cs")))
        assertFalse(PagePipeline.scriptDisagrees(listOf(p(cyr)), listOf("uk")))
        assertFalse(PagePipeline.scriptDisagrees(listOf(p("Latin text only, long enough to count as a page of letters.")), listOf("cs")))
        assertFalse(PagePipeline.scriptDisagrees(listOf(p("Кіт")), listOf("cs")))   // too little text to judge
    }

    // --- text direction ---

    @Test fun rtlTextDetection() {
        assertTrue(ScriptText.isRtlText("القراءة المريحة مهمة جدا"))
        assertFalse(ScriptText.isRtlText("The quick brown fox"))
        assertTrue(ScriptText.isRtlText("مرحبا Hello بالعالم"))
        assertTrue(ScriptText.isRtlText("\u200Eيتعلم\u200E \u200Eالطلاب\u200E \u200Ew\u200E"))
        assertFalse(ScriptText.isRtlText("日本語"))
        assertTrue(Languages.isRtl(listOf("ar", "en")))
        assertFalse(Languages.isRtl(listOf("en", "ar")))
    }

    // --- search folding and snippets ---

    private fun found(text: String, q: String): List<String> = SearchFold.matches(text, q).map { text.substring(it.first, it.last + 1) }

    @Test fun searchFoldsLatinDiacriticsAndCase() {
        assertEquals(listOf("Příliš"), found("Příliš žluťoučký kůň", "prilis"))
        assertEquals(listOf("kůň"), found("Příliš žluťoučký kůň", "KUN"))
        assertEquals(listOf("Straße"), found("Die Straße ist lang", "straße"))
        assertEquals(listOf("café"), found("a café b", "cafe"))
    }

    @Test fun searchKeepsCyrillicAndHangulDistinctions() {
        assertEquals(listOf("Читач"), found("Читач відкриває", "читач"))
        assertTrue(found("йти", "ити").isEmpty())            // й is not и
        assertEquals(listOf("화면"), found("작은 화면에서", "화면"))
    }

    @Test fun searchIgnoresArabicVowelMarks() {
        assertEquals(1, found("القِراءة المريحة", "القراءة").size)
        assertEquals(1, found("أحمد هنا", "احمد").size)
    }

    @Test fun cjkSubstringMatchIgnoresInventedSpaces() {
        val text = "小さな 画面 で長い文書を読む"
        assertEquals(listOf("画面"), found(text, "画面"))
        assertEquals(listOf("な 画面 で"), found(text, "な画面で"))
        assertEquals(listOf("文書"), found(text, "文書"))
    }

    @Test fun matchesNeverEndInsideACombiningSequence() {
        val nfd = "café au lait"       // e + combining acute
        val m = SearchFold.matches(nfd, "cafe")
        assertEquals(1, m.size)
        assertEquals("café", nfd.substring(m[0].first, m[0].last + 1))
        val hindi = "छोटी स्क्रीन पर"
        assertEquals(1, SearchFold.matches(hindi, "स्क्रीन").size)
        assertTrue(SearchFold.matches(hindi, "xyz").isEmpty())
    }

    @Test fun snippetsDoNotSplitGraphemes() {
        // Emoji (surrogate pair), a base letter + combining mark, and a Devanagari conjunct sit exactly on the cut.
        val pad = "a".repeat(39)
        val cases = listOf("😀", "é", "क्षि", "स्क्री")
        for (g in cases) {
            val text = pad + g + "NEEDLE" + g + pad
            val at = text.indexOf("NEEDLE")
            val snippet = buildSnippet(text, at, 6)
            assertFalse("lone surrogate in snippet for $g", snippet.any { Character.isSurrogate(it) && !snippet.contains(g) })
            assertTrue(snippet.contains("NEEDLE"))
            val body = snippet.removePrefix("…").removeSuffix("…")
            assertFalse("snippet starts with a combining mark", body.isNotEmpty() && Character.getType(body[0]) == Character.NON_SPACING_MARK.toInt())
        }
        val emoji = "x".repeat(40) + "😀" + "NEEDLE" + "y".repeat(10)
        val s = buildSnippet(emoji, emoji.indexOf("NEEDLE"), 6)
        assertTrue(s.contains("😀") || !s.contains("\uD83D") && !s.contains("\uDE00"))
    }
}
