package com.pavlo.pdfer.ui

import android.graphics.Bitmap
import android.graphics.Rect
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.pavlo.pdfer.PdferApp
import com.pavlo.pdfer.data.ColumnSplitter
import com.pavlo.pdfer.data.DocumentRef
import com.pavlo.pdfer.data.FormulaComplexity
import com.pavlo.pdfer.data.ImagePrep
import com.pavlo.pdfer.data.LibraryRepository
import com.pavlo.pdfer.data.Languages
import com.pavlo.pdfer.data.ModelStatus
import com.pavlo.pdfer.data.SearchFold
import com.pavlo.pdfer.data.AnalyzedPage
import com.pavlo.pdfer.data.MathText
import com.pavlo.pdfer.data.OcrQuality
import com.pavlo.pdfer.data.AnalyzedPara
import com.pavlo.pdfer.data.PageElement
import com.pavlo.pdfer.data.PagePipeline
import com.pavlo.pdfer.data.PdfPageSource
import com.pavlo.pdfer.data.ReaderSettings
import com.pavlo.pdfer.data.Reflow
import com.pavlo.pdfer.data.SettingsStore
import com.pavlo.pdfer.data.StoredElement
import com.pavlo.pdfer.data.StoredPage
import com.pavlo.pdfer.data.TessManager
import com.pavlo.pdfer.data.TextPara
import com.pavlo.pdfer.data.buildSnippet
import com.pavlo.pdfer.data.downscaled
import java.io.FileOutputStream
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

sealed interface PageContent {
    data object Loading : PageContent
    data class Ready(val elements: List<PageElement>) : PageContent
    data class Empty(val message: String) : PageContent
    data class Error(val message: String) : PageContent
}

sealed interface DownloadState {
    data object Idle : DownloadState
    data class Running(val progress: Float) : DownloadState
    data object Done : DownloadState
    data object Failed : DownloadState
}

data class SearchHit(val page: Int, val snippet: String)

sealed interface SearchState {
    data object Idle : SearchState
    data class Indexing(val done: Int, val total: Int) : SearchState
    data class Results(val query: String, val hits: List<SearchHit>) : SearchState
}

