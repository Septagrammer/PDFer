package com.pavlo.pdfer.data

/**
 * Post-OCR repair for Czech soft consonants. Tesseract frequently renders the caron on
 * d, t, l as a trailing apostrophe-like mark ("d'abel", "t`ukat", "l'udia").
 *
 * Rule (kept IDENTICAL to the iOS `CzechText.normalize`):
 *  1. A text (line or paragraph, whichever the caller passes) has Czech evidence iff it
 *     contains at least one of: ě š č ř ž ů ť ď ň Ě Š Č Ř Ž Ů Ť Ď Ň.
 *  2. Without evidence the text is returned unchanged.
 *  3. With evidence, every match of  ([dtlDTL])(apostrophe-like)(\p{L}+)  becomes
 *     ď/ť/ľ/Ď/Ť/Ľ followed by the letters, UNLESS the letter run is an English contraction
 *     suffix (s, t, d, m, ll, re, ve; case-insensitive), so "that'll", "it's", "what'd"
 *     survive even inside a mixed English + Czech paragraph. ("don't", "I'd", "I'll" never
 *     match at all: the character before the apostrophe is not d/t/l.)
 *  4. With evidence, a few Latin letters that Tesseract's Czech/English models substitute for Czech
 *     consonants are mapped back, 1:1 and nothing else: Ñ->Ň, ñ->ň, Ş->Š, ş->š, Ț->Ť, ț->ť, İ->Í
 *     (ü, ö, ł and every other letter are left alone).
 *  Apostrophe-like characters: ' (U+0027) ’ (U+2019) ` (U+0060) ´ (U+00B4) ʼ (U+02BC).
 */
object CzechText {
    private const val EVIDENCE = "ěščřžůťďňĚŠČŘŽŮŤĎŇ"
    private val pattern = Regex("([dtlDTL])['’`´ʼ](\\p{L}+)")
    private val englishSuffix = setOf("s", "t", "d", "m", "ll", "re", "ve")

    fun looksCzech(text: String): Boolean = text.any { it in EVIDENCE }

    fun normalize(text: String): String {
        if (!looksCzech(text)) return text
        return mapConfusions(pattern.replace(text) { m ->
            val letters = m.groupValues[2]
            if (letters.lowercase() in englishSuffix) {
                m.value
            } else {
                val soft = when (m.groupValues[1]) {
                    "d" -> "ď"
                    "t" -> "ť"
                    "l" -> "ľ"
                    "D" -> "Ď"
                    "T" -> "Ť"
                    else -> "Ľ"
                }
                soft + letters
            }
        })
    }

    private val confusions = mapOf('Ñ' to 'Ň', 'ñ' to 'ň', 'Ş' to 'Š', 'ş' to 'š', 'Ț' to 'Ť', 'ț' to 'ť', 'İ' to 'Í')

    /** Rule 4 (only reached with Czech evidence). */
    private fun mapConfusions(s: String): String {
        val sb = StringBuilder(s.length)
        for (c in s) sb.append(confusions[c] ?: c)
        return sb.toString()
    }
}
