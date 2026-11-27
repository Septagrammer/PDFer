package com.pavlo.pdfer.data

import android.graphics.Bitmap
import android.graphics.Color
import android.util.Log
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.nl.languageid.LanguageIdentification
import com.google.mlkit.nl.languageid.LanguageIdentificationOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Outcome of language detection. [languages] is the primary-language set (English is added
 * implicitly at OCR time); [script] the dominant writing system; [confidence] the winning pass'
 * mean word confidence (0..100); [detectionModelsMissing] when a script model could not be
 * downloaded and detection had to settle for what was on the device.
 */
data class Detection(
    val languages: List<String>,
    val script: LangScript,
    val confidence: Double,
    val detectionModelsMissing: Boolean = false,
)

/** ML Kit language ID restricted to our Latin-script languages, with the pure-Kotlin heuristic as fallback. */
object DefaultLatinIdentifier : LatinIdentifier {
    private val client by lazy {
        LanguageIdentification.getClient(
            LanguageIdentificationOptions.Builder().setConfidenceThreshold(0.01f).build(),
        )
    }

    override suspend fun identify(text: String): List<LangGuess> = withContext(Dispatchers.Default) {
        val ml = try {
            Tasks.await(client.identifyPossibleLanguages(text)).map { LangGuess(it.languageTag, it.confidence.toDouble()) }
        } catch (e: Throwable) {
            Log.w("LanguageDetector", "ML Kit language id unavailable, using heuristic: $e")
            emptyList()
        }
        val latinOnly = ml.filter { Languages.get(it.code)?.script == LangScript.LATIN }
        latinOnly.ifEmpty { LanguageId.latinHeuristic(text) }
    }
}

/**
 * Automatic language detection for a document, with no user picker.
 *
 * Design (Tesseract4Android exposes no OSD/script-detection call, so detection is by recognition):
 *  1. Stage A: one pass over the top band of the page with the `script/Latin` model (1.5 MB, downloaded
 *     on demand; the bundled eng+rus+ukr+ces engine if it cannot be). A confident Latin read is accepted
 *     and its text goes to language ID (ML Kit restricted to the 16 Latin-script languages).
 *  2. Stage B (non-Latin or low confidence): passes with script/Cyrillic, Arabic, Devanagari, Japanese and
 *     Hangul. Each is scored as mean confidence times the share of letters that belong to its own script
 *     (Latin letters count as compatible: every script model reads Latin too, so mixed pages survive).
 *     A script whose own letters are under half (or under 25 letters) cannot win, which keeps a Latin page from being claimed
 *     by a script model that merely reads Latin.
 *  3. Script to language: Arabic->ar, Devanagari->hi, Japanese->ja, Hangul->ko, Cyrillic->ru/uk by
 *     letters (iїєґ vs ыэъё), Latin->ML Kit.
 */
