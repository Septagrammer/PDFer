package com.pavlo.pdfer.data

import android.graphics.Rect
import kotlinx.serialization.Serializable

/**
 * A recognized paragraph with its bounding box (OCR bitmap pixel space).
 * [lineHeightPx] is the median height of its text lines (its glyph size); the caller
 * compares it against the page-wide median to decide whether it is a heading.
 * [heading] is a per-call estimate (one band only) — prefer a global decision via [lineHeightPx].
 */
data class TextPara(
    val box: Rect, val text: String, val heading: Boolean = false, val lineHeightPx: Int = 0,
    /** One table row (cells joined left to right); never a heading or a formula. */
    val table: Boolean = false,
    /** Mean Tesseract word confidence of the paragraph, 0..100 (100 = unknown / not measured). */
    val confidence: Float = 100f,
)

/** One ordered piece of a reflowed page: text, a heading, a formula line, or a figure. */
sealed interface PageElement {
    data class Paragraph(val text: String) : PageElement
    /** A section/title line, rendered larger and bold. */
    data class Heading(val text: String) : PageElement
    /** A math formula kept as text, shown monospaced (not justified prose). */
    data class Formula(val text: String) : PageElement
    /** [path] is an absolute file path to the cropped image (original colors, deskewed). */
    data class Figure(val path: String, val widthPx: Int, val heightPx: Int) : PageElement
    /**
     * A "complex" formula (see [FormulaComplexity]) shown as a crop of the original page. [alt] is the
     * recognized text (search + accessibility); [bodyLinePx] is the page's body line height in the crop's
     * pixels, so the reader can scale the crop to the current text size.
     */
    data class FormulaImage(
        val path: String, val alt: String, val widthPx: Int, val heightPx: Int, val bodyLinePx: Int,
    ) : PageElement
}

/** On-disk cache form of a page's layout (one entry per element, in reading order). */
@Serializable
data class StoredPage(val elements: List<StoredElement>)

@Serializable
data class StoredElement(
    val text: String? = null,
    val image: String? = null,   // absolute path to the cropped PNG
    val formula: Boolean = false,
    val heading: Boolean = false,
    val w: Int = 0,
    val h: Int = 0,
    /** Set (together with [image]) for a formula image: the recognized text. Absent in old caches. */
    val alt: String? = null,
    /** Body line height in crop pixels (formula images only). */
    val lh: Int = 0,
)
