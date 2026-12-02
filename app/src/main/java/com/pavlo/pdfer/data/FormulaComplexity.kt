package com.pavlo.pdfer.data

import android.graphics.Bitmap
import android.graphics.Rect

/**
 * Decides when a formula is too complex to trust as text and is shown as a crop of the page instead.
 * Shared rule (identical on iOS): a formula is complex if ANY of
 *  1. mean OCR confidence < [MIN_CONFIDENCE] (0..100);
 *  2. its source region is taller than [MAX_HEIGHT_RATIO] x the body line height;
 *  3. its text contains a complex symbol ([hasComplexSymbol]);
 *  4. its region contains a horizontal fraction bar ([findFractionBar]).
 */
object FormulaComplexity {
    const val MIN_CONFIDENCE = 80f
    const val MAX_HEIGHT_RATIO = 1.6f
    const val BAR_MIN_WIDTH_FRACTION = 0.4f

    /** Crop padding around a formula image, in body line heights. */
    const val CROP_PAD = 0.25f

    private const val SYMBOLS = "√∫∑∏∂∞≤≥≠≈±→"

    /** Rule 3: a symbol plain text cannot carry, a Greek letter, or U+FFFD / "?" where a symbol was expected. */
    fun hasComplexSymbol(text: String): Boolean = text.any {
        it in SYMBOLS || it == '?' || it == '�' ||
            it in 'Ͱ'..'Ͽ' || it in 'ἀ'..'῿'
    }

    fun isComplex(text: String, confidence: Float, regionHeight: Int, bodyLineHeight: Int, hasBar: Boolean): Boolean =
        confidence < MIN_CONFIDENCE ||
            (bodyLineHeight > 0 && regionHeight > bodyLineHeight * MAX_HEIGHT_RATIO) ||
            hasComplexSymbol(text) || hasBar

    /**
     * A fraction bar in region coordinates. [inkTop]/[inkBottom] = vertical extent of the numerator above and
     * the denominator below the bar (contiguous ink, blank gaps under 0.5 line heights bridged).
     */
    data class Bar(val top: Int, val bottom: Int, val left: Int, val right: Int, val inkTop: Int, val inkBottom: Int)

    /**
     * Looks for a fraction bar in [ink] (row-major, [w] x [h], true = dark). The region is the formula box
     * widened/extended by the caller; [boxWidth] is the formula box width and [lineH] the body line height.
     * A bar is a band of at most 0.25 line heights (min 3 px) in which a dark run is at least 40% of [boxWidth]
     * wide, with ink both within one line height above and below it (inside the run's columns).
     */
    fun findFractionBar(ink: BooleanArray, w: Int, h: Int, boxWidth: Int, lineH: Int): Bar? {
        if (w <= 0 || h <= 0 || lineH <= 0 || boxWidth <= 0) return null
        val minRun = (boxWidth * BAR_MIN_WIDTH_FRACTION).toInt().coerceAtLeast(6)
        val maxThick = (lineH * 0.25f).toInt().coerceAtLeast(3)
        val minInk = (lineH / 4).coerceAtLeast(6)
        val gapTol = 2
        // Per row: longest dark run (bridging 1-2 px gaps) and where it is.
        val runLen = IntArray(h); val runL = IntArray(h)
        for (y in 0 until h) {
            var best = 0; var bestL = 0
            var start = -1; var last = -1
            for (x in 0 until w) {
                if (ink[y * w + x]) {
                    if (start < 0 || x - last > gapTol + 1) { start = x }
                    last = x
                    if (last - start + 1 > best) { best = last - start + 1; bestL = start }
                }
            }
            runLen[y] = best; runL[y] = bestL
        }
        var y = 0
        while (y < h) {
            if (runLen[y] < minRun) { y++; continue }
            var y2 = y
            while (y2 + 1 < h && runLen[y2 + 1] >= minRun) y2++
            val thick = y2 - y + 1
            if (thick <= maxThick) {
                // Columns of the band: widest run inside it.
                var l = Int.MAX_VALUE; var r = -1
                for (yy in y..y2) { l = minOf(l, runL[yy]); r = maxOf(r, runL[yy] + runLen[yy] - 1) }
                val above = inkCount(ink, w, l, r, maxOf(0, y - lineH), y - 1)
                val below = inkCount(ink, w, l, r, y2 + 1, minOf(h - 1, y2 + lineH))
                if (above >= minInk && below >= minInk) {
                    val gap = (lineH * 0.5f).toInt().coerceAtLeast(2)
                    return Bar(y, y2, l, r, extent(ink, w, h, l, r, y, -1, gap, lineH), extent(ink, w, h, l, r, y2, +1, gap, lineH))
                }
            }
            y = y2 + 1
        }
        return null
    }

