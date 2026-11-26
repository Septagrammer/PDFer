package com.pavlo.pdfer

import android.graphics.Canvas
import android.util.Log
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.pavlo.pdfer.data.OcrQuality
import com.pavlo.pdfer.data.PagePipeline
import com.pavlo.pdfer.data.TessManager
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Per-character recall and CER for every Czech diacritic (lower and upper case) through the
 * production OCR path (PDF -> PagePipeline incl. CzechText), at 11/14/18 pt, serif and sans,
 * clean and scan-degraded. Output: "BENCH czech <FAST|BEST> recall_<char>=<v>" and
 * "BENCH czech <FAST|BEST> cer_<size>_<font>_<variant>=<v>".
 */
@RunWith(AndroidJUnit4::class)
class CzechDiacriticsBenchmarkTest {
    private val ctx get() = ApplicationProvider.getApplicationContext<PdferApp>()
    private val dir by lazy { File(ctx.cacheDir, "czech").apply { mkdirs() } }

    companion object {
        val LOWER = listOf(
            "Příliš žluťoučký kůň úpěl ďábelské ódy.",
            "Dívka zpívala píseň, zatímco ďáblové tančili na louce.",
            "Žlutý kůň snědl pět šedých ryb a nedbal na řeč.",
        )
        val UPPER = "ČESKÁ ŘEKA ŠUMÍ. ŽÁBA ŤUKÁ NA ĎÁBLA. ÉRA, ÓDA A ÚKOL. KŮŇ VĚŽ TÝDEN."
        val CHARS = "áéíóúýčďěňřšťžůÁÉÍÓÚÝČĎĚŇŘŠŤŽŮ".toList()
    }

    private fun log(q: String, metric: String, v: Double) {
        val line = "BENCH czech $q $metric=${"%.3f".format(v)}"
        Log.i("BENCH", line); println(line)
    }

    private data class Result(val recall: Map<Char, Pair<Int, Int>>, val cers: Map<String, Double>, val ocr: Map<String, String>)

    private fun measure(quality: OcrQuality, tess: TessManager): Result {
        val total = HashMap<Char, Int>(); val hit = HashMap<Char, Int>()
        val cers = LinkedHashMap<String, Double>()
        val ocr = LinkedHashMap<String, String>()
        var seed = 100
        for (pt in listOf(11f, 14f, 18f)) for (serif in listOf(true, false)) for (variant in listOf("clean", "scan")) {
            seed++
            val page = ScanCorpus.newPage()
            val c = Canvas(page)
            val paint = ScanCorpus.textPaint(serif, pt)
            var y = 170f
            val blocks = LOWER + UPPER
            for (b in blocks) y += ScanCorpus.paragraph(c, b, ScanCorpus.MARGIN, y, ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN, paint) + 36f
            val ref = ScanCorpus.norm(blocks.joinToString(" "))
            val name = "cz_${pt.toInt()}_${if (serif) "serif" else "sans"}_$variant"
            val src = if (variant == "scan") ScanCorpus.degrade(page, seed, angle = 0.8f + (seed % 4) * 0.6f, jpegQuality = 45 + (seed % 3) * 5) else page
            val rendered = ScanCorpus.viaPdf(src, dir, name)
            if (src !== page) src.recycle()
            val res = runBlocking { PagePipeline.analyze(rendered, quality, true, tess) }
            val hyp = ScanCorpus.norm(res.paras.joinToString(" ") { it.text })
            res.aligned.recycle(); page.recycle()
            cers["${pt.toInt()}_${if (serif) "serif" else "sans"}_$variant"] = ScanCorpus.cer(ref, hyp)
            ocr[name] = hyp
            val matched = ScanCorpus.matchedRefIndices(ref, hyp)
            ref.forEachIndexed { i, ch ->
                if (ch in CHARS) {
                    total[ch] = (total[ch] ?: 0) + 1
                    if (matched[i]) hit[ch] = (hit[ch] ?: 0) + 1
                }
            }
        }
        return Result(CHARS.associateWith { (hit[it] ?: 0) to (total[it] ?: 0) }, cers, ocr)
    }

    private fun run(quality: OcrQuality, minRecall: Double, maxCer: Double, perCharFloor: Double, tess: TessManager) {
        val r = measure(quality, tess)
        val q = quality.name
        var sumHit = 0; var sumTot = 0
        for ((ch, ht) in r.recall) {
            val rec = ht.first.toDouble() / ht.second.coerceAtLeast(1)
            sumHit += ht.first; sumTot += ht.second
            log(q, "recall_$ch", rec)
        }
        log(q, "recall_all", sumHit.toDouble() / sumTot)
        for ((k, v) in r.cers) log(q, "cer_$k", v)
        log(q, "cer_mean", r.cers.values.average())
        r.ocr.forEach { (k, v) -> Log.i("BENCH", "BENCH czech $q ocr_$k=${v.take(300)}") }
        assertTrue("$q overall diacritic recall ${sumHit.toDouble() / sumTot} < $minRecall", sumHit.toDouble() / sumTot >= minRecall)
        assertTrue("$q mean CER ${r.cers.values.average()} > $maxCer", r.cers.values.average() <= maxCer)
        for ((ch, ht) in r.recall) {
            val rec = ht.first.toDouble() / ht.second.coerceAtLeast(1)
            assertTrue("$q recall of '$ch' = $rec", rec >= perCharFloor)
        }
    }

    @Test
    fun fastRecallAndCer() {
        val tess = TessManager(ctx)
        try { // measured 2026-11-25 on the emulator: recall_all 0.877, mean CER 0.036, worst char 0.333 (ť, ž)
        run(OcrQuality.FAST, 0.83, 0.06, 0.25, tess) } finally { tess.shutdown() }
    }

    @Test
    fun bestRecallAndCer() {
        val tess = TessManager(ctx)
        try {
            if (!tess.bestAvailable()) {
                val ok = runBlocking { tess.downloadBest { } }
                if (!ok) { log("BEST", "unavailable_no_network", 1.0) }
                assumeTrue("tessdata_best could not be downloaded (no network)", ok)
            }
            // measured: recall_all 0.791, mean CER 0.064, worst char 0.083 (ú). BEST is currently WORSE than FAST here.
            run(OcrQuality.BEST, 0.74, 0.09, 0.05, tess)
        } finally { tess.shutdown() }
    }
}
