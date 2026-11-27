package com.pavlo.pdfer.data

import android.graphics.Bitmap
import android.graphics.Rect
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.abs

/** A paragraph after collapsing line wraps, flagged as formula and/or heading. */
data class AnalyzedPara(
    val box: Rect, val text: String, val formula: Boolean, val heading: Boolean = false,
)

/**
 * OCR result for one page. [aligned] is the deskewed colour page; the caller owns (recycles) it.
 * [languages] is the language set the text was recognized with (detected on this page when none
 * was given); [detection] is set only when detection ran for this call; [confidence] is the mean
 * word confidence of the final recognition (0..100).
 */
class AnalyzedPage(
    val paras: List<AnalyzedPara>, val figures: List<Rect>, val aligned: Bitmap,
    val languages: List<String> = emptyList(),
    val detection: Detection? = null,
    val confidence: Double = 0.0,
)

/** Heading decision against the page's body medians (pure, unit-tested). */
object HeadingRule {
    /** A formula-like line must be at least this much taller than body text to be a heading (others: 1.3x). */
    const val FORMULA_MIN_RATIO = 1.6f

    fun isHeading(lineHeight: Int, median: Int, width: Int, medianWidth: Int, boxHeight: Int, formulaLike: Boolean): Boolean {
        if (median <= 0 || lineHeight <= 0) return false
        if (formulaLike) return lineHeight >= median * FORMULA_MIN_RATIO
        val tall = lineHeight >= median * 1.3f
        val shortLine = medianWidth > 0 && width < medianWidth * 0.6f
        val singleLine = boxHeight < median * 2f
        return tall || (shortLine && singleLine && lineHeight >= median * 1.05f)
    }
}

/**
 * The production page-analysis path: deskew, binarize, language detection, column split, OCR,
 * heading/formula classification and Czech repair. `ReaderViewModel` and the instrumented
 * benchmarks both go through [analyze], so the benchmarks measure what users get.
 */
object PagePipeline {

    /** Everything one OCR run needs: engine, quality, language set, reading direction and a confidence sink. */
    private class Run(
        val tess: TessManager, val quality: OcrQuality, val langs: List<String>, val rtl: Boolean, val stats: OcrStats,
    )

    /** OCR the horizontal slice [y0, y1) of [bmp]; boxes are returned in [bmp] coordinates. */
    private suspend fun ocrSlice(bmp: Bitmap, y0: Int, y1: Int, run: Run): List<TextPara> {
        val slice = withContext(Dispatchers.Default) { Bitmap.createBitmap(bmp, 0, y0, bmp.width, y1 - y0) }
        val out = ocrBand(slice, run).map {
            it.copy(box = Rect(it.box.left, it.box.top + y0, it.box.right, it.box.bottom + y0))
        }
        slice.recycle()
        return out
    }

    /** One table row as one paragraph: every cell is OCR'd on its own, joined in reading order. */
    private suspend fun ocrTableRow(bmp: Bitmap, row: TableRow, run: Run): List<TextPara> {
        val pad = 10
        val top = (row.top - 4).coerceAtLeast(0); val bottom = (row.bottom + 4).coerceAtMost(bmp.height)
        val cells = ArrayList<String>()
        for (cell in (if (run.rtl) row.cells.reversed() else row.cells)) {
            val l = (cell.first - 4).coerceAtLeast(0); val r = (cell.last + 5).coerceAtMost(bmp.width)
            if (r - l < 2 || bottom - top < 2) continue
            val crop = withContext(Dispatchers.Default) {
                val padded = Bitmap.createBitmap(r - l + 2 * pad, bottom - top + 2 * pad, Bitmap.Config.ARGB_8888)
                padded.eraseColor(android.graphics.Color.WHITE)
                val src = Bitmap.createBitmap(bmp, l, top, r - l, bottom - top)
                android.graphics.Canvas(padded).drawBitmap(src, pad.toFloat(), pad.toFloat(), null)
                src.recycle()
                padded
            }
            val t = run.tess.recognizeLine(crop, run.quality, run.langs)
            crop.recycle()
            val cell = OcrDebris.cleanCell(t.replace(Regex("\\s+"), " "))
            if (cell.isNotEmpty()) cells += cell
        }
        if (cells.isEmpty()) return emptyList()
        val box = Rect(row.cells.first().first, row.top, row.cells.last().last + 1, row.bottom)
        return listOf(TextPara(box, cells.joinToString(" "), false, 0, table = true))
    }

