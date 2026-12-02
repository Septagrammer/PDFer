package com.pavlo.pdfer

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import com.pavlo.pdfer.core.PdfPageSource
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Random

/**
 * Synthetic scanned-document corpus with known ground truth. Pages are drawn with Canvas at
 * 150 dpi, optionally degraded like a scan (rotation, blur, uneven lighting, speckle, JPEG),
 * wrapped back into a one-page PDF and rendered through the production [PdfPageSource].
 */
object ScanCorpus {
    const val DPI = 150f
    const val PAGE_W = 1275          // 8.5in @150dpi
    const val PAGE_H = 1650          // 11in @150dpi
    const val MARGIN = 110f

    fun px(pt: Float) = pt * DPI / 72f

    fun textPaint(serif: Boolean, pt: Float, bold: Boolean = false, italic: Boolean = false) = TextPaint().apply {
        isAntiAlias = true
        color = Color.BLACK
        textSize = px(pt)
        val style = when {
            bold && italic -> Typeface.BOLD_ITALIC
            bold -> Typeface.BOLD
            italic -> Typeface.ITALIC
            else -> Typeface.NORMAL
        }
        typeface = Typeface.create(if (serif) Typeface.SERIF else Typeface.SANS_SERIF, style)
    }

    fun newPage(): Bitmap = Bitmap.createBitmap(PAGE_W, PAGE_H, Bitmap.Config.ARGB_8888).also { it.eraseColor(Color.WHITE) }

