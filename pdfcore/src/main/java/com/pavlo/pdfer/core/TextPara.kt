package com.pavlo.pdfer.core

import android.graphics.Rect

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
