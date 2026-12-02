import Foundation

/// Lightweight scan enhancement on raw pixel buffers:
/// grayscale -> deskew (projection-profile angle search) -> Otsu binarization.
/// The original page is never modified; this feeds OCR only.
enum ImagePrep {
    /// Smallest skew worth correcting, in degrees.
    static let minSkew = 0.4

    static func enhance(_ src: PixelImage, binarize doBinarize: Bool = true) -> PixelImage {
        let gray = toGray(src)
        let angle = estimateSkewDegrees(gray)
        let deskewed = abs(angle) >= minSkew ? rotate(gray, angle) : gray
        return doBinarize ? otsu(deskewed) : deskewed
    }

    /// Rotate by `deg` around the center, same size, white background. Colors kept.
    static func rotate(_ src: PixelImage, _ deg: Double) -> PixelImage { src.rotated(degrees: deg) }

    /// Grayscale + illumination flattening + Otsu binarization (no deskew).
    static func binarize(_ src: PixelImage) -> PixelImage { otsu(flatten(src)) }

    /// Grayscale with uneven lighting removed. Scans have gray paper and gradients that make a
    /// global threshold (Otsu) split the page into light/dark halves instead of text/paper.
    /// The paper brightness is modelled as a plane a + b*u + c*v fitted (least squares,
    /// iteratively rejecting cells darker than the plane, e.g. photos or text blocks) to the
    /// 90th-percentile brightness of a coarse cell grid; each pixel is divided by it. On an
    /// evenly lit white page the plane is ~255 and the image is returned unchanged.
    static func flatten(_ src: PixelImage) -> PixelImage {
        let gray = toGray(src)
        let w = gray.width, h = gray.height
        // Cell statistics on at most ~1000px wide (cheap), in normalized coordinates.
        let step = max(w / 1000, 1)
        let cell = 40
        let sw = w / step, sh = h / step
        guard sw >= cell * 2, sh >= cell * 2 else { return gray }
        var us: [Double] = [], vs: [Double] = [], vals: [Double] = []
        var cy = 0
        while cy + cell <= sh {
            var cx = 0
            while cx + cell <= sw {
                var hist = [Int](repeating: 0, count: 256)
                for y in stride(from: cy, to: cy + cell, by: 2) {
                    for x in stride(from: cx, to: cx + cell, by: 2) {
                        hist[Int(gray.pixels[(y * step) * w + x * step] & 0xFF)] += 1
                    }
                }
                let total = hist.reduce(0, +)
                var acc = 0, p90 = 255
                for v in stride(from: 255, through: 0, by: -1) {
                    acc += hist[v]
                    if acc * 10 >= total { p90 = v; break }
                }
                us.append((Double(cx) + Double(cell) / 2) / Double(sw))
                vs.append((Double(cy) + Double(cell) / 2) / Double(sh))
                vals.append(Double(p90))
                cx += cell
            }
            cy += cell
        }
        var keep = [Bool](repeating: true, count: vals.count)
        var plane: (Double, Double, Double) = (vals.max() ?? 255, 0, 0)
        for _ in 0..<4 {
            // normal equations for [1 u v]
            var m = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3)
            var r = [Double](repeating: 0, count: 3)
            var n = 0
            for i in vals.indices where keep[i] {
                let row = [1.0, us[i], vs[i]]
                for a in 0..<3 { for b in 0..<3 { m[a][b] += row[a] * row[b] }; r[a] += row[a] * vals[i] }
                n += 1
            }
            guard n >= 6, let sol = solve3(m, r) else { break }
            plane = (sol[0], sol[1], sol[2])
            for i in vals.indices {
                let fit = plane.0 + plane.1 * us[i] + plane.2 * vs[i]
                keep[i] = vals[i] >= fit - max(0.04 * fit, 6)
            }
        }
        var px = gray.pixels
        for y in 0..<h {
            let v = Double(y) / Double(h)
            for x in 0..<w {
                let bg = max(plane.0 + plane.1 * Double(x) / Double(w) + plane.2 * v, 32)
                let l = Double(px[y * w + x] & 0xFF)
                px[y * w + x] = pxGray(min(255, Int(l * 255 / bg)))
            }
        }
        return PixelImage(width: w, height: h, pixels: px)
    }

    private static func solve3(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        var m = a, r = b
        for i in 0..<3 {
            var piv = i
            for k in i..<3 where abs(m[k][i]) > abs(m[piv][i]) { piv = k }
            if abs(m[piv][i]) < 1e-9 { return nil }
            m.swapAt(i, piv); r.swapAt(i, piv)
            for k in (i + 1)..<3 {
                let f = m[k][i] / m[i][i]
                for j in i..<3 { m[k][j] -= f * m[i][j] }
                r[k] -= f * r[i]
            }
        }
        var x = [Double](repeating: 0, count: 3)
        for i in stride(from: 2, through: 0, by: -1) {
            var s = r[i]
            for j in (i + 1)..<3 { s -= m[i][j] * x[j] }
            x[i] = s / m[i][i]
        }
        return x
    }

    static func toGray(_ src: PixelImage) -> PixelImage {
        var px = src.pixels
        for i in px.indices { px[i] = pxGray(pxLuma(px[i])) }
        return PixelImage(width: src.width, height: src.height, pixels: px)
    }

    /// Estimate skew in degrees: rotate a downscaled copy through +-4 degrees and pick the
    /// angle whose horizontal dark-pixel projection is most "peaky" (text rows line up).
    /// Applying `rotate(img, result)` straightens the page.
    static func estimateSkewDegrees(_ gray: PixelImage) -> Double {
        var small: PixelImage
        if gray.width > 900 {
            let s = 900.0 / Double(gray.width)
            small = gray.scaled(width: 900, height: max(Int(Double(gray.height) * s), 1))
        } else { small = gray }
        small = flatten(small)
        let threshold = otsuThreshold(small.pixels)
        var bestAngle = 0.0
        var bestScore = scoreRows(small, threshold)
        var a = -4.0
        while a <= 4.0 {
            if a != 0 {
                let s = scoreRows(small.rotated(degrees: a), threshold)
                if s > bestScore { bestScore = s; bestAngle = a }
            }
            a += 0.5
        }
        return bestAngle
    }

    /// Sum(dark_row^2) / total dark: normalized so the winner has the sharpest row peaks.
    private static func scoreRows(_ img: PixelImage, _ threshold: Int) -> Double {
        var sumSq = 0.0
        var total = 0
        let w = img.width
        for y in 0..<img.height {
            var dark = 0
            let row = y * w
            for x in 0..<w where pxLuma(img.pixels[row + x]) < threshold { dark += 1 }
            sumSq += Double(dark) * Double(dark)
            total += dark
        }
        return total == 0 ? 0 : sumSq / Double(total)
    }

    static func otsuThreshold(_ px: [UInt32]) -> Int {
        var hist = [Int](repeating: 0, count: 256)
        for p in px where (p >> 24) > 0 { hist[pxLuma(p)] += 1 }
        let total = hist.reduce(0, +)
        if total == 0 { return 128 }
        var sum = 0.0
        for t in 0..<256 { sum += Double(t) * Double(hist[t]) }
        var sumB = 0.0, maxVar = 0.0
        var wB = 0, thr = 128
        for t in 0..<256 {
            wB += hist[t]; if wB == 0 { continue }
            let wF = total - wB; if wF == 0 { break }
            sumB += Double(t) * Double(hist[t])
            let mB = sumB / Double(wB)
            let mF = (sum - sumB) / Double(wF)
            let between = Double(wB) * Double(wF) * (mB - mF) * (mB - mF)
            if between > maxVar { maxVar = between; thr = t }
        }
        return thr
    }

    private static func otsu(_ gray: PixelImage) -> PixelImage {
        let thr = otsuThreshold(gray.pixels)
        var px = gray.pixels
        for i in px.indices { px[i] = pxLuma(px[i]) < thr ? 0xFF00_0000 : 0xFFFF_FFFF }
        return PixelImage(width: gray.width, height: gray.height, pixels: px)
    }
}
