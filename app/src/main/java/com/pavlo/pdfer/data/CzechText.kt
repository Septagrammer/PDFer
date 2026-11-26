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
 *  Apostrophe-like characters: ' (U+0027) ’ (U+2019) ` (U+0060) ´ (U+00B4) ʼ (U+02BC).
 */
object CzechText {
    private const val EVIDENCE = "ěščřžůťďňĚŠČŘŽŮŤĎŇ"
    private val pattern = Regex("([dtlDTL])['’`´ʼ](\\p{L}+)")
    private val englishSuffix = setOf("s", "t", "d", "m", "ll", "re", "ve")

    fun looksCzech(text: String): Boolean = text.any { it in EVIDENCE }

    fun normalize(text: String): String {
        if (!looksCzech(text)) return text
        return pattern.replace(text) { m ->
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
        }
    }
}
