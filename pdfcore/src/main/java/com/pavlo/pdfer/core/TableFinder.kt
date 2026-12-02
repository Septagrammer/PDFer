package com.pavlo.pdfer.core

import android.graphics.Bitmap

/** One table row: its pixel band ([top] inclusive, [bottom] exclusive) and cell x-ranges, left to right. */
data class TableRow(val top: Int, val bottom: Int, val cells: List<IntRange>)

/** A detected table: rows in top-to-bottom order, [top]/[bottom] bound them on the page. */
data class TableRegion(val top: Int, val bottom: Int, val rows: List<TableRow>)

/**
 * Detects a table on a (binarized, deskewed, rule-free) page so it can be OCR'd cell by cell
 * and row by row instead of being read column by column.
 *
 * Text rows come from the horizontal ink profile. A row is split into cells wherever the
 * horizontal gap exceeds ~2 text heights (word gaps are far smaller). A table is a run of
 * >= 4 consecutive rows with >= 2 cells where most rows have >= 3 cells, and whose cells fill
 * only a minority of their column pitch. That last test separates tables from multi-column
 * prose, whose columns are almost as wide as their pitch.
 */
object TableFinder {
    private const val TARGET_W = 1000
    private const val MIN_ROWS = 4
    private const val MAX_FILL = 0.6f

    private fun dark(p: Int): Boolean =
        (((p shr 16) and 0xFF) * 77 + ((p shr 8) and 0xFF) * 150 + (p and 0xFF) * 29) shr 8 < 128

    private class Row(val y0: Int, val y1: Int, val segs: List<IntRange>)

    fun find(bmp: Bitmap): TableRegion? {
        val fullW = bmp.width; val fullH = bmp.height
        if (fullW < 200 || fullH < 200) return null
        val scale = if (fullW > TARGET_W) TARGET_W.toFloat() / fullW else 1f
        val w = (fullW * scale).toInt().coerceAtLeast(1)
        val h = (fullH * scale).toInt().coerceAtLeast(1)
        val small = if (scale < 1f) Bitmap.createScaledBitmap(bmp, w, h, true) else bmp
        val px = IntArray(w * h)
        small.getPixels(px, 0, w, 0, 0, w, h)
        if (small !== bmp) small.recycle()

        val ink = IntArray(h)
        for (y in 0 until h) { var n = 0; for (x in 0 until w) if (dark(px[y * w + x])) n++; ink[y] = n }

        // Text-row bands (small gaps of 1-3 px, e.g. around i-dots, are bridged).
        val rows = ArrayList<Row>()
        var y = 0
        while (y < h) {
            if (ink[y] < 2) { y++; continue }
            val y0 = y
            var last = y
            while (y < h && y - last <= 3) { if (ink[y] >= 2) last = y; y++ }
            val y1 = last + 1
            val rh = y1 - y0
            if (rh < 5) { y = y1 + 1; continue }          // dust / rule remnant: ignored, does not break a run
            if (rh in 5..80) rows.add(Row(y0, y1, segments(px, w, y0, y1, rh)))
            else rows.add(Row(y0, y1, emptyList()))   // too tall (figure/blob): breaks a table run
            y = y1 + 1
        }

        var best: List<Row>? = null
        var i = 0
        while (i < rows.size) {
            if (rows[i].segs.size < 2) { i++; continue }
            var j = i
            while (j < rows.size && rows[j].segs.size >= 2) j++
            val run = rows.subList(i, j)
            if (isTable(run) && (best == null || run.size > best.size)) best = run
            i = j
        }
        val table = best ?: return null
        val inv = 1f / scale
        return TableRegion(
            top = (table.first().y0 * inv).toInt(),
            bottom = (table.last().y1 * inv).toInt().coerceAtMost(fullH),
            rows = table.map { r ->
                TableRow(
                    (r.y0 * inv).toInt(), (r.y1 * inv).toInt().coerceAtMost(fullH),
                    r.segs.map { (it.first * inv).toInt()..(it.last * inv).toInt().coerceAtMost(fullW - 1) },
                )
            },
        )
    }

    private fun segments(px: IntArray, w: Int, y0: Int, y1: Int, rh: Int): List<IntRange> {
        val gap = maxOf(8, (2.0f * rh).toInt())
        val segs = ArrayList<IntRange>()
        var start = -1; var lastInk = -1
        for (x in 0 until w) {
            var any = false
            for (yy in y0 until y1) if (dark(px[yy * w + x])) { any = true; break }
            if (any) {
                if (start < 0) start = x else if (x - lastInk > gap) { segs.add(start..lastInk); start = x }
                lastInk = x
            }
        }
        if (start >= 0) segs.add(start..lastInk)
        return segs
    }

    private fun isTable(run: List<Row>): Boolean {
        if (run.size < MIN_ROWS) return false
        val counts = run.map { it.segs.size }.sorted()
        val median = counts[counts.size / 2]
        if (median < 3) return false
        if (run.count { it.segs.size >= 3 } < run.size * 0.6f) return false
        val fills = ArrayList<Float>()
        for (r in run) {
            if (r.segs.size != median) continue
            for (k in 0 until r.segs.size - 1) {
                val pitch = r.segs[k + 1].first - r.segs[k].first
                if (pitch > 0) fills.add((r.segs[k].last - r.segs[k].first + 1).toFloat() / pitch)
            }
        }
        if (fills.isEmpty()) return false
        fills.sort()
        return fills[fills.size / 2] < MAX_FILL
    }
}
