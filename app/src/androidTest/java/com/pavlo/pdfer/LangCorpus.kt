package com.pavlo.pdfer

import android.graphics.Bitmap
import android.graphics.Canvas
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File

/**
 * The shared multi-language ground truth (repo-root testdata/ocr-languages.json, mounted into the
 * androidTest assets by a sourceSets entry, not copied) and page rendering for it. Android's system
 * fonts (Noto) cover all six scripts, so no font files are bundled.
 */
object LangCorpus {
    data class Entry(val code: String, val script: String, val rtl: Boolean, val tess: String, val text: List<String>)

    fun load(): List<Entry> {
        val ctx = InstrumentationRegistry.getInstrumentation().context
        val raw = ctx.assets.open("ocr-languages.json").bufferedReader().readText()
        val langs = Json.parseToJsonElement(raw).jsonObject.getValue("languages").jsonObject
        return langs.map { (code, v) ->
            val o = v.jsonObject
            Entry(
                code, o.getValue("script").jsonPrimitive.content, o.getValue("rtl").jsonPrimitive.content.toBoolean(),
                o.getValue("tesseract").jsonPrimitive.content, o.getValue("text").jsonArray.map { it.jsonPrimitive.content },
            )
        }
    }

    /** A one-column page with each of [paragraphs] as its own block (body text, 18 pt sans). */
    fun page(paragraphs: List<String>, pt: Float = 18f): Bitmap {
        val bmp = ScanCorpus.newPage()
        val c = Canvas(bmp)
        val paint = ScanCorpus.textPaint(false, pt)
        var y = 330f
        for (p in paragraphs) y += ScanCorpus.paragraph(c, p, ScanCorpus.MARGIN, y, ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN, paint) + 40f
        return bmp
    }

    /** Render [page] through a one-page PDF (production render path), degrading it like a scan if [scan]. */
    fun render(page: Bitmap, dir: File, name: String, scan: Boolean, seed: Int): Bitmap {
        val src = if (scan) ScanCorpus.degrade(page, seed, angle = 0.8f + (seed % 4) * 0.5f, jpegQuality = 55) else page
        val out = ScanCorpus.viaPdf(src, dir, name)
        if (src !== page) src.recycle()
        return out
    }

    /** CER with whitespace ignored for scripts written without spaces (ja); plain otherwise. */
    fun cer(code: String, ref: String, hyp: String): Double =
        if (code == "ja") ScanCorpus.cer(ref.replace(Regex("\\s+"), ""), hyp.replace(Regex("\\s+"), "")) else ScanCorpus.cer(ref, hyp)
}
