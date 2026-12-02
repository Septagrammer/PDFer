import CryptoKit
import Foundation
import PDFerCore

enum LibraryError: LocalizedError {
    case unavailable, copyIncomplete, duplicateIds
    var errorDescription: String? {
        switch self {
        case .unavailable: return "The selected document is no longer available."
        case .copyIncomplete: return "The imported PDF was copied incompletely."
        case .duplicateIds: return "Library index must not contain duplicate document ids."
        }
    }
}

/// Owns imported documents, the recents index, and the per-page layout cache.
/// An actor: every mutation is serialized, and the index is committed to disk before the
/// in-memory state (and therefore the UI) changes.
actor LibraryRepository {
    nonisolated let docsDir: URL
    nonisolated let ocrDir: URL
    nonisolated let importDir: URL
    nonisolated let indexURL: URL

    private let writer: (Data, URL) throws -> Void
    private(set) var docs: [DocumentRef]

    /// - Parameters:
    ///   - supportDir: durable storage (documents + `library.json`), e.g. Application Support.
    ///   - cacheDir: purgeable storage (OCR layout cache, temporary import copies).
    ///   - writer: index writer; injectable so tests can simulate a failed commit.
    init(supportDir: URL, cacheDir: URL,
         writer: @escaping (Data, URL) throws -> Void = { data, url in try data.write(to: url, options: .atomic) }) {
        let fm = FileManager.default
        docsDir = supportDir.appendingPathComponent("docs", isDirectory: true)
        ocrDir = cacheDir.appendingPathComponent("ocr", isDirectory: true)
        importDir = cacheDir.appendingPathComponent("import", isDirectory: true)
        indexURL = supportDir.appendingPathComponent("library.json")
        self.writer = writer
        for d in [docsDir, ocrDir, importDir] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        if let data = try? Data(contentsOf: indexURL),
           let list = try? JSONDecoder().decode([DocumentRef].self, from: data) {
            docs = list
        } else {
            docs = []
        }
    }

    nonisolated func fileURL(_ doc: DocumentRef) -> URL { docsDir.appendingPathComponent(doc.fileName) }

    func byId(_ id: String) -> DocumentRef? { docs.first { $0.id == id } }

    /// Commit `list` to disk, then publish it. Rejects a bad serialization before replacing
    /// the last known-good index.
    private func persist(_ list: [DocumentRef]) throws {
        guard Set(list.map { $0.id }).count == list.count else { throw LibraryError.duplicateIds }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(list)
        _ = try JSONDecoder().decode([DocumentRef].self, from: data)
        try writer(data, indexURL)
        docs = list
    }

    // MARK: import

    /// Copy a picked PDF into app storage and register it (deduplicated by content hash).
    /// The caller is responsible for security-scoped access to `url`.
    func importPDF(from url: URL, displayName: String? = nil, now: Double) throws -> DocumentRef {
        let fm = FileManager.default
        let tmp = importDir.appendingPathComponent("import-\(UUID().uuidString).pdf")
        defer { try? fm.removeItem(at: tmp) }

        // Stream into a temporary copy while hashing the content.
        guard fm.fileExists(atPath: url.path) || (try? url.checkResourceIsReachable()) == true else {
            throw LibraryError.unavailable
        }
        let input: FileHandle
        do { input = try FileHandle(forReadingFrom: url) } catch { throw LibraryError.unavailable }
        defer { try? input.close() }
        fm.createFile(atPath: tmp.path, contents: nil)
        let output = try FileHandle(forWritingTo: tmp)
        var hasher = SHA256()
        do {
            while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
                hasher.update(data: chunk)
            }
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        let id = String(hasher.finalize().map { String(format: "%02x", $0) }.joined().prefix(24))

        // Validate the temporary copy before it can become library state.
        let pageCount = try PdfPageSource.pageCount(of: tmp)

        if let existing = docs.first(where: { $0.id == id }) {
            var refreshed = existing
            refreshed.lastOpenedAt = max(existing.lastOpenedAt, now)
            try persist(docs.map { $0.id == id ? refreshed : $0 })
            return refreshed
        }

        let fileName = "\(id).pdf"
        let destination = docsDir.appendingPathComponent(fileName)
        try? fm.removeItem(at: destination)
        try fm.copyItem(at: tmp, to: destination)
        let srcSize = (try fm.attributesOfItem(atPath: tmp.path)[.size] as? NSNumber)?.intValue ?? -1
        let dstSize = (try fm.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.intValue ?? -2
        guard srcSize == dstSize else { try? fm.removeItem(at: destination); throw LibraryError.copyIncomplete }

        var title = displayName ?? url.lastPathComponent
        if title.lowercased().hasSuffix(".pdf") { title = String(title.dropLast(4)) }
        if title.isEmpty { title = "document" }
        let doc = DocumentRef(id: id, title: title, fileName: fileName, pageCount: pageCount,
                              addedAt: now, lastPage: 0, lastOpenedAt: now)
        do {
            try persist([doc] + docs)
        } catch {
            try? fm.removeItem(at: destination)   // never leave an unindexed file behind
            throw error
        }
        return doc
    }

    /// Stores the detected languages. With `onlyIfEmpty` the first detection wins.
    func setLanguages(_ id: String, _ languages: [String], onlyIfEmpty: Bool = true) throws {
        guard let existing = docs.first(where: { $0.id == id }), !languages.isEmpty else { return }
        if onlyIfEmpty, !(existing.languages ?? []).isEmpty { return }
        guard existing.languages != languages else { return }
        try persist(docs.map { var d = $0; if d.id == id { d.languages = languages }; return d })
    }

    func touch(_ id: String, now: Double) throws {
        guard let existing = docs.first(where: { $0.id == id }), now >= existing.lastOpenedAt else { return }
        try persist(docs.map { var d = $0; if d.id == id { d.lastOpenedAt = now }; return d })
    }

    func saveLastPage(_ id: String, page: Int, now: Double) throws {
        guard let existing = docs.first(where: { $0.id == id }), now >= existing.lastOpenedAt else { return }
        let valid = min(max(page, 0), max(existing.pageCount - 1, 0))
        try persist(docs.map {
            var d = $0
            if d.id == id { d.lastPage = valid; d.lastOpenedAt = now }
            return d
        })
    }

    /// Logical deletion is durable before cleanup; a failed cleanup leaves only orphaned
    /// files, never an index entry pointing at deleted content. Cleanup uses the canonical
    /// stored record, not the caller's copy.
    func delete(_ id: String) throws {
        guard let existing = docs.first(where: { $0.id == id }) else { return }
        try persist(docs.filter { $0.id != id })
        try? FileManager.default.removeItem(at: fileURL(existing))
        try? FileManager.default.removeItem(at: ocrDir.appendingPathComponent(existing.id, isDirectory: true))
    }

    // MARK: page layout cache

    nonisolated func layoutDir(_ docId: String) -> URL { ocrDir.appendingPathComponent(docId, isDirectory: true) }

    @discardableResult
    nonisolated func ensureLayoutDir(_ docId: String) -> URL {
        let d = layoutDir(docId)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    nonisolated func layoutFile(_ docId: String, _ page: Int, _ variant: String) -> URL {
        layoutDir(docId).appendingPathComponent("\(page)_\(variant).json")
    }

    /// File name (relative to the layout dir) of the crop of figure `idx`.
    nonisolated func figureName(_ page: Int, _ variant: String, _ idx: Int) -> String {
        "\(page)_\(variant)_img\(idx).png"
    }

    /// The cached layout, or nil if absent, corrupt, or any referenced crop is missing.
    nonisolated func cachedLayout(_ docId: String, _ page: Int, _ variant: String) -> StoredPage? {
        let f = layoutFile(docId, page, variant)
        guard let data = try? Data(contentsOf: f),
              let sp = try? JSONDecoder().decode(StoredPage.self, from: data) else { return nil }
        let dir = layoutDir(docId)
        for e in sp.elements {
            if let img = e.image, !FileManager.default.fileExists(atPath: dir.appendingPathComponent(img).path) {
                return nil
            }
        }
        return sp
    }

    nonisolated func saveLayout(_ docId: String, _ page: Int, _ variant: String, _ layout: StoredPage) {
        ensureLayoutDir(docId)
        if let data = try? JSONEncoder().encode(layout) {
            try? data.write(to: layoutFile(docId, page, variant), options: .atomic)
        }
    }
}
