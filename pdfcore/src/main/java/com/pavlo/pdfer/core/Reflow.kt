package com.pavlo.pdfer.core

/**
 * Turns raw Tesseract output into clean, reflowable paragraphs.
 *
 * Tesseract (PSM_AUTO) already orders text across columns and separates blocks
 * with blank lines. We collapse the hard line wraps inside each paragraph so the
 * UI can reflow text to any width, and we repair end-of-line hyphenation (Latin and
 * Cyrillic only; never Arabic, Devanagari or CJK, where a trailing "-" is not a word break).
 */
object Reflow {

    /**
     * Collapse one Tesseract paragraph (with hard line wraps) into a single flowing string.
     * [lang] is the document's primary ISO code (null = generic Latin rules): it decides whether
     * hyphenation is repaired and whether CJK lines join without a space.
     */
    fun collapse(block: String, lang: String? = null): String = paragraphs(block, lang).joinToString(" ")

    private fun repairsHyphens(lang: String?): Boolean {
        val script = lang?.let { Languages.get(it)?.script } ?: return true
        return script == LangScript.LATIN || script == LangScript.CYRILLIC
    }

    private const val CJK_CLASS = "\\p{IsHan}\\p{IsHiragana}\\p{IsKatakana}\\u3000-\\u303F\\uFF00-\\uFFEF"

    /** Japanese text carries no inter-character spaces; Tesseract invents them between glyphs. */
    private val cjkGap = Regex("(?<=[$CJK_CLASS])[ \\t]+(?=[$CJK_CLASS])")

    private fun joinsWithoutSpace(prev: CharSequence, next: String): Boolean {
        if (prev.isEmpty() || next.isEmpty()) return false
        return ScriptText.isCjk(Character.codePointBefore(prev, prev.length)) && ScriptText.isCjk(next.codePointAt(0))
    }

    fun paragraphs(raw: String, lang: String? = null): List<String> {
        if (raw.isBlank()) return emptyList()
        val hyphens = repairsHyphens(lang)
        val cjk = lang == "ja" || lang == "ko"
        val lines = raw.replace("\r\n", "\n").split("\n")
        val paras = mutableListOf<String>()
        val current = StringBuilder()

        fun flush() {
            val p = current.toString().trim()
            if (p.isNotEmpty()) paras += p
            current.clear()
        }

        for (line in lines) {
            var t = ScriptText.foldFullwidth(line.trim())
            if (lang == "ja") t = cjkGap.replace(t, "")
            if (t.isEmpty()) {
                flush()
                continue
            }
            if (current.isEmpty()) {
                current.append(t)
            } else {
                val prev = current.toString()
                if (cjk && joinsWithoutSpace(current, t)) {
                    current.append(t)
                } else if (hyphens && prev.endsWith("-") && prev.length >= 2 && prev[prev.length - 2].isLetter()) {
                    // word split across lines: "infor-\nmation" -> "information"
                    current.setLength(current.length - 1)
                    current.append(t)
                } else {
                    current.append(' ').append(t)
                }
            }
        }
        flush()
        return paras
    }
}
