package com.pavlo.pdfer.data

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import kotlin.math.abs

/**
 * Lightweight scan enhancement, pure Kotlin (no OpenCV):
 *   grayscale → deskew (projection-profile angle search) → Otsu binarization.
 *
 * Helps Tesseract on tilted, low-contrast, or noisy scans. The original page is
 * never modified — this runs only on the bitmap fed to OCR.
 */
object ImagePrep {

    fun enhance(src: Bitmap, binarize: Boolean = true): Bitmap {
        val gray = toGray(src)
        val angle = estimateSkewDegrees(gray)
        val deskewed = if (abs(angle) >= 0.4f) rotate(gray, angle).also { gray.recycle() } else gray
        if (!binarize) return deskewed
        return otsu(deskewed).also { if (it != deskewed) deskewed.recycle() }
    }

    /** Smallest skew worth correcting, in degrees. */
    const val MIN_SKEW = 0.4f

    /** Rotate [src] by [deg] around its center, same size, white background. Original colors kept. */
    fun rotate(src: Bitmap, deg: Float): Bitmap = rotateWhite(src, deg)

    /** Grayscale + Otsu binarization (no deskew). For feeding aligned pages to OCR. */
    fun binarize(src: Bitmap): Bitmap {
        val gray = toGray(src)
        return otsu(gray).also { if (it != gray) gray.recycle() }
    }

    /**
     * Median height (px) of the text lines of a binarized page, from the row ink profile: runs of rows
     * with ink (gaps of up to 2 rows bridged) of at least 8 px. 0 when no line is found. Includes
     * ascenders, descenders and above/below-base marks, so it is the "line box" Tesseract normalises.
     */
    fun estimateLineHeight(bin: Bitmap): Int {
        val w = bin.width; val h = bin.height
        val px = IntArray(w * h)
        bin.getPixels(px, 0, w, 0, 0, w, h)
        val minInk = (w * 0.003f).toInt().coerceAtLeast(3)
        val runs = ArrayList<Int>()
        var start = -1; var lastInk = -1
        for (y in 0 until h) {
            var n = 0
            val row = y * w
            for (x in 0 until w) if (luma(px[row + x]) < 128) n++
            if (n >= minInk) {
                if (start < 0) start = y else if (y - lastInk > 3) { runs += lastInk - start + 1; start = y }
                lastInk = y
            }
        }
        if (start >= 0) runs += lastInk - start + 1
        val lines = runs.filter { it >= 8 }.sorted()
        return if (lines.isEmpty()) 0 else lines[lines.size / 2]
    }

    internal fun luma(p: Int): Int =
        (Color.red(p) * 77 + Color.green(p) * 150 + Color.blue(p) * 29) shr 8

    private fun toGray(src: Bitmap): Bitmap {
        val w = src.width; val h = src.height
        val px = IntArray(w * h)
        src.getPixels(px, 0, w, 0, 0, w, h)
        for (i in px.indices) {
            val g = luma(px[i])
            px[i] = Color.rgb(g, g, g)
        }
        return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
    }

    private fun rotateWhite(src: Bitmap, deg: Float): Bitmap {
        val out = Bitmap.createBitmap(src.width, src.height, Bitmap.Config.ARGB_8888)
        val c = Canvas(out)
        c.drawColor(Color.WHITE)
        val m = Matrix().apply { postRotate(deg, src.width / 2f, src.height / 2f) }
        c.drawBitmap(src, m, Paint(Paint.FILTER_BITMAP_FLAG))
        return out
    }

    /**
     * Estimate skew in degrees by rotating a downscaled copy through a small range
     * and picking the angle whose horizontal dark-pixel projection is most "peaky"
     * (text rows line up → high sum of squared per-row darkness).
     */
    fun estimateSkewDegrees(gray: Bitmap): Float {
        val scale = if (gray.width > 900) 900f / gray.width else 1f
        val small = if (scale < 1f)
            Bitmap.createScaledBitmap(gray, (gray.width * scale).toInt(), (gray.height * scale).toInt(), true)
        else gray

        val w = small.width; val h = small.height
        val px = IntArray(w * h)
        small.getPixels(px, 0, w, 0, 0, w, h)
        // Unevenly lit scans: without flattening, Otsu marks the shaded side as "ink" and the
        // row-peakiness score then locks onto the shading instead of the text lines.
        flattenBackground(px, w, h)
        if (small != gray) small.recycle()
        val flat = Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
        val threshold = inkThreshold(px)

        var bestAngle = 0f
        var bestScore = scoreRows(flat, threshold)
        var a = -4f
        val buf = IntArray(w * h)
        while (a <= 4f) {
            if (a != 0f) {
                val r = rotateWhite(flat, a)
                val s = scoreRows(r, threshold, buf)
                if (s > bestScore) { bestScore = s; bestAngle = a }
                r.recycle()
            }
            a += 0.5f
        }
        flat.recycle()
        return bestAngle
    }

