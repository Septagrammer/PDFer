package com.pavlo.pdfer.data

import com.pavlo.pdfer.core.OcrQuality
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pure-JVM tests for the app side of multi-language support: cache key, old index, search folding and snippets. */
class LanguageStorageAndSearchTest {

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
