package com.pavlo.pdfer

import android.net.Uri
import android.os.ParcelFileDescriptor
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.pavlo.pdfer.data.LangScript
import com.pavlo.pdfer.data.OcrQuality
import com.pavlo.pdfer.ui.ReaderScreen
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * The reader with real models: offline "Language model for ... needs a download" banner with Retry
 * (real network switched off via `svc`), the read-only "Detected language" row, and screenshots of
 * Arabic (RTL), Japanese and Hindi pages for visual review (no tofu, correct direction).
 * No NavHost here (see MainActivityImportTest): the reader is composed directly.
 */
@RunWith(AndroidJUnit4::class)
class ReaderLanguageUiTest {
    @get:Rule val rule = createAndroidComposeRule<ComponentActivity>()
    private val app get() = ApplicationProvider.getApplicationContext<PdferApp>()
    private val auto get() = InstrumentationRegistry.getInstrumentation().uiAutomation

    private fun shell(cmd: String): String {
        val pfd = auto.executeShellCommand(cmd)
        return ParcelFileDescriptor.AutoCloseInputStream(pfd).use { it.readBytes().decodeToString() }
    }

    private fun online(): Boolean = try {
        (URL("https://github.com/tesseract-ocr/tessdata_fast/raw/main/osd.traineddata").openConnection() as HttpURLConnection).run {
            connectTimeout = 5000; readTimeout = 5000; requestMethod = "HEAD"; responseCode in 200..399
        }
    } catch (_: Exception) { false }

    private fun network(on: Boolean) {
        val v = if (on) "enable" else "disable"
        shell("svc wifi $v"); shell("svc data $v")
        val deadline = System.currentTimeMillis() + 30_000
        while (System.currentTimeMillis() < deadline && online() != on) Thread.sleep(500)
    }

    /** A one-page PDF of the corpus text for [code] (unique bytes so each run imports a fresh document). */
    private fun importPage(code: String, extra: String? = null): String {
        val e = LangCorpus.load().first { it.code == code }
        val dir = File(app.cacheDir, "ui_lang").apply { mkdirs() }
        val page = LangCorpus.page(e.text + listOfNotNull(extra))
        ScanCorpus.viaPdf(page, dir, "ui_$code").recycle()
        page.recycle()
        val pdf = File(dir, "ui_$code.pdf").also { it.appendText("\n% ${System.nanoTime()}") }
        return runBlocking { app.library.import(Uri.fromFile(pdf), System.currentTimeMillis()) }.id
    }

    private fun waitForPage() {
        rule.waitUntil(timeoutMillis = 180_000) { rule.onAllNodesWithText("Recognizing text…").fetchSemanticsNodes().isEmpty() }
        rule.waitForIdle()
    }

    private fun screenshot(name: String) {
        val dir = "/data/local/tmp/pdfer-lang-shots"
        shell("mkdir -p $dir"); shell("screencap -p $dir/$name.png")
        Log.i("LANG", "LANG screenshot $dir/$name.png")
    }

    @Test fun offlineMissingModelShowsBannerAndRetryRecovers() {
        // Needs the network once to stage the detection model, then plays offline.
        assumeTrue("no network to stage models", online())
        runBlocking { app.tess.provision(OcrQuality.FAST, listOf("de"), scripts = listOf(LangScript.LATIN)) }
        File(app.filesDir, "tessdata/deu.traineddata").delete()
        app.tess.allowRetry()
        val id = importPage("de", "Ausgabe ${System.nanoTime() % 1000}")
        try {
            network(false)
            rule.setContent { ReaderScreen(app, id, onBack = {}) }
            rule.waitUntil(timeoutMillis = 180_000) { rule.onAllNodesWithTag("modelBanner").fetchSemanticsNodes().isNotEmpty() }
            rule.onNodeWithText("Language model for German needs a download").assertExists()
            rule.onNodeWithTag("modelRetry").assertExists()
            waitForPage()                        // non-blocking: the page still shows (read with English)
            screenshot("offline_banner")
            // The degraded read must not be cached as the real thing.
            assertTrue(File(app.cacheDir, "ocr/$id").listFiles { f -> f.name.startsWith("0_") && f.name.endsWith(".json") }.orEmpty().isEmpty())

            network(true)
            rule.onNodeWithTag("modelRetry").performClick()
            rule.waitUntil(timeoutMillis = 180_000) { rule.onAllNodesWithTag("modelBanner").fetchSemanticsNodes().isEmpty() }
            waitForPage()
            assertTrue(File(app.filesDir, "tessdata/deu.traineddata").length() > 0)
            assertEquals("de", app.library.byId(id)?.languages?.firstOrNull())
        } finally {
            network(true)
        }
    }

    private fun shoot(code: String, name: String, expectName: String) {
        assumeTrue("needs network to stage models", online())
        val id = importPage(code)
        rule.setContent { ReaderScreen(app, id, onBack = {}) }
        waitForPage()
        assertEquals(code, app.library.byId(id)?.languages?.firstOrNull())
        screenshot("${name}_reader")
        rule.onNodeWithContentDescription("Text settings").performClick()
        rule.waitUntil(timeoutMillis = 10_000) { rule.onAllNodesWithTag("detectedLanguage").fetchSemanticsNodes().isNotEmpty() }
        rule.onNodeWithTag("detectedLanguage").assertTextContains("Detected language: $expectName")
        screenshot("${name}_settings")
    }

    @Test fun arabicPageIsRightToLeftAndShowsDetectedLanguage() = shoot("ar", "arabic", "Arabic")
    @Test fun japanesePageShowsDetectedLanguage() = shoot("ja", "japanese", "Japanese")
    @Test fun hindiPageShowsDetectedLanguage() = shoot("hi", "hindi", "Hindi")
}