    /**
     * "Peakiness" of the horizontal dark-pixel projection: Σ(dark_row²) normalized by
     * total dark pixels. Normalizing removes the bias toward angles that simply keep
     * more ink on-screen (rotation pushes corner pixels into alpha=0 white), so the
     * winner is the angle with the sharpest row peaks — i.e. text horizontal.
     */
    private fun scoreRows(bmp: Bitmap, threshold: Int, reuse: IntArray? = null): Double {
        val w = bmp.width; val h = bmp.height
        val px = reuse ?: IntArray(w * h)
        bmp.getPixels(px, 0, w, 0, 0, w, h)
        var sumSq = 0.0
        var total = 0L
        for (y in 0 until h) {
            var dark = 0
            val row = y * w
            for (x in 0 until w) {
                val p = px[row + x]
                if (Color.alpha(p) > 0 && luma(p) < threshold) dark++
            }
            sumSq += dark.toDouble() * dark
            total += dark
        }
        return if (total == 0L) 0.0 else sumSq / total
    }

    /**
     * Threshold for a background-flattened page (paper ~255). Plain Otsu on a sparse page
     * (few lines, lots of paper) splits shades of paper instead of ink from paper and lands
     * far too high, turning faint shading black; clamping keeps it in the ink/paper valley.
     */
    internal fun inkThreshold(px: IntArray): Int = otsuThreshold(px).coerceIn(90, 165)

    internal fun otsuThreshold(px: IntArray): Int {
        val hist = IntArray(256)
        for (p in px) if (Color.alpha(p) > 0) hist[luma(p)]++
        val total = hist.sum()
        if (total == 0) return 128
        var sum = 0.0
        for (t in 0..255) sum += t.toDouble() * hist[t]
        var sumB = 0.0; var wB = 0; var maxVar = 0.0; var thr = 128
        for (t in 0..255) {
            wB += hist[t]; if (wB == 0) continue
            val wF = total - wB; if (wF == 0) break
            sumB += t.toDouble() * hist[t]
            val mB = sumB / wB
            val mF = (sum - sumB) / wF
            val between = wB.toDouble() * wF * (mB - mF) * (mB - mF)
            if (between > maxVar) { maxVar = between; thr = t }
        }
        return thr
    }

    private fun otsu(gray: Bitmap): Bitmap {
        val w = gray.width; val h = gray.height
        val px = IntArray(w * h)
        gray.getPixels(px, 0, w, 0, 0, w, h)
        flattenBackground(px, w, h)
        val thr = inkThreshold(px)
        val black = Color.BLACK; val white = Color.WHITE
        for (i in px.indices) {
            px[i] = if (Color.alpha(px[i]) > 0 && luma(px[i]) < thr) black else white
        }
        despeckle(px, w, h, speckleArea(w))
        removeRules(px, w, h)
        despeckle(px, w, h, speckleArea(w))
        clearBorder(px, w, h)
        return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
    }

