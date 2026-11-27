package com.pavlo.pdfer.data

/**
 * Post-OCR cleanup of scanner/ruling debris. Remnants of table rules and box borders come back from OCR as
 * lines like "| | — - — ‘|" or "— — — — — що —"; ruled-table cells come back with a stray "|" or quote at their
 * edges. Pure logic, unit-tested; shared by the page pipeline (paragraph lines) and the table-row reader (cells).
 */
object OcrDebris {
    private const val STROKES = "|\u00a6\u2014\u2013\u2212-_~\u2018\u2019'\"\u201c\u201d`"
    private const val DOTS = ".,:;!\u00a1=\u201a"
    private const val MIN_RULE_CHARS = 4
    private const val SPECKS = ",.;:'\"`\u201a\u2018\u2019\u201c\u201d|\u00a6"
    private val EMPTY_MARKERS = setOf("-", "\u2013", "\u2014")   // a lone dash is a real "n/a" cell

    /** A rule/box stroke as OCR renders it: bars, any dash or connector (em, en, figure dash, underscore), or quote marks. */
    private fun isStroke(c: Char): Boolean = c in STROKES || when (Character.getType(c).toByte()) {
        Character.DASH_PUNCTUATION, Character.CONNECTOR_PUNCTUATION,
        Character.INITIAL_QUOTE_PUNCTUATION, Character.FINAL_QUOTE_PUNCTUATION -> true
        else -> false
    }

    private fun isBar(c: Char): Boolean = c in "|\u00a6_~" || Character.getType(c).toByte().let {
        it == Character.DASH_PUNCTUATION || it == Character.CONNECTOR_PUNCTUATION
    }

    /**
     * True for a line that is mostly rule/box characters with (almost) no real content:
     *  - four or more stroke/punctuation marks (two or more of them strokes) and at most about half as many
     *    letters/digits;
     *  - three or more marks and no letters or digits at all;
     *  - two or more bars/dashes and one or two letters, no digits (a rule fragment with a speck read as letters).
     * Lines such as a dashed page number, "U.S.", "a | b | c" and "x = 1 - 2 - 3" are real text.
     */
    fun isRuleDebris(line: String): Boolean {
        var strokes = 0; var bars = 0; var punct = 0; var letters = 0; var digits = 0
        for (c in line) when {
            c.isDigit() -> digits++
            c.isLetter() -> letters++
            isStroke(c) -> { strokes++; punct++; if (isBar(c)) bars++ }
            c in DOTS -> punct++
        }
        val alnum = letters + digits
        if (punct >= MIN_RULE_CHARS && alnum <= (punct + 2) / 2 && strokes >= 2) return true
        if (alnum == 0 && punct >= 3 && strokes >= 1) return true
        return bars >= 2 && digits == 0 && letters in 1..2
    }

    private val leadingJunk = Regex("^(?:[|¦]+\\s*|[\"'‘’“”`]+\\s+)+")
    private val trailingJunk = Regex("(?:\\s*[|¦]+|\\s+[\"'‘’“”`]+)+$")

    /** Strips stray "|" and detached quote marks at the edges of [s] (a quote glued to a word is kept). */
    fun trimEdges(s: String): String {
        val t = s.trim()
        val noLead = leadingJunk.replace(t, "")
        val noTrail = trailingJunk.replace(noLead, "")
        return noTrail.trim()
    }

    /** One OCR line: empty when it is rule debris, otherwise with its edges trimmed. */
    fun cleanLine(line: String): String = if (isRuleDebris(line)) "" else trimEdges(line)

    /** A multi-line paragraph: debris lines dropped, edges trimmed; empty when nothing remains. */
    fun cleanParagraph(text: String): String =
        text.split('\n').map { cleanLine(it) }.filter { it.isNotEmpty() }.joinToString("\n")

    /** A table cell: edge junk trimmed; empty when nothing alphanumeric is left (punctuation-only cells are debris). */
    fun cleanCell(cell: String): String {
        // Detached punctuation specks inside the cell ("31 \u201a") are noise as well.
        val tokens = cell.trim().split(Regex("\\s+")).filter { tok -> tok.any { it.isLetterOrDigit() } || tok.any { it !in SPECKS } }
        val t = trimEdges(tokens.joinToString(" "))
        return if (t.none { it.isLetterOrDigit() } && t !in EMPTY_MARKERS) "" else t
    }
}
