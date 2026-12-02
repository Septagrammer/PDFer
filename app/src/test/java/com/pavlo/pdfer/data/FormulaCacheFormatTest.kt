package com.pavlo.pdfer.data

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Formula-image layout cache: old caches still decode, formula images round-trip, the cache key carries the pipeline version. */
class FormulaCacheFormatTest {
    // Data model: old caches still decode; formula images round-trip.
    private val json = Json { ignoreUnknownKeys = true }

    @Test fun oldCacheEntriesDecode() {
        val old = """{"elements":[{"text":"hello","formula":true},{"image":"/x/0_fast_e1_img0.png","w":10,"h":20}]}"""
        val p = json.decodeFromString(StoredPage.serializer(), old)
        assertNull(p.elements[0].alt); assertEquals(0, p.elements[0].lh)
        assertNull(p.elements[1].alt)
        assertEquals(20, p.elements[1].h)
    }

    @Test fun formulaImageRoundTrips() {
        val e = StoredElement(image = "/x/a.png", formula = true, w = 100, h = 60, alt = "a+b 2", lh = 40)
        val back = json.decodeFromString(StoredPage.serializer(), json.encodeToString(StoredPage.serializer(), StoredPage(listOf(e))))
        assertEquals(e, back.elements.single())
    }

    @Test fun variantCarriesPipelineVersion() {
        assertEquals("fast_e1_cs_p2", ReaderSettings().ocrVariant(listOf("cs")))
    }
}
