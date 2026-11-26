package com.pavlo.pdfer

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.pavlo.pdfer.data.ColumnSplitter
import com.pavlo.pdfer.data.ImagePrep
import com.pavlo.pdfer.data.TableFinder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.Random

/** Regression tests for the fixes found by QualityBenchmarkTest (scan prep + table layout). */
@RunWith(AndroidJUnit4::class)
class ScanPrepRegressionTest {

    private fun textPage(): Bitmap {
        val page = ScanCorpus.newPage()
        val c = Canvas(page)
        val paint = ScanCorpus.textPaint(true, 11f)
        var y = 200f
        repeat(3) {
            y += ScanCorpus.paragraph(
                c, "Reading for long periods demands comfortable spacing and a calm background. " +
                    "Therefore the application lets the user change the typeface and the size of the letters.",
                ScanCorpus.MARGIN, y, ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN, paint,
            ) + 30f
        }
        return page
    }

    private fun blackCount(b: Bitmap, x0: Int, y0: Int, x1: Int, y1: Int): Int {
        val w = x1 - x0; val h = y1 - y0
        val px = IntArray(w * h)
        b.getPixels(px, 0, w, x0, y0, w, h)
        return px.count { it == Color.BLACK }
    }

    /** Multiplies the page by a strong left-to-right/bottom shading (a lamp on one side). */
    private fun shade(src: Bitmap, darkest: Float): Bitmap {
        val w = src.width; val h = src.height
        val px = IntArray(w * h)
        src.getPixels(px, 0, w, 0, 0, w, h)
        for (y in 0 until h) for (x in 0 until w) {
            val f = darkest + (1f - darkest) * (x.toFloat() / w * 0.6f + (1f - y.toFloat() / h) * 0.4f)
            val p = px[y * w + x]
            px[y * w + x] = Color.rgb((Color.red(p) * f).toInt(), (Color.green(p) * f).toInt(), (Color.blue(p) * f).toInt())
        }
        return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
    }

    @Test
    fun binarizeKeepsShadedPaperWhite() {
        // Regression: global Otsu turned the dark side of an unevenly lit page solid black.
        val lit = textPage()
        val shaded = shade(lit, 0.55f)
        val bin = ImagePrep.binarize(shaded)
        val ref = ImagePrep.binarize(lit)
        try {
            val w = bin.width; val h = bin.height
            // empty dark-corner area (lower left) must stay paper
            val corner = blackCount(bin, (w * 0.03f).toInt(), (h * 0.6f).toInt(), (w * 0.3f).toInt(), (h * 0.97f).toInt())
            assertEquals("shaded empty paper became black", 0, corner)
            // text is still there, within 25% of the evenly lit page
            val inkShaded = blackCount(bin, 0, 0, w, (h * 0.4f).toInt())
            val inkRef = blackCount(ref, 0, 0, w, (h * 0.4f).toInt())
            assertTrue("ink lost: $inkShaded vs $inkRef", inkShaded > inkRef * 0.75 && inkShaded < inkRef * 1.35)
        } finally { lit.recycle(); shaded.recycle(); bin.recycle(); ref.recycle() }
    }

    @Test
    fun binarizeRemovesSaltAndPepperDust() {
        val page = textPage()
        val rnd = Random(7)
        val speckled = page.copy(Bitmap.Config.ARGB_8888, true)
        // 1-2 px specks, the size of scanner dust, over the whole page (also on the text rows)
        repeat(9000) {
            val x = rnd.nextInt(speckled.width - 3); val y = rnd.nextInt(speckled.height - 3)
            for (dx in 0..rnd.nextInt(2)) speckled.setPixel(x + dx, y, Color.BLACK)
        }
        val clean = ImagePrep.binarize(page)
        val dusty = ImagePrep.binarize(speckled)
        try {
            val w = clean.width; val h = clean.height
            val a = blackCount(clean, 0, 0, w, h); val b = blackCount(dusty, 0, 0, w, h)
            // dust adds nothing noticeable once removed (<5% extra ink; unremoved it would be >15%)
            assertTrue("dust survived: $b vs $a", b < a * 1.05)
        } finally { page.recycle(); speckled.recycle(); clean.recycle(); dusty.recycle() }
    }

    @Test
    fun binarizeErasesRulingLinesButKeepsText() {
        val page = textPage()
        val c = Canvas(page)
        val line = Paint().apply { color = Color.BLACK; strokeWidth = 3f }
        c.drawLine(100f, 900f, 1175f, 900f, line)          // horizontal rule below the text
        c.drawLine(640f, 950f, 640f, 1500f, line)          // vertical rule in the empty area
        val withText = ImagePrep.binarize(page)
        try {
            val w = withText.width; val h = withText.height
            val sx = w / ScanCorpus.PAGE_W.toFloat()
            // rule bands are gone
            val hBand = blackCount(withText, (150 * sx).toInt(), (895 * sx).toInt(), (1100 * sx).toInt(), (905 * sx).toInt())
            val vBand = blackCount(withText, (635 * sx).toInt(), (960 * sx).toInt(), (645 * sx).toInt(), (1490 * sx).toInt())
            assertEquals("horizontal rule survived", 0, hBand)
            assertEquals("vertical rule survived", 0, vBand)
            // text rows are intact
            assertTrue(blackCount(withText, 0, 0, w, (h * 0.4f).toInt()) > 5000)
        } finally { page.recycle(); withText.recycle() }
    }