    /**
     * Flat-field correction for unevenly lit scans. A single global Otsu threshold turns the
     * dark side of a shaded page solid black (and the text on it unreadable). The paper
     * brightness is estimated per 32 px cell (75th percentile of luma, so text ink does not
     * pull it down), widened by a 5x5-cell max filter, smoothed, and every pixel is divided
     * by it. Floored at [MIN_PAPER] so genuinely dark regions (figures) stay dark.
     */
    internal fun flattenBackground(px: IntArray, w: Int, h: Int) {
        val cell = 32
        val cw = (w + cell - 1) / cell; val ch = (h + cell - 1) / cell
        if (cw < 2 || ch < 2) return
        val bg = FloatArray(cw * ch)
        val hist = IntArray(256)
        for (cy in 0 until ch) for (cx in 0 until cw) {
            java.util.Arrays.fill(hist, 0)
            var n = 0
            for (y in cy * cell until minOf(h, (cy + 1) * cell)) for (x in cx * cell until minOf(w, (cx + 1) * cell)) {
                hist[luma(px[y * w + x])]++; n++
            }
            val target = n * 0.25f
            var acc = 0; var v = 255
            while (v > 0) { acc += hist[v]; if (acc >= target) break; v-- }
            bg[cy * cw + cx] = v.toFloat()
        }
        val widened = FloatArray(cw * ch)
        for (cy in 0 until ch) for (cx in 0 until cw) {
            var m = 0f
            for (dy in -2..2) for (dx in -2..2) {
                val x = cx + dx; val y = cy + dy
                if (x in 0 until cw && y in 0 until ch && bg[y * cw + x] > m) m = bg[y * cw + x]
            }
            widened[cy * cw + cx] = m
        }
        val smooth = FloatArray(cw * ch)
        for (cy in 0 until ch) for (cx in 0 until cw) {
            var sum = 0f; var n = 0
            for (dy in -1..1) for (dx in -1..1) {
                val x = cx + dx; val y = cy + dy
                if (x in 0 until cw && y in 0 until ch) { sum += widened[y * cw + x]; n++ }
            }
            smooth[cy * cw + cx] = sum / n
        }
        for (y in 0 until h) {
            // bilinear sample of the cell grid at cell centres
            val fy = ((y + 0.5f) / cell - 0.5f).coerceIn(0f, ch - 1f)
            val y0 = fy.toInt(); val y1 = minOf(y0 + 1, ch - 1); val ty = fy - y0
            for (x in 0 until w) {
                val fx = ((x + 0.5f) / cell - 0.5f).coerceIn(0f, cw - 1f)
                val x0 = fx.toInt(); val x1 = minOf(x0 + 1, cw - 1); val tx = fx - x0
                val top = smooth[y0 * cw + x0] * (1 - tx) + smooth[y0 * cw + x1] * tx
                val bot = smooth[y1 * cw + x0] * (1 - tx) + smooth[y1 * cw + x1] * tx
                val paper = maxOf(MIN_PAPER, top * (1 - ty) + bot * ty)
                val g = (luma(px[y * w + x]) * 255f / paper).toInt().coerceIn(0, 255)
                px[y * w + x] = Color.rgb(g, g, g)
            }
        }
    }

    private const val MIN_PAPER = 150f

    /**
     * Erases table/box ruling lines from a binarized buffer: horizontal black runs longer than
     * ~3% of the page width and vertical runs longer than ~3% of its height are not text
     * (the longest horizontal stroke of a glyph is a small fraction of that). Ruling lines
     * make Tesseract's layout analysis treat the whole table as a graphic and return nothing.
     */
    // Irregular positions so the samples do not all land on crossings of a regular grid.
    private val SAMPLE_FRACTIONS = listOf(0.113f, 0.231f, 0.347f, 0.463f, 0.571f, 0.689f, 0.797f, 0.913f)

    internal fun removeRules(px: IntArray, w: Int, h: Int) {
        val black = Color.BLACK
        val minH = (w * 0.03f).toInt().coerceAtLeast(40)
        val minV = (h * 0.03f).toInt().coerceAtLeast(40)
        val maxThick = (w * 14f / 2300f).toInt().coerceAtLeast(6)
        val mark = BooleanArray(w * h)
        // A long run is a ruling line only if it is thin where it is crossed vertically
        // (horizontally for vertical runs), judged by the median of five samples so that crossings
        // with perpendicular rules do not hide a line; merged blurry glyph rows are thick there.
        fun thickV(x: Int, y: Int): Int {
            var a = y; var b = y
            while (a > 0 && px[(a - 1) * w + x] == black && y - a < maxThick * 3) a--
            while (b < h - 1 && px[(b + 1) * w + x] == black && b - y < maxThick * 3) b++
            return b - a + 1
        }
        fun thickH(x: Int, y: Int): Int {
            var a = x; var b = x
            while (a > 0 && px[y * w + a - 1] == black && x - a < maxThick * 3) a--
            while (b < w - 1 && px[y * w + b + 1] == black && b - x < maxThick * 3) b++
            return b - a + 1
        }
        for (y in 0 until h) {
            var x = 0
            while (x < w) {
                if (px[y * w + x] == black) {
                    val s = x
                    while (x < w && px[y * w + x] == black) x++
                    if (x - s >= minH) {
                        val samples = SAMPLE_FRACTIONS.map { thickV(s + ((x - s) * it).toInt(), y) }.sorted()
                        if (samples[samples.size / 2] <= maxThick) for (k in s until x) mark[y * w + k] = true
                    }
                } else x++
            }
        }
        for (x in 0 until w) {
            var y = 0
            while (y < h) {
                if (px[y * w + x] == black) {
                    val s = y
                    while (y < h && px[y * w + x] == black) y++
                    if (y - s >= minV) {
                        val samples = SAMPLE_FRACTIONS.map { thickH(x, s + ((y - s) * it).toInt()) }.sorted()
                        if (samples[samples.size / 2] <= maxThick) for (k in s until y) mark[k * w + x] = true
                    }
                } else y++
            }
        }
        for (i in px.indices) if (mark[i]) px[i] = Color.WHITE
    }

