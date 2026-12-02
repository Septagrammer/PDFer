import UIKit
import XCTest
@testable import PDFer
@testable import PDFerCore

/// Synthetic documents with known ground truth, optionally degraded like a scan.
enum ScanSim {
    static let page = CGRect(x: 0, y: 0, width: 612, height: 792)

    // MARK: drawing

    static func serif(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> UIFont {
        let name = bold ? "TimesNewRomanPS-BoldMT" : italic ? "TimesNewRomanPS-ItalicMT" : "TimesNewRomanPSMT"
        return UIFont(name: name, size: size) ?? .systemFont(ofSize: size)
    }
    static func sans(_ size: CGFloat, bold: Bool = false) -> UIFont {
        .systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    /// Draws wrapped text; returns the bottom y.
    @discardableResult
    static func para(_ s: String, x: CGFloat, y: CGFloat, w: CGFloat, font: UIFont,
                     align: NSTextAlignment = .left, rtl: Bool = false) -> CGFloat {
        let p = NSMutableParagraphStyle(); p.alignment = align
        if rtl { p.baseWritingDirection = .rightToLeft; p.alignment = .right }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black, .paragraphStyle: p]
        let r = CGRect(x: x, y: y, width: w, height: 1000)
        let h = ceil((s as NSString).boundingRect(with: r.size, options: .usesLineFragmentOrigin, attributes: attrs, context: nil).height)
        (s as NSString).draw(in: CGRect(x: x, y: y, width: w, height: h + 2), withAttributes: attrs)
        return y + h
    }

    static func line(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
        let p = UIBezierPath(); p.move(to: CGPoint(x: x0, y: y0)); p.addLine(to: CGPoint(x: x1, y: y1))
        UIColor.black.setStroke(); p.lineWidth = 0.8; p.stroke()
    }

    static func pdf(in dir: URL, name: String, _ draw: () -> Void) -> URL {
        let url = dir.appendingPathComponent(name)
        try! UIGraphicsPDFRenderer(bounds: page).writePDF(to: url) { ctx in ctx.beginPage(); draw() }
        return url
    }

    // MARK: degradation

    struct Params {
        var dpi = 170.0, angle = 1.5, blur = 1, noise = 28.0, specks = 0.002, gradient = 0.18, jpeg = 0.5
    }

    private static func boxBlur(_ img: PixelImage, radius r: Int) -> PixelImage {
        guard r > 0 else { return img }
        let w = img.width, h = img.height
        var tmp = [UInt32](repeating: 0xFFFF_FFFF, count: w * h)
        var out = tmp
        let n = 2 * r + 1
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0
                for k in -r...r { sum += pxLuma(img.pixels[y * w + min(max(x + k, 0), w - 1)]) }
                tmp[y * w + x] = pxGray(sum / n)
            }
        }
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0
                for k in -r...r { sum += pxLuma(tmp[min(max(y + k, 0), h - 1) * w + x]) }
                out[y * w + x] = pxGray(sum / n)
            }
        }
        return PixelImage(width: w, height: h, pixels: out)
    }

    /// Rasterize `pdf` at 150-200 dpi, rotate, blur, uneven lighting, noise, JPEG, then embed as a PDF page.
    static func scan(_ pdf: URL, params p: Params = Params(), in dir: URL, name: String) async throws -> URL {
        let src = try await PdfPageSource(url: pdf).render(0, dpi: p.dpi, maxPx: 4000)
        var img = src.rotated(degrees: p.angle)
        img = boxBlur(img, radius: p.blur)
        var seed: UInt64 = 20260
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }
        let w = img.width, h = img.height
        for y in 0..<h {
            for x in 0..<w {
                var g = Double(pxLuma(img.pixels[y * w + x]))
                let light = 1 - p.gradient * (0.5 * Double(x) / Double(w) + 0.5 * Double(y) / Double(h))
                g = (g * 0.93 + 8) * light                       // gray paper + uneven lighting
                g += (rnd() + rnd() + rnd() - 1.5) * p.noise      // ~gaussian noise
                if rnd() < p.specks { g = 20 }                    // salt/pepper specks
                img.pixels[y * w + x] = pxGray(min(255, max(0, Int(g))))
            }
        }
        guard let cg = img.makeCGImage(), let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: p.jpeg),
              let decoded = UIImage(data: jpeg) else { throw PdfError.renderFailed }
        let url = dir.appendingPathComponent(name)
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: url) { ctx in
            ctx.beginPage()
            decoded.draw(in: page)
        }
        return url
    }

    // MARK: metrics

    static func norm(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    static func lev(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [Int](repeating: 0, count: b.count + 1); cur[0] = i
            for j in 1...b.count { cur[j] = min(prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1), prev[j] + 1, cur[j - 1] + 1) }
            prev = cur
        }
        return prev[b.count]
    }

    static func cer(_ truth: String, _ text: String) -> Double {
        let t = Array(norm(truth)), o = Array(norm(text))
        return Double(lev(t, o)) / Double(max(t.count, 1))
    }

    /// Best-substring match quality in 0...1 (free start/end inside `text`).
    static func sim(_ truth: String, in text: String) -> Double {
        let a = Array(norm(truth)), b = Array(norm(text))
        if a.isEmpty { return 1 }
        if b.isEmpty { return 0 }
        var prev = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            var cur = [Int](repeating: 0, count: b.count + 1); cur[0] = i
            for j in 1...b.count { cur[j] = min(prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1), prev[j] + 1, cur[j - 1] + 1) }
            prev = cur
        }
        return max(0, 1 - Double(prev.min()!) / Double(a.count))
    }

    /// Per truth character: true when it was matched exactly in an optimal alignment.
    static func matchedFlags(_ truth: String, _ text: String) -> [Bool] {
        let a = Array(norm(truth)), b = Array(norm(text))
        var d = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        if !a.isEmpty && !b.isEmpty {
            for i in 1...a.count { for j in 1...b.count {
                d[i][j] = min(d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1), d[i - 1][j] + 1, d[i][j - 1] + 1)
            } }
        }
        var flags = [Bool](repeating: false, count: a.count)
        var i = a.count, j = b.count
        while i > 0 {
            if j > 0, d[i][j] == d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1) {
                flags[i - 1] = a[i - 1] == b[j - 1]; i -= 1; j -= 1
            } else if d[i][j] == d[i - 1][j] + 1 { i -= 1 }
            else { j -= 1 }
        }
        return flags
    }

    static func texts(_ els: [PageElement]) -> [String] {
        els.compactMap { e -> String? in
            switch e { case .paragraph(let t), .heading(let t), .formula(let t), .formulaImage(_, _, _, let t, _): return t; case .figure: return nil }
        }
    }

    // MARK: running the production pipeline

    static func layout(_ pdf: URL, in dir: URL, settings: ReaderSettings = ReaderSettings()) async throws -> [PageElement] {
        let repo = LibraryRepository(supportDir: dir.appendingPathComponent("s-\(UUID().uuidString)"),
                                     cacheDir: dir.appendingPathComponent("c-\(UUID().uuidString)"))
        let doc = try await repo.importPDF(from: pdf, now: 1)
        let pipe = PagePipeline(docId: doc.id, repo: repo, source: try PdfPageSource(url: repo.fileURL(doc)), ocr: OCREngine())
        return try await pipe.layout(index: 0, settings: settings)
    }
}