    private fun inkCount(ink: BooleanArray, w: Int, l: Int, r: Int, y0: Int, y1: Int): Int {
        var n = 0
        for (y in y0..y1) { if (y < 0) continue; for (x in l..r) if (ink[y * w + x]) n++ }
        return n
    }

    /** Walks from [from] in direction [dir] while ink continues (blank runs under [gap] bridged), up to 1.5 line heights. */
    private fun extent(ink: BooleanArray, w: Int, h: Int, l: Int, r: Int, from: Int, dir: Int, gap: Int, lineH: Int): Int {
        var last = from; var blank = 0; var y = from + dir
        val limit = (lineH * 1.5f).toInt()
        while (y in 0 until h && kotlin.math.abs(y - from) <= limit) {
            var any = false
            for (x in l..r) if (ink[y * w + x]) { any = true; break }
            if (any) { last = y; blank = 0 } else { blank++; if (blank >= gap) break }
            y += dir
        }
        return last
    }

    /**
     * Fraction-bar search around a formula [box] on the colour/gray page [page]: the region is [box] extended by one
     * line height up and down and by a quarter of its width left and right. Returns the bar in PAGE coordinates.
     */
    fun findFractionBar(page: Bitmap, box: Rect, lineH: Int): Bar? {
        if (lineH <= 0) return null
        val padX = box.width() / 4
        val region = Rect(
            (box.left - padX).coerceAtLeast(0), (box.top - lineH).coerceAtLeast(0),
            (box.right + padX).coerceAtMost(page.width), (box.bottom + lineH).coerceAtMost(page.height),
        )
        val w = region.width(); val h = region.height()
        if (w < 8 || h < 8) return null
        val px = IntArray(w * h)
        page.getPixels(px, 0, w, region.left, region.top, w, h)
        val gray = IntArray(px.size) { ImagePrep.luma(px[it]) }
        val thr = ImagePrep.inkThreshold(gray)
        val ink = BooleanArray(px.size) { gray[it] < thr }
        val b = findFractionBar(ink, w, h, box.width(), lineH) ?: return null
        return Bar(b.top + region.top, b.bottom + region.top, b.left + region.left, b.right + region.left, b.inkTop + region.top, b.inkBottom + region.top)
    }

    // ---- unclaimed ink: parts of a formula Tesseract did not recognize (limits, stacked terms) ----

    /** Dark pixels of [bin] (a binarized, despeckled page) inside [r]; ink inside any of [masks] is cleared. */
    private fun maskedInk(bin: Bitmap, r: Rect, masks: List<Rect>): BooleanArray {
        val w = r.width(); val h = r.height()
        val px = IntArray(w * h)
        bin.getPixels(px, 0, w, r.left, r.top, w, h)
        val ink = BooleanArray(w * h) { ImagePrep.luma(px[it]) < 128 }
        for (m in masks) {
            val l = (m.left - 3 - r.left).coerceIn(0, w); val rr = (m.right + 3 - r.left).coerceIn(0, w)
            val t = (m.top - 3 - r.top).coerceIn(0, h); val b = (m.bottom + 3 - r.top).coerceIn(0, h)
            for (y in t until b) for (x in l until rr) ink[y * w + x] = false
        }
        return ink
    }

    /**
     * Grows a formula [box] over ink that was not recognized as any paragraph ([others] are the other paragraph
     * boxes): integral limits, a numerator or denominator Tesseract dropped. Looks up to 1.5 line heights above
     * and below (columns: the box widened by a quarter on each side); ink must continue without gaps of more than
     * three quarters of a line height (the first ink may be anywhere in the reach) and amount to at least a quarter line height of pixels to count.
     */
    fun extendOverUnclaimedInk(bin: Bitmap, box: Rect, others: List<Rect>, lineH: Int): Rect {
        if (lineH <= 0) return Rect(box)
        val reach = (lineH * 1.5f).toInt()
        val padX = box.width() / 4
        val r = Rect(
            (box.left - padX).coerceAtLeast(0), (box.top - reach).coerceAtLeast(0),
            (box.right + padX).coerceAtMost(bin.width), (box.bottom + reach).coerceAtMost(bin.height),
        )
        val w = r.width(); val h = r.height()
        if (w < 8 || h < 8) return Rect(box)
        val ink = maskedInk(bin, r, others)
        val minInk = (lineH / 4).coerceAtLeast(6)
        val gap = (lineH * 0.75f).toInt().coerceAtLeast(2)
        fun walk(from: Int, dir: Int): Int {
            var y = from; var blank = 0; var last = -1; var count = 0
            while (y in 0 until h) {
                var n = 0
                for (x in 0 until w) if (ink[y * w + x]) n++
                if (n > 0) { last = y; blank = 0; count += n } else { blank++; if (blank > gap && last >= 0) break }
                y += dir
            }
            return if (count >= minInk) last else -1
        }
        val out = Rect(box)
        val up = walk(box.top - r.top - 1, -1)
        if (up >= 0) out.top = minOf(out.top, r.top + up)
        val down = walk(box.bottom - r.top, +1)
        if (down >= 0) out.bottom = maxOf(out.bottom, r.top + down + 1)
        return out
    }

