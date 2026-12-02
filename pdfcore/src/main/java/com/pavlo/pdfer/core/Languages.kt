package com.pavlo.pdfer.core

import java.util.Locale

/** Writing systems the OCR pipeline distinguishes. [model] is the tessdata `script/<model>` name. */
enum class LangScript(val model: String) {
    LATIN("Latin"), CYRILLIC("Cyrillic"), ARABIC("Arabic"),
    DEVANAGARI("Devanagari"), JAPANESE("Japanese"), HANGUL("Hangul"),
}

/** One supported OCR language: ISO 639-1 [code], Tesseract code and script. */
data class OcrLang(val code: String, val tess: String, val script: LangScript, val rtl: Boolean = false) {
    /** English display name ("Czech"), via the platform locale data. */
    val displayName: String get() = Languages.displayName(code)
}

/**
 * The 22 supported languages (identical to the iOS app and testdata/ocr-languages.json).
 * Users never pick a language: it is detected per document.
 */
object Languages {
    val all: List<OcrLang> = listOf(
        OcrLang("ar", "ara", LangScript.ARABIC, rtl = true),
        OcrLang("cs", "ces", LangScript.LATIN),
        OcrLang("da", "dan", LangScript.LATIN),
        OcrLang("de", "deu", LangScript.LATIN),
        OcrLang("en", "eng", LangScript.LATIN),
        OcrLang("es", "spa", LangScript.LATIN),
        OcrLang("fi", "fin", LangScript.LATIN),
        OcrLang("fr", "fra", LangScript.LATIN),
        OcrLang("hi", "hin", LangScript.DEVANAGARI),
        OcrLang("id", "ind", LangScript.LATIN),
        OcrLang("it", "ita", LangScript.LATIN),
        OcrLang("ja", "jpn", LangScript.JAPANESE),
        OcrLang("ko", "kor", LangScript.HANGUL),
        OcrLang("nl", "nld", LangScript.LATIN),
        OcrLang("pl", "pol", LangScript.LATIN),
        OcrLang("pt", "por", LangScript.LATIN),
        OcrLang("ro", "ron", LangScript.LATIN),
        OcrLang("ru", "rus", LangScript.CYRILLIC),
        OcrLang("sv", "swe", LangScript.LATIN),
        OcrLang("tr", "tur", LangScript.LATIN),
        OcrLang("uk", "ukr", LangScript.CYRILLIC),
        OcrLang("vi", "vie", LangScript.LATIN),
    )
    private val byCode = all.associateBy { it.code }

    /** Languages whose tessdata_fast model ships inside the APK. */
    val bundled: List<String> = listOf("en", "ru", "uk", "cs")

    fun get(code: String): OcrLang? = byCode[code]
    fun displayName(code: String): String =
        Locale.forLanguageTag(code).getDisplayLanguage(Locale.ENGLISH).ifBlank { code }
    fun forScript(script: LangScript): List<OcrLang> = all.filter { it.script == script }

    /** Normalised language set: known codes only, de-duplicated, order preserved. */
    fun normalize(codes: Collection<String>): List<String> = codes.filter { it in byCode }.distinct()

    /** Tesseract codes for [codes] (see [ocrLanguages]). */
    fun tessCodes(codes: Collection<String>): List<String> = ocrLanguages(codes).map { byCode.getValue(it).tess }

    /**
     * ISO codes the engine reads: [codes] plus English when the document is Latin or Cyrillic (English words
     * are everywhere there). For Arabic, Devanagari, Japanese and Hangul documents English is NOT implicit:
     * joined to the script model it turns Devanagari words into Latin garbage ("स्क्रीन" -> "hid"), so detection
     * lists "en" explicitly only when the page really contains Latin words.
     */
    fun ocrLanguages(codes: Collection<String>): List<String> {
        val n = normalize(codes)
        val first = n.firstOrNull()?.let { byCode[it]?.script }
        val implicitEnglish = first == null || first == LangScript.LATIN || first == LangScript.CYRILLIC
        return (if (implicitEnglish) n + "en" else n).distinct()
    }

    /**
     * Languages the engine is initialised with. A document whose language is only English keeps the original
     * bundled eng+rus+ukr+ces engine: those models cost nothing (no download), and a multi-model engine reads noisy
     * English scans, captions and tables measurably better than eng alone (it was the shipped behaviour).
     */
    fun engineLanguages(codes: Collection<String>): List<String> {
        val n = normalize(codes)
        return if (n.isEmpty() || n == listOf("en")) bundled else n
    }

    /** Cache-key fragment of a language set: sorted ISO codes, e.g. "cs-en"; "auto" before detection. */
    fun key(codes: Collection<String>): String =
        normalize(codes).sorted().joinToString("-").ifEmpty { "auto" }

    /** True when the primary (first) language is written right to left. */
    fun isRtl(codes: Collection<String>): Boolean = normalize(codes).firstOrNull()?.let { byCode[it]?.rtl } ?: false

    /** "Czech" / "Czech, English" for the settings sheet. */
    fun describe(codes: Collection<String>): String =
        normalize(codes).joinToString(", ") { displayName(it) }
}
