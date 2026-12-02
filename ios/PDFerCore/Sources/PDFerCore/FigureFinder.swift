import Foundation

/// Finds figure/photo regions on a (deskewed) color page so they can be cropped and shown
/// in original colors instead of being OCR'd into garbage.
///
/// A pixel is "figure content" when it is OUTSIDE every recognized text box AND is either
/// dark ink (line-art) or mid-gray continuous tone (photos). Content is grouped on a coarse
/// cell grid; only large, densely-filled blocks survive.
enum FigureFinder {
    private static let targetW = 1000
    private static let cell = 12
    private static let cellFill: Float = 0.22
    private static let minAreaFrac: Float = 0.02
    private static let minFill: Float = 0.18
    private static let pad = 3
    private static let midLow = 60
    private static let midHigh = 205

    static func find(_ color: PixelImage, textBoxes: [PxRect]) -> [PxRect] {
        let fullW = color.width, fullH = color.height
        if fullW < 40 || fullH < 40 { return [] }
        let scale: Float = fullW > targetW ? Float(targetW) / Float(fullW) : 1
        let w = max(Int(Float(fullW) * scale), 1)
        let h = max(Int(Float(fullH) * scale), 1)
        // Flatten the lighting first: gray paper or a lighting gradient must not read as
        // "mid-gray continuous tone" (that made a whole scanned page one big figure).
        let px = ImagePrep.flatten(color.scaled(width: w, height: h)).pixels

        var inText = [Bool](repeating: false, count: w * h)
        for b in textBoxes {
            let l = Int(Float(b.left) * scale) - pad
            let t = Int(Float(b.top) * scale) - pad
            let r = Int(Float(b.right) * scale) + pad
            let bo = Int(Float(b.bottom) * scale) + pad
            let y0 = max(t, 0), y1 = min(bo, h), x0 = max(l, 0), x1 = min(r, w)
            if y0 >= y1 || x0 >= x1 { continue }
            for y in y0..<y1 {
                let row = y * w
                for x in x0..<x1 { inText[row + x] = true }
            }
        }

        let thr = ImagePrep.otsuThreshold(px)
        var content = [Bool](repeating: false, count: w * h)
        for i in px.indices where !inText[i] {
            let l = pxLuma(px[i])
            content[i] = l < thr || (l >= midLow && l <= midHigh)
        }

        let gw = (w + cell - 1) / cell
        let gh = (h + cell - 1) / cell
        var filled = [Bool](repeating: false, count: gw * gh)
        for gy in 0..<gh {
            for gx in 0..<gw {
                var cnt = 0, tot = 0
                let y1 = min((gy + 1) * cell, h), x1 = min((gx + 1) * cell, w)
                for y in (gy * cell)..<y1 {
                    let row = y * w
                    for x in (gx * cell)..<x1 { tot += 1; if content[row + x] { cnt += 1 } }
                }
                if tot > 0 && Float(cnt) / Float(tot) >= cellFill { filled[gy * gw + gx] = true }
            }
        }

        // Connected components on the cell grid (8-connectivity).
        var comp = [Int](repeating: -1, count: gw * gh)
        var rects: [PxRect] = []
        var id = 0
        for startCell in filled.indices {
            if !filled[startCell] || comp[startCell] != -1 { continue }
            comp[startCell] = id
            var stack = [startCell]
            var minX = gw, minY = gh, maxX = 0, maxY = 0, cells = 0
            while let cur = stack.popLast() {
                let cx = cur % gw, cy = cur / gw
                cells += 1
                minX = min(minX, cx); maxX = max(maxX, cx)
                minY = min(minY, cy); maxY = max(maxY, cy)
                for dy in -1...1 {
                    for dx in -1...1 {
                        if dx == 0 && dy == 0 { continue }
                        let nx = cx + dx, ny = cy + dy
                        if nx < 0 || ny < 0 || nx >= gw || ny >= gh { continue }
                        let ni = ny * gw + nx
                        if filled[ni] && comp[ni] == -1 { comp[ni] = id; stack.append(ni) }
                    }
                }
            }
            id += 1

            let bboxCells = (maxX - minX + 1) * (maxY - minY + 1)
            if Float(cells) / Float(bboxCells) < minFill { continue }
            let pxX0 = minX * cell, pxY0 = minY * cell
            let pxX1 = min((maxX + 1) * cell, w), pxY1 = min((maxY + 1) * cell, h)
            if Float((pxX1 - pxX0) * (pxY1 - pxY0)) / (Float(w) * Float(h)) < minAreaFrac { continue }
            let fx0 = min(max(Int(Float(pxX0) / scale), 0), fullW)
            let fy0 = min(max(Int(Float(pxY0) / scale), 0), fullH)
            let fx1 = min(max(Int(Float(pxX1) / scale), 0), fullW)
            let fy1 = min(max(Int(Float(pxY1) / scale), 0), fullH)
            if fx1 - fx0 < 24 || fy1 - fy0 < 24 { continue }
            rects.append(PxRect(left: fx0, top: fy0, right: fx1, bottom: fy1))
        }
        return mergeOverlapping(rects)
    }

    private static func mergeOverlapping(_ rects: [PxRect]) -> [PxRect] {
        var out = rects
        var merged = true
        while merged {
            merged = false
            outer: for i in out.indices {
                var j = i + 1
                while j < out.count {
                    if out[i].intersects(out[j]) || out[i].inset(dx: -12, dy: -12).intersects(out[j]) {
                        out[i] = out[i].union(out[j])
                        out.remove(at: j)
                        merged = true
                        break outer
                    }
                    j += 1
                }
            }
        }
        return out
    }
}
