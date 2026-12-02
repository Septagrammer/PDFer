package com.pavlo.pdfer.core

/** Unicode-script helpers shared by detection, reflow, math classification and rendering. */
object ScriptText {

    fun scriptOf(cp: Int): LangScript? {
        if (!Character.isLetter(cp)) return null
        return when (Character.UnicodeScript.of(cp)) {
            Character.UnicodeScript.LATIN -> LangScript.LATIN
            Character.UnicodeScript.CYRILLIC -> LangScript.CYRILLIC
            Character.UnicodeScript.ARABIC -> LangScript.ARABIC
            Character.UnicodeScript.DEVANAGARI -> LangScript.DEVANAGARI
            Character.UnicodeScript.HIRAGANA, Character.UnicodeScript.KATAKANA,
            Character.UnicodeScript.HAN -> LangScript.JAPANESE
            Character.UnicodeScript.HANGUL -> LangScript.HANGUL
            else -> null
        }
    }

    /** Letter counts per script. Letters of other scripts are ignored. */
    fun shares(text: String): Map<LangScript, Int> {
        val m = HashMap<LangScript, Int>()
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            scriptOf(cp)?.let { m[it] = (m[it] ?: 0) + 1 }
            i += Character.charCount(cp)
        }
        return m
    }

    fun isCjk(cp: Int): Boolean = when (Character.UnicodeScript.of(cp)) {
        Character.UnicodeScript.HAN, Character.UnicodeScript.HIRAGANA, Character.UnicodeScript.KATAKANA -> true
        else -> cp in 0x3000..0x303F || cp in 0xFF00..0xFFEF    // CJK punctuation, full-width forms
    }

    /** A letter of Han/kana/Hangul/Arabic/Devanagari: two of these in a line mean it is prose, not a formula. */
    fun isNonLatinLetter(cp: Int): Boolean {
        if (!Character.isLetter(cp)) return false
        return when (Character.UnicodeScript.of(cp)) {
            Character.UnicodeScript.ARABIC, Character.UnicodeScript.DEVANAGARI, Character.UnicodeScript.HANGUL,
            Character.UnicodeScript.HAN, Character.UnicodeScript.HIRAGANA, Character.UnicodeScript.KATAKANA -> true
            else -> false
        }
    }

    /**
     * Fold fullwidth ASCII forms (U+FF01..U+FF5E) back to ASCII in a line that has no CJK or Hangul. Latin
     * and Cyrillic pages never contain real fullwidth text; OCR emits it from wide-set fonts. Lines with
     * CJK or Hangul are left alone (fullwidth digits and punctuation belong there).
     */
    fun foldFullwidth(line: String): String {
        var hasFullwidth = false
        var i = 0
        while (i < line.length) {
            val cp = line.codePointAt(i)
            when (Character.UnicodeScript.of(cp)) {
                Character.UnicodeScript.HAN, Character.UnicodeScript.HIRAGANA, Character.UnicodeScript.KATAKANA,
                Character.UnicodeScript.HANGUL -> return line
                else -> {}
            }
            if (cp in 0xFF01..0xFF5E) hasFullwidth = true
            i += Character.charCount(cp)
        }
        if (!hasFullwidth) return line
        val sb = StringBuilder(line.length)
        for (c in line) sb.append(if (c.code in 0xFF01..0xFF5E) (c.code - 0xFEE0).toChar() else c)
        return sb.toString()
    }

    /** True when strongly right-to-left characters outnumber strongly left-to-right ones. */
    fun isRtlText(text: String): Boolean {
        var rtl = 0; var ltr = 0
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            // Directional marks (LRM/RLM/embeddings) are inserted by OCR and must not vote.
            if (cp in 0x200E..0x200F || cp in 0x202A..0x202E || cp in 0x2066..0x2069) { i += 1; continue }
            when (Character.getDirectionality(cp)) {
                Character.DIRECTIONALITY_RIGHT_TO_LEFT, Character.DIRECTIONALITY_RIGHT_TO_LEFT_ARABIC -> rtl++
                Character.DIRECTIONALITY_LEFT_TO_RIGHT -> ltr++
                else -> {}
            }
            i += Character.charCount(cp)
        }
        return rtl > ltr
    }

    /** Dominant script of [text] and its share of all script letters (0 when no letters). */
    fun dominant(text: String): Pair<LangScript, Double>? {
        val s = shares(text)
        val total = s.values.sum()
        if (total == 0) return null
        val top = s.maxByOrNull { it.value }!!
        return top.key to top.value.toDouble() / total
    }

    // --- Latin / Cyrillic look-alike repair ---

    /** Cyrillic letters drawn like a Latin letter (and the Latin they stand for). */
    private val CYR_TO_LAT: Map<Char, Char> = mapOf(
        'а' to 'a', 'е' to 'e', 'о' to 'o', 'р' to 'p', 'с' to 'c', 'у' to 'y', 'х' to 'x', 'і' to 'i', 'ј' to 'j',
        'А' to 'A', 'В' to 'B', 'Е' to 'E', 'К' to 'K', 'М' to 'M', 'Н' to 'H', 'О' to 'O', 'Р' to 'P', 'С' to 'C',
        'Т' to 'T', 'Х' to 'X', 'І' to 'I',
    )
    private val LAT_TO_CYR: Map<Char, Char> = CYR_TO_LAT.entries.associate { (k, v) -> v to k }

    /** Extra Cyrillic shapes that a sans-serif "m", "k", "h", "b" turn into inside a formula ("mc" read as "тс"). */
    private val FORMULA_CYR_TO_LAT: Map<Char, Char> = CYR_TO_LAT + mapOf('т' to 'm', 'к' to 'k', 'н' to 'h', 'в' to 'b')

    private fun isLatinLetter(c: Char) = c.isLetter() && Character.UnicodeScript.of(c.code) == Character.UnicodeScript.LATIN
    private fun isCyrillicLetter(c: Char) = c.isLetter() && Character.UnicodeScript.of(c.code) == Character.UnicodeScript.CYRILLIC

    /**
     * Repairs Latin/Cyrillic look-alikes at the post-OCR boundary (the English engine also carries rus+ukr+ces, which
     * read "a" as Cyrillic "а", "mc" as "тс", and so on). Works on one line:
     *  1. Inside a word that mixes both scripts, the minority letters become the majority script's look-alikes
     *     (only when every minority letter has one; ties are left alone).
     *  2. A word made only of look-alikes (a one-letter word included) takes the script of the REST of the line,
     *     but only when [langs] has neither Russian nor Ukrainian.
     *  3. A formula-like line whose Cyrillic letters all have a Latin look-alike (including the formula-only
     *     т/к/н/в) becomes Latin entirely, whatever the languages.
     * A genuine Russian/Ukrainian line is never altered, and neither is a Latin word inside one.
     */
    fun repairLookalikes(line: String, langs: Collection<String>): String {
        if (line.none { isCyrillicLetter(it) }) return line   // Latin words in a Cyrillic line are never touched
        if (MathText.isFormulaLike(line)) {
            val cyr = line.filter { isCyrillicLetter(it) }
            if (cyr.all { it in FORMULA_CYR_TO_LAT } && line.any { isLatinLetter(it) || it.isDigit() || it == '=' }) {
                return line.map { if (isCyrillicLetter(it)) FORMULA_CYR_TO_LAT.getValue(it) else it }.joinToString("")
            }
        }
        val cyrillicDoc = "ru" in langs || "uk" in langs
        val lineLat = line.count { isLatinLetter(it) }; val lineCyr = line.count { isCyrillicLetter(it) }
        val sb = StringBuilder(line.length)
        var i = 0
        while (i < line.length) {
            if (!line[i].isLetter()) { sb.append(line[i]); i++; continue }
            var j = i
            while (j < line.length && line[j].isLetter()) j++
            sb.append(repairWord(line.substring(i, j), lineLat, lineCyr, !cyrillicDoc))
            i = j
        }
        return sb.toString()
    }

    private fun repairWord(word: String, lineLat: Int, lineCyr: Int, followLine: Boolean): String {
        val lat = word.count { isLatinLetter(it) }; val cyr = word.count { isCyrillicLetter(it) }
        if (lat > 0 && cyr > 0) {
            if (lat > cyr && word.filter { isCyrillicLetter(it) }.all { it in CYR_TO_LAT })
                return word.map { if (isCyrillicLetter(it)) CYR_TO_LAT.getValue(it) else it }.joinToString("")
            if (cyr > lat && word.filter { isLatinLetter(it) }.all { it in LAT_TO_CYR })
                return word.map { if (isLatinLetter(it)) LAT_TO_CYR.getValue(it) else it }.joinToString("")
            return word
        }
        if (!followLine || cyr == 0 || !word.all { it in CYR_TO_LAT }) return word
        // A word of look-alikes only: follow the rest of the line.
        return if (lineLat > lineCyr - cyr) word.map { CYR_TO_LAT.getValue(it) }.joinToString("") else word
    }
}
