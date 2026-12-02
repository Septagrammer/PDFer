package com.pavlo.pdfer.data

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FormulaComplexityTest {
    private fun complex(text: String, conf: Float = 95f, height: Int = 40, body: Int = 40, bar: Boolean = false) =
        FormulaComplexity.isComplex(text, conf, height, body, bar)

    // Simple, confidently read formulas stay text.
    @Test fun simpleFormulasStayText() {
        for (f in listOf("E = mc^2", "a^2 + b^2 = c^2", "x_1 + x_2", "f(x) = 3x^2 - 2x + 1", "(a+b)/2"))
            assertFalse(f, complex(f))
    }

    // Trigger 1: confidence.
    @Test fun lowConfidenceIsComplex() {
        assertTrue(complex("E = mc^2", conf = 79.9f))
        assertFalse(complex("E = mc^2", conf = 80f))
    }

    // Trigger 2: region taller than 1.6 x body line height.
    @Test fun tallRegionIsComplex() {
        assertFalse(complex("x = 1", height = 64, body = 40))   // exactly 1.6x
        assertTrue(complex("x = 1", height = 65, body = 40))
        assertFalse("unknown body height never triggers", complex("x = 1", height = 500, body = 0))
    }

    // Trigger 3: symbols, Greek letters, '?' / U+FFFD.
    @Test fun symbolsAreComplex() {
        for (c in "√∫∑∏∂∞≤≥≠≈±→") assertTrue("$c", complex("x $c y"))
        for (c in listOf("α", "π", "Σ", "ω", "Δ")) assertTrue(c, complex("$c + 1 = 2"))
        assertTrue(complex("a? + b? = c?"))
        assertTrue(complex("a� + 1 = 2"))
        assertFalse(complex("a + b = c"))
    }

    // Trigger 4: bar. Synthetic ink grid: numerator, bar, denominator.
    private class Grid(val w: Int, val h: Int) {
        val ink = BooleanArray(w * h)
        fun rect(x0: Int, y0: Int, x1: Int, y1: Int) { for (y in y0..y1) for (x in x0..x1) ink[y * w + x] = true }
        /** Text-like ink: short strokes with gaps. */
        fun text(x0: Int, y0: Int, y1: Int, glyphs: Int) { for (g in 0 until glyphs) rect(x0 + g * 8, y0, x0 + g * 8 + 3, y1) }
    }

    private fun stacked(barWidth: Int = 80, numerator: Boolean = true, denominator: Boolean = true): Grid {
        val g = Grid(160, 120)
        if (numerator) g.text(40, 20, 45, 8)          // numerator ink above the bar
        g.rect(40, 55, 40 + barWidth - 1, 57)          // bar, 3 px
        if (denominator) g.text(60, 66, 90, 3)         // denominator below
        return g
    }

    @Test fun detectsFractionBar() {
        val g = stacked()
        val bar = FormulaComplexity.findFractionBar(g.ink, g.w, g.h, boxWidth = 80, lineH = 30)
        assertNotNull(bar)
        assertEquals(55, bar!!.top); assertEquals(57, bar.bottom)
        assertEquals(40, bar.left); assertEquals(119, bar.right)
        assertTrue(bar.inkTop <= 22); assertTrue(bar.inkBottom >= 88)
    }

    @Test fun barNeedsInkAboveAndBelow() {
        for ((n, d) in listOf(false to true, true to false, false to false)) {
            val g = stacked(numerator = n, denominator = d)
            assertNull("num=$n den=$d", FormulaComplexity.findFractionBar(g.ink, g.w, g.h, 80, 30))
        }
    }

    @Test fun barMustBe40PercentOfBoxWidth() {
        val g = stacked(barWidth = 30)
        assertNull(FormulaComplexity.findFractionBar(g.ink, g.w, g.h, boxWidth = 80, lineH = 30))   // 30 < 32
        assertNotNull(FormulaComplexity.findFractionBar(g.ink, g.w, g.h, boxWidth = 70, lineH = 30))  // 30 >= 28
    }

    @Test fun thickFilledBlockIsNotABar() {
        val g = Grid(160, 120)
        g.text(40, 20, 45, 8); g.rect(40, 50, 119, 70); g.text(60, 76, 100, 3)
        assertNull(FormulaComplexity.findFractionBar(g.ink, g.w, g.h, 80, 30))
    }

    @Test fun plainTextLineIsNotABar() {
        val g = Grid(160, 120)
        g.text(10, 40, 60, 18)
        assertNull(FormulaComplexity.findFractionBar(g.ink, g.w, g.h, 80, 30))
    }

    // Data model: old caches still decode; formula images round-trip.
    private val json = Json { ignoreUnknownKeys = true }

    @Test fun oldCacheEntriesDecode() {
        val old = """{"elements":[{"text":"hello","formula":true},{"image":"/x/0_fast_e1_img0.png","w":10,"h":20}]}"""
        val p = json.decodeFromString(StoredPage.serializer(), old)
        assertNull(p.elements[0].alt); assertEquals(0, p.elements[0].lh)
        assertNull(p.elements[1].alt)
        assertEquals(20, p.elements[1].h)
    }

    @Test fun formulaImageRoundTrips() {
        val e = StoredElement(image = "/x/a.png", formula = true, w = 100, h = 60, alt = "a+b 2", lh = 40)
        val back = json.decodeFromString(StoredPage.serializer(), json.encodeToString(StoredPage.serializer(), StoredPage(listOf(e))))
        assertEquals(e, back.elements.single())
    }

    @Test fun variantCarriesPipelineVersion() {
        assertEquals("fast_e1_cs_p2", ReaderSettings().ocrVariant(listOf("cs")))
    }
}