class ReaderViewModel(
    private val library: LibraryRepository,
    private val tess: TessManager,
    private val settingsStore: SettingsStore,
    private val docId: String,
) : ViewModel() {

    val doc: DocumentRef? = library.byId(docId)
    private val source: PdfPageSource? =
        doc?.let { runCatching { PdfPageSource(library.file(it)) }.getOrNull() }

    val settings = settingsStore.settings
    val pageCount: Int get() = doc?.pageCount ?: 0

    private val _page = MutableStateFlow(doc?.lastPage ?: 0)
    val page: StateFlow<Int> = _page.asStateFlow()

    private val _content = MutableStateFlow<PageContent>(PageContent.Loading)
    val content: StateFlow<PageContent> = _content.asStateFlow()

    private val _original = MutableStateFlow<Bitmap?>(null)
    val original: StateFlow<Bitmap?> = _original.asStateFlow()

    private val _bestDownload = MutableStateFlow<DownloadState>(DownloadState.Idle)
    val bestDownload: StateFlow<DownloadState> = _bestDownload.asStateFlow()

    private val _searchState = MutableStateFlow<SearchState>(SearchState.Idle)
    val searchState: StateFlow<SearchState> = _searchState.asStateFlow()

    private val _highlight = MutableStateFlow<String?>(null)
    val highlight: StateFlow<String?> = _highlight.asStateFlow()

    /** Detected document languages (ISO codes); empty until the first page has been analyzed. */
    private val _languages = MutableStateFlow(doc?.languages ?: emptyList())
    val languages: StateFlow<List<String>> = _languages.asStateFlow()

    /** Model downloads / missing models, for the banner and the settings sheet. */
    val modelStatus: StateFlow<ModelStatus> = tess.status

    private val _progressError = MutableStateFlow<String?>(null)
    val progressError: StateFlow<String?> = _progressError.asStateFlow()

    fun dismissProgressError() { _progressError.value = null }

    private var current = ReaderSettings()
    private var variant = current.ocrVariant(_languages.value)
    private val languageMutex = Mutex()   // only one page may run first-time language detection
    private var settingsLoaded = false

    private val renderMutex = Mutex()   // PdfRenderer allows only one open page at a time
    private var ocrJob: Job? = null
    private var prefetchJob: Job? = null
    private var searchJob: Job? = null
    private var downloadJob: Job? = null
    private var originalJob: Job? = null
    private var progressJob: Job? = null

    init {
        viewModelScope.launch {
            settingsStore.settings.collect { s ->
                current = s
                // effectiveVariant + bestAvailable touch the filesystem — keep off the main thread.
                val newVariant = withContext(Dispatchers.Default) { effectiveVariant(s) }
                val first = !settingsLoaded
                settingsLoaded = true
                if (first) {
                    variant = newVariant
                    loadPage(_page.value)
                } else if (newVariant != variant) {
                    variant = newVariant
                    loadPage(_page.value)   // re-OCR with the new options
                }
                maybeDownloadBest()
            }
        }
    }

    private fun effectiveVariant(s: ReaderSettings, langs: List<String> = _languages.value): String {
        val q = if (s.quality == OcrQuality.BEST && !tess.bestAvailable(langs.ifEmpty { Languages.bundled })) OcrQuality.FAST else s.quality
        return s.copy(quality = q).ocrVariant(langs)
    }

    // --- navigation ---

    fun goTo(index: Int, preserveHighlight: Boolean = false) {
        val target = index.coerceIn(0, (pageCount - 1).coerceAtLeast(0))
        val settled = _content.value !is PageContent.Loading && _content.value !is PageContent.Error
        if (target == _page.value && settled) return   // allow retry when Error/Loading
        if (!preserveHighlight) _highlight.value = null
        _page.value = target
        doc?.let { document ->
            // Only the final page in a fast sequence is allowed to persist its progress.
            progressJob?.cancel()
            progressJob = viewModelScope.launch {
                try {
                    library.saveLastPage(document.id, target, System.currentTimeMillis())
                } catch (c: CancellationException) {
                    throw c
                } catch (_: Exception) {
                    if (isActive) _progressError.value = "Could not save reading progress. Check available storage and try changing the page again."
                }
            }
        }
        loadPage(target)
    }

    // Manual paging drops any active search highlight; openHit() explicitly keeps it.
    fun next() = goTo(_page.value + 1)
    fun prev() = goTo(_page.value - 1)

    // --- OCR pipeline ---

    private suspend fun renderPage(index: Int): Bitmap =
        renderMutex.withLock { withContext(Dispatchers.Default) { source!!.render(index) } }

    /**
     * Build the reflowed page (cache-first): paragraphs interleaved with figures.
     * The page is deskewed in COLOR so figure crops keep their original colors but are
     * aligned; a binarized copy is used only for OCR.
     */
    private suspend fun ocrLayout(index: Int): List<PageElement> {
        val s = current
        val known = _languages.value
        if (known.isNotEmpty()) return ocrWithLanguages(index, s, known)
        // First page of the document: detect the language once; concurrent page loads wait for it.
        return languageMutex.withLock {
            val again = _languages.value
            if (again.isNotEmpty()) return@withLock ocrWithLanguages(index, s, again)
            val rendered = renderPage(index)
            val page = PagePipeline.analyze(rendered, s.quality, s.enhance, tess, null)
            val det = page.detection
            if (det != null && !det.detectionModelsMissing && page.languages.isNotEmpty()) {
                _languages.value = page.languages
                runCatching { library.setLanguages(docId, page.languages) }
                variant = effectiveVariant(current)
                maybeDownloadBest()
            }
            finishPage(index, effectiveVariant(s, page.languages), page)
        }
    }

    private suspend fun ocrWithLanguages(index: Int, s: ReaderSettings, langs: List<String>): List<PageElement> {
        val v = effectiveVariant(s, langs)
        library.cachedLayout(docId, index, v)?.let { return it.toElements() }
        val rendered = renderPage(index)
        val page = PagePipeline.analyze(rendered, s.quality, s.enhance, tess, langs)
        return finishPage(index, v, page)
    }

    /** Crop figures, cache the layout (unless models were missing: a degraded read must not stick) and return it. */
    private suspend fun finishPage(index: Int, v: String, page: AnalyzedPage): List<PageElement> {
        val aligned = page.aligned
        val stored = withContext(Dispatchers.Default) {
            buildStored(index, v, page.paras, page.figures, aligned)
        }
        aligned.recycle()
        val st = tess.status.value
        val degraded = st is ModelStatus.Missing && !st.best
        if (!degraded) library.saveLayout(docId, index, v, stored)
        return stored.toElements()
    }

    /** Crop figures from the aligned color page and interleave them with paragraphs by reading order. */
    private fun buildStored(
        index: Int, variant: String, paras: List<AnalyzedPara>, figures: List<Rect>, aligned: Bitmap,
    ): StoredPage {
        val keyed = ArrayList<Pair<Double, StoredElement>>()
        var formulaImages = 0
        paras.forEachIndexed { i, p ->
            val crop = if (p.complex) cropFormula(index, variant, figures.size + formulaImages, p, aligned) else null
            if (crop != null) formulaImages++
            keyed += i.toDouble() to (crop ?: StoredElement(text = p.text, formula = p.formula, heading = p.heading))
        }
        figures.forEachIndexed { idx, box ->
            val safe = Rect(
                box.left.coerceIn(0, aligned.width - 1),
                box.top.coerceIn(0, aligned.height - 1),
                box.right.coerceIn(1, aligned.width),
                box.bottom.coerceIn(1, aligned.height),
            )
            if (safe.width() < 8 || safe.height() < 8) return@forEachIndexed
            val crop = Bitmap.createBitmap(aligned, safe.left, safe.top, safe.width(), safe.height())
            val file = library.figureFile(docId, index, variant, idx)
            runCatching {
                FileOutputStream(file).use { crop.compress(Bitmap.CompressFormat.PNG, 100, it) }
            }
            crop.recycle()
            // Place the figure after every paragraph whose vertical center sits above it.
            val above = paras.count { it.box.centerY() < safe.centerY() }
            keyed += (above - 0.5) to StoredElement(image = file.absolutePath, w = safe.width(), h = safe.height())
        }
        keyed.sortBy { it.first }
        return StoredPage(keyed.map { it.second })
    }

    /**
     * Crop a complex formula (its region plus [FormulaComplexity.CROP_PAD] x body line height on every side,
     * clamped to the page) from the aligned colour page. Null (formula stays text) if the crop cannot be written.
     */
    private fun cropFormula(index: Int, variant: String, n: Int, p: AnalyzedPara, aligned: Bitmap): StoredElement? {
        val pad = (p.bodyLinePx * FormulaComplexity.CROP_PAD).toInt()
        val r = Rect(
            (p.box.left - pad).coerceIn(0, aligned.width - 1), (p.box.top - pad).coerceIn(0, aligned.height - 1),
            (p.box.right + pad).coerceIn(1, aligned.width), (p.box.bottom + pad).coerceIn(1, aligned.height),
        )
        if (r.width() < 8 || r.height() < 8) return null
        val crop = Bitmap.createBitmap(aligned, r.left, r.top, r.width(), r.height())
        val file = library.figureFile(docId, index, variant, n)
        val ok = runCatching { FileOutputStream(file).use { crop.compress(Bitmap.CompressFormat.PNG, 100, it) } }.getOrDefault(false)
        crop.recycle()
        if (!ok) return null
        return StoredElement(
            image = file.absolutePath, formula = true, w = r.width(), h = r.height(),
            alt = p.text, lh = p.bodyLinePx,
        )
    }

    private fun StoredPage.toElements(): List<PageElement> = elements.mapNotNull { e ->
        when {
            e.image != null && e.alt != null -> PageElement.FormulaImage(e.image, e.alt, e.w, e.h, e.lh)
            e.image != null -> PageElement.Figure(e.image, e.w, e.h)
            e.text != null && e.heading -> PageElement.Heading(e.text)
            e.text != null && e.formula -> PageElement.Formula(e.text)
            e.text != null -> PageElement.Paragraph(e.text)
            else -> null
        }
    }

    /** Plain text of a page (headings + paragraphs + formulas), for search. */
    private suspend fun pageText(index: Int): String =
        ocrLayout(index).mapNotNull {
            when (it) {
                is PageElement.Paragraph -> it.text
                is PageElement.Heading -> it.text
                is PageElement.Formula -> it.text
                is PageElement.FormulaImage -> it.alt
                else -> null
            }
        }.joinToString("\n\n")

    private fun loadPage(index: Int) {
        if (source == null) {
            _content.value = PageContent.Error("Cannot open this PDF.")
            return
        }
        originalJob?.cancel()
        _original.value?.recycle()      // release the previous page's "view original" bitmap
        _original.value = null
        ocrJob?.cancel()
        prefetchJob?.cancel()
        _content.value = PageContent.Loading
        ocrJob = viewModelScope.launch(Dispatchers.Default) {
            val elements = try {
                ocrLayout(index)
            } catch (c: CancellationException) {
                throw c                  // let a superseded page flip cancel cleanly
            } catch (e: Exception) {
                if (isActive && index == _page.value) {
                    _content.value = PageContent.Error(e.message ?: "OCR failed")
                }
                return@launch
            }
            // A faster page flip may have superseded us while OCR was running.
            if (!isActive || index != _page.value) return@launch
            _content.value =
                if (elements.isEmpty()) PageContent.Empty("No text recognized on this page.")
                else PageContent.Ready(elements)
            prefetchNeighbors(index)
        }
    }

    /** OCR the adjacent pages in the background so flipping feels instant. */
    private fun prefetchNeighbors(index: Int) {
        prefetchJob?.cancel()
        prefetchJob = viewModelScope.launch(Dispatchers.Default) {
            for (p in listOf(index + 1, index - 1)) {
                if (p !in 0 until pageCount) continue
                if (library.cachedLayout(docId, p, effectiveVariant(current)) != null) continue
                runCatching { ocrLayout(p) }
            }
        }
    }

    /** Render the current page image for the "view original" overlay. */
    fun loadOriginal() {
        if (source == null || _original.value != null || originalJob?.isActive == true) return
        val index = _page.value
        originalJob = viewModelScope.launch {
            // Capture ownership inside the worker: cancellation can discard a
            // withContext return value before dispatching back to the main thread.
            var rendered: Bitmap? = null
            try {
                renderMutex.withLock {
                    withContext(Dispatchers.Default) {
                        rendered = source.render(index, targetDpi = 200).downscaled(2200)
                    }
                }
                if (isActive && index == _page.value) {
                    _original.value = rendered
                    rendered = null
                }
            } catch (c: CancellationException) {
                throw c
            } catch (_: Exception) {
                // Leave the overlay empty so rendering can be retried.
            } finally {
                rendered?.recycle()
            }
        }
    }

    // --- best models ---

    /** Start the background tessdata_best download for the document's languages when Best is selected. */
    private fun maybeDownloadBest() {
        val langs = _languages.value
        if (current.quality != OcrQuality.BEST || langs.isEmpty()) return
        if (tess.bestAvailable(langs)) return
        downloadBest()
    }

    private fun downloadBest() {
        if (_bestDownload.value is DownloadState.Running) return
        val langs = _languages.value.ifEmpty { Languages.bundled }
        downloadJob = viewModelScope.launch {
            _bestDownload.value = DownloadState.Running(0f)
            val missing = tess.provision(OcrQuality.BEST, langs, includeFast = false) { f -> _bestDownload.value = DownloadState.Running(f) }
            val ok = missing == null
            _bestDownload.value = if (ok) DownloadState.Done else DownloadState.Failed
            if (ok && current.quality == OcrQuality.BEST) {
                variant = effectiveVariant(current)
                loadPage(_page.value)   // re-OCR current page with best now available
            }
        }
    }

    /** Retry button: forget earlier download failures, fetch again, and re-read the current page. */
    fun retryModels() {
        tess.allowRetry()
        tess.clearStatus()
        if (_bestDownload.value is DownloadState.Failed) _bestDownload.value = DownloadState.Idle
        maybeDownloadBest()
        loadPage(_page.value)
    }

    fun retryBestDownload() = retryModels()

    // --- full-text search ---

    fun search(query: String) {
        val q = query.trim()
        if (q.isEmpty()) { clearSearch(); return }
        searchJob?.cancel()
        searchJob = viewModelScope.launch(Dispatchers.Default) {
            val hits = mutableListOf<SearchHit>()
            for (p in 0 until pageCount) {
                ensureActive()           // stop OCR-ing pages if the search was cancelled
                _searchState.value = SearchState.Indexing(p, pageCount)
                val text = try {
                    pageText(p)
                } catch (c: CancellationException) {
                    throw c
                } catch (e: Exception) {
                    ""
                }
                val m = SearchFold.matches(text, q).firstOrNull()
                if (m != null) hits += SearchHit(p, buildSnippet(text, m.first, m.last + 1 - m.first))
            }
            _searchState.value = SearchState.Results(q, hits)
        }
    }

    fun openHit(hit: SearchHit, query: String) {
        _highlight.value = query
        goTo(hit.page, preserveHighlight = true)
    }

    fun clearSearch() {
        searchJob?.cancel()
        _searchState.value = SearchState.Idle
        _highlight.value = null
    }

    override fun onCleared() {
        ocrJob?.cancel(); prefetchJob?.cancel(); searchJob?.cancel(); downloadJob?.cancel(); originalJob?.cancel(); progressJob?.cancel()
        _original.value?.recycle()
        source?.close()
    }

    class Factory(private val app: PdferApp, private val docId: String) :
        ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T =
            ReaderViewModel(app.library, app.tess, app.settings, docId) as T
    }
}
