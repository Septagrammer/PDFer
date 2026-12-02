import UIKit
import XCTest
@testable import PDFer
@testable import PDFerCore

enum TestSupport {
    /// A fresh unique temp directory.
    static func tempDir(_ name: String = "pdfer-test") -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Writes a PDF with one page per entry; each entry is a list of text lines.
    static func makePDF(pages: [[String]], at dir: URL, name: String = "doc.pdf", fontSize: CGFloat = 20) -> URL {
        let url = dir.appendingPathComponent(name)
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: rect)
        try! renderer.writePDF(to: url) { ctx in
            for lines in pages {
                ctx.beginPage()
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: fontSize), .foregroundColor: UIColor.black]
                var y: CGFloat = 72
                for l in lines {
                    (l as NSString).draw(at: CGPoint(x: 72, y: y), withAttributes: attrs)
                    y += fontSize * 1.6
                }
            }
        }
        return url
    }

    /// Draws text lines on a white bitmap (top-left based coordinates).
    static func textImage(lines: [String], width: Int = 1000, height: Int = 400, fontSize: CGFloat = 44) -> PixelImage {
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let img = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: fmt).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: fontSize), .foregroundColor: UIColor.black]
            var y: CGFloat = 30
            for l in lines { (l as NSString).draw(at: CGPoint(x: 40, y: y), withAttributes: attrs); y += fontSize * 1.5 }
        }
        return PixelImage(cgImage: img.cgImage!)
    }

    /// White image with horizontal black "text lines" (thick bars) spanning x0..<x1.
    static func barsImage(width: Int, height: Int, rows: [Int], x0: Int, x1: Int, thickness: Int = 6) -> PixelImage {
        var px = [UInt32](repeating: 0xFFFF_FFFF, count: width * height)
        for r in rows {
            for y in r..<min(r + thickness, height) { for x in x0..<x1 { px[y * width + x] = 0xFF00_0000 } }
        }
        return PixelImage(width: width, height: height, pixels: px)
    }

    static func fill(_ img: inout PixelImage, _ r: PxRect, _ value: UInt32) {
        for y in r.top..<r.bottom { for x in r.left..<r.right { img.pixels[y * img.width + x] = value } }
    }
}

extension TestSupport {
    /// One page; each block is (x, y from top, lines). Lines are drawn without wrapping.
    static func makePositionedPDF(blocks: [(CGFloat, CGFloat, [String])], at dir: URL,
                                  name: String = "pos.pdf", fontSize: CGFloat = 16) -> URL {
        let url = dir.appendingPathComponent(name)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        try! renderer.writePDF(to: url) { ctx in
            ctx.beginPage()
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: fontSize), .foregroundColor: UIColor.black]
            for (x, y0, lines) in blocks {
                var y = y0
                for l in lines { (l as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs); y += fontSize * 1.4 }
            }
        }
        return url
    }
}
