package com.pavlo.pdfer.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Rect
import com.googlecode.tesseract.android.TessBaseAPI
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.io.FilterInputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL

/** Opens a model download. Injectable so tests can simulate a missing network. */
fun interface ModelDownloader {
    @Throws(IOException::class)
    fun open(url: String): InputStream
}

object HttpModelDownloader : ModelDownloader {
    override fun open(url: String): InputStream {
        val c = URL(url).openConnection() as HttpURLConnection
        c.connectTimeout = 15_000
        c.readTimeout = 30_000
        try {
            if (c.responseCode !in 200..299) throw IOException("OCR model download failed: HTTP ${c.responseCode}")
            return object : FilterInputStream(c.inputStream) {
                override fun close() { try { super.close() } finally { c.disconnect() } }
            }
        } catch (e: IOException) {
            c.disconnect(); throw e
        }
    }
}

/** What the model store is doing, for the reader's banner and settings sheet. */
sealed interface ModelStatus {
    data object Idle : ModelStatus
    data class Downloading(val label: String, val progress: Float, val best: Boolean) : ModelStatus
    /** [codes] = languages whose model is unavailable; [detection] = script detection models; [best] = only the Best set. */
    data class Missing(val codes: List<String>, val detection: Boolean, val best: Boolean) : ModelStatus
}

/** Mean-confidence accumulator over several recognition calls (weighted by text length). */
class OcrStats {
    private var weighted = 0.0
    private var chars = 0
    fun add(conf: Int, textLength: Int) { weighted += conf.toDouble() * textLength; chars += textLength }
    val mean: Double get() = if (chars == 0) 0.0 else weighted / chars
    val characters: Int get() = chars
}

/** Result of one throw-away recognition pass used for language detection. */
data class DetectionPass(val text: String, val confidence: Int)

/**
 * Owns the Tesseract engines and the on-disk models. The native API is not thread-safe, so all
 * recognition is serialized through a mutex and runs on the Default dispatcher.
 *
 * Models (all tessdata_fast unless noted):
 *  - eng, rus, ukr, ces: bundled in assets, copied out on first launch.
 *  - the other languages and `script/<Script>` detection models: downloaded on demand into
 *    filesDir/tessdata (same directory, so the engine sees them as one set).
 *  - BEST: tessdata_best for the document's languages, downloaded on demand into filesDir/best/tessdata.
 * Every download goes through one serialized, fail-closed path: temp file, fsync, atomic rename,
 * so a model becomes visible only when complete. Failed downloads are remembered for a few minutes
 * (so paging offline is not slowed by repeated timeouts) until the user retries.
 */
