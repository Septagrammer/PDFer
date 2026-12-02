import Combine
import Foundation
import PDFerCore
import UIKit

enum PageContent: Equatable {
    case loading
    case ready([PageElement])
    case empty(String)
    case error(String)
}

struct SearchHit: Identifiable, Equatable {
    let page: Int
    let snippet: String
    var id: Int { page }
}

enum SearchState: Equatable {
    case idle
    case indexing(done: Int, total: Int)
    case results(query: String, hits: [SearchHit])
}

/// Reader state: current page, cache-first OCR, prefetch, original-page rendering, search.
/// Every async result is checked against a request identity so a superseded page flip can
/// never paint stale content over a newer page.
@MainActor
final class ReaderModel: ObservableObject {
    let doc: DocumentRef
    let pageCount: Int

    @Published private(set) var page: Int
    @Published private(set) var content: PageContent = .loading
    @Published private(set) var original: UIImage?
    @Published private(set) var originalFailed = false
    /// Detected document languages (most likely first); empty until detected.
    @Published private(set) var languages: [String]
    @Published private(set) var searchState: SearchState = .idle
    @Published private(set) var highlight: String?
    @Published var progressError: String?

    private let repo: LibraryRepository
    private let ocr: OCREngine
    private let source: PdfPageSource?
    private var settings: ReaderSettings
    private var cancellable: AnyCancellable?

    private var requestID = 0
    private var originalRequestID = 0
    private var ocrJob: Task<Void, Never>?
    private var prefetchJob: Task<Void, Never>?
    private var searchJob: Task<Void, Never>?
    private var originalJob: Task<Void, Never>?
    private var progressJob: Task<Void, Never>?

    /// Called on the main actor after reading progress was durably saved (the library list
    /// refreshes its "last read" label from it).
    private let onProgressSaved: (@MainActor () async -> Void)?

    init(doc: DocumentRef, repo: LibraryRepository, ocr: OCREngine, settingsStore: SettingsStore,
         onProgressSaved: (@MainActor () async -> Void)? = nil) {
        self.onProgressSaved = onProgressSaved
        self.doc = doc
        self.languages = doc.languages ?? []
        self.repo = repo
        self.ocr = ocr
        self.settings = settingsStore.settings
        self.pageCount = doc.pageCount
        self.page = min(max(doc.lastPage, 0), max(doc.pageCount - 1, 0))
        self.source = try? PdfPageSource(url: repo.fileURL(doc))
        cancellable = settingsStore.$settings.dropFirst().sink { [weak self] new in
            guard let self else { return }
            let changed = new.ocrVariant != self.settings.ocrVariant
            self.settings = new
            if changed { self.loadPage(self.page) }   // re-OCR with the new options
        }
        loadPage(page)
    }

    deinit {
        ocrJob?.cancel(); prefetchJob?.cancel(); searchJob?.cancel()
        originalJob?.cancel(); progressJob?.cancel()
    }

    func dismissProgressError() { progressError = nil }

    private func pipeline() -> PagePipeline? {
        guard let source else { return nil }
        return PagePipeline(docId: doc.id, repo: repo, source: source, ocr: ocr)
    }

    // MARK: navigation

    func goTo(_ index: Int, preserveHighlight: Bool = false) {
        let target = min(max(index, 0), max(pageCount - 1, 0))
        let settled: Bool
        switch content { case .loading, .error: settled = false; default: settled = true }
        if target == page && settled { return }   // allow retry when Error/Loading
        if !preserveHighlight { highlight = nil }
        page = target
        // Only the final page in a fast sequence persists its progress.
        progressJob?.cancel()
        let id = doc.id
        progressJob = Task { [weak self, repo] in
            do {
                try await repo.saveLastPage(id, page: target, now: LibraryModel.nowMs())
                await self?.onProgressSaved?()
            } catch {
                guard !Task.isCancelled else { return }
                self?.progressError = "Could not save reading progress. Check available storage and try changing the page again."
            }
        }
        loadPage(target)
    }

    func next() { goTo(page + 1) }
    func prev() { goTo(page - 1) }
    func retry() { goTo(page) }

    // MARK: OCR pipeline

    private func loadPage(_ index: Int) {
        guard let pipe = pipeline() else {
            content = .error("Cannot open this PDF.")
            return
        }
        originalJob?.cancel(); originalJob = nil; original = nil; originalFailed = false
        ocrJob?.cancel(); prefetchJob?.cancel()
        content = .loading
        requestID += 1
        let rid = requestID
        let s = settings
        let repo = self.repo
        ocrJob = Task { [weak self] in
            do {
                let elements = try await pipe.layout(index: index, settings: s)
                let detected = await repo.byId(pipe.docId)?.languages ?? []
                // A faster page flip may have superseded us while OCR was running.
                guard let self, !Task.isCancelled, rid == self.requestID, index == self.page else { return }
                if self.languages != detected { self.languages = detected }
                self.content = elements.isEmpty ? .empty("No text recognized on this page.") : .ready(elements)
                self.prefetchNeighbors(of: index, settings: s)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, rid == self.requestID, index == self.page else { return }
                self.content = .error(error.localizedDescription)
            }
        }
    }

    /// OCR the adjacent pages in the background so flipping feels instant.
    private func prefetchNeighbors(of index: Int, settings s: ReaderSettings) {
        guard let pipe = pipeline() else { return }
        prefetchJob?.cancel()
        let count = pageCount
        let repo = self.repo, id = doc.id
        prefetchJob = Task.detached(priority: .utility) {
            for p in [index + 1, index - 1] where p >= 0 && p < count {
                if Task.isCancelled { return }
                if repo.cachedLayout(id, p, s.ocrVariant) != nil { continue }
                _ = try? await pipe.layout(index: p, settings: s)
            }
        }
    }

    // MARK: original page

    func loadOriginal() {
        guard let source, original == nil, originalJob == nil else { return }
        let index = page
        originalRequestID += 1
        let rid = originalRequestID
        originalFailed = false
        originalJob = Task { [weak self] in
            defer { if let m = self, m.originalRequestID == rid { m.originalJob = nil } }
            do {
                let img = try await source.render(index, dpi: 200).downscaled(maxPx: 2200)
                guard let cg = img.makeCGImage() else { throw PdfError.renderFailed }
                guard let self, !Task.isCancelled, rid == self.originalRequestID, index == self.page else { return }
                self.original = UIImage(cgImage: cg)
            } catch {
                guard let self, !Task.isCancelled, rid == self.originalRequestID else { return }
                self.originalFailed = true   // leave the overlay empty so it can be retried
            }
        }
    }

    // MARK: full-text search

    func search(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { clearSearch(); return }
        guard let pipe = pipeline() else { return }
        searchJob?.cancel()
        let s = settings
        let total = pageCount
        searchJob = Task { [weak self] in
            var hits: [SearchHit] = []
            for p in 0..<total {
                if Task.isCancelled { return }
                self?.searchState = .indexing(done: p, total: total)
                let text = (try? await pipe.layout(index: p, settings: s).plainText) ?? ""
                if Task.isCancelled { return }
                if let at = findMatch(in: text, query: q) {
                    hits.append(SearchHit(page: p, snippet: buildSnippet(text, at: at, len: q.count)))
                }
            }
            self?.searchState = .results(query: q, hits: hits)
        }
    }

    func openHit(_ hit: SearchHit, query: String) {
        highlight = query
        goTo(hit.page, preserveHighlight: true)
    }

    func clearSearch() {
        searchJob?.cancel()
        searchState = .idle
        highlight = nil
    }
}
