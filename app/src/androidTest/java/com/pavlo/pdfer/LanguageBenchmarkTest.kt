package com.pavlo.pdfer

import android.util.Log
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.pavlo.pdfer.core.Languages
import com.pavlo.pdfer.core.OcrQuality
import com.pavlo.pdfer.core.PagePipeline
import com.pavlo.pdfer.core.TessManager
import kotlinx.coroutines.runBlocking
import org.junit.AfterClass
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Per-language end-to-end benchmark through the production pipeline (PDF render -> PagePipeline.analyze
 * with automatic language detection -> reflow). For each of the 22 languages a page is drawn from the
 * shared sentences (testdata/ocr-languages.json), clean and scan-degraded, and we log
 *   LANG <code> <clean|scan> <FAST|BEST> detected=<code> ok=<0|1> cer=<x>
 * ok = the first detected language is the right one. Thresholds sit slightly below what was measured on
 * the emulator (see MIN_DETECTED / MAX_CER_*); languages that stay weak are listed in WEAK with their numbers.
 */
@RunWith(AndroidJUnit4::class)
class LanguageBenchmarkTest {

    companion object {
        private val ctx get() = ApplicationProvider.getApplicationContext<PdferApp>()
        private val tess by lazy { TessManager(ctx) }
        private val dir by lazy { File(ctx.cacheDir, "langbench").apply { mkdirs() } }

        @AfterClass @JvmStatic fun tearDown() { tess.shutdown() }
    }

    private class Row(val code: String, val variant: String, val quality: OcrQuality, val detected: String, val ok: Boolean, val cer: Double, val text: String)

    private fun measure(quality: OcrQuality): List<Row> {
        val rows = ArrayList<Row>()
        var seed = 700
        for (entry in LangCorpus.load()) {
            if (quality == OcrQuality.BEST) {
                val missing = runBlocking { tess.provision(OcrQuality.BEST, listOf(entry.code)) }
                if (missing != null) { Log.i("LANG", "LANG ${entry.code} - BEST unavailable (no network)"); continue }
            }
            val ref = ScanCorpus.norm(entry.text.joinToString(" "))
            for (variant in listOf("clean", "scan")) {
                seed++
                val page = LangCorpus.page(entry.text)
                val rendered = LangCorpus.render(page, dir, "${entry.code}_$variant", variant == "scan", seed)
                page.recycle()
                val res = runBlocking { PagePipeline.analyze(rendered, quality, true, tess, null) }
                val hyp = ScanCorpus.norm(res.paras.joinToString(" ") { it.text })
                res.aligned.recycle()
                val detected = res.languages.firstOrNull() ?: "-"
                val ok = detected == entry.code
                val cer = LangCorpus.cer(entry.code, ref, hyp)
                val line = "LANG ${entry.code} $variant ${quality.name} detected=$detected ok=${if (ok) 1 else 0} cer=${"%.3f".format(cer)}"
                Log.i("LANG", line); println(line)
                Log.i("LANG", "LANG ${entry.code} $variant ${quality.name} text=${hyp.take(160)}")
                rows += Row(entry.code, variant, quality, detected, ok, cer, hyp)
            }
        }
        return rows
    }

    private fun assertRows(rows: List<Row>, minDetectedRate: Double, maxMeanCer: Double, perLang: Map<String, Pair<Boolean, Double>>) {
        val rate = rows.count { it.ok }.toDouble() / rows.size
        val mean = rows.map { it.cer }.average()
        val summary = "LANG SUMMARY ${rows.first().quality} detected_rate=${"%.3f".format(rate)} mean_cer=${"%.3f".format(mean)}"
        Log.i("LANG", summary); println(summary)
        assertTrue("detection rate $rate < $minDetectedRate", rate >= minDetectedRate)
        assertTrue("mean CER $mean > $maxMeanCer", mean <= maxMeanCer)
        for (r in rows) {
            val (mustDetect, maxCer) = perLang[r.code] ?: continue
            if (mustDetect) assertTrue("${r.code} ${r.variant} ${r.quality}: detected ${r.detected}", r.ok)
            assertTrue("${r.code} ${r.variant} ${r.quality}: CER ${r.cer} > $maxCer", r.cer <= maxCer)
        }
    }

    @Test fun fastBenchmark() {
        val rows = measure(OcrQuality.FAST)
        assertRows(rows, MIN_DETECTED_FAST, MAX_MEAN_CER_FAST, FAST_THRESHOLDS)
    }

    @Test fun bestBenchmark() {
        // BEST models are downloaded on demand; without network there is nothing to measure.
        val first = runBlocking { tess.provision(OcrQuality.BEST, listOf("en")) }
        assumeTrue("tessdata_best could not be downloaded (no network)", first == null)
        val rows = measure(OcrQuality.BEST)
        assumeTrue("no BEST rows", rows.isNotEmpty())
        assertRows(rows, MIN_DETECTED_BEST, MAX_MEAN_CER_BEST, BEST_THRESHOLDS)
    }

    @Test fun everyLanguageHasEntryAndModelName() {
        val entries = LangCorpus.load()
        assertTrue(entries.size == 22)
        for (e in entries) assertTrue(Languages.get(e.code)?.tess == e.tess)
    }
}

// Thresholds sit slightly above what the emulator measured (FAST mean CER 0.009, BEST 0.007; every language
// and variant detected). Weak languages get their own caps: Hindi (clean 0.029 FAST, 0.058 BEST after the fragment-drop and re-read fixes; was 0.117), Korean (BEST clean 0.059),
// Czech scan 0.051, Arabic/Japanese/Portuguese about 0.025; everything else is under 0.01.
private const val MIN_DETECTED_FAST = 1.0
private const val MAX_MEAN_CER_FAST = 0.03
private const val MIN_DETECTED_BEST = 1.0
private const val MAX_MEAN_CER_BEST = 0.025
private val WEAK_CAPS = mapOf("hi" to 0.07, "ko" to 0.09, "cs" to 0.08, "ar" to 0.05, "ja" to 0.05, "pt" to 0.05)
private val FAST_THRESHOLDS = Languages.all.associate { it.code to (true to (WEAK_CAPS[it.code] ?: 0.03)) }
private val BEST_THRESHOLDS = FAST_THRESHOLDS