    /**
     * Column-aware OCR of [bmp] (no tables): header band whole, then each column in reading order
     * (left to right, or right to left for RTL languages).
     */
    private suspend fun ocrBand(bmp: Bitmap, run: Run): List<TextPara> {
        val layout = withContext(Dispatchers.Default) { ColumnSplitter.analyze(bmp) }
        android.util.Log.d("PagePipeline", "layout columns=${layout.columns} header=${layout.headerBottomPx} size=${bmp.width}x${bmp.height}")
        if (layout.columns.size <= 1) return run.tess.recognizeParas(bmp, run.quality, run.langs, run.stats)
        val acc = ArrayList<TextPara>()
        val top = layout.headerBottomPx.coerceIn(0, bmp.height - 1)
        if (top > 8) {
            val header = withContext(Dispatchers.Default) { Bitmap.createBitmap(bmp, 0, 0, bmp.width, top) }
            acc += run.tess.recognizeParas(header, run.quality, run.langs, run.stats)   // header boxes are already page coords
            header.recycle()
        }
        val colH = bmp.height - top
        for (band in (if (run.rtl) layout.columns.reversed() else layout.columns)) {
            val sub = withContext(Dispatchers.Default) {
                Bitmap.createBitmap(bmp, band.first, top, band.last - band.first + 1, colH)
            }
            run.tess.recognizeParas(sub, run.quality, run.langs, run.stats).forEach {
                acc += it.copy(box = Rect(it.box.left + band.first, it.box.top + top, it.box.right + band.first, it.box.bottom + top))
            }
            sub.recycle()
        }
        return acc
    }

    /** OCR of the whole (binarized) page with one language set: tables row by row, the rest by columns. */
    private suspend fun ocrPage(ocrBmp: Bitmap, run: Run): List<TextPara> {
        // A table must be read row by row (cells in reading order), never column by column, so it
        // is carved out first; the text above and below it goes through the normal path.
        val table = withContext(Dispatchers.Default) { TableFinder.find(ocrBmp) }
        android.util.Log.d("PagePipeline", "table=${table?.let { "${it.rows.size} rows ${it.top}..${it.bottom}" }}")
        if (table == null) return ocrBand(ocrBmp, run)
        val acc = ArrayList<TextPara>()
        val pad = 6
        val aboveEnd = (table.top - pad).coerceIn(0, ocrBmp.height)
        if (aboveEnd > 12) acc += ocrSlice(ocrBmp, 0, aboveEnd, run)
        for (row in table.rows) acc += ocrTableRow(ocrBmp, row, run)
        val belowStart = (table.bottom + pad).coerceIn(0, ocrBmp.height)
        if (ocrBmp.height - belowStart > 12) acc += ocrSlice(ocrBmp, belowStart, ocrBmp.height, run)
        return acc
    }

    /** True when [paras] read in [langs] are mostly in a writing system the language set cannot produce. */
    internal fun scriptDisagrees(paras: List<TextPara>, langs: List<String>): Boolean {
        val text = paras.joinToString(" ") { it.text }
        val shares = ScriptText.shares(text)
        val total = shares.values.sum()
        if (total < 30) return false
        val expected = langs.mapNotNull { Languages.get(it)?.script }.toSet() + LangScript.LATIN
        val foreign = shares.filterKeys { it !in expected }.values.sum()
        return foreign.toDouble() / total >= 0.6
    }

    private class Recognized(val paras: List<TextPara>, val stats: OcrStats, val langs: List<String>)

    private suspend fun recognize(ocrBmp: Bitmap, quality: OcrQuality, langs: List<String>, tess: TessManager): Recognized {
        // Required (FAST) models are fetched on demand; if the network is down, recognition continues
        // with what is on the device and TessManager.status reports what is missing.
        tess.provision(OcrQuality.FAST, langs)
        val stats = OcrStats()
        val paras = ocrPage(ocrBmp, Run(tess, quality, langs, Languages.isRtl(langs), stats))
        return Recognized(paras, stats, langs)
    }

