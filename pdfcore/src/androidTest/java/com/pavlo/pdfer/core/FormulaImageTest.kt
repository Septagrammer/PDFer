package com.pavlo.pdfer.core

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Complexity triggers on synthetic bitmaps (no OCR). The formula-image layout cache is tested in :app. */
@RunWith(AndroidJUnit4::class)
class FormulaImageTest {
    private val lineH = 40
    private val ink = Paint().apply { color = Color.BLACK; strokeWidth = 3f; textSize = 36f; isAntiAlias = true }

    private fun page(draw: Canvas.() -> Unit): Bitmap =
        Bitmap.createBitmap(800, 600, Bitmap.Config.ARGB_8888).also { it.eraseColor(Color.WHITE); Canvas(it).draw() }

    // numerator "a+b" at y 200..240, bar at y 252, denominator "2" below.
    private fun stackedFraction() = page {
        drawText("a+b", 300f, 235f, ink)
        drawRect(280f, 250f, 440f, 254f, ink)
        drawText("2", 350f, 287f, ink)
    }

    private val numeratorBox = Rect(300, 205, 372, 240)

    @Test fun fractionBarDetectedOnBitmap() {
        val bmp = stackedFraction()
        val bar = FormulaComplexity.findFractionBar(bmp, numeratorBox, lineH)
        assertNotNull(bar)
        assertTrue("bar rows ${bar!!.top}..${bar.bottom}", bar.top in 248..256)
        assertTrue("denominator ink included: ${bar.inkBottom}", bar.inkBottom >= 278)
        bmp.recycle()
    }

    @Test fun underlineWithoutInkBelowIsNotABar() {
        val bmp = page { drawText("a+b", 300f, 235f, ink); drawRect(280f, 250f, 440f, 254f, ink) }
        assertNull(FormulaComplexity.findFractionBar(bmp, numeratorBox, lineH))
        bmp.recycle()
    }

    @Test fun shortDashIsNotABar() {
        // A minus sign / dash narrower than 40% of the formula box.
        val bmp = page { drawText("a+b", 300f, 235f, ink); drawRect(320f, 250f, 330f, 254f, ink); drawText("2", 320f, 287f, ink) }
        assertNull(FormulaComplexity.findFractionBar(bmp, numeratorBox, lineH))
        bmp.recycle()
    }

    @Test fun plainTextLineHasNoBar() {
        val bmp = page { drawText("E = mc2", 300f, 235f, ink) }
        assertNull(FormulaComplexity.findFractionBar(bmp, Rect(300, 205, 480, 240), lineH))
        bmp.recycle()
    }

    private fun para(box: Rect, text: String, conf: Float = 95f) = AnalyzedPara(box, text, formula = true, confidence = conf)

    @Test fun stackedFractionBecomesOneComplexFormula() {
        val bmp = stackedFraction()
        val out = PagePipeline.markComplexFormulas(bmp, bmp, listOf(para(numeratorBox, "a+b"), para(Rect(352, 262, 372, 290), "2")), lineH)
        val f = out.single()
        assertTrue(f.complex)
        assertEquals("a+b 2", f.text)
        assertTrue("region covers numerator and denominator: ${f.box}", f.box.top <= 205 && f.box.bottom >= 278)
        assertEquals(lineH, f.bodyLinePx)
        bmp.recycle()
    }

    @Test fun simpleConfidentFormulaStaysText() {
        val bmp = page { drawText("E = mc2", 300f, 235f, ink) }
        val p = para(Rect(300, 205, 480, 240), "E = mc^2")
        val out = PagePipeline.markComplexFormulas(bmp, bmp, listOf(p), lineH).single()
        assertTrue(out.formula); assertFalse(out.complex); assertEquals(p.box, out.box)
        bmp.recycle()
    }

    @Test fun eachTriggerMakesAFormulaComplex() {
        val bmp = page { drawText("x = 1", 300f, 235f, ink) }
        val box = Rect(300, 205, 400, 240)
        fun complex(text: String, conf: Float = 95f, b: Rect = box) =
            PagePipeline.markComplexFormulas(bmp, bmp, listOf(para(b, text, conf)), lineH).single().complex
        assertFalse(complex("x = 1"))
        assertTrue("confidence", complex("x = 1", conf = 70f))
        assertTrue("height", complex("x = 1", b = Rect(300, 190, 400, 260)))          // 70 px > 1.6 x 40
        assertTrue("symbol", complex("x ≤ 1"))
        assertTrue("greek", complex("α = 1"))
        assertTrue("question mark", complex("a? = 1"))
        bmp.recycle()
    }
}
