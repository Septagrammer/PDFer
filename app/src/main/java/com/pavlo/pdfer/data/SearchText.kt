package com.pavlo.pdfer.data

import com.pavlo.pdfer.core.ScriptText
import java.text.BreakIterator
import java.text.Normalizer
import java.util.Locale

private val WHITESPACE = Regex("\\s+")

/**
 * Builds a search-result snippet around a match.
 *
 * Takes up to 40 characters of context on each side of the match (clamped to the
 * text bounds), collapses all runs of whitespace to single spaces, trims, and adds
 * a leading/trailing ellipsis when the snippet was cut off from the surrounding text.
 * The cut points are moved outward to grapheme-cluster boundaries so a surrogate pair,
 * a base letter with its combining marks, or a Devanagari conjunct is never split.
 *
 * @param text the full text being searched
 * @param at   start index of the match within [text]
 * @param len  length of the match
 */
internal fun buildSnippet(text: String, at: Int, len: Int): String {
    var start = (at - 40).coerceAtLeast(0)
    var end = (at + len + 40).coerceAtMost(text.length)
    if (start > 0 || end < text.length) {
        val bi = BreakIterator.getCharacterInstance(Locale.ROOT)
        bi.setText(text)
        if (start > 0 && !bi.isBoundary(start)) start = bi.preceding(start).coerceAtLeast(0)
        if (end < text.length && !bi.isBoundary(end)) end = bi.following(end).let { if (it == BreakIterator.DONE) text.length else it }
    }
    val raw = text.substring(start, end).replace(WHITESPACE, " ").trim()
    return (if (start > 0) "…" else "") + raw + (if (end < text.length) "…" else "")
}

/**
 * Script-aware search folding. Both the page text and the query are folded the same way:
 *  - case-folded (Locale.ROOT);
 *  - Latin letters lose diacritics ("Příliš" matches "prilis"); Cyrillic, Hangul and Devanagari
 *    keep theirs (their marks carry meaning: й, vowel signs);
 *  - Arabic tashkeel and tatweel are dropped and alef variants unified;
 *  - compatibility forms (full-width, half-width kana) fold to their plain form;
 *  - whitespace between two CJK characters is ignored, since Japanese is written without it.
 * Every folded char remembers its index in the original text so matches map back exactly.
 */
object SearchFold {
    class Folded(val text: String, val origStart: IntArray, val origEnd: IntArray)

    private fun isArabicMark(cp: Int) = cp in 0x064B..0x065F || cp == 0x0670 || cp == 0x0640 || cp in 0x06D6..0x06ED

    private fun foldChar(cp: Int, script: Character.UnicodeScript): String {
        val s = String(Character.toChars(cp))
        return when {
            script == Character.UnicodeScript.ARABIC -> when {
                isArabicMark(cp) -> ""
                cp == 0x0623 || cp == 0x0625 || cp == 0x0622 || cp == 0x0671 -> "ا"
                cp == 0x0649 -> "ي"
                cp == 0x0629 -> "ه"
                else -> s
            }
            script == Character.UnicodeScript.LATIN || script == Character.UnicodeScript.COMMON -> {
                val d = Normalizer.normalize(s, Normalizer.Form.NFKD)
                val sb = StringBuilder()
                d.codePoints().forEach { c -> if (Character.getType(c) != Character.NON_SPACING_MARK.toInt()) sb.appendCodePoint(c) }
                sb.toString().lowercase(Locale.ROOT)
            }
            isArabicMark(cp) -> ""
            script == Character.UnicodeScript.INHERITED -> if (cp in 0x0300..0x036F) "" else s
            else -> Normalizer.normalize(s, Normalizer.Form.NFKC).lowercase(Locale.ROOT)
        }
    }

    fun fold(text: String): Folded {
        val sb = StringBuilder()
        val starts = ArrayList<Int>(text.length)
        val ends = ArrayList<Int>(text.length)
        var i = 0
        var prevCjk = false
        while (i < text.length) {
            val cp = text.codePointAt(i)
            val n = Character.charCount(cp)
            val script = Character.UnicodeScript.of(cp)
            val cjk = ScriptText.isCjk(cp)
            if (Character.isWhitespace(cp) && prevCjk) {
                // A gap between CJK characters is dropped only if CJK follows the whitespace run.
                var j = i
                while (j < text.length && Character.isWhitespace(text.codePointAt(j))) j += Character.charCount(text.codePointAt(j))
                if (j < text.length && ScriptText.isCjk(text.codePointAt(j))) { i = j; continue }
            }
            val f = foldChar(cp, script)
            for (ch in f) { sb.append(ch); starts += i; ends += i + n }
            prevCjk = cjk
            i += n
        }
        return Folded(sb.toString(), starts.toIntArray(), ends.toIntArray())
    }

    /** Extend [end] over trailing combining marks so a highlight never cuts a grapheme. */
    private fun extendOverMarks(text: String, end: Int): Int {
        var e = end
        while (e < text.length) {
            val cp = text.codePointAt(e)
            val t = Character.getType(cp)
            if (t == Character.NON_SPACING_MARK.toInt() || t == Character.ENCLOSING_MARK.toInt() || t == Character.COMBINING_SPACING_MARK.toInt()) {
                e += Character.charCount(cp)
            } else break
        }
        return e
    }

    /** All non-overlapping matches of [query] in [text], as ranges (start inclusive, end exclusive) in [text]. */
    fun matches(text: String, query: String): List<IntRange> {
        val q = fold(query.trim()).text
        if (q.isEmpty()) return emptyList()
        val f = fold(text)
        val out = ArrayList<IntRange>()
        var from = 0
        while (true) {
            val idx = f.text.indexOf(q, from)
            if (idx < 0) break
            val last = idx + q.length - 1
            val s = f.origStart[idx]
            val e = extendOverMarks(text, f.origEnd[last])
            out += s until e
            from = idx + q.length
        }
        return out
    }
}
