package com.pavlo.pdfer

import android.graphics.Bitmap
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.pavlo.pdfer.data.LibraryRepository
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.FileOutputStream

/** The formula-image layout cache (the bitmap complexity checks live in :pdfcore's FormulaImageTest). */
@RunWith(AndroidJUnit4::class)
class FormulaLayoutCacheTest {
    private val ctx = ApplicationProvider.getApplicationContext<PdferApp>()
    private val repo = LibraryRepository(ctx)
    private val docId = "formulaimage_doc"

    @After fun cleanup() { File(ctx.cacheDir, "ocr/$docId").deleteRecursively() }

    // ---- layout cache ----

    private fun layoutFile(page: Int, variant: String) = File(ctx.cacheDir, "ocr/$docId").apply { mkdirs() }.resolve("${page}_$variant.json")

    @Test fun oldCacheStillDecodes() {
        val fig = repo.figureFile(docId, 0, "fast_e1_en", 0)
        FileOutputStream(fig).use { Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, it) }
        layoutFile(0, "fast_e1_en").writeText(
            """{"elements":[{"text":"Title","heading":true},{"text":"E = mc2","formula":true},{"image":"${fig.absolutePath}","w":4,"h":4}]}"""
        )
        val got = repo.cachedLayout(docId, 0, "fast_e1_en")
        assertNotNull(got)
        assertEquals(3, got!!.elements.size)
        assertNull(got.elements[1].alt)
        assertNull(got.elements[2].alt)
    }

    @Test fun missingFormulaCropIsACacheMiss() {
        val fig = repo.figureFile(docId, 1, "fast_e1_en_p2", 3)
        FileOutputStream(fig).use { Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, it) }
        val el = com.pavlo.pdfer.data.StoredElement(image = fig.absolutePath, formula = true, w = 4, h = 4, alt = "a+b 2", lh = 40)
        repo.saveLayout(docId, 1, "fast_e1_en_p2", com.pavlo.pdfer.data.StoredPage(listOf(el)))
        assertEquals("a+b 2", repo.cachedLayout(docId, 1, "fast_e1_en_p2")!!.elements.single().alt)
        fig.delete()
        assertNull(repo.cachedLayout(docId, 1, "fast_e1_en_p2"))
    }

    @Test fun oldVariantKeysNeverMatch() {
        layoutFile(2, "fast_e1_en").writeText("""{"elements":[{"text":"old"}]}""")
        assertNotNull(repo.cachedLayout(docId, 2, "fast_e1_en"))
        assertNull(repo.cachedLayout(docId, 2, com.pavlo.pdfer.data.ReaderSettings().ocrVariant(listOf("en"))))
    }
}
