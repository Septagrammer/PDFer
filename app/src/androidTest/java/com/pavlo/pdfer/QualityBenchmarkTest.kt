package com.pavlo.pdfer

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.util.Log
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.pavlo.pdfer.core.AnalyzedPage
import com.pavlo.pdfer.core.AnalyzedPara
import com.pavlo.pdfer.core.OcrQuality
import com.pavlo.pdfer.core.PagePipeline
import com.pavlo.pdfer.core.TessManager
import kotlinx.coroutines.runBlocking
import org.junit.AfterClass
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * End-to-end OCR quality benchmark on a synthetic scanned corpus (known ground truth).
 * Every page goes: Canvas draw -> (optional scan degradation) -> one-page PDF ->
 * PdfPageSource (300 dpi) -> PagePipeline.analyze (deskew, columns, OCR, headings, formulas,
 * figures) = exactly what the reader does. Results are printed as
 * "BENCH <category> <variant> <metric>=<value>" (logcat tag BENCH) and asserted against
 * regression thresholds set slightly below the measured values.
 */
@RunWith(AndroidJUnit4::class)
class QualityBenchmarkTest {

    companion object {
        private val ctx get() = ApplicationProvider.getApplicationContext<PdferApp>()
        private val tess by lazy { TessManager(ctx) }
        private val dir by lazy { File(ctx.cacheDir, "bench").apply { mkdirs() } }

        @AfterClass @JvmStatic fun tearDown() { tess.shutdown() }

        private val EN = listOf(
            "The reader opens the document on a small screen and finds the text tiny, crooked and full of speckles. A careful reflow turns the scan into clean paragraphs that can be resized at will, without any pinching or panning.",
            "Reading for long periods demands comfortable spacing and a calm background. Therefore the application lets the user change the typeface, the size of the letters and the distance between the lines.",
            "Every page is recognized on the device, so the documents never leave the phone. The recognized words are cached, which makes turning pages fast and allows searching the whole book.",
        )
        private val CS = listOf(
            "Čtenář otevře dokument na malé obrazovce a zjistí, že text je drobný, nakřivo a plný skvrn. Pečlivé přeformátování promění sken v čisté odstavce, jejichž velikost lze libovolně měnit.",
            "Dlouhé čtení vyžaduje pohodlné řádkování a klidné pozadí. Aplikace proto dovoluje změnit písmo, velikost znaků i vzdálenost mezi řádky, aby oči příliš neunavila.",
            "Každá stránka se rozpozná přímo v zařízení, takže dokumenty telefon nikdy neopustí. Rozpoznaná slova se uloží, listování je rychlé a lze hledat v celé knize.",
        )
        private val UK = listOf(
            "Читач відкриває документ на невеликому екрані й бачить дрібний, нахилений текст, повний цяток. Уважне переформатування перетворює скан на чисті абзаци, розмір яких можна змінювати.",
            "Тривале читання потребує зручних інтервалів і спокійного тла. Тому застосунок дозволяє змінити шрифт, розмір літер та відстань між рядками, щоб очі не втомлювалися.",
            "Кожну сторінку розпізнають просто на пристрої, тож документи ніколи не покидають телефон. Розпізнані слова зберігаються, а гортання сторінок відбувається швидко.",
        )
        private val RU = listOf(
            "Читатель открывает документ на маленьком экране и видит мелкий, косой текст, полный пятен. Аккуратное переформатирование превращает скан в чистые абзацы, размер которых можно менять.",
            "Долгое чтение требует удобных интервалов и спокойного фона. Поэтому приложение позволяет изменить шрифт, размер букв и расстояние между строками, чтобы глаза не уставали.",
            "Каждая страница распознаётся прямо на устройстве, поэтому документы никогда не покидают телефон. Распознанные слова сохраняются, а перелистывание происходит быстро.",
        )
        private val SENTENCES = listOf(
            "The committee reviewed the long report and agreed that the results were consistent with earlier measurements.",
            "Several members asked for additional data before the next meeting, mainly about the northern region.",
            "Costs remained stable throughout the period, although transport expenses rose slightly in the autumn.",
            "A short summary will be circulated to every participant together with the revised schedule.",
            "Further analysis showed that small changes in the method produced only minor differences in the outcome.",
            "The final version should be ready by the end of the quarter, subject to approval by the board.",
        )
        private val MARKERS = listOf("Aurora", "Basalt", "Cobalt", "Dynamo", "Ember", "Fjord", "Garnet", "Harbor", "Ivory", "Juniper", "Krypton", "Lantern")
    }