    /**
     * Fraction bars (with their numerator, denominator and same-row neighbours) that lie wholly in unrecognized
     * territory: the bar is a thin dark run of 1.5 to 8 line heights on the colour/gray page, with unclaimed ink
     * within one line height both above and below it. Returns the regions (page coordinates).
     */
    fun findOrphanFractions(page: Bitmap, bin: Bitmap, boxes: List<Rect>, lineH: Int): List<Rect> {
        if (lineH <= 0) return emptyList()
        val w = page.width; val h = page.height
        val minRun = (lineH * 1.5f).toInt(); val maxRun = lineH * 8
        val maxThick = (lineH * 0.25f).toInt().coerceAtLeast(3)
        val px = IntArray(w)
        val gray = IntArray(w * h)
        for (y in 0 until h) { page.getPixels(px, 0, w, 0, y, w, 1); for (x in 0 until w) gray[y * w + x] = ImagePrep.luma(px[x]) }
        val thr = ImagePrep.inkThreshold(gray)
        val out = ArrayList<Rect>()
        var y = 0
        fun run(row: Int): Triple<Int, Int, Int> {      // longest dark run (gaps up to 2 px bridged): length, left, right
            var best = 0; var bl = 0; var start = -1; var last = -1
            for (x in 0 until w) if (gray[row * w + x] < thr) {
                if (start < 0 || x - last > 3) start = x
                last = x
                if (last - start + 1 > best) { best = last - start + 1; bl = start }
            }
            return Triple(best, bl, bl + best - 1)
        }
        while (y < h) {
            val (len, l0, r0) = run(y)
            if (len < minRun || len > maxRun) { y++; continue }
            var y2 = y; var l = l0; var r = r0
            while (y2 + 1 < h) { val (n, nl, nr) = run(y2 + 1); if (n < minRun || n > maxRun) break; y2++; l = minOf(l, nl); r = maxOf(r, nr) }
            val thick = y2 - y + 1
            val inside = boxes.any { it.contains((l + r) / 2, (y + y2) / 2) }
            if (thick <= maxThick && !inside && out.none { it.contains((l + r) / 2, y) }) {
                val region = Rect(l, maxOf(0, y - (lineH * 1.5f).toInt()), r + 1, minOf(h, y2 + 1 + (lineH * 1.5f).toInt()))
                val ink = maskedInk(bin, region, boxes)
                val rw = region.width(); val rh = region.height()
                fun count(y0: Int, y1: Int): Int { var n = 0; for (yy in y0 until y1) for (x in 0 until rw) if (ink[yy * rw + x]) n++; return n }
                val barTop = y - region.top; val barBot = y2 + 1 - region.top
                val minInk = (lineH / 4).coerceAtLeast(6)
                val aboveN = count(maxOf(0, barTop - lineH), barTop); val belowN = count(barBot, minOf(rh, barBot + lineH))
                if (aboveN >= minInk && belowN >= minInk) {
                    val grown = extendOverUnclaimedInk(bin, Rect(l, y, r + 1, y2 + 1), boxes, lineH)
                    // Same-row neighbours ("= c"): unclaimed ink beside the bar within 0.6 line heights of it.
                    val band = Rect(maxOf(0, l - (lineH * 1.5f).toInt()), maxOf(0, y - (lineH * 0.6f).toInt()), minOf(w, r + 1 + lineH * 4), minOf(h, y2 + 1 + (lineH * 0.6f).toInt()))
                    val bi = maskedInk(bin, band, boxes); val bw = band.width()
                    var maxX = r + 1 - band.left; var cur = maxX; var blank = 0
                    for (x in (r + 1 - band.left) until bw) {
                        var any = false
                        for (yy in 0 until band.height()) if (bi[yy * bw + x]) { any = true; break }
                        if (any) { cur = x; blank = 0 } else { blank++; if (blank > lineH * 1.5f) break }
                    }
                    maxX = cur
                    grown.right = maxOf(grown.right, band.left + maxX + 1)
                    out += grown
                }
            }
            y = y2 + 1
        }
        return out
    }
}
