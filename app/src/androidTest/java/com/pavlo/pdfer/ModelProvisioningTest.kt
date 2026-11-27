package com.pavlo.pdfer

import android.content.Context
import android.content.ContextWrapper
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.pavlo.pdfer.data.ModelDownloader
import com.pavlo.pdfer.data.ModelStatus
import com.pavlo.pdfer.data.OcrQuality
import com.pavlo.pdfer.data.TessManager
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.atomic.AtomicInteger

/**
 * On-demand model provisioning with an injected downloader (no real network): fail-closed, atomic,
 * serialized, backed off until Retry, and recognition still works with what is on the device.
 * A private filesDir per test keeps the app's real models untouched.
 */
@RunWith(AndroidJUnit4::class)
class ModelProvisioningTest {
    private val real get() = ApplicationProvider.getApplicationContext<PdferApp>()
    private lateinit var root: File
    private lateinit var ctx: Context
    private val managers = ArrayList<TessManager>()

    @Before fun setUp() {
        root = File(real.cacheDir, "prov_${System.nanoTime()}").apply { mkdirs() }
        ctx = object : ContextWrapper(real) {
            override fun getFilesDir() = File(root, "files").apply { mkdirs() }
            override fun getApplicationContext(): Context = this
        }
    }

    @After fun tearDown() { managers.forEach { it.shutdown() }; root.deleteRecursively() }

    private fun manager(clock: () -> Long = System::currentTimeMillis, d: ModelDownloader) =
        TessManager(ctx, d, clock).also { managers += it }

    private fun fakeModel(): ByteArray = real.assets.open("tessdata/eng.traineddata").use { it.readBytes() }
    private fun leftovers() = File(ctx.filesDir, "tessdata").walkTopDown().filter { it.name.endsWith(".part") }.toList()
    private fun model(name: String) = File(ctx.filesDir, "tessdata/$name.traineddata")

    @Test fun offlineProvisionReportsMissingAndRecognizesWithWhatIsAvailable() = runBlocking {
        val tm = manager { throw IOException("offline") }
        val missing = tm.provision(OcrQuality.FAST, listOf("de"))
        assertNotNull(missing)
        assertEquals(listOf("de"), missing!!.codes)
        assertFalse(missing.detection)
        assertEquals(missing, tm.status.value)
        assertFalse(model("deu").exists())
        assertTrue(leftovers().isEmpty())
        // Never a hard failure: German requested, English (bundled) used.
        val bmp = TestFixtures.textBitmap("Hello World OCR")
        try { assertTrue(tm.recognize(bmp, OcrQuality.FAST, listOf("de")).lowercase().contains("hello")) } finally { bmp.recycle() }
    }

    @Test fun missingScriptModelIsReportedAsDetectionMissing() = runBlocking {
        val tm = manager { throw IOException("offline") }
        val missing = tm.provision(OcrQuality.FAST, emptyList(), scripts = listOf(com.pavlo.pdfer.data.LangScript.ARABIC))
        assertNotNull(missing)
        assertTrue(missing!!.detection)
        assertTrue(missing.codes.isEmpty())
    }

    @Test fun truncatedAndTinyDownloadsNeverBecomeModels() = runBlocking {
        val broken = ModelDownloader {
            object : InputStream() {
                var n = 0
                override fun read(): Int = if (n++ < 50_000) 1 else throw IOException("connection reset")
                override fun read(b: ByteArray, off: Int, len: Int): Int {
                    if (n >= 50_000) throw IOException("connection reset")
                    val k = minOf(len, 50_000 - n); for (i in 0 until k) b[off + i] = 1; n += k; return k
                }
            }
        }
        val tm = manager(d = broken)
        assertNotNull(tm.provision(OcrQuality.FAST, listOf("fr")))
        assertFalse(model("fra").exists()); assertTrue(leftovers().isEmpty())
        val tiny = manager { ByteArrayInputStream(ByteArray(100)) }
        assertNotNull(tiny.provision(OcrQuality.FAST, listOf("fr")))
        assertFalse(model("fra").exists()); assertTrue(leftovers().isEmpty())
    }

    @Test fun successfulDownloadIsAtomicAndSerialized() = runBlocking {
        val bytes = fakeModel()
        val calls = AtomicInteger()
        val tm = manager { calls.incrementAndGet(); ByteArrayInputStream(bytes) }
        val results = (1..4).map { async { tm.provision(OcrQuality.FAST, listOf("de")) } }.awaitAll()
        assertTrue(results.all { it == null })
        assertEquals("the same model is fetched once", 1, calls.get())
        assertEquals(bytes.size.toLong(), model("deu").length())
        assertTrue(leftovers().isEmpty())
        assertEquals(ModelStatus.Idle, tm.status.value)
        assertEquals(emptyList<String>(), tm.missingLanguages(OcrQuality.FAST, listOf("de", "en")))
    }

    @Test fun failuresBackOffUntilRetry() = runBlocking {
        val calls = AtomicInteger()
        var now = 1_000L
        val tm = manager({ now }) { calls.incrementAndGet(); throw IOException("offline") }
        assertNotNull(tm.provision(OcrQuality.FAST, listOf("pl")))
        val first = calls.get()
        assertNotNull(tm.provision(OcrQuality.FAST, listOf("pl")))            // paging offline must not hammer the network
        assertEquals(first, calls.get())
        assertEquals(listOf("pl"), (tm.status.value as ModelStatus.Missing).codes)
        tm.allowRetry()                                                       // the Retry button
        assertNotNull(tm.provision(OcrQuality.FAST, listOf("pl")))
        assertTrue(calls.get() > first)
        now += 10 * 60_000L                                                   // backoff expires on its own
        val before = calls.get()
        tm.provision(OcrQuality.FAST, listOf("pl"))
        assertTrue(calls.get() > before)
    }

    @Test fun bestModelsAreFetchedPerLanguageAndFallBackToFast() = runBlocking {
        val bytes = fakeModel()
        val urls = java.util.Collections.synchronizedList(ArrayList<String>())
        val tm = manager { u -> urls += u; ByteArrayInputStream(bytes) }
        assertNull(tm.provision(OcrQuality.BEST, listOf("cs")))
        assertTrue(urls.any { it.contains("tessdata_best/raw/main/ces.traineddata") })
        assertTrue(urls.any { it.contains("tessdata_best/raw/main/eng.traineddata") })
        assertTrue(tm.bestAvailable(listOf("cs")))
        assertFalse(tm.bestAvailable(listOf("de")))
        // The language a Best download did not cover still recognizes (FAST fallback), never throws.
        val bmp = TestFixtures.textBitmap("Hello World OCR")
        try { assertTrue(tm.recognize(bmp, OcrQuality.BEST, listOf("de")).lowercase().contains("hello")) } finally { bmp.recycle() }
        assertTrue(InstrumentationRegistry.getInstrumentation().context.assets.list("").orEmpty().contains("ocr-languages.json"))
    }
}