class LanguageDetector(
    private val tess: TessManager,
    private val latin: LatinIdentifier = DefaultLatinIdentifier,
) {
    companion object {
        const val LATIN_ACCEPT = 75.0
        const val EARLY_EXIT = 80.0
        const val MIN_OWN_SHARE = 0.5
        const val MIN_LETTERS_NON_LATIN = 25
        const val MIN_LETTERS = 6
        private const val CROP_HEIGHT = 1100

        /** Top band of the text area: white margin skipped, at most [CROP_HEIGHT] rows. */
        fun crop(bmp: Bitmap): Bitmap {
            val w = bmp.width; val h = bmp.height
            val row = IntArray(w)
            val need = (w * 0.008).toInt().coerceAtLeast(4)
            var run = 0; var top = 0
            for (y in 0 until h) {
                bmp.getPixels(row, 0, w, 0, y, w, 1)
                var dark = 0
                for (p in row) if ((Color.red(p) + Color.green(p) + Color.blue(p)) < 3 * 110) dark++
                if (dark >= need) { run++; if (run >= 3) { top = y - 3; break } } else run = 0
            }
            top = (top - 12).coerceAtLeast(0)
            val height = (h - top).coerceAtMost(CROP_HEIGHT)
            if (height < 40) return bmp.copy(bmp.config ?: Bitmap.Config.ARGB_8888, false)
            return Bitmap.createBitmap(bmp, 0, top, w, height)
        }

        /** Score of [pass] as the [script] model's read: confidence x compatible-letter share; 0 if its own share is too low. */
        fun score(script: LangScript, pass: DetectionPass): Double {
            val s = ScriptText.shares(pass.text)
            val total = s.values.sum()
            if (total < MIN_LETTERS) return 0.0
            val own = (s[script] ?: 0).toDouble()
            if (script != LangScript.LATIN && (own / total < MIN_OWN_SHARE || total < MIN_LETTERS_NON_LATIN)) return 0.0
            val compatible = own + if (script != LangScript.LATIN) (s[LangScript.LATIN] ?: 0) else 0
            return pass.confidence * compatible / total
        }

        private const val SEGMENT_MIN_CHARS = 25
        private const val SEGMENT_CONFIDENT = 0.7
        private const val SECOND_LANGUAGE_SHARE = 0.25

        /** Sentences of [text] for per-segment language ID; fragments under [SEGMENT_MIN_CHARS] join the previous one. */
        fun segments(text: String): List<String> {
            val out = ArrayList<String>()
            for (part in text.split(Regex("(?<=[.!?])\\s+|\\n+")).map { it.trim() }.filter { it.isNotEmpty() }) {
                if (out.isNotEmpty() && out.last().length < SEGMENT_MIN_CHARS) out[out.lastIndex] = out.last() + " " + part
                else out += part
            }
            return out
        }

        /**
         * Latin-script language set: the whole text's top guess first (the document's main language), plus at most
         * one more language that confidently covers at least a quarter of the sentences (mixed EN+CS pages).
         * [segmentTops] = (confident top guess, characters) per sentence.
         */
        fun latinSet(whole: List<LangGuess>, segmentTops: List<Pair<LangGuess, Int>>): List<String> {
            val top = whole.firstOrNull()?.code ?: segmentTops.maxByOrNull { it.second }?.first?.code ?: "en"
            val weights = HashMap<String, Int>()
            for ((g, n) in segmentTops) if (g.score >= SEGMENT_CONFIDENT) weights[g.code] = (weights[g.code] ?: 0) + n
            val total = weights.values.sum()
            val extra = if (total == 0) null else weights.filter { it.key != top && it.value.toDouble() / total >= SECOND_LANGUAGE_SHARE }
                .maxByOrNull { it.value }?.key
            return listOfNotNull(top, extra)
        }

        /** Languages for [script] read as [text]; Latin goes through [guesses] (already restricted to Latin languages). */
        fun languagesFor(script: LangScript, text: String, guesses: List<LangGuess>): List<String> = when (script) {
            LangScript.CYRILLIC -> listOf(LanguageId.cyrillic(text))
            LangScript.LATIN -> latinSet(guesses, emptyList())
            else -> {
                val sh = ScriptText.shares(text)
                val total = sh.values.sum()
                val latinWords = total >= LATIN_WORDS_MIN_LETTERS && (sh[LangScript.LATIN] ?: 0).toDouble() / total >= LATIN_WORDS_SHARE
                listOfNotNull(LanguageId.forScript(script)!!, if (latinWords) "en" else null)
            }
        }

        private const val LATIN_WORDS_MIN_LETTERS = 20
        private const val LATIN_WORDS_SHARE = 0.10
    }

    private suspend fun latinResult(pass: DetectionPass, missing: Boolean): Detection {
        val whole = latin.identify(pass.text)
        val segs = segments(pass.text).filter { it.length >= SEGMENT_MIN_CHARS }.mapNotNull { seg ->
            latin.identify(seg).firstOrNull()?.let { it to seg.length }
        }
        return Detection(latinSet(whole, segs), LangScript.LATIN, pass.confidence.toDouble(), missing)
    }

    /** Detect the language of the page bitmap [page] (colour or binarized). */
    suspend fun detect(page: Bitmap): Detection {
        val crop = withContext(Dispatchers.Default) { crop(page) }
        try {
            var missing = false
            // --- stage A: Latin ---
            tess.provision(OcrQuality.FAST, emptyList(), scripts = listOf(LangScript.LATIN))
            val latinPass = tess.scriptPass(crop, LangScript.LATIN)
            val a = latinPass ?: tess.bundledPass(crop).also { missing = true }
            val aScore = score(LangScript.LATIN, a)
            Log.d("LanguageDetector", "stage A conf=${a.confidence} score=$aScore bundled=${latinPass == null} text=${a.text.take(60).replace('\n', ' ')}")
            if (latinPass == null) {
                // Offline and no script model: decide between Latin and Cyrillic from the bundled read.
                val dom = ScriptText.dominant(a.text)
                return if (dom?.first == LangScript.CYRILLIC && dom.second > 0.5)
                    Detection(listOf(LanguageId.cyrillic(a.text)), LangScript.CYRILLIC, a.confidence.toDouble(), true)
                else latinResult(DetectionPass(a.text, a.confidence), true)
            }
            if (aScore >= LATIN_ACCEPT) {
                // A Latin model drops what it cannot read, so a Latin + Cyrillic page still looks clean. The bundled
                // engine (eng+rus+ukr+ces, already on the device) reads both: if a quarter of its letters are
                // Cyrillic, the document is Cyrillic with English words.
                val both = tess.bundledPass(crop)
                val sh = ScriptText.shares(both.text)
                val letters = sh.values.sum()
                val cyr = sh[LangScript.CYRILLIC] ?: 0
                Log.d("LanguageDetector", "latin accepted; bundled cyrillic share=${if (letters == 0) 0.0 else cyr.toDouble() / letters} conf=${both.confidence}")
                if (letters >= 20 && cyr.toDouble() / letters >= 0.25 && both.confidence >= 60)
                    return Detection(listOf(LanguageId.cyrillic(both.text)), LangScript.CYRILLIC, both.confidence.toDouble(), false)
                return latinResult(a, false)
            }

            // --- stage B: other scripts ---
            var bestScript = LangScript.LATIN; var bestScore = aScore; var bestText = a.text
            for (script in listOf(LangScript.CYRILLIC, LangScript.ARABIC, LangScript.DEVANAGARI, LangScript.JAPANESE, LangScript.HANGUL)) {
                tess.provision(OcrQuality.FAST, emptyList(), scripts = listOf(script))
                val p = tess.scriptPass(crop, script)
                if (p == null) { missing = true; continue }
                val sc = score(script, p)
                Log.d("LanguageDetector", "stage B $script conf=${p.confidence} score=$sc")
                if (sc > bestScore) { bestScript = script; bestScore = sc; bestText = p.text }
                if (sc >= EARLY_EXIT) break
            }
            if (bestScript == LangScript.LATIN) return latinResult(DetectionPass(bestText, a.confidence), missing)
            return Detection(languagesFor(bestScript, bestText, emptyList()), bestScript, bestScore, missing)
        } finally {
            crop.recycle()
        }
    }
}
