package com.pavlo.pdfer

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest

/**
 * VIEW-intent import flows, driven through the real activity and the accessibility tree.
 *
 * Deliberately NO Compose test rule: the rule swaps the effect dispatcher/clock for every
 * composition, and tearing the activity down while NavHost's own effects are parked on that
 * virtual clock makes Navigation throw "State must be at least CREATED to move to DESTROYED"
 * (reader entry still INITIALIZED) in onDestroy. The same flows on the real clock exit
 * cleanly (also verified by hand on the emulator). A second "open PDF" is delivered with a
 * real startActivity(SINGLE_TOP), i.e. through MainActivity.onNewIntent; because
 * MainActivity calls setIntent(), ActivityScenario no longer recognises the activity by
 * its start intent, so the caller restores it before close().
 */
@RunWith(AndroidJUnit4::class)
class MainActivityImportTest {

    private val app get() = ApplicationProvider.getApplicationContext<PdferApp>()

    private fun viewIntent(ctx: Context, uri: Uri) =
        Intent(Intent.ACTION_VIEW, uri).setClass(ctx, MainActivity::class.java)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)

    private fun idOf(pdf: File) = MessageDigest.getInstance("SHA-256").digest(pdf.readBytes())
        .joinToString("") { "%02x".format(it) }.take(24)

    private fun freshPdf(): File {
        val pdf = File.createTempFile("view-import", ".pdf", app.cacheDir)
        TestFixtures.writeOnePagePdf(pdf)
        pdf.appendText("\n% view-import-${System.nanoTime()}")
        return pdf
    }

    private fun find(node: AccessibilityNodeInfo?, match: (AccessibilityNodeInfo) -> Boolean): Boolean {
        node ?: return false
        if (match(node)) return true
        for (i in 0 until node.childCount) if (find(node.getChild(i), match)) return true
        return false
    }

    private fun onScreen(text: String? = null, desc: String? = null): Boolean {
        val root = InstrumentationRegistry.getInstrumentation().uiAutomation.rootInActiveWindow
        return find(root) { n ->
            (text != null && n.text?.toString() == text) ||
                (desc != null && n.contentDescription?.toString() == desc)
        }
    }

    private fun waitFor(what: String, timeoutMs: Long = 25_000, cond: () -> Boolean) {
        val end = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < end) { if (cond()) return; Thread.sleep(200) }
        throw AssertionError("timed out waiting for $what")
    }

    private fun deliverNewIntent(scenario: ActivityScenario<MainActivity>, uri: Uri): Intent {
        var original: Intent? = null
        scenario.onActivity {
            original = it.intent
            it.startActivity(viewIntent(it, uri).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP))
        }
        return original!!
    }

    private fun restoreIntent(scenario: ActivityScenario<MainActivity>, original: Intent) {
        scenario.onActivity { it.intent = original }
    }

    @Test
    fun secondViewIntentImportsAndOpensReader() {
        val pdf = freshPdf()
        val id = idOf(pdf)
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                waitFor("library") { onScreen(text = "PDFer") }
                val launchIntent = deliverNewIntent(scenario, Uri.fromFile(pdf))
                waitFor("reader") { onScreen(desc = "Back") }
                assertTrue(app.library.byId(id) != null)
                restoreIntent(scenario, launchIntent)
            }
        } finally {
            app.library.byId(id)?.let { runBlocking { app.library.delete(it) } }
            pdf.delete()
        }
    }

    @Test
    fun viewIntentAtLaunchImportsAndOpensReader() {
        val pdf = freshPdf()
        val id = idOf(pdf)
        try {
            ActivityScenario.launch<MainActivity>(viewIntent(app, Uri.fromFile(pdf))).use {
                waitFor("reader") { onScreen(desc = "Back") }
                assertTrue(app.library.byId(id) != null)
            }
        } finally {
            app.library.byId(id)?.let { runBlocking { app.library.delete(it) } }
            pdf.delete()
        }
    }

    @Test
    fun invalidViewImportShowsErrorAndKeepsLibrary() {
        val invalid = File.createTempFile("invalid-view", ".pdf", app.cacheDir)
        invalid.writeText("not a PDF")
        val before = app.library.docs.value.size
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                waitFor("library") { onScreen(text = "PDFer") }
                val launchIntent = deliverNewIntent(scenario, Uri.fromFile(invalid))
                waitFor("error dialog") { onScreen(text = "Couldn’t open PDF") }
                restoreIntent(scenario, launchIntent)
            }
            assertEquals(before, app.library.docs.value.size)
        } finally {
            invalid.delete()
        }
    }

    @Test
    fun unreadableOrRevokedUriShowsErrorAndKeepsLibrary() {
        // A content URI nobody serves: the same failure shape as a revoked grant.
        val gone = Uri.parse("content://com.pavlo.pdfer.revoked/doc/1.pdf")
        val before = app.library.docs.value.size
        ActivityScenario.launch<MainActivity>(viewIntent(app, gone)).use {
            waitFor("error dialog") { onScreen(text = "Couldn’t open PDF") }
        }
        assertEquals(before, app.library.docs.value.size)
    }
}