class TessManager(
    private val appContext: Context,
    private val downloader: ModelDownloader = HttpModelDownloader,
    private val clock: () -> Long = System::currentTimeMillis,
) {

    private val fastDir: File = appContext.filesDir                 // contains tessdata/
    private val bestDir: File = File(appContext.filesDir, "best")   // contains tessdata/

    private val mutex = Mutex()
    private val provisioningMutex = Mutex()
    private val engines = LinkedHashMap<String, TessBaseAPI>()      // LRU, access order kept manually
    private val failedAt = java.util.concurrent.ConcurrentHashMap<String, Long>()

    private val _status = MutableStateFlow<ModelStatus>(ModelStatus.Idle)
    val status: StateFlow<ModelStatus> = _status.asStateFlow()

    // --- model files ---

    private fun fastFile(tess: String) = File(fastDir, "tessdata/$tess.traineddata")
    private fun scriptFile(s: LangScript) = File(fastDir, "tessdata/script/${s.model}.traineddata")
    private fun bestFile(tess: String) = File(bestDir, "tessdata/$tess.traineddata")
    private fun File.ok() = exists() && length() > 0

    private fun ensureFastData() {
        val tessdata = File(fastDir, "tessdata").apply { mkdirs() }
        val assets = appContext.assets
        for (name in assets.list("tessdata").orEmpty()) {
            val out = File(tessdata, name)
            if (out.exists() && out.length() > 0) continue
            val tmp = File(tessdata, "$name.part")
            try {
                assets.open("tessdata/$name").use { input ->
                    FileOutputStream(tmp).use { output ->
                        input.copyTo(output)
                        output.fd.sync()
                    }
                }
                if (tmp.length() == 0L || !tmp.renameTo(out)) {
                    throw IOException("Could not provision OCR model $name")
                }
            } finally {
                tmp.delete()
            }
        }
    }

    fun fastAvailable(codes: Collection<String>): Boolean {
        ensureFastData()
        return Languages.tessCodes(codes).all { fastFile(it).ok() }
    }

    fun scriptAvailable(script: LangScript): Boolean = scriptFile(script).ok()

    /** True when every tessdata_best model for [codes] (plus English) is on disk. */
    fun bestAvailable(codes: Collection<String> = Languages.bundled): Boolean =
        Languages.tessCodes(Languages.engineLanguages(codes)).all { bestFile(it).ok() }

    /** Language codes in [codes] whose model is not on disk for [quality]. */
    fun missingLanguages(quality: OcrQuality, codes: Collection<String>): List<String> {
        ensureFastData()
        return Languages.normalize(codes).filter { c ->
            val t = Languages.get(c)!!.tess
            if (quality == OcrQuality.BEST) !bestFile(t).ok() else !fastFile(t).ok()
        }
    }

    // --- provisioning ---

    private class Job(val url: String, val dest: File, val label: String, val best: Boolean, val lang: String?, val script: LangScript?)

    private fun jobsFor(quality: OcrQuality, codes: Collection<String>, scripts: Collection<LangScript>, includeFast: Boolean): List<Job> {
        val jobs = ArrayList<Job>()
        val fastBase = "https://github.com/tesseract-ocr/tessdata_fast/raw/main"
        val bestBase = "https://github.com/tesseract-ocr/tessdata_best/raw/main"
        for (c in Languages.ocrLanguages(Languages.engineLanguages(codes))) {
            val t = Languages.get(c)!!.tess
            if (includeFast && !fastFile(t).ok()) jobs += Job("$fastBase/$t.traineddata", fastFile(t), Languages.displayName(c), false, c, null)
            if (quality == OcrQuality.BEST && !bestFile(t).ok()) jobs += Job("$bestBase/$t.traineddata", bestFile(t), Languages.displayName(c), true, c, null)
        }
        for (s in scripts) if (!scriptFile(s).ok()) {
            jobs += Job("$fastBase/script/${s.model}.traineddata", scriptFile(s), s.model + " script", false, null, s)
        }
        return jobs
    }

    private fun fetch(job: Job) {
        job.dest.parentFile?.mkdirs()
        val tmp = File(job.dest.parentFile, "${job.dest.name}.part")
        try {
            downloader.open(job.url).use { input ->
                FileOutputStream(tmp).use { output ->
                    input.copyTo(output, 64 * 1024)
                    output.fd.sync()
                }
            }
            // A model becomes visible only after its complete temporary file has been synced
            // and atomically switched into place.
            if (tmp.length() < MIN_MODEL_BYTES || !tmp.renameTo(job.dest)) {
                throw IOException("Could not install OCR model ${job.dest.name}")
            }
        } finally {
            tmp.delete()
        }
    }

    /**
     * Make the models for [codes] (and the detection [scripts]) available, downloading what is
     * missing. FAST models are always ensured (they are also the fallback for BEST); tessdata_best
     * only when [quality] is BEST. Never throws for network failures: it returns, and publishes via
     * [status], what is still missing. Failures are not retried automatically for a few minutes
     * unless [force] (the Retry button).
     */
    suspend fun provision(
        quality: OcrQuality,
        codes: Collection<String>,
        scripts: Collection<LangScript> = emptyList(),
        includeFast: Boolean = true,
        force: Boolean = false,
        onProgress: (Float) -> Unit = {},
    ): ModelStatus.Missing? = withContext(Dispatchers.IO) {
        provisioningMutex.withLock {
            ensureFastData()
            if (force) failedAt.clear()
            val jobs = jobsFor(quality, codes, scripts, includeFast)
            val failedJobs = ArrayList<Job>()
            jobs.forEachIndexed { i, job ->
                val key = job.dest.absolutePath
                val last = failedAt[key]
                if (last != null && clock() - last < RETRY_BACKOFF_MS) { failedJobs += job; return@forEachIndexed }
                _status.value = ModelStatus.Downloading(job.label, i.toFloat() / jobs.size, job.best)
                onProgress(i.toFloat() / jobs.size)
                try {
                    fetch(job)
                    failedAt.remove(key)
                } catch (e: Exception) {
                    failedAt[key] = clock(); failedJobs += job
                }
            }
            onProgress(1f)
            if (failedJobs.isEmpty()) {
                _status.value = ModelStatus.Idle
                null
            } else {
                val m = ModelStatus.Missing(
                    codes = failedJobs.mapNotNull { it.lang }.distinct(),
                    detection = failedJobs.any { it.script != null },
                    best = failedJobs.all { it.best },
                )
                _status.value = m
                m
            }
        }
    }

    /** Download the tessdata_best models for the bundled languages (legacy entry point). */
    suspend fun downloadBest(onProgress: (Float) -> Unit): Boolean =
        provision(OcrQuality.BEST, Languages.bundled, includeFast = false, force = true, onProgress = onProgress) == null

    fun clearStatus() { _status.value = ModelStatus.Idle }

    /** Forget remembered download failures so the next provisioning call tries the network again (Retry). */
    fun allowRetry() { failedAt.clear() }

    // --- engines ---

    private data class Resolved(val dir: File, val lang: String)

    /**
     * Picks the data directory and the `+`-joined language string for [codes] at [quality]. BEST needs
     * every best model for the set; otherwise FAST with whichever fast models exist (English at worst),
     * so recognition never hard-fails on a missing model.
     */
    private fun resolve(quality: OcrQuality, codes: Collection<String>): Resolved {
        ensureFastData()
        val tess = Languages.tessCodes(Languages.engineLanguages(codes))
        if (quality == OcrQuality.BEST && tess.all { bestFile(it).ok() }) return Resolved(bestDir, tess.joinToString("+"))
        val have = tess.filter { fastFile(it).ok() }.ifEmpty { listOf("eng") }
        return Resolved(fastDir, have.joinToString("+"))
    }

    private fun engineFor(dir: File, lang: String): TessBaseAPI {
        val key = dir.absolutePath + "|" + lang
        engines.remove(key)?.let { engines[key] = it; return it }   // move to most-recent
        val t = TessBaseAPI()
        check(t.init(dir.absolutePath, lang)) { "Tesseract init failed for $lang (missing traineddata?)" }
        // PSM_AUTO: automatic page segmentation: detects columns/blocks and emits text in reading order.
        t.pageSegMode = TessBaseAPI.PageSegMode.PSM_AUTO
        engines[key] = t
        while (engines.size > MAX_ENGINES) {
            val eldest = engines.keys.first()
            engines.remove(eldest)?.recycle()
        }
        return t
    }

    /**
     * Run recognition on [bitmap] with the engine's current settings (PSM_AUTO) and return text + mean confidence.
     * For non-Latin/Cyrillic scripts PSM_AUTO's layout analysis is sometimes unstable (a clean Hangul page
     * read as noise, or a whole line dropped), so those pages are also read as a single block and the read with
     * clearly more recognized text (characters x confidence, by a 5% margin) wins. Confidence alone is not
     * enough: a read that lost half the page can still report a high mean. On return the winning read is the
     * engine's active result.
     */
    private fun readPage(t: TessBaseAPI, bitmap: Bitmap, retryAsBlock: Boolean): Pair<String, Int> {
        t.setImage(bitmap)
        val text = t.getUTF8Text().orEmpty()
        val conf = t.meanConfidence()
        if (!retryAsBlock) return text to conf
        t.clear()
        t.pageSegMode = TessBaseAPI.PageSegMode.PSM_SINGLE_BLOCK
        t.setImage(bitmap)
        val text2 = t.getUTF8Text().orEmpty()
        val conf2 = t.meanConfidence()
        val score1 = text.count { !it.isWhitespace() } * conf.toDouble()
        val score2 = text2.count { !it.isWhitespace() } * conf2.toDouble()
        if (score2 > score1 * 1.05) { t.pageSegMode = TessBaseAPI.PageSegMode.PSM_AUTO; return text2 to conf2 }   // result stays valid
        t.clear()
        t.pageSegMode = TessBaseAPI.PageSegMode.PSM_AUTO
        t.setImage(bitmap)
        return t.getUTF8Text().orEmpty() to t.meanConfidence()
    }

    private fun needsBlockRetry(script: LangScript?) = script != null && script != LangScript.LATIN && script != LangScript.CYRILLIC

    /** Throw-away pass with the `script/<Script>` model (language detection); null if it is not on disk. */
    suspend fun scriptPass(bitmap: Bitmap, script: LangScript): DetectionPass? =
        withContext(Dispatchers.Default) {
            if (!scriptAvailable(script)) return@withContext null
            mutex.withLock {
                val t = engineFor(fastDir, "script/${script.model}")
                try {
                    val (text, conf) = readPage(t, bitmap, needsBlockRetry(script))
                    DetectionPass(text, conf)
                } finally { t.clear() }
            }
        }

    /** Throw-away pass with the bundled eng+rus+ukr+ces engine (detection when script models are unavailable). */
    suspend fun bundledPass(bitmap: Bitmap): DetectionPass =
        withContext(Dispatchers.Default) {
            mutex.withLock {
                val r = resolve(OcrQuality.FAST, Languages.bundled)
                val t = engineFor(r.dir, r.lang)
                try {
                    t.setImage(bitmap)
                    val text = t.getUTF8Text().orEmpty()
                    DetectionPass(text, t.meanConfidence())
                } finally { t.clear() }
            }
        }

    /**
     * Recognize a full page bitmap. Falls back to FAST if BEST is requested but
     * not yet downloaded, so recognition never hard-fails on a missing model.
     */
    suspend fun recognize(bitmap: Bitmap, quality: OcrQuality, langs: Collection<String> = Languages.bundled): String =
        withContext(Dispatchers.Default) {
            mutex.withLock {
                val r = resolve(quality, langs)
                val t = engineFor(r.dir, r.lang)
                try {
                    t.setImage(bitmap)
                    t.getUTF8Text().orEmpty()
                } finally {
                    t.clear()
                }
            }
        }

    /** Recognize a small block of text (a formula region: stacked lines, several parts) as one block. */
    suspend fun recognizeBlock(
        bitmap: Bitmap, quality: OcrQuality, langs: Collection<String> = Languages.bundled,
    ): String =
        withContext(Dispatchers.Default) {
            mutex.withLock {
                val r = resolve(quality, langs)
                val t = engineFor(r.dir, r.lang)
                try {
                    t.pageSegMode = TessBaseAPI.PageSegMode.PSM_SINGLE_BLOCK
                    t.setImage(bitmap)
                    t.getUTF8Text().orEmpty().trim()
                } finally {
                    t.clear()
                    t.pageSegMode = TessBaseAPI.PageSegMode.PSM_AUTO
                }
            }
        }

    /** Recognize a single text line (one table cell crop). */
    suspend fun recognizeLine(
        bitmap: Bitmap, quality: OcrQuality, langs: Collection<String> = Languages.bundled,
    ): String =
        withContext(Dispatchers.Default) {
            mutex.withLock {
                val r = resolve(quality, langs)
                val t = engineFor(r.dir, r.lang)
                try {
                    t.pageSegMode = TessBaseAPI.PageSegMode.PSM_SINGLE_LINE
                    t.setImage(bitmap)
                    t.getUTF8Text().orEmpty().trim()
                } finally {
                    t.clear()
                    t.pageSegMode = TessBaseAPI.PageSegMode.PSM_AUTO
                }
            }
        }

    /**
     * Recognize and return paragraphs with their bounding boxes, in reading order
     * (Tesseract orders across columns). Boxes are in [bitmap]'s pixel space.
     * [stats], if given, accumulates the mean word confidence.
     */
    suspend fun recognizeParas(
        bitmap: Bitmap, quality: OcrQuality, langs: Collection<String> = Languages.bundled, stats: OcrStats? = null,
    ): List<TextPara> =
        withContext(Dispatchers.Default) {
            mutex.withLock {
                val r = resolve(quality, langs)
                val t = engineFor(r.dir, r.lang)
                try {
                    val (whole, conf) = readPage(t, bitmap, needsBlockRetry(Languages.get(langs.firstOrNull() ?: "en")?.script))
                    stats?.add(conf, whole.count { !it.isWhitespace() })

                    // Pass 1: text-line boxes → page median line height (body text size).
                    val lineBoxes = ArrayList<Rect>()
                    val lineText = HashMap<Rect, String>()
                    val it1 = t.resultIterator
                    it1.begin()
                    val line = TessBaseAPI.PageIteratorLevel.RIL_TEXTLINE
                    do {
                        val b = it1.getBoundingRect(line)
                        if (b != null && b.height() > 0 && b.width() > 0) {
                            lineBoxes.add(b)
                            lineText[b] = it1.getUTF8Text(line).orEmpty().trim()
                        }
                    } while (it1.next(line))
                    val median = medianHeight(lineBoxes)

                    // Pass 2: paragraphs in reading order; a paragraph whose lines are
                    // notably taller than the body median is flagged as a heading.
                    val out = ArrayList<TextPara>()
                    val confs = ArrayList<Float>()
                    val it2 = t.resultIterator
                    it2.begin()
                    val para = TessBaseAPI.PageIteratorLevel.RIL_PARA
                    do {
                        val text = (it2.getUTF8Text(para) ?: "").trim()
                        if (text.isNotEmpty()) {
                            val box = it2.getBoundingRect(para)
                            if (box != null && box.width() > 0 && box.height() > 0) {
                                val lh = paraLineHeight(box, lineBoxes)
                                val heading = median > 0f && lineBoxes.size >= 3 && lh >= median * 1.25f
                                val pc = it2.confidence(para)
                                val lines = lineBoxes.filter { box.contains(it) }
                                val split = (1 until lines.size).firstOrNull { i ->
                                    lines[i].top - lines[i - 1].bottom > lh * 1.5f &&
                                        MathText.isFormulaLike(lineText[lines[i - 1]].orEmpty())
                                }
                                if (split == null) {
                                    out.add(TextPara(box, text, heading, lh.toInt(), confidence = pc))
                                    confs.add(pc)
                                } else {
                                    for (group in listOf(lines.take(split), lines.drop(split))) {
                                        val bounds = Rect(group.first())
                                        group.forEach { bounds.union(it) }
                                        out.add(TextPara(bounds, group.joinToString("\n") { lineText[it].orEmpty() }, heading, lh.toInt(), confidence = pc))
                                        confs.add(pc)
                                    }
                                }
                            }
                        }
                    } while (it2.next(para))
                    val kept = dropFragments(out, confs)
                    val script = Languages.get(langs.firstOrNull() ?: "en")?.script
                    if (needsBlockRetry(script)) rereadWeakLines(t, bitmap, kept, quality, langs) else kept.map { it.first }
                } finally {
                    t.clear()
                }
            }
        }

    /**
     * Drops layout-analysis debris: a paragraph of under [FRAGMENT_CHARS] characters read with confidence under
     * [FRAGMENT_CONF] (a speck, a rule piece, a diacritic split off its word), or one that lies mostly inside another
     * paragraph's box and is not confident. Returns (paragraph, confidence) pairs.
     */
    internal fun dropFragments(paras: List<TextPara>, confs: List<Float>): List<Pair<TextPara, Float>> {
        val out = ArrayList<Pair<TextPara, Float>>()
        for (i in paras.indices) {
            val p = paras[i]; val c = confs[i]
            val chars = p.text.count { !it.isWhitespace() }
            val tiny = chars < FRAGMENT_CHARS && c < FRAGMENT_CONF
            val inside = c < FRAGMENT_CONF && paras.indices.any { j ->
                j != i && paras[j].text.length > p.text.length && overlapShare(p.box, paras[j].box) >= 0.5f
            }
            if (tiny || inside) android.util.Log.d("TessManager", "drop fragment conf=$c text=${p.text.take(20)}")
            else out += p to c
        }
        return out
    }

    private fun overlapShare(a: Rect, b: Rect): Float {
        val iw = (minOf(a.right, b.right) - maxOf(a.left, b.left)).coerceAtLeast(0)
        val ih = (minOf(a.bottom, b.bottom) - maxOf(a.top, b.top)).coerceAtLeast(0)
        val area = a.width().toLong() * a.height()
        return if (area <= 0) 0f else iw.toLong().times(ih).toFloat() / area
    }

    /**
     * Second opinion for weakly read lines of non-Latin pages: the paragraph's own crop is read again as one line
     * (or one block) with the page's primary language alone. That removes layout-analysis damage (a matra split off
     * as its own block) and the Latin look-alikes an English model adds to a Devanagari/Arabic/CJK word. The new
     * text replaces the old one only when it is clearly more confident and not much shorter.
     */
    private fun rereadWeakLines(
        t: TessBaseAPI, bitmap: Bitmap, paras: List<Pair<TextPara, Float>>, quality: OcrQuality, langs: Collection<String>,
    ): List<TextPara> {
        val primary = langs.firstOrNull() ?: return paras.map { it.first }
        val r = resolve(quality, listOf(primary))
        val engine = engineFor(r.dir, r.lang)
        val primaryScript = Languages.get(primary)?.script
        val pad = 12
        return paras.map { (p, conf) ->
            // Weak lines, and lines mixing the page script with a few Latin letters (an English model guessing at a
            // native word), get the second opinion.
            val shares = ScriptText.shares(p.text)
            val ownLetters = shares[primaryScript] ?: 0
            val latin = shares[LangScript.LATIN] ?: 0
            val mixed = ownLetters >= 4 && latin in 1..ownLetters
            if (conf >= REREAD_BELOW && !mixed) return@map p
            val l = (p.box.left - 4).coerceAtLeast(0); val tp = (p.box.top - 4).coerceAtLeast(0)
            val rr = (p.box.right + 4).coerceAtMost(bitmap.width); val bt = (p.box.bottom + 4).coerceAtMost(bitmap.height)
            if (rr - l < 4 || bt - tp < 4) return@map p
            val crop = Bitmap.createBitmap(rr - l + 2 * pad, bt - tp + 2 * pad, Bitmap.Config.ARGB_8888)
            crop.eraseColor(android.graphics.Color.WHITE)
            val src = Bitmap.createBitmap(bitmap, l, tp, rr - l, bt - tp)
            android.graphics.Canvas(crop).drawBitmap(src, pad.toFloat(), pad.toFloat(), null)
            src.recycle()
            try {
                t.clear()
                engine.clear()
                engine.pageSegMode = if (p.text.contains('\n')) TessBaseAPI.PageSegMode.PSM_SINGLE_BLOCK else TessBaseAPI.PageSegMode.PSM_SINGLE_LINE
                engine.setImage(crop)
                val text2 = engine.getUTF8Text().orEmpty().trim()
                val conf2 = engine.meanConfidence()
                val chars1 = p.text.count { !it.isWhitespace() }; val chars2 = text2.count { !it.isWhitespace() }
                val better = conf2 >= conf + (if (mixed) 0f else REREAD_GAIN) && chars2 >= chars1 * 0.8
                android.util.Log.d("TessManager", "reread conf $conf -> $conf2 ${if (better) "ACCEPT" else "keep"}: ${text2.take(40)}")
                if (better) p.copy(text = text2, confidence = conf2.toFloat()) else p
            } finally {
                engine.clear()
                engine.pageSegMode = TessBaseAPI.PageSegMode.PSM_AUTO
                crop.recycle()
            }
        }
    }

    private fun medianHeight(boxes: List<Rect>): Float {
        if (boxes.isEmpty()) return 0f
        val hs = boxes.map { it.height() }.sorted()
        return hs[hs.size / 2].toFloat()
    }

    /**
     * Median height of the text lines inside [para] (its glyph size), or 0 if none are
     * found — never the paragraph box height, which includes padding and would falsely
     * look like a heading.
     */
    private fun paraLineHeight(para: Rect, lines: List<Rect>): Float {
        val inside = lines.filter { para.contains(it.centerX(), it.centerY()) }
        if (inside.isEmpty()) return 0f
        val hs = inside.map { it.height() }.sorted()
        return hs[hs.size / 2].toFloat()
    }

    fun shutdown() {
        engines.values.forEach { it.recycle() }
        engines.clear()
    }

    private companion object {
        const val MAX_ENGINES = 3
        const val FRAGMENT_CHARS = 4
        const val FRAGMENT_CONF = 60f
        const val REREAD_BELOW = 90f
        const val REREAD_GAIN = 2f
        const val MIN_MODEL_BYTES = 10_000L
        const val RETRY_BACKOFF_MS = 5 * 60_000L
    }
}
