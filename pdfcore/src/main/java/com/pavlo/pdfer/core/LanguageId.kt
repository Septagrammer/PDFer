package com.pavlo.pdfer.core

import java.util.Locale

/** A language guess with a 0..1 confidence. */
data class LangGuess(val code: String, val score: Double)

/** Identifies the language of Latin-script text. The production implementation wraps ML Kit. */
fun interface LatinIdentifier {
    suspend fun identify(text: String): List<LangGuess>
}

/**
 * Pure-Kotlin language rules. The script already narrows most cases to one language
 * (Arabic, Devanagari, Japanese, Hangul); Cyrillic needs a ru/uk decision; Latin has 16 candidates
 * and is normally handled by ML Kit, with [latinHeuristic] (diacritics + stopwords) as the
 * offline-safe fallback if ML Kit cannot load.
 */
object LanguageId {

    /** The single language for scripts that map to exactly one supported language. */
    fun forScript(script: LangScript): String? = when (script) {
        LangScript.ARABIC -> "ar"
        LangScript.DEVANAGARI -> "hi"
        LangScript.JAPANESE -> "ja"
        LangScript.HANGUL -> "ko"
        else -> null
    }

    private const val UK_ONLY = "іїєґІЇЄҐ"
    private const val RU_ONLY = "ыэъёЫЭЪЁ"
    private val ukWords = setOf("і", "та", "що", "не", "це", "як", "на", "є", "він", "до", "але", "його", "вона", "щоб", "який", "який", "тому", "вже")
    private val ruWords = setOf("и", "что", "не", "это", "как", "на", "он", "но", "его", "она", "чтобы", "который", "поэтому", "уже", "был", "быть")

    /** ru or uk for Cyrillic [text]; Russian when nothing decides. */
    fun cyrillic(text: String): String {
        val uk = text.count { it in UK_ONLY }
        val ru = text.count { it in RU_ONLY }
        if (uk != ru) return if (uk > ru) "uk" else "ru"
        val words = text.lowercase(Locale.ROOT).split(Regex("[^\\p{L}]+")).filter { it.isNotEmpty() }
        val u = words.count { it in ukWords - ruWords }
        val r = words.count { it in ruWords - ukWords }
        return if (u > r) "uk" else "ru"
    }

    private val evidence: Map<String, String> = mapOf(
        "cs" to "ěřůťďňĚŘŮŤĎŇ",
        "pl" to "ąęłńśźżĄĘŁŃŚŹŻ",
        "ro" to "ăâîșțşţĂÂÎȘȚŞŢ",
        "tr" to "ğıİşĞŞ",
        "vi" to "ạảãắằẳẵặấầẩẫậẹẻẽếềểễệịỉĩọỏõốồổỗộớờởỡợụủũứừửữựỳỵỷỹđĐơưƠƯ",
        "da" to "æøåÆØÅ",
        "sv" to "åÅ",
        "de" to "ßẞ",
        "es" to "ñÑ¿¡",
        "pt" to "ãõÃÕ",
        "fr" to "œŒêèÈÊâ",
        "fi" to "äÄ",
    )

    private val stopwords: Map<String, Set<String>> = mapOf(
        "en" to setOf("the", "and", "of", "to", "is", "in", "that", "it", "for", "with", "was", "on", "are", "this"),
        "de" to setOf("der", "die", "das", "und", "ist", "nicht", "ein", "eine", "zu", "mit", "den", "auf", "auch", "über"),
        "fr" to setOf("le", "la", "les", "des", "et", "est", "un", "une", "que", "pour", "dans", "qui", "pas", "sur"),
        "es" to setOf("el", "la", "los", "las", "de", "que", "y", "en", "un", "una", "es", "por", "con", "para"),
        "it" to setOf("il", "lo", "gli", "di", "che", "e", "un", "una", "per", "con", "non", "sono", "della", "alle"),
        "pt" to setOf("o", "os", "as", "de", "que", "e", "um", "uma", "para", "com", "não", "em", "do", "da"),
        "nl" to setOf("de", "het", "een", "en", "van", "is", "dat", "op", "te", "niet", "met", "voor", "zijn", "lange"),
        "da" to setOf("og", "i", "at", "det", "en", "til", "er", "som", "på", "af", "for", "med", "den", "af"),
        "sv" to setOf("och", "att", "det", "en", "som", "är", "på", "av", "för", "med", "den", "till", "inte", "att"),
        "fi" to setOf("ja", "on", "ei", "että", "se", "oli", "mutta", "kun", "ovat", "hyvä", "jos", "tai", "niin", "vain"),
        "pl" to setOf("i", "w", "nie", "na", "z", "do", "że", "to", "się", "jest", "lub", "dla", "po", "jak"),
        "cs" to setOf("a", "je", "se", "na", "že", "to", "v", "s", "do", "když", "ale", "pro", "jako", "po"),
        "ro" to setOf("și", "este", "în", "de", "la", "cu", "pe", "un", "o", "nu", "se", "care", "pentru", "sau"),
        "tr" to setOf("ve", "bir", "bu", "için", "ile", "de", "da", "çok", "ama", "gibi", "daha", "olan", "ben", "var"),
        "id" to setOf("yang", "dan", "di", "ini", "itu", "dengan", "untuk", "dari", "pada", "tidak", "para", "adalah", "ke", "sangat"),
        "vi" to setOf("và", "là", "của", "có", "không", "một", "các", "trong", "được", "cho", "những", "này", "với", "rất"),
    )

    /** Ranks the 16 Latin-script languages by diacritic evidence and stopword hits; empty if no signal. */
    fun latinHeuristic(text: String): List<LangGuess> {
        val words = text.lowercase(Locale.ROOT).split(Regex("[^\\p{L}']+")).filter { it.isNotEmpty() }
        val scores = HashMap<String, Double>()
        for ((lang, set) in stopwords) {
            val hits = words.count { it in set }
            if (hits > 0) scores[lang] = (scores[lang] ?: 0.0) + hits * 1.0
        }
        for ((lang, chars) in evidence) {
            val hits = text.count { it in chars }
            if (hits > 0) scores[lang] = (scores[lang] ?: 0.0) + hits * 2.0
        }
        val total = scores.values.sum()
        if (total <= 0.0) return emptyList()
        return scores.entries.sortedByDescending { it.value }.map { LangGuess(it.key, it.value / total) }
    }
}
