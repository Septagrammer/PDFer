import UIKit
import XCTest
@testable import PDFer
@testable import PDFerCore

/// Shared ground truth (testdata/ocr-languages.json, bundled as a test resource) and page drawing.
enum LangFixtures {
    struct Entry { let code: String; let rtl: Bool; let text: [String] }

    static let entries: [Entry] = {
        let url = Bundle(for: LangBundleToken.self).url(forResource: "ocr-languages", withExtension: "json")!
        let root = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let langs = root["languages"] as! [String: [String: Any]]
        return langs.keys.sorted().map {
            Entry(code: $0, rtl: langs[$0]!["rtl"] as! Bool, text: langs[$0]!["text"] as! [String])
        }
    }()

    static func entry(_ code: String) -> Entry { entries.first { $0.code == code }! }

    /// A font that has the script's glyphs.
    static func font(_ code: String, _ size: CGFloat) -> UIFont {
        let name: String?
        switch code {
        case "ja": name = "HiraginoSans-W3"
        case "ko": name = "AppleSDGothicNeo-Regular"
        case "hi": name = "KohinoorDevanagari-Regular"
        case "ar": name = "GeezaPro"
        default: name = nil
        }
        if let name, let f = UIFont(name: name, size: size) { return f }
        return .systemFont(ofSize: size)
    }

    /// One page: each sentence is its own paragraph (single column).
    static func page(_ code: String, sentences: [String], in dir: URL, name: String, size: CGFloat = 22) -> URL {
        let rtl = entry(code).rtl
        return ScanSim.pdf(in: dir, name: name) {
            var y: CGFloat = 110
            for s in sentences {
                y = ScanSim.para(s, x: 76, y: y, w: 460, font: font(code, size), rtl: rtl) + 36
            }
        }
    }

    /// Imports `pdf`, runs the production pipeline on the given pages and returns the last page's
    /// elements plus the stored document languages.
    static func run(_ pdf: URL, in dir: URL, pages: [Int] = [0], settings: ReaderSettings = ReaderSettings())
        async throws -> (elements: [PageElement], languages: [String], repo: LibraryRepository, doc: DocumentRef) {
        let repo = LibraryRepository(supportDir: dir.appendingPathComponent("s-\(UUID().uuidString)"),
                                     cacheDir: dir.appendingPathComponent("c-\(UUID().uuidString)"))
        let doc = try await repo.importPDF(from: pdf, now: 1)
        let pipe = PagePipeline(docId: doc.id, repo: repo, source: try PdfPageSource(url: repo.fileURL(doc)), ocr: OCREngine())
        var els: [PageElement] = []
        for p in pages { els = try await pipe.layout(index: p, settings: settings) }
        let langs = await repo.byId(doc.id)?.languages ?? []
        return (els, langs, repo, doc)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }
}

final class LangBundleToken {}
