package com.pavlo.pdfer.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CzechTextTest {
    @Test fun softConsonantsBecomeCaronLetters() {
        assertEquals("Příliš kůň ďábel", CzechText.normalize("Příliš kůň d'ábel"))
        assertEquals("ďábel a ťukat řeka", CzechText.normalize("d'ábel a t'ukat řeka"))
        assertEquals("Ďábel žije", CzechText.normalize("D'ábel žije"))
    }

    @Test fun allApostropheVariantsAreAccepted() {
        for (a in listOf("'", "’", "`", "´", "ʼ")) {
            assertEquals("ďábel ťuk řeka", CzechText.normalize("d${a}ábel t${a}uk řeka"))
        }
    }

    @Test fun uppercase() {
        assertEquals("ĎÁBEL ŤUK ĽUD ŘEKA", CzechText.normalize("D'ÁBEL T'UK L'UD ŘEKA"))
        assertEquals("Ťuk č", CzechText.normalize("T'uk č"))
    }

    @Test fun lowerLBecomesLCaron() {
        assertEquals("ľudia ě", CzechText.normalize("l'udia ě"))
    }

    @Test fun textWithoutCzechEvidenceIsUntouched() {
        for (s in listOf("don't stop", "that'll do", "I'd go", "it's d'accord", "t'ukat", "d'ábel")) {
            assertEquals(s, CzechText.normalize(s))
        }
    }

    @Test fun englishContractionsSurviveInMixedParagraph() {
        val mixed = "Příliš žluťoučký kůň: don't worry, that'll work, I'd say it's what'd we'll d'ábel."
        val expected = "Příliš žluťoučký kůň: don't worry, that'll work, I'd say it's what'd we'll ďábel."
        assertEquals(expected, CzechText.normalize(mixed))
    }

    @Test fun ukrainianAndRussianUntouched() {
        val s = "Усе д'яке м'який об'єм п'ять"
        assertEquals(s, CzechText.normalize(s))
    }

    @Test fun evidenceDetection() {
        assertTrue(CzechText.looksCzech("řeka"))
        assertTrue(CzechText.looksCzech("ŇŤ"))
        assertFalse(CzechText.looksCzech("á é í ó ú ý"))
        assertFalse(CzechText.looksCzech("plain text"))
    }

    @Test fun multiLineParagraphUsesParagraphEvidence() {
        assertEquals("první řádek\nďábel zde", CzechText.normalize("první řádek\nd'ábel zde"))
    }
}