    /**
     * Analyze one rendered page. [languages] = the document's languages (null or empty = detect on this
     * page). With given languages the page is still checked: if its text is mostly in another writing
     * system, or confidence is very low, the page's language is re-detected and the better read kept.
     */
    suspend fun analyze(
        rendered: Bitmap, quality: OcrQuality, enhance: Boolean, tess: TessManager,
        languages: List<String>? = null,
        detector: LanguageDetector = LanguageDetector(tess),
    ): AnalyzedPage {
        val angle = if (enhance) {
            withContext(Dispatchers.Default) { ImagePrep.estimateSkewDegrees(rendered) }
        } else 0f
        android.util.Log.d("PagePipeline", "skew=$angle")
        val aligned =
            if (abs(angle) >= ImagePrep.MIN_SKEW) {
                withContext(Dispatchers.Default) { ImagePrep.rotate(rendered, angle).also { rendered.recycle() } }
            } else rendered
        val ocrBmp = if (enhance) withContext(Dispatchers.Default) { ImagePrep.binarize(aligned) } else aligned

        // Language: given for the document, otherwise detected here.
        var detection: Detection? = null
        var langs = Languages.normalize(languages.orEmpty())
        if (langs.isEmpty()) {
            detection = detector.detect(ocrBmp)
            langs = detection.languages
        }

        // Split into text columns ourselves and OCR each in reading order, so order is guaranteed even
        // when columns' lines align (where Tesseract reads across). A full-width header is OCR'd whole.
        var rec = recognize(ocrBmp, quality, langs, tess)

        // Per-page check against the document's languages.
        if (detection == null && (rec.stats.mean < 50.0 && rec.stats.characters > 0 || scriptDisagrees(rec.paras, langs))) {
            val d = detector.detect(ocrBmp)
            val primaryScript = Languages.get(langs.first())?.script
            val differs = d.script != primaryScript && d.languages.first() != langs.first()
            android.util.Log.d("PagePipeline", "page check: conf=${rec.stats.mean} redetect=${d.languages} differs=$differs")
            if (differs) {
                val alt = recognize(ocrBmp, quality, d.languages, tess)
                if (alt.stats.mean > rec.stats.mean) { rec = alt; langs = d.languages; detection = d }
            }
        }
        if (ocrBmp !== aligned) ocrBmp.recycle()
        val paras = rec.paras

        // Decide headings against PAGE-wide medians (consistent across columns). A heading
        // is either clearly taller than body text, OR a short standalone line (not a
        // full-width body paragraph) that is at least slightly taller than body.
        val body = paras.filter { it.lineHeightPx > 0 && it.box.height() >= it.lineHeightPx * 1.8f }
        val pool = body.ifEmpty { paras.filter { it.lineHeightPx > 0 } }
        val heights = pool.map { it.lineHeightPx }.sorted()
        val median = if (heights.isEmpty()) 0 else heights[heights.size / 2]
        val widths = pool.map { it.box.width() }.sorted()
        val medianW = if (widths.isEmpty()) 0 else widths[widths.size / 2]
        fun isHeading(p: TextPara, formulaLike: Boolean): Boolean = HeadingRule.isHeading(
            p.lineHeightPx, median, p.box.width(), medianW, p.box.height(), formulaLike,
        )
        val primary = langs.firstOrNull()
        val czech = "cs" in langs
        val resolved = paras.mapNotNull { p ->
            val cleaned = if (p.table) p.text else OcrDebris.cleanParagraph(p.text)
            if (cleaned.isEmpty()) return@mapNotNull null
            val repaired = cleaned.split('\n').joinToString("\n") { ScriptText.repairLookalikes(it, langs) }
            val collapsed = Reflow.collapse(if (czech) CzechText.normalize(repaired) else repaired, primary)
            if (collapsed.isEmpty()) return@mapNotNull null
            if (p.table && OcrDebris.isRuleDebris(collapsed)) return@mapNotNull null
            if (p.table) return@mapNotNull AnalyzedPara(p.box, collapsed, formula = false, heading = false)
            val formulaLike = MathText.isFormulaLike(collapsed)
            val heading = isHeading(p, formulaLike)
            // Headings stay headings; only non-heading lines are tested for formula-ness.
            AnalyzedPara(p.box, collapsed, !heading && formulaLike, heading)
        }
        val figures = withContext(Dispatchers.Default) { FigureFinder.find(aligned, resolved.map { it.box }) }
        return AnalyzedPage(resolved, figures, aligned, langs, detection, rec.stats.mean)
    }
}
