import Foundation
import PDFKit
import UIKit

public enum PdfError: LocalizedError {
    case unreadable, locked, empty, pageMissing(Int), renderFailed
    public var errorDescription: String? {
        switch self {
        case .unreadable: return "This file is not a readable PDF."
        case .locked: return "This PDF is password protected."
        case .empty: return "This PDF has no pages."
        case .pageMissing(let i): return "Page \(i + 1) is not available."
        case .renderFailed: return "Could not render this page."
        }
    }
}

/// Renders pages of a single local PDF to pixel buffers. An actor so PDFKit is only
/// touched one call at a time.
public actor PdfPageSource {
    private let document: PDFDocument
    public nonisolated let pageCount: Int

    public init(url: URL) throws {
        document = try PdfPageSource.open(url)
        pageCount = document.pageCount
    }

    /// Validate a file as a readable, unlocked, non-empty PDF and return it.
    static func open(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else { throw PdfError.unreadable }
        if doc.isLocked { throw PdfError.locked }
        if doc.pageCount <= 0 { throw PdfError.empty }
        return doc
    }

    public static func pageCount(of url: URL) throws -> Int { try open(url).pageCount }

    func embeddedLine(_ index: Int, at rect: PxRect, width: Int, height: Int) -> String? {
        guard let page = document.page(at: index), page.rotation == 0 else { return nil }
        let bounds = page.bounds(for: .cropBox)
        let sx = bounds.width / CGFloat(width), sy = bounds.height / CGFloat(height)
        let selection = CGRect(x: bounds.minX + CGFloat(rect.left) * sx,
                               y: bounds.maxY - CGFloat(rect.bottom) * sy,
                               width: CGFloat(rect.width) * sx, height: CGFloat(rect.height) * sy)
        return page.selection(for: selection)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Render `index` at roughly `dpi`, capping the longest side at `maxPx`.
    public func render(_ index: Int, dpi: Double = 300, maxPx: Int = 3000) throws -> PixelImage {
        guard let page = document.page(at: index) else { throw PdfError.pageMissing(index) }
        var box = page.bounds(for: .cropBox)
        if page.rotation % 180 != 0 { box = CGRect(x: 0, y: 0, width: box.height, height: box.width) }
        var scale = dpi / 72.0
        let longest = Double(max(box.width, box.height)) * scale
        if longest > Double(maxPx) { scale *= Double(maxPx) / longest }
        let w = max(Int(Double(box.width) * scale), 1)
        let h = max(Int(Double(box.height) * scale), 1)

        // thumbnail(of:for:) honors page rotation; it is drawn onto white so transparent
        // PDFs OCR like paper scans.
        let thumb = page.thumbnail(of: CGSize(width: w, height: h), for: .cropBox)
        guard let cg = thumb.cgImage else { throw PdfError.renderFailed }
        return PixelImage(cgImage: cg, width: w, height: h)
    }
}
