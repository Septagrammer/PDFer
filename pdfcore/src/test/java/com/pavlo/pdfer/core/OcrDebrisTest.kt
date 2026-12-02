package com.pavlo.pdfer.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OcrDebrisTest {
    @Test fun ruleFragmentsAreDebris() {
        for (s in listOf("| | — - — ‘|", "НИ —_ - —", "— — — — — що —", "— — - - 1", "— - —", "НИ - —", "― ― ― ― ― що ―", "|||||", "_ _ _ _ _")) {
            assertTrue("debris: $s", OcrDebris.isRuleDebris(s))
            assertEquals("", OcrDebris.cleanLine(s))
        }
    }

    @Test fun realLinesAreNotDebris() {
        for (s in listOf("Apple 12 3.50 fresh", "— 5 —", "- item one", "a | b | c", "Price: 4.20", "\"Quoted\" text, said he.", "x = 1 - 2 - 3", "1 - 2", "U.S.", "“I”", "I. A.", "e-mail", "...")) {
            assertFalse("kept: $s", OcrDebris.isRuleDebris(s))
        }
    }

    @Test fun strayEdgeBarsAndQuotesAreTrimmed() {
        assertEquals("Item Count Price Remark", OcrDebris.trimEdges("| Item Count Price Remark"))
        assertEquals("Plum 31 2.10 sweet", OcrDebris.trimEdges("\" Plum 31 2.10 sweet"))
        assertEquals("Pear 7 4.20 ripe", OcrDebris.trimEdges("Pear 7 4.20 ripe |"))
        assertEquals("Pear", OcrDebris.trimEdges("| Pear ‘|"))
        // A quote glued to its word is real text.
        assertEquals("“Hello” she said", OcrDebris.trimEdges("“Hello” she said"))
        assertEquals("it's", OcrDebris.trimEdges("it's"))
    }

    @Test fun paragraphsDropDebrisLinesOnly() {
        assertEquals("Apple 12\nPear 7", OcrDebris.cleanParagraph("Apple 12\n| | — - — ‘|\nPear 7"))
        assertEquals("", OcrDebris.cleanParagraph("— — — —\n| | | |"))
    }

    @Test fun cellsKeepContentAndLoneDashes() {
        assertEquals("fresh", OcrDebris.cleanCell("| fresh"))
        assertEquals("", OcrDebris.cleanCell("‚"))
        assertEquals("", OcrDebris.cleanCell("|"))
        assertEquals("—", OcrDebris.cleanCell("—"))
        assertEquals("4.20", OcrDebris.cleanCell("4.20"))
    }
}