    @Test
    fun skewEstimateIgnoresShadingOnSparsePage() {
        // Regression: shading dominated the row-peakiness score and pinned the angle at -4.
        val page = textPage()
        val rot = TestFixtures.rotated(page, 1.5f)
        val shaded = shade(rot, 0.55f)
        try {
            val angle = ImagePrep.estimateSkewDegrees(shaded)
            assertTrue("angle=$angle (expected about -1.5)", angle in -2.0f..-1.0f)
        } finally { page.recycle(); rot.recycle(); shaded.recycle() }
    }

    // ---- tables ----

    private val rows = listOf(
        listOf("Item", "Count", "Price", "Remark"), listOf("Apple", "12", "3.50", "fresh"),
        listOf("Pear", "7", "4.20", "ripe"), listOf("Plum", "31", "2.10", "sweet"),
        listOf("Grape", "5", "6.80", "seedless"), listOf("Lemon", "18", "1.90", "sour"),
    )

    private fun tablePage(): Bitmap {
        val page = ScanCorpus.newPage()
        val c = Canvas(page)
        val tp = ScanCorpus.textPaint(false, 11f)
        val colW = (ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN) / 4f
        for (r in rows.indices) for (k in 0 until 4) c.drawText(rows[r][k], ScanCorpus.MARGIN + k * colW + 16f, 400f + r * 78f, tp)
        return page
    }

    @Test
    fun tableFinderFindsRowsAndCellsLeftToRight() {
        val page = tablePage()
        val bin = ImagePrep.binarize(page)
        try {
            val t = TableFinder.find(bin)
            assertNotNull("table not detected", t)
            t!!
            assertEquals(6, t.rows.size)
            t.rows.forEach { r ->
                assertEquals(4, r.cells.size)
                assertTrue(r.cells.zipWithNext().all { (a, b) -> a.last < b.first })
            }
            assertTrue(t.rows.zipWithNext().all { (a, b) -> a.bottom <= b.top })
        } finally { page.recycle(); bin.recycle() }
    }

    @Test
    fun tableFinderIgnoresMultiColumnProse() {
        val page = ScanCorpus.newPage()
        val c = Canvas(page)
        val body = ScanCorpus.textPaint(true, 10.5f)
        val text = (1..12).joinToString(" ") { "The committee reviewed the long report and agreed with the earlier measurements." }
        val colW = (ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN - 90f) / 3f
        for (k in 0 until 3) ScanCorpus.paragraph(c, text, ScanCorpus.MARGIN + k * (colW + 45f), 300f, colW, body)
        val bin = ImagePrep.binarize(page)
        try {
            assertNull("prose columns misdetected as a table", TableFinder.find(bin))
        } finally { page.recycle(); bin.recycle() }
    }

    @Test
    fun tableFinderIgnoresSingleColumnProse() {
        val page = textPage()
        val bin = ImagePrep.binarize(page)
        try { assertNull(TableFinder.find(bin)) } finally { page.recycle(); bin.recycle() }
    }

    // ---- column header band ----

    @Test
    fun titleBandIsFoundDespiteGutterSpecks() {
        // Regression: a single leftover speck in the gutter counted as a spanning title row,
        // the gap rule then ended the scan before the real title and it was cut between columns.
        val page = ScanCorpus.newPage()
        val c = Canvas(page)
        c.drawText("Quarterly Findings of the Reading Study", ScanCorpus.MARGIN, 190f, ScanCorpus.textPaint(false, 24f, bold = true))
        val body = ScanCorpus.textPaint(true, 10.5f)
        val text = (1..14).joinToString(" ") { "The committee reviewed the long report and agreed with the earlier measurements." }
        val colW = (ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN - 60f) / 2f
        for (k in 0 until 2) ScanCorpus.paragraph(c, text, ScanCorpus.MARGIN + k * (colW + 60f), 480f, colW, body)
        val gx = (ScanCorpus.MARGIN + colW + 30f).toInt()
        for (y in listOf(30, 60, 90, 120)) page.setPixel(gx, y, Color.BLACK)   // specks above the title
        val bin = ImagePrep.binarize(page)
        try {
            val layout = ColumnSplitter.analyze(bin)
            assertEquals(2, layout.columns.size)
            assertTrue("title band missing: header=${layout.headerBottomPx}", layout.headerBottomPx > 190 - 40)
        } finally { page.recycle(); bin.recycle() }
    }
}
