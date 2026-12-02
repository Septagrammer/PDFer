import XCTest
@testable import PDFer
@testable import PDFerCore

final class LibraryRepositoryTests: XCTestCase {
    var root: URL!
    var support: URL!
    var caches: URL!

    override func setUp() {
        root = TestSupport.tempDir("lib")
        support = root.appendingPathComponent("support")
        caches = root.appendingPathComponent("caches")
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func makeRepo(writer: ((Data, URL) throws -> Void)? = nil) -> LibraryRepository {
        if let writer { return LibraryRepository(supportDir: support, cacheDir: caches, writer: writer) }
        return LibraryRepository(supportDir: support, cacheDir: caches)
    }

    private func pdf(_ text: String, pages: Int = 2, name: String = "a.pdf") -> URL {
        TestSupport.makePDF(pages: Array(repeating: [text], count: pages), at: root, name: name)
    }

    func testImportCopiesAndIndexes() async throws {
        let repo = makeRepo()
        let doc = try await repo.importPDF(from: pdf("one"), now: 1000)
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertEqual(doc.title, "a")
        XCTAssertEqual(doc.id.count, 24)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.fileURL(doc).path))
        let docs = await repo.docs
        XCTAssertEqual(docs, [doc])
        // Index is on disk and a new repository instance loads it.
        let reloaded = await makeRepo().docs
        XCTAssertEqual(reloaded, [doc])
    }

    func testImportDedupesByContentAndRefreshesOpenTime() async throws {
        let repo = makeRepo()
        let first = try await repo.importPDF(from: pdf("same", name: "a.pdf"), now: 1000)
        let copy = root.appendingPathComponent("renamed.pdf")
        try FileManager.default.copyItem(at: root.appendingPathComponent("a.pdf"), to: copy)
        let second = try await repo.importPDF(from: copy, now: 5000)
        XCTAssertEqual(first.id, second.id)
        let docs = await repo.docs
        XCTAssertEqual(docs.count, 1)
        XCTAssertEqual(docs[0].lastOpenedAt, 5000)
        XCTAssertEqual(docs[0].addedAt, 1000)
    }

    func testSimultaneousImportsDedupe() async throws {
        let repo = makeRepo()
        let url = pdf("race")
        async let a = repo.importPDF(from: url, now: 1)
        async let b = repo.importPDF(from: url, now: 2)
        let (x, y) = try await (a, b)
        XCTAssertEqual(x.id, y.id)
        let n = await repo.docs.count
        XCTAssertEqual(n, 1)
    }

    func testInvalidPDFIsRejectedAndLeavesNoState() async throws {
        let repo = makeRepo()
        let bad = root.appendingPathComponent("bad.pdf")
        try Data("not a pdf".utf8).write(to: bad)
        do { _ = try await repo.importPDF(from: bad, now: 1); XCTFail("expected failure") } catch {}
        let n = await repo.docs.count
        XCTAssertEqual(n, 0)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: repo.docsDir.path))?.count, 0)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: repo.importDir.path))?.count, 0)
    }

    func testMissingSourceFails() async {
        let repo = makeRepo()
        do { _ = try await repo.importPDF(from: root.appendingPathComponent("nope.pdf"), now: 1); XCTFail() } catch {}
    }

    func testFailedIndexCommitDoesNotPublish() async throws {
        struct Boom: Error {}
        let repo = makeRepo(writer: { _, _ in throw Boom() })
        do { _ = try await repo.importPDF(from: pdf("x"), now: 1); XCTFail("expected failure") } catch {}
        let n = await repo.docs.count
        XCTAssertEqual(n, 0)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: repo.docsDir.path))?.count, 0)
    }

    func testLastPageIsClampedAndStaleTimestampsIgnored() async throws {
        let repo = makeRepo()
        let doc = try await repo.importPDF(from: pdf("x", pages: 3), now: 1000)
        try await repo.saveLastPage(doc.id, page: 99, now: 2000)
        var d = await repo.byId(doc.id)
        XCTAssertEqual(d?.lastPage, 2)
        try await repo.saveLastPage(doc.id, page: -5, now: 3000)
        d = await repo.byId(doc.id)
        XCTAssertEqual(d?.lastPage, 0)
        try await repo.saveLastPage(doc.id, page: 1, now: 10)   // older than lastOpenedAt: ignored
        d = await repo.byId(doc.id)
        XCTAssertEqual(d?.lastPage, 0)
    }

    func testVariantCacheIsolationAndMissingCropInvalidation() async throws {
        let repo = makeRepo()
        let doc = try await repo.importPDF(from: pdf("x"), now: 1)
        let dir = repo.ensureLayoutDir(doc.id)
        let name = repo.figureName(0, "fast_e1", 0)
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent(name))
        let page = StoredPage(elements: [StoredElement(text: "hi"), StoredElement(image: name, w: 4, h: 4)])
        repo.saveLayout(doc.id, 0, "fast_e1", page)

        XCTAssertEqual(repo.cachedLayout(doc.id, 0, "fast_e1"), page)
        // Other variants and pages are separate entries.
        for v in ["fast_e0", "best_e1", "best_e0"] { XCTAssertNil(repo.cachedLayout(doc.id, 0, v)) }
        XCTAssertNil(repo.cachedLayout(doc.id, 1, "fast_e1"))

        let other = StoredPage(elements: [StoredElement(text: "other")])
        repo.saveLayout(doc.id, 0, "best_e1", other)
        XCTAssertEqual(repo.cachedLayout(doc.id, 0, "best_e1"), other)
        XCTAssertEqual(repo.cachedLayout(doc.id, 0, "fast_e1"), page)

        // A missing figure crop turns the entry into a miss.
        try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        XCTAssertNil(repo.cachedLayout(doc.id, 0, "fast_e1"))
        XCTAssertEqual(repo.cachedLayout(doc.id, 0, "best_e1"), other)
    }

    func testDeleteRemovesIndexFileAndCache() async throws {
        let repo = makeRepo()
        let doc = try await repo.importPDF(from: pdf("x"), now: 1)
        repo.saveLayout(doc.id, 0, "fast_e1", StoredPage(elements: [StoredElement(text: "t")]))
        // A caller holding a stale/forged record must not influence cleanup paths.
        try await repo.delete(doc.id)
        let n = await repo.docs.count
        XCTAssertEqual(n, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.fileURL(doc).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.layoutDir(doc.id).path))
        let reloaded = await makeRepo().docs
        XCTAssertEqual(reloaded, [])
        // Deleting again is a no-op.
        try await repo.delete(doc.id)
    }

    func testCorruptIndexLoadsAsEmpty() async throws {
        try Data("{broken".utf8).write(to: support.appendingPathComponent("library.json"))
        let docs = await makeRepo().docs
        XCTAssertEqual(docs, [])
    }
}

@MainActor
final class ReaderProgressTests: XCTestCase {
    /// Regression: the library list showed a stale "last read" page after reading, because
    /// nothing refreshed it when the reader saved progress.
    func testReaderReportsSavedProgress() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LibraryRepository(supportDir: dir.appendingPathComponent("s"), cacheDir: dir.appendingPathComponent("c"))
        let url = TestSupport.makePDF(pages: [["one"], ["two"], ["three"]], at: dir)
        let doc = try await repo.importPDF(from: url, now: 1)
        let saved = expectation(description: "progress saved callback")
        let suite = "pdfer.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ReaderModel(doc: doc, repo: repo, ocr: OCREngine(), settingsStore: SettingsStore(defaults: defaults),
                                onProgressSaved: { saved.fulfill() })
        model.goTo(2)
        await fulfillment(of: [saved], timeout: 10)
        let page = await repo.byId(doc.id)?.lastPage
        XCTAssertEqual(page, 2)
    }
}
