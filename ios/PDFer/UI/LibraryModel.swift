import Foundation
import PDFerCore
import SwiftUI

/// UI-facing state for the library list. All persistence goes through the repository actor.
@MainActor
final class LibraryModel: ObservableObject {
    let repo: LibraryRepository
    let ocr: OCREngine

    @Published private(set) var docs: [DocumentRef] = []
    @Published var importing = false
    private var activeImports = 0
    @Published var importError: String?
    @Published var deleteError: String?
    @Published var path: [String] = []

    init(repo: LibraryRepository, ocr: OCREngine = OCREngine()) {
        self.repo = repo
        self.ocr = ocr
        Task { await refresh() }
    }

    static func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }

    func refresh() async { docs = await repo.docs }

    /// Import a PDF from the file picker or an "Open in" URL, then open it.
    @discardableResult
    func importPDF(_ url: URL) -> Task<Void, Never> {
        Task {
            activeImports += 1
            importing = true
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                // Files delivered by "Open in" land in our Inbox and are ours to remove,
                // whether or not the import succeeded (the library keeps its own copy).
                if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
                activeImports -= 1
                importing = activeImports > 0
            }
            do {
                let doc = try await repo.importPDF(from: url, displayName: url.lastPathComponent, now: Self.nowMs())
                await refresh()
                path = [doc.id]
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    func delete(_ doc: DocumentRef) {
        Task {
            do {
                try await repo.delete(doc.id)
                await refresh()
            } catch {
                deleteError = error.localizedDescription
            }
        }
    }
}
