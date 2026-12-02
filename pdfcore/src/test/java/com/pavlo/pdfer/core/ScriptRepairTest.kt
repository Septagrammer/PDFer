package com.pavlo.pdfer.core

import org.junit.Assert.assertEquals
import org.junit.Test

/** Latin/Cyrillic look-alike repair at the post-OCR boundary. */
class ScriptRepairTest {
    private val en = listOf("en")
    private val ru = listOf("ru")
    private val uk = listOf("uk")

    // --- Cyrillic look-alikes in Latin text ---

    @Test fun singleCyrillicLetterInEnglishProseBecomesLatin() {
        assertEquals("on a small screen", ScriptText.repairLookalikes("on а small screen", en))
    }

    @Test fun mixedWordTakesItsMajorityScript() {
        assertEquals("screen", ScriptText.repairLookalikes("sсreen", en))            // Cyrillic с inside a Latin word
        assertEquals("compare", ScriptText.repairLookalikes("сompare", en))
        assertEquals("read", ScriptText.repairLookalikes("rеad", en))
    }

    @Test fun formulasBecomeLatin() {
        assertEquals("E = mc", ScriptText.repairLookalikes("Е = тс", en))
        assertEquals("a? + b* = c?", ScriptText.repairLookalikes("а? + b* = с?", en))
        // Formula repair also applies when the document languages include Russian.
        assertEquals("E = mc", ScriptText.repairLookalikes("Е = тс", ru))
    }

    @Test fun uppercaseLookalikes() {
        assertEquals("BOOK", ScriptText.repairLookalikes("ВOOK", en))
        assertEquals("HOME", ScriptText.repairLookalikes("HOMЕ", en))
        assertEquals("Hello World", ScriptText.repairLookalikes("Hellо Wоrld", en))
    }

    // --- Latin look-alikes in Cyrillic text (the other direction) ---

    @Test fun latinLookalikesInsideACyrillicWordBecomeCyrillic() {
        assertEquals("привіт", ScriptText.repairLookalikes("привiт", uk))   // Latin i in a Ukrainian word
        assertEquals("москва", ScriptText.repairLookalikes("москвa", ru))
    }

    // --- negatives ---

    @Test fun genuineRussianAndUkrainianLinesAreUntouched() {
        val line = "а вот и он ушел отсюда"
        assertEquals(line, ScriptText.repairLookalikes(line, ru))
        val ukLine = "Це сонце і вода"
        assertEquals(ukLine, ScriptText.repairLookalikes(ukLine, uk))
    }

    @Test fun englishWordInsideARussianLineIsUntouched() {
        val line = "Это массив Windows и Office она"
        assertEquals(line, ScriptText.repairLookalikes(line, ru))
    }

    @Test fun singleLetterWordFollowsNothingInARussianDocument() {
        // "а" is a real Russian word, and the document is Russian: leave it even among Latin words.
        assertEquals("Windows а Office", ScriptText.repairLookalikes("Windows а Office", ru))
    }

    @Test fun wordsWithANonLookalikeCyrillicLetterAreNotForced() {
        // "д" has no Latin twin: a mixed word cannot be repaired, so it stays as read.
        assertEquals("abд", ScriptText.repairLookalikes("abд", en))
        assertEquals("да", ScriptText.repairLookalikes("да", en))
    }

    @Test fun tiedMixedWordIsLeftAlone() {
        assertEquals("aа", ScriptText.repairLookalikes("aа", en))
    }

    @Test fun pureLatinAndNonLetterLinesAreUntouched() {
        assertEquals("The quick brown fox, 12 times.", ScriptText.repairLookalikes("The quick brown fox, 12 times.", en))
        assertEquals("x = 2^2", ScriptText.repairLookalikes("x = 2^2", en))
    }
}
