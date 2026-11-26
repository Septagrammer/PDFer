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

/** OCR result for one page. [aligned] is the deskewed colour page; the caller owns (recycles) it. */
class AnalyzedPage(val paras: List<AnalyzedPara>, val figures: List<Rect>, val aligned: Bitmap)

/**
 * The production page-analysis path: deskew, binarize, column split, OCR, heading/formula
 * classification and Czech repair. `ReaderViewModel` and the instrumented quality benchmark
 * both go through [analyze], so the benchmark measures what users get.
 */
object PagePipeline {

    /** OCR the horizontal slice [y0, y1) of [bmp]; boxes are returned in [bmp] coordinates. */
    private suspend fun ocrSlice(bmp: Bitmap, y0: Int, y1: Int, quality: OcrQuality, tess: TessManager): List<TextPara> {
        val slice = withContext(Dispatchers.Default) { Bitmap.createBitmap(bmp, 0, y0, bmp.width, y1 - y0) }
        val out = ocrBand(slice, quality, tess).map {
            it.copy(box = Rect(it.box.left, it.box.top + y0, it.box.right, it.box.bottom + y0))
        }
        slice.recycle()
        return out
    }

    /** One table row as one paragraph: every cell is OCR'd on its own, joined left to right. */
    private suspend fun ocrTableRow(bmp: Bitmap, row: TableRow, quality: OcrQuality, tess: TessManager): List<TextPara> {
        val pad = 10
        val top = (row.top - 4).coerceAtLeast(0); val bottom = (row.bottom + 4).coerceAtMost(bmp.height)
        val cells = ArrayList<String>()
        for (cell in row.cells) {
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
            val t = tess.recognizeLine(crop, quality)
            crop.recycle()
            if (t.isNotBlank()) cells += t.replace(Regex("\\s+"), " ")
        }
        if (cells.isEmpty()) return emptyList()
        val box = Rect(row.cells.first().first, row.top, row.cells.last().last + 1, row.bottom)
        return listOf(TextPara(box, cells.joinToString(" "), false, 0, table = true))
    }

    /** Column-aware OCR of [bmp] (no tables): header band whole, then each column left to right. */
    private suspend fun ocrBand(bmp: Bitmap, quality: OcrQuality, tess: TessManager): List<TextPara> {
        val layout = withContext(Dispatchers.Default) { ColumnSplitter.analyze(bmp) }
        android.util.Log.d("PagePipeline", "layout columns=${layout.columns} header=${layout.headerBottomPx} size=${bmp.width}x${bmp.height}")
        if (layout.columns.size <= 1) return tess.recognizeParas(bmp, quality)
        val acc = ArrayList<TextPara>()
        val top = layout.headerBottomPx.coerceIn(0, bmp.height - 1)
        if (top > 8) {
            val header = withContext(Dispatchers.Default) { Bitmap.createBitmap(bmp, 0, 0, bmp.width, top) }
            acc += tess.recognizeParas(header, quality)   // header boxes are already page coords
            header.recycle()
        }
        val colH = bmp.height - top
        for (band in layout.columns) {
            val sub = withContext(Dispatchers.Default) {
                Bitmap.createBitmap(bmp, band.first, top, band.last - band.first + 1, colH)
            }
            tess.recognizeParas(sub, quality).forEach {
                acc += it.copy(box = Rect(it.box.left + band.first, it.box.top + top, it.box.right + band.first, it.box.bottom + top))
            }
            sub.recycle()
        }
        return acc
    }

    suspend fun analyze(
        rendered: Bitmap, quality: OcrQuality, enhance: Boolean, tess: TessManager,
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

        // Split into text columns ourselves and OCR each left-to-right, so reading order
        // is guaranteed even when columns' lines align (where Tesseract reads across).
        // A full-width header (spanning title) is OCR'd whole above the columns.
        // A table must be read row by row (cells left to right), never column by column, so it
        // is carved out first; the text above and below it goes through the normal path.
        val table = withContext(Dispatchers.Default) { TableFinder.find(ocrBmp) }
        android.util.Log.d("PagePipeline", "table=${table?.let { "${it.rows.size} rows ${it.top}..${it.bottom}" }}")
        val paras = if (table == null) {
            ocrBand(ocrBmp, quality, tess)
        } else {
            val acc = ArrayList<TextPara>()
            val pad = 6
            val aboveEnd = (table.top - pad).coerceIn(0, ocrBmp.height)
            if (aboveEnd > 12) acc += ocrSlice(ocrBmp, 0, aboveEnd, quality, tess)
            for (row in table.rows) acc += ocrTableRow(ocrBmp, row, quality, tess)
            val belowStart = (table.bottom + pad).coerceIn(0, ocrBmp.height)
            if (ocrBmp.height - belowStart > 12) acc += ocrSlice(ocrBmp, belowStart, ocrBmp.height, quality, tess)
            acc
        }
        if (ocrBmp !== aligned) ocrBmp.recycle()

        // Decide headings against PAGE-wide medians (consistent across columns). A heading
        // is either clearly taller than body text, OR a short standalone line (not a
        // full-width body paragraph) that is at least slightly taller than body.
        val body = paras.filter { it.lineHeightPx > 0 && it.box.height() >= it.lineHeightPx * 1.8f }
        val pool = body.ifEmpty { paras.filter { it.lineHeightPx > 0 } }
        val heights = pool.map { it.lineHeightPx }.sorted()
        val median = if (heights.isEmpty()) 0 else heights[heights.size / 2]
        val widths = pool.map { it.box.width() }.sorted()
        val medianW = if (widths.isEmpty()) 0 else widths[widths.size / 2]
        fun isHeading(p: TextPara): Boolean {
            if (median <= 0 || p.lineHeightPx <= 0) return false
            val tall = p.lineHeightPx >= median * 1.3f
            val shortLine = medianW > 0 && p.box.width() < medianW * 0.6f
            val singleLine = p.box.height() < median * 2f
            return tall || (shortLine && singleLine && p.lineHeightPx >= median * 1.05f)
        }
        val resolved = paras.mapNotNull { p ->
            val collapsed = Reflow.collapse(CzechText.normalize(p.text))
            if (collapsed.isEmpty()) return@mapNotNull null
            if (p.table) return@mapNotNull AnalyzedPara(p.box, collapsed, formula = false, heading = false)
            val heading = isHeading(p)
            // Headings stay headings; only non-heading lines are tested for formula-ness.
            AnalyzedPara(p.box, collapsed, !heading && MathText.isFormulaLike(collapsed), heading)
        }
        val figures = withContext(Dispatchers.Default) { FigureFinder.find(aligned, resolved.map { it.box }) }
        return AnalyzedPage(resolved, figures, aligned)
    }
}