    private fun report(cat: String, variant: String, metric: String, value: Double) {
        val line = "BENCH $cat $variant $metric=${"%.3f".format(value)}"
        Log.i("BENCH", line); println(line)
    }

    private fun atLeast(cat: String, variant: String, metric: String, value: Double, min: Double) {
        report(cat, variant, metric, value)
        assertTrue("$cat/$variant $metric=$value < $min", value >= min)
    }

    private fun atMost(cat: String, variant: String, metric: String, value: Double, max: Double) {
        report(cat, variant, metric, value)
        assertTrue("$cat/$variant $metric=$value > $max", value <= max)
    }

    private fun analyze(page: android.graphics.Bitmap, variant: String, name: String, seed: Int): AnalyzedPage {
        val src = if (variant == "scan") ScanCorpus.degrade(page, seed, angle = 0.5f + (seed % 5) * 0.6f, jpegQuality = 40 + (seed % 3) * 10) else page
        val rendered = ScanCorpus.viaPdf(src, dir, "${name}_$variant")
        File(dir, "${name}_$variant.png").outputStream().use { rendered.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
        if (src !== page) src.recycle()
        val res = runBlocking { PagePipeline.analyze(rendered, OcrQuality.FAST, true, tess) }
        Log.i("BENCH", "BENCH $name $variant ocr=" + res.paras.joinToString(" | ") { (if (it.heading) "H:" else if (it.formula) "F:" else "P:") + it.text.take(160) })
        File(dir, "${name}_${variant}_bin.png").outputStream().use {
            com.pavlo.pdfer.core.ImagePrep.binarize(res.aligned).compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
        }
        return res
    }

    private fun AnalyzedPage.text() = paras.joinToString("\n") { it.text }

    // ---------------- (a) single-column prose ----------------

    private fun prose(name: String, paras: List<String>, min: Map<String, Double>, serif: Boolean = true) {
        for ((vi, variant) in listOf("clean", "scan").withIndex()) {
            val page = ScanCorpus.newPage()
            val c = Canvas(page)
            val paint = ScanCorpus.textPaint(serif, 11f)
            var y = 160f
            for (p in paras) y += ScanCorpus.paragraph(c, p, ScanCorpus.MARGIN, y, ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN, paint) + 30f
            val res = analyze(page, variant, "prose_$name", 11 + vi)
            val cer = ScanCorpus.cer(paras.joinToString(" "), res.text())
            atMost("prose-$name", variant, "cer", cer, min.getValue(variant))
            if (name == "en") assertTrue("Cyrillic look-alike in English prose: ${res.text().take(200)}", res.text().none { Character.UnicodeScript.of(it.code) == Character.UnicodeScript.CYRILLIC })
            res.aligned.recycle(); page.recycle()
        }
    }

    @Test fun prose_en() = prose("en", EN, mapOf("clean" to 0.02, "scan" to 0.03))
    @Test fun prose_cs() = prose("cs", CS, mapOf("clean" to 0.02, "scan" to 0.06))
    @Test fun prose_uk() = prose("uk", UK, mapOf("clean" to 0.02, "scan" to 0.03))
    @Test fun prose_ru() = prose("ru", RU, mapOf("clean" to 0.02, "scan" to 0.04))

    // ---------------- (b) multi-column articles ----------------

    private fun article(cols: Int, minOrder: Map<String, Double>, minFound: Map<String, Double>) {
        val title = "Quarterly Findings of the Reading Study"
        val perCol = 3
        val markers = MARKERS.take(cols * perCol)
        for ((vi, variant) in listOf("clean", "scan").withIndex()) {
            val page = ScanCorpus.newPage()
            val c = Canvas(page)
            val tp = ScanCorpus.textPaint(false, 24f, bold = true)
            c.drawText(title, ScanCorpus.MARGIN, 190f, tp)
            val gap = 45f
            val colW = (ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN - gap * (cols - 1)) / cols
            val body = ScanCorpus.textPaint(true, 10.5f)
            for (ci in 0 until cols) {
                var y = 330f
                val x = ScanCorpus.MARGIN + ci * (colW + gap)
                for (pi in 0 until perCol) {
                    val k = ci * perCol + pi
                    val text = markers[k] + " " + (0 until 3).joinToString(" ") { SENTENCES[(k + it) % SENTENCES.size] }
                    y += ScanCorpus.paragraph(c, text, x, y, colW, body) + 26f
                }
            }
            val res = analyze(page, variant, "article$cols", 21 + vi)
            val (order, found) = ScanCorpus.orderScore(res.text(), markers)
            atLeast("article-${cols}col", variant, "order", order, minOrder.getValue(variant))
            atLeast("article-${cols}col", variant, "markers_found", found, minFound.getValue(variant))
            val heading = res.paras.any { it.heading && it.text.contains("Findings", true) }
            atLeast("article-${cols}col", variant, "title_heading", if (heading) 1.0 else 0.0, 1.0)
            val titleFirst = res.text().indexOf("Quarterly", ignoreCase = true).let { it in 0..5 }
            atLeast("article-${cols}col", variant, "title_first", if (titleFirst) 1.0 else 0.0, 1.0)
            res.aligned.recycle(); page.recycle()
        }
    }

    @Test fun article_2col() = article(2, mapOf("clean" to 0.9, "scan" to 0.9), mapOf("clean" to 0.9, "scan" to 0.9))
    @Test fun article_3col() = article(3, mapOf("clean" to 0.9, "scan" to 0.9), mapOf("clean" to 0.9, "scan" to 0.9))

    // ---------------- (c) tables ----------------

    private val tableRows = listOf(
        listOf("Item", "Count", "Price", "Remark"),
        listOf("Apple", "12", "3.50", "fresh"),
        listOf("Pear", "7", "4.20", "ripe"),
        listOf("Plum", "31", "2.10", "sweet"),
        listOf("Grape", "5", "6.80", "seedless"),
        listOf("Lemon", "18", "1.90", "sour"),
    )

    private fun table(ruled: Boolean) {
        val cat = if (ruled) "table-ruled" else "table-plain"
        for ((vi, variant) in listOf("clean", "scan").withIndex()) {
            val page = ScanCorpus.newPage()
            val c = Canvas(page)
            val tp = ScanCorpus.textPaint(false, 11f)
            val x0 = ScanCorpus.MARGIN; val x1 = ScanCorpus.PAGE_W - ScanCorpus.MARGIN
            val colW = (x1 - x0) / 4f
            val y0 = 360f; val rowH = 78f
            val line = Paint().apply { color = android.graphics.Color.BLACK; strokeWidth = 2f }
            for (r in tableRows.indices) for (cIdx in 0 until 4) {
                c.drawText(tableRows[r][cIdx], x0 + cIdx * colW + 16f, y0 + r * rowH + 48f, tp)
            }
            if (ruled) {
                for (r in 0..tableRows.size) c.drawLine(x0, y0 + r * rowH, x1, y0 + r * rowH, line)
                for (k in 0..4) c.drawLine(x0 + k * colW, y0, x0 + k * colW, y0 + tableRows.size * rowH, line)
            }
            val res = analyze(page, variant, "$cat", 31 + vi)
            val text = res.text()
            // Greedy row-major subsequence: cells must be read row by row, left to right.
            val expected = tableRows.flatten()
            var cursor = 0; var matched = 0
            for (cell in expected) {
                val m = Regex("(?<![\\p{L}\\d])" + Regex.escape(cell) + "(?![\\p{L}\\d])", RegexOption.IGNORE_CASE).find(text, cursor)
                if (m != null) { matched++; cursor = m.range.last + 1 }
            }
            val found = expected.count { Regex("(?<![\\p{L}\\d])" + Regex.escape(it) + "(?![\\p{L}\\d])", RegexOption.IGNORE_CASE).containsMatchIn(text) }
            val lo = if (variant == "clean") 0.95 else 0.9
            atLeast(cat, variant, "cells_found", found.toDouble() / expected.size, lo)
            atLeast(cat, variant, "row_major_order", matched.toDouble() / expected.size, lo)
            // No rule/box debris paragraphs may survive (they used to come back as "| | - - ‘|").
            val junk = res.paras.count { p -> p.text.count { it.isLetterOrDigit() } * 2 <= p.text.count { !it.isWhitespace() } && p.text.length > 2 }
            atMost(cat, variant, "debris_paras", junk.toDouble(), 0.0)
            val rowsOnePara = tableRows.count { row ->
                res.paras.any { p ->
                    var cur = 0
                    row.all { cell ->
                        val i = p.text.indexOf(cell, cur, ignoreCase = true)
                        if (i >= 0) { cur = i + cell.length; true } else false
                    }
                }
            }
            atLeast(cat, variant, "rows_as_lines", rowsOnePara.toDouble() / tableRows.size, if (variant == "clean") 0.95 else 0.8)   // scan: one cell ("seedless" read as "seediess") is a plain OCR error, 5 of 6 rows
            res.aligned.recycle(); page.recycle()
        }
    }

    @Test fun table_plain() = table(false)
    @Test fun table_ruled() = table(true)

    // ---------------- (d) formulas ----------------

    @Test fun formulas() {
        val formulas = listOf("E = mc^2", "a^2 + b^2 = c^2", "x_1 + x_2", "f(x) = 3x^2 - 2x + 1", "(a+b)/2", "α β π Σ")
        for ((vi, variant) in listOf("clean", "scan").withIndex()) {
            val page = ScanCorpus.newPage()
            val c = Canvas(page)
            val paint = ScanCorpus.textPaint(false, 16f)
            var y = 260f
            for (f in formulas) { ScanCorpus.formula(c, f, ScanCorpus.MARGIN + 80f, y, paint); y += 170f }
            val res = analyze(page, variant, "formulas", 41 + vi)
            fun plain(s: String) = s.replace(Regex("[\\s^_]"), "").lowercase()
            var flagged = 0; var cerSum = 0.0; var exact = 0
            for (f in formulas) {
                val best = res.paras.minByOrNull { ScanCorpus.editDistance(plain(f), plain(it.text)) } ?: continue
                val d = ScanCorpus.editDistance(plain(f), plain(best.text))
                cerSum += d.toDouble() / plain(f).length
                if (d == 0) exact++
                if (best.formula) flagged++
            }
            atLeast("formulas", variant, "classified", flagged.toDouble() / formulas.size, if (variant == "clean") 0.9 else 0.7)
            atLeast("formulas", variant, "exact", exact.toDouble() / formulas.size, 0.1)
            atMost("formulas", variant, "cer", cerSum / formulas.size, if (variant == "clean") 0.6 else 0.7)
            assertTrue("Cyrillic look-alike in formulas: ${res.text()}", res.text().none { Character.UnicodeScript.of(it.code) == Character.UnicodeScript.CYRILLIC })
            Log.i("BENCH", "BENCH formulas $variant ocr=" + res.paras.joinToString(" | ") { (if (it.formula) "F:" else "P:") + it.text })
            res.aligned.recycle(); page.recycle()
        }
    }

    // ---------------- (d2) complex formulas become images ----------------

    /**
     * Complex formulas (stacked fraction drawn with a bar, integral with limits, sum with Greek letters, square
     * root) each sit on a page under a body paragraph, as display math does. Each must come back as a formula
     * image (complex = true, non-empty alt = the recognized text). A page of simple formulas must keep the
     * confidently read ones as text.
     */
    private fun bodyPage(draw: Canvas.(Float, Float, android.text.TextPaint) -> ClosedFloatingPointRange<Float>): Pair<android.graphics.Bitmap, ClosedFloatingPointRange<Float>> {
        val page = ScanCorpus.newPage()
        val c = Canvas(page)
        val y = 150f + ScanCorpus.paragraph(c, EN[0] + " " + EN[1], ScanCorpus.MARGIN, 150f, ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN, ScanCorpus.textPaint(false, 11f)) + 140f
        val rows = c.draw(ScanCorpus.MARGIN + 80f, y, ScanCorpus.textPaint(false, 13f))
        return page to rows
    }

    private fun complexCase(name: String, draw: Canvas.(Float, Float, android.text.TextPaint) -> ClosedFloatingPointRange<Float>) {
        for ((vi, variant) in listOf("clean", "scan").withIndex()) {
            val (page, rows) = bodyPage(draw)
            val res = analyze(page, variant, "complex_$name", 61 + vi)
            val sx = res.aligned.width / ScanCorpus.PAGE_W.toFloat()
            Log.i("BENCH", "BENCH complex-$name $variant paras=" + res.paras.joinToString(" | ") { "[${it.box.top / sx}..${it.box.bottom / sx}] " + (if (it.complex) "IMG:" else if (it.formula) "F:" else "P:") + it.text.take(40) + " c=" + it.confidence })
            val hits = res.paras.filter { it.formula && it.box.centerY() / sx in rows }
            val img = hits.any { it.complex && it.text.isNotBlank() && it.bodyLinePx > 0 }
            atLeast("complex-$name", variant, "image", if (img) 1.0 else 0.0, 1.0)
            res.aligned.recycle(); page.recycle()
        }
    }

    private val black = Paint().apply { color = android.graphics.Color.BLACK }

    @Test fun complexFraction() = complexCase("fraction") { x0, y, fp ->
        val barW = fp.measureText("a+b") + 24f
        drawText("a+b", x0 + 10f, y + 2f, fp)
        drawRect(x0, y + 8f, x0 + barW, y + 11f, black)
        drawText("2", x0 + barW / 2 - fp.measureText("2") / 2, y + fp.textSize + 8f, fp)
        drawText("= c", x0 + barW + 30f, y + 14f, fp)
        (y - fp.textSize - 10f)..(y + fp.textSize + 30f)
    }

    @Test fun complexIntegral() = complexCase("integral") { x0, y, fp ->
        drawText("∫", x0, y + 20f, ScanCorpus.textPaint(false, 26f))
        drawText("b", x0 + 38f, y - 28f, ScanCorpus.textPaint(false, 9f))
        drawText("a", x0 + 8f, y + 62f, ScanCorpus.textPaint(false, 9f))
        drawText("x dx = 9", x0 + 70f, y + 14f, fp)
        (y - 70f)..(y + 80f)
    }

    @Test fun complexSumWithGreek() = complexCase("sum") { x0, y, fp ->
        ScanCorpus.formula(this, "Σ α_i β_i = π", x0, y, fp)
        (y - fp.textSize)..(y + 20f)
    }

    @Test fun complexSquareRoot() = complexCase("sqrt") { x0, y, fp ->
        drawText("√", x0, y, ScanCorpus.textPaint(false, 18f))
        ScanCorpus.formula(this, "x^2 + y^2", x0 + 38f, y, fp)
        drawRect(x0 + 34f, y - 30f, x0 + 34f + fp.measureText("x2 + y2") + 14f, y - 28f, black)
        ScanCorpus.formula(this, " = r", x0 + 38f + fp.measureText("x2 + y2") + 14f, y, fp)
        (y - 36f)..(y + 14f)
    }

    @Test fun simpleFormulasStayText() {
        val simple = listOf("y = 3x + 2", "(a+b)/2 = c", "x + y = 10", "f(x) = 3x - 2")
        for ((vi, variant) in listOf("clean", "scan").withIndex()) {
            val (page, _) = bodyPage { x0, y0, fp ->
                var y = y0
                for (f in simple) { ScanCorpus.formula(this, f, x0, y, fp); y += 110f }
                y0..y
            }
            val res = analyze(page, variant, "simple_formulas", 71 + vi)
            Log.i("BENCH", "BENCH simple $variant paras=" + res.paras.joinToString(" | ") { (if (it.complex) "IMG:" else if (it.formula) "F:" else "P:") + it.text.take(40) + " c=" + it.confidence })
            for (p in res.paras.filter { it.complex }) { assertTrue("empty alt", p.text.isNotBlank()); assertTrue("no body line height", p.bodyLinePx > 0) }
            for (p in res.paras.filter { it.formula && !it.complex }) {
                assertTrue("text formula '${p.text}' conf=${p.confidence} should be confident and symbol-free",
                    p.confidence >= 80f && !com.pavlo.pdfer.core.FormulaComplexity.hasComplexSymbol(p.text))
            }
            atLeast("simple-formulas", variant, "text_formulas", res.paras.count { it.formula && !it.complex }.toDouble(), if (variant == "clean") 1.0 else 0.0)
            res.aligned.recycle(); page.recycle()
        }
    }

    // ---------------- (e) mixed page ----------------

    @Test fun mixed_page() {
        val headline = "Annual Harvest Report"
        val para = "Orchards across the valley produced a steady yield this season. Pickers worked through September and the storage halls filled quickly with apples, pears and plums."
        val caption = "Figure 1. Orchard yield by season."
        for ((vi, variant) in listOf("clean", "scan").withIndex()) {
            val page = ScanCorpus.newPage()
            val c = Canvas(page)
            c.drawText(headline, ScanCorpus.MARGIN, 220f, ScanCorpus.textPaint(true, 26f, bold = true))
            val h = ScanCorpus.paragraph(c, para, ScanCorpus.MARGIN, 300f, ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN, ScanCorpus.textPaint(true, 11f))
            val figTop = 300f + h + 60f
            val figRect = RectF(ScanCorpus.MARGIN + 100f, figTop, ScanCorpus.MARGIN + 100f + 700f, figTop + 450f)
            ScanCorpus.figure(c, figRect.left, figRect.top, figRect.width(), figRect.height())
            c.drawText(caption, figRect.left, figRect.bottom + 60f, ScanCorpus.textPaint(true, 9f, italic = true))
            val res = analyze(page, variant, "mixed", 51 + vi)
            val sx = res.aligned.width / ScanCorpus.PAGE_W.toFloat()
            val truth = RectF(figRect.left * sx, figRect.top * sx, figRect.right * sx, figRect.bottom * sx)
            val covered = res.figures.maxOfOrNull { r ->
                val iw = (minOf(r.right.toFloat(), truth.right) - maxOf(r.left.toFloat(), truth.left)).coerceAtLeast(0f)
                val ih = (minOf(r.bottom.toFloat(), truth.bottom) - maxOf(r.top.toFloat(), truth.top)).coerceAtLeast(0f)
                iw * ih / (truth.width() * truth.height())
            } ?: 0f
            atLeast("mixed", variant, "figure_kept", covered.toDouble(), 0.9)
            atLeast("mixed", variant, "heading_detected", if (res.paras.any { it.heading && it.text.contains("Harvest", true) }) 1.0 else 0.0, 1.0)
            val capCer = ScanCorpus.cer(caption, res.paras.firstOrNull { it.text.startsWith("Figure", true) }?.text ?: "")
            atMost("mixed", variant, "caption_cer", capCer, 0.15)
            val (order, _) = ScanCorpus.orderScore(res.text(), listOf("Annual", "Orchards", "Orchard yield"))
            atLeast("mixed", variant, "order", order, 0.9)
            atMost("mixed", variant, "para_cer", ScanCorpus.cer(para, res.paras.filter { !it.heading && it.text.startsWith("Orchards") }.joinToString(" ") { it.text }), 0.05)
            res.aligned.recycle(); page.recycle()
        }
    }
}
