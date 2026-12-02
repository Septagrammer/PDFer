package com.pavlo.pdfer

import android.graphics.Canvas
import android.util.Log
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.pavlo.pdfer.core.OcrQuality
import com.pavlo.pdfer.core.PagePipeline
import com.pavlo.pdfer.core.TessManager
import kotlinx.coroutines.runBlocking
import org.junit.AfterClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Mixed-language pages and right-to-left column order, through the production pipeline with auto detection. */
@RunWith(AndroidJUnit4::class)
class MultiLangPagesTest {

    companion object {
        private val ctx get() = ApplicationProvider.getApplicationContext<PdferApp>()
        private val tess by lazy { TessManager(ctx) }
        private val dir by lazy { File(ctx.cacheDir, "multilang").apply { mkdirs() } }

        @AfterClass @JvmStatic fun tearDown() { tess.shutdown() }

        private const val EN = "Every page is recognized on the device, so the documents never leave the phone. The recognized words are cached, which makes turning pages fast."
        private const val CS = "Každá stránka se rozpozná přímo v zařízení, takže dokumenty telefon nikdy neopustí. Rozpoznaná slova se uloží, listování je rychlé a lze hledat v celé knize."
        private const val UK = "Кожну сторінку розпізнають просто на пристрої, тож документи ніколи не покидають телефон. Розпізнані слова зберігаються, а гортання сторінок відбувається швидко."

        // Arabic: right column first (reading order) and left column second.
        private val AR_RIGHT = listOf(
            "القراءة المريحة مهمة جدا للوثائق الطويلة على شاشة الهاتف الصغيرة.",
            "يتعلم الطلاب في المكتبة كل يوم بهدوء وصبر.",
            "تساعد الصور الواضحة على فهم النص بسرعة أكبر.",
            "يقرأ المعلم الكتاب الجديد أمام الصف كل صباح.",
            "تحفظ الكلمات المعروفة في الذاكرة لمدة طويلة.",
        )
        private val AR_LEFT = listOf(
            "يذهب الأطفال إلى المدرسة في الصباح الباكر كل يوم.",
            "تقرأ الأم كتابا جميلا عن تاريخ المدينة القديمة.",
            "يحب الجميع الجلوس في الحديقة بعد الظهر.",
            "تنتظر الطائرة في المطار منذ ساعات طويلة.",
            "يشرب الضيوف الشاي الساخن مع الحلوى اللذيذة.",
        )
    }

    private fun wordRecall(ref: String, hyp: String): Double {
        val words = ref.split(Regex("[\\s,.]+")).filter { it.length >= 4 }
        val h = hyp.lowercase()
        return words.count { h.contains(it.lowercase().trim('.', ',')) }.toDouble() / words.size
    }

    private fun mixed(name: String, first: String, second: String, scan: Boolean, seed: Int) = runBlocking {
        val page = LangCorpus.page(listOf(first, second))
        val rendered = LangCorpus.render(page, dir, name, scan, seed)
        page.recycle()
        val res = PagePipeline.analyze(rendered, OcrQuality.FAST, true, tess, null)
        val hyp = ScanCorpus.norm(res.paras.joinToString(" ") { it.text })
        res.aligned.recycle()
        val r1 = wordRecall(first, hyp); val r2 = wordRecall(second, hyp)
        val line = "LANG mixed $name languages=${res.languages} recall_first=${"%.2f".format(r1)} recall_second=${"%.2f".format(r2)} cer=${"%.3f".format(ScanCorpus.cer("$first $second", hyp))}"
        Log.i("LANG", line); println(line)
        Triple(res.languages, r1, r2)
    }

    @Test fun mixedEnglishAndCzechPage() {
        for ((scan, seed) in listOf(false to 31, true to 32)) {
            val (langs, rEn, rCs) = mixed("encs_${if (scan) "scan" else "clean"}", EN, CS, scan, seed)
            assertTrue("Czech not detected in $langs", "cs" in langs)
            assertTrue("English part recall $rEn", rEn >= if (scan) 0.6 else 0.8)
            assertTrue("Czech part recall $rCs", rCs >= if (scan) 0.55 else 0.75)
        }
    }

    @Test fun mixedEnglishAndUkrainianPage() {
        for ((scan, seed) in listOf(false to 41, true to 42)) {
            val (langs, rEn, rUk) = mixed("enuk_${if (scan) "scan" else "clean"}", EN, UK, scan, seed)
            assertTrue("Ukrainian not detected in $langs", "uk" in langs)
            assertTrue("English part recall $rEn", rEn >= if (scan) 0.6 else 0.8)
            assertTrue("Ukrainian part recall $rUk", rUk >= if (scan) 0.55 else 0.75)
        }
    }

    @Test fun twoColumnArabicPageReadsRightColumnFirst() = runBlocking {
        val page = ScanCorpus.newPage()
        val c = Canvas(page)
        val paint = ScanCorpus.textPaint(false, 17f)
        val colW = 430f
        val gutter = ScanCorpus.PAGE_W - 2 * ScanCorpus.MARGIN - 2 * colW
        val rightX = ScanCorpus.PAGE_W - ScanCorpus.MARGIN - colW
        val leftX = ScanCorpus.MARGIN
        var yr = 330f; var yl = 330f
        for (p in AR_RIGHT) yr += ScanCorpus.paragraph(c, p, rightX, yr, colW, paint) + 40f
        for (p in AR_LEFT) yl += ScanCorpus.paragraph(c, p, leftX, yl, colW, paint) + 40f
        assertTrue(gutter > 100f)
        val rendered = LangCorpus.render(page, dir, "ar_2col", false, 51)
        page.recycle()
        val res = PagePipeline.analyze(rendered, OcrQuality.FAST, true, tess, null)
        res.aligned.recycle()
        assertEquals("ar", res.languages.first())
        val text = res.paras.joinToString("\n") { it.text }
        Log.i("LANG", "LANG ar_2col languages=${res.languages} text=${text.take(400).replace('\n', '|')}")
        fun pos(words: List<String>) = words.mapNotNull { w -> text.indexOf(w).takeIf { it >= 0 } }
        val rightWords = AR_RIGHT.flatMap { it.split(" ") }.filter { it.length >= 4 }.distinct()
        val leftWords = AR_LEFT.flatMap { it.split(" ") }.filter { it.length >= 4 }.distinct()
        val rp = pos(rightWords); val lp = pos(leftWords)
        assertTrue("too few right-column words found (${rp.size})", rp.size >= 8)
        assertTrue("too few left-column words found (${lp.size})", lp.size >= 8)
        // Reading order: the median right-column word sits before the median left-column word, and
        // the first word of the right column comes before the first of the left.
        assertTrue("right column must come first", rp.sorted()[rp.size / 2] < lp.sorted()[lp.size / 2])
        assertTrue("first right word before first left word", rp.min() < lp.min())
    }
}
