package com.pavlo.pdfer

import android.util.Log
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.pavlo.pdfer.data.OcrQuality
import com.pavlo.pdfer.data.PagePipeline
import com.pavlo.pdfer.data.TessManager
import kotlinx.coroutines.runBlocking
import org.junit.AfterClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Regression for a Devanagari page: no stray fragment line, no Latin junk ("hid") for a Devanagari word,
 * clean CER well under the old 0.117.
 */
@RunWith(AndroidJUnit4::class)
class HindiScriptTest {
    companion object {
        private val ctx get() = ApplicationProvider.getApplicationContext<PdferApp>()
        private val tess by lazy { TessManager(ctx) }
        private val dir by lazy { File(ctx.cacheDir, "hindi").apply { mkdirs() } }
        @AfterClass @JvmStatic fun tearDown() { tess.shutdown() }
    }

    @Test fun bestCleanHindiIsBetterThanBefore() {
        val missing = runBlocking { tess.provision(OcrQuality.BEST, listOf("hi")) }
        org.junit.Assume.assumeTrue("tessdata_best not downloadable (offline)", missing == null)
        val (lines, cer) = run("clean", OcrQuality.BEST)
        // BEST clean still drops two matras (was 0.117 before the fragment fix); capped, not solved.
        assertTrue("Hindi BEST clean CER $cer", cer < 0.07)
        assertTrue("fragment line in $lines", lines.none { l -> l.count { !it.isWhitespace() } < 4 })
    }

    private fun run(variant: String, quality: OcrQuality = OcrQuality.FAST): Pair<List<String>, Double> {
        val entry = LangCorpus.load().first { it.code == "hi" }
        val page = LangCorpus.page(entry.text)
        val rendered = LangCorpus.render(page, dir, "hi_${variant}_${quality.name}", variant == "scan", 702)
        page.recycle()
        val res = runBlocking { PagePipeline.analyze(rendered, quality, true, tess, null) }
        val lines = res.paras.map { it.text }
        res.aligned.recycle()
        val cer = ScanCorpus.cer(ScanCorpus.norm(entry.text.joinToString(" ")), ScanCorpus.norm(lines.joinToString(" ")))
        Log.i("LANG", "LANG HINDI $variant cer=${"%.3f".format(cer)} langs=${res.languages} lines=$lines")
        assertEquals(listOf("hi"), res.languages)
        return lines to cer
    }

    @Test fun cleanHindiHasNoLatinJunkOrFragmentLines() {
        val (lines, cer) = run("clean")
        assertTrue("Hindi clean CER $cer", cer < 0.03)
        assertFalse("Latin junk in a Devanagari page: $lines", lines.any { l -> l.any { it in 'a'..'z' || it in 'A'..'Z' } })
        assertTrue("fragment line in $lines", lines.none { l -> l.count { !it.isWhitespace() } < 4 })
    }

    @Test fun scanHindiStaysReadable() {
        val (lines, cer) = run("scan")
        assertTrue("Hindi scan CER $cer", cer < 0.08)
        assertTrue("Latin junk in $lines", lines.none { l -> l.any { it in 'a'..'z' || it in 'A'..'Z' } })
    }

    /** Hindi + English with both languages given: the Devanagari line must not turn into Latin look-alikes. */
    @Test fun mixedHindiAndEnglishKeepsEachScript() {
        val entry = LangCorpus.load().first { it.code == "hi" }
        val page = LangCorpus.page(listOf(entry.text[0], "Reading long documents on a small screen is tiresome."))
        val rendered = LangCorpus.render(page, dir, "hi_mixed", false, 703)
        page.recycle()
        val res = runBlocking { PagePipeline.analyze(rendered, OcrQuality.FAST, true, tess, listOf("hi", "en")) }
        val lines = res.paras.map { it.text }
        res.aligned.recycle()
        Log.i("LANG", "LANG HINDI mixed lines=$lines")
        val hindi = lines.first()
        assertTrue("first line should be Devanagari: $lines", hindi.count { it.code in 0x0900..0x097F } >= 20)
        assertFalse("Latin junk inside the Devanagari line: $hindi", hindi.any { it in 'a'..'z' })
        assertTrue("English sentence lost: $lines", lines.joinToString(" ").contains("small screen", ignoreCase = true))
    }
}