    /** Draws a wrapped paragraph; returns its height in px. */
    fun paragraph(c: Canvas, text: String, x: Float, y: Float, width: Float, paint: TextPaint, spacing: Float = 1.15f): Float {
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, width.toInt())
            .setAlignment(Layout.Alignment.ALIGN_NORMAL).setLineSpacing(0f, spacing).build()
        c.save(); c.translate(x, y); layout.draw(c); c.restore()
        return layout.height.toFloat()
    }

    /** Draws a formula with ^x / _x markup as real raised/lowered small glyphs. */
    fun formula(c: Canvas, markup: String, x: Float, baseline: Float, paint: TextPaint) {
        var cx = x
        val small = TextPaint(paint).apply { textSize = paint.textSize * 0.62f }
        var i = 0
        while (i < markup.length) {
            val ch = markup[i]
            if ((ch == '^' || ch == '_') && i + 1 < markup.length) {
                val dy = if (ch == '^') -paint.textSize * 0.38f else paint.textSize * 0.18f
                val t = markup[i + 1].toString()
                c.drawText(t, cx, baseline + dy, small)
                cx += small.measureText(t)
                i += 2
            } else {
                val t = ch.toString()
                c.drawText(t, cx, baseline, paint)
                cx += paint.measureText(t)
                i++
            }
        }
    }

    /** Photo-like block: smooth gradients and shapes. */
    fun figure(c: Canvas, left: Float, top: Float, w: Float, h: Float) {
        val p = Paint(Paint.ANTI_ALIAS_FLAG)
        p.shader = LinearGradient(left, top, left + w, top + h, Color.rgb(40, 70, 110), Color.rgb(200, 170, 120), Shader.TileMode.CLAMP)
        c.drawRect(left, top, left + w, top + h, p)
        p.shader = RadialGradient(left + w * 0.65f, top + h * 0.4f, h * 0.35f, Color.rgb(250, 240, 200), Color.rgb(120, 90, 60), Shader.TileMode.CLAMP)
        c.drawCircle(left + w * 0.65f, top + h * 0.4f, h * 0.35f, p)
        p.shader = null
        p.color = Color.rgb(60, 90, 50)
        c.drawRect(left, top + h * 0.75f, left + w, top + h, p)
    }

    // ---- degradation ----

    /** Scan-like degradation. [angle] degrees rotation, mild blur, uneven light, speckle, JPEG. */
    fun degrade(clean: Bitmap, seed: Int, angle: Float = 1.6f, jpegQuality: Int = 50): Bitmap {
        val rnd = Random(seed.toLong())
        val w = clean.width; val h = clean.height
        val rotated = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        rotated.eraseColor(Color.WHITE)
        Canvas(rotated).apply {
            rotate(angle, w / 2f, h / 2f)
            drawBitmap(clean, 0f, 0f, Paint(Paint.FILTER_BITMAP_FLAG))
        }
        val px = IntArray(w * h)
        rotated.getPixels(px, 0, w, 0, 0, w, h)
        rotated.recycle()
        // 3x3 box blur on gray
        val gray = IntArray(w * h) { val p = px[it]; (Color.red(p) * 77 + Color.green(p) * 150 + Color.blue(p) * 29) shr 8 }
        val blurred = IntArray(w * h)
        for (y in 0 until h) for (x in 0 until w) {
            var sum = 0; var n = 0
            for (dy in -1..1) for (dx in -1..1) {
                val xx = x + dx; val yy = y + dy
                if (xx in 0 until w && yy in 0 until h) { sum += gray[yy * w + xx]; n++ }
            }
            blurred[y * w + x] = sum / n
        }
        val out = IntArray(w * h)
        for (y in 0 until h) for (x in 0 until w) {
            // uneven lighting: darker toward the bottom-left, plus a soft diagonal shadow
            val light = 0.74f + 0.26f * (0.55f * x / w + 0.45f * (1f - y / h.toFloat()))
            var v = (blurred[y * w + x] * light).toInt()
            val r = rnd.nextFloat()
            if (r < 0.004f) v = rnd.nextInt(90)          // pepper specks
            else if (r < 0.006f) v = 255                  // salt specks
            v = v.coerceIn(0, 255)
            out[y * w + x] = Color.rgb(v, v, v)
        }
        val bmp = Bitmap.createBitmap(out, w, h, Bitmap.Config.ARGB_8888)
        val bytes = ByteArrayOutputStream().also { bmp.compress(Bitmap.CompressFormat.JPEG, jpegQuality, it) }.toByteArray()
        bmp.recycle()
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
    }

    /** Wraps [page] as a full-page image in a one-page PDF and renders it back (production path). */
    fun viaPdf(page: Bitmap, dir: File, name: String): Bitmap {
        val file = File(dir, "$name.pdf")
        val doc = PdfDocument()
        try {
            val info = PdfDocument.PageInfo.Builder(612, 792, 1).create()
            val p = doc.startPage(info)
            p.canvas.drawBitmap(page, null, android.graphics.RectF(0f, 0f, 612f, 792f), Paint(Paint.FILTER_BITMAP_FLAG))
            doc.finishPage(p)
            file.outputStream().use { doc.writeTo(it) }
        } finally { doc.close() }
        return PdfPageSource(file).use { it.render(0) }
    }

    // ---- metrics ----

    fun norm(s: String): String = s.replace(Regex("\\s+"), " ").trim()

    /** Levenshtein edit distance. */
    fun editDistance(a: String, b: String): Int {
        val prev = IntArray(b.length + 1) { it }
        val cur = IntArray(b.length + 1)
        for (i in 1..a.length) {
            cur[0] = i
            for (j in 1..b.length) {
                val cost = if (a[i - 1] == b[j - 1]) 0 else 1
                cur[j] = minOf(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            System.arraycopy(cur, 0, prev, 0, cur.size)
        }
        return prev[b.length]
    }

    fun cer(ref: String, hyp: String): Double {
        val r = norm(ref); val h = norm(hyp)
        return editDistance(r, h).toDouble() / r.length.coerceAtLeast(1)
    }

    /** Indices of [ref] characters that the optimal alignment matches exactly to [hyp]. */
    fun matchedRefIndices(ref: String, hyp: String): BooleanArray {
        val n = ref.length; val m = hyp.length
        val d = Array(n + 1) { IntArray(m + 1) }
        for (i in 0..n) d[i][0] = i
        for (j in 0..m) d[0][j] = j
        for (i in 1..n) for (j in 1..m) {
            val cost = if (ref[i - 1] == hyp[j - 1]) 0 else 1
            d[i][j] = minOf(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
        }
        val matched = BooleanArray(n)
        var i = n; var j = m
        while (i > 0 && j > 0) {
            val cost = if (ref[i - 1] == hyp[j - 1]) 0 else 1
            when {
                d[i][j] == d[i - 1][j - 1] + cost -> { if (cost == 0) matched[i - 1] = true; i--; j-- }
                d[i][j] == d[i - 1][j] + 1 -> i--
                else -> j--
            }
        }
        return matched
    }

    /** Fraction of consecutive found markers that appear in increasing order; found/total. */
    fun orderScore(text: String, markers: List<String>): Pair<Double, Double> {
        val pos = markers.map { Regex("\\b" + Regex.escape(it) + "\\b", RegexOption.IGNORE_CASE).find(text)?.range?.first ?: -1 }
        val found = pos.filter { it >= 0 }
        val found01 = found.size.toDouble() / markers.size
        if (found.size < 2) return (if (found.size == markers.size) 1.0 else 0.0) to found01
        var ok = 0
        for (i in 1 until found.size) if (found[i] > found[i - 1]) ok++
        return ok.toDouble() / (found.size - 1) to found01
    }
}