    /** Whites out a 2% frame: scanner edges and deskew wedges are never document text. */
    internal fun clearBorder(px: IntArray, w: Int, h: Int) {
        val bx = (w * 0.02f).toInt(); val by = (h * 0.02f).toInt()
        for (y in 0 until h) {
            val edgeY = y < by || y >= h - by
            for (x in 0 until w) if (edgeY || x < bx || x >= w - bx) px[y * w + x] = Color.WHITE
        }
    }

    /** Largest isolated black blob (px) treated as scanner dust, scaled to the page width. */
    internal fun speckleArea(width: Int): Int {
        val k = width / 2300f
        return (12f * k * k).toInt().coerceAtLeast(3)
    }

    /**
     * Removes 8-connected black components smaller than [minArea] pixels from a binarized
     * buffer (black = opaque black, anything else white). Salt-and-pepper dust otherwise
     * makes Tesseract's layout analysis discard whole text blocks as noise.
     *
     * A small component is kept when it is a full stop sitting on the baseline between two glyph-sized
     * components (see [isDecimalPoint]): a decimal point is no bigger than dust, and deleting it turned
     * "4.20" into "420" on scans.
     */
    internal fun despeckle(px: IntArray, w: Int, h: Int, minArea: Int) {
        if (minArea <= 1) return
        val black = Color.BLACK
        val seen = ByteArray(w * h)
        var stack = IntArray(1024)
        val scratch = IntArray(minArea)
        val bigBoxes = ArrayList<IntArray>()     // x0, x1, y0, y1 of glyph-sized components
        val smalls = ArrayList<IntArray>()       // x0, x1, y0, y1, then the pixel indices
        for (start in px.indices) {
            if (px[start] != black || seen[start].toInt() != 0) continue
            var sp = 0
            stack[sp++] = start; seen[start] = 1
            var count = 0
            var x0 = w; var x1 = -1; var y0 = h; var y1 = -1
            while (sp > 0) {
                val cur = stack[--sp]
                if (count < minArea) scratch[count] = cur
                count++
                val cx = cur % w; val cy = cur / w
                if (cx < x0) x0 = cx
                if (cx > x1) x1 = cx
                if (cy < y0) y0 = cy
                if (cy > y1) y1 = cy
                for (dy in -1..1) {
                    val ny = cy + dy
                    if (ny < 0 || ny >= h) continue
                    for (dx in -1..1) {
                        val nx = cx + dx
                        if (nx < 0 || nx >= w || (dx == 0 && dy == 0)) continue
                        val ni = ny * w + nx
                        if (px[ni] == black && seen[ni].toInt() == 0) {
                            seen[ni] = 1
                            if (sp == stack.size) stack = stack.copyOf(stack.size * 2)
                            stack[sp++] = ni
                        }
                    }
                }
            }
            if (count < minArea) smalls += intArrayOf(x0, x1, y0, y1) + scratch.copyOf(count)
            else bigBoxes += intArrayOf(x0, x1, y0, y1)
        }
        val glyphH = medianGlyphHeight(bigBoxes)
        for (c in smalls) {
            if (glyphH > 0 && isDecimalPoint(c[0], c[1], c[2], c[3], glyphH, bigBoxes)) continue
            for (k in 4 until c.size) px[c[k]] = Color.WHITE
        }
    }

    /** Median height of glyph-sized components (8 px up to 400 px), 0 when there are too few to say. */
    private fun medianGlyphHeight(boxes: List<IntArray>): Int {
        val hs = boxes.map { it[3] - it[2] + 1 }.filter { it in 8..400 }.sorted()
        return if (hs.size < 8) 0 else hs[hs.size / 2]
    }

    /**
     * A small blob is a full stop (decimal point) when it is compact and no taller than 30% of a glyph, and a
     * glyph-sized component lies on each side within 0.7 glyph heights with the blob at its foot (its vertical
     * centre in the lower third of the neighbour). Random dust almost never lands exactly there.
     */
    internal fun isDecimalPoint(x0: Int, x1: Int, y0: Int, y1: Int, glyphH: Int, big: List<IntArray>): Boolean {
        val dw = x1 - x0 + 1; val dh = y1 - y0 + 1
        if (dw < 2 || dh < 2 || dw > glyphH * 0.3f || dh > glyphH * 0.3f) return false
        val cy = (y0 + y1) / 2
        val reach = glyphH * 0.7f
        var left = false; var right = false
        for (b in big) {
            val bh = b[3] - b[2] + 1
            if (bh < glyphH * 0.5f || bh > glyphH * 1.6f) continue
            if (cy < b[3] - bh * 0.35f || cy > b[3] + glyphH * 0.1f) continue
            if (b[1] < x0 && x0 - b[1] <= reach) left = true
            else if (b[0] > x1 && b[0] - x1 <= reach) right = true
            if (left && right) return true
        }
        return false
    }
}
