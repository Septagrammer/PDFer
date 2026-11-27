import Foundation

/// Result of column analysis: a full-width header band on top (e.g. a spanning title)
/// plus the ordered left-to-right column x-ranges below it.
struct PageColumns: Equatable {
    var headerBottomPx: Int
    var columns: [ClosedRange<Int>]
}

/// Detects text columns by finding tall, near-empty vertical gutters in a (binarized,
/// deskewed) page. OCR-ing each column separately and concatenating left-to-right
/// guarantees reading order. A full-width title crossing the gutters is reported as a
/// header band. Conservative: single-column pages are left whole.
enum ColumnSplitter {
    private static let targetW = 1000
    private static let minGutterFrac: Float = 0.022
    private static let minColFrac: Float = 0.06
    private static let maxColumns = 8
    private static let minSpanInk = 3

    /// Text columns are dense (ink on most rows) and their lines need not line up; table columns
    /// are sparse (short cells separated by blank row gaps) and their ink rows coincide.
    /// Table = every band has ink on < 50% of the rows between its first and last ink row, at
    /// least 4 ink runs, and the runs of every band overlap the runs of the first band.
    static func isTable(_ px: [UInt32], w: Int, bands: [ClosedRange<Int>], yStart: Int, yEnd: Int) -> Bool {
        var runsPerBand: [[ClosedRange<Int>]] = []
        for b in bands {
            var runs: [ClosedRange<Int>] = []
            var start = -1, ink = 0
            var minX = Int.max, maxX = -1, fullRuns = 0
            for y in yStart..<yEnd {
                var dark = false
                for x in b where pxLuma(px[y * w + x]) < 128 {
                    dark = true; minX = min(minX, x); maxX = max(maxX, x)
                }
                if dark { ink += 1; if start < 0 { start = y } }
                else if start >= 0 {
                    runs.append(start...(y - 1)); if Float(maxX - minX + 1) >= 0.85 * Float(b.count) { fullRuns += 1 }; minX = Int.max; maxX = -1; start = -1
                }
            }
            if start >= 0 { runs.append(start...(yEnd - 1)); if Float(maxX - minX + 1) >= 0.85 * Float(b.count) { fullRuns += 1 } }
            guard runs.count >= 4, let f = runs.first, let l = runs.last else { return false }
            if Float(ink) / Float(l.upperBound - f.lowerBound + 1) >= 0.5 { return false }
            // text lines fill their column; most table cells are short words inside a wide column
            if Float(fullRuns) >= 0.4 * Float(runs.count) { return false }
            runsPerBand.append(runs)
        }
        guard let ref = runsPerBand.first else { return false }
        for other in runsPerBand.dropFirst() {
            let hits = ref.filter { r in other.contains { $0.overlaps(r) } }.count
            if Float(hits) < Float(ref.count) * 0.7 { return false }
        }
        return true
    }

    static func columns(_ img: PixelImage) -> [ClosedRange<Int>] { analyze(img).columns }

    static func analyze(_ img: PixelImage) -> PageColumns {
        let fullW = img.width, fullH = img.height
        let whole = PageColumns(headerBottomPx: 0, columns: [0...max(fullW - 1, 0)])
        if fullW < 200 { return whole }

        let scale: Float = fullW > targetW ? Float(targetW) / Float(fullW) : 1
        let w = max(Int(Float(fullW) * scale), 1)
        let h = max(Int(Float(fullH) * scale), 1)
        let px = img.scaled(width: w, height: h).pixels

        // Vertical ink profile over the BODY only (skip top ~18% where a title lives).
        let yStart = Int(Float(h) * 0.18)
        let yEnd = min(max(Int(Float(h) * 0.95), yStart + 1), h)
        var darkPerCol = [Int](repeating: 0, count: w)
        if yStart < yEnd {
            for y in yStart..<yEnd {
                let row = y * w
                for x in 0..<w where pxLuma(px[row + x]) < 128 { darkPerCol[x] += 1 }
            }
        }
        // Max-filter smoothing bridges within-column gaps.
        let k = max(Int(Float(w) * 0.008), 1)
        var prof = [Int](repeating: 0, count: w)
        for x in 0..<w {
            var m = 0
            for j in max(x - k, 0)...min(x + k, w - 1) where darkPerCol[j] > m { m = darkPerCol[j] }
            prof[x] = m
        }
        let inked = prof.filter { $0 > 0 }.sorted()
        if Float(inked.count) < Float(w) * 0.05 { return whole }
        let typical = inked[inked.count / 2]
        let inkThr = max(Float(typical) * 0.12, 1)
        guard let firstX = (0..<w).first(where: { Float(prof[$0]) > inkThr }),
              let lastX = (0..<w).reversed().first(where: { Float(prof[$0]) > inkThr }) else { return whole }
        if Float(lastX - firstX) < Float(w) * 0.3 { return whole }

        let minGutter = max(Int(Float(w) * minGutterFrac), 4)
        var bands: [ClosedRange<Int>] = []
        var bandStart = firstX
        var x = firstX
        while x <= lastX {
            if Float(prof[x]) <= inkThr {
                var g = x
                while g <= lastX && Float(prof[g]) <= inkThr { g += 1 }
                if g - x >= minGutter {
                    if x - 1 >= bandStart { bands.append(bandStart...(x - 1)) }
                    bandStart = g
                }
                x = g
            } else { x += 1 }
        }
        if bandStart <= lastX { bands.append(bandStart...lastX) }

        let wide = bands.filter { Float($0.upperBound - $0.lowerBound + 1) >= Float(w) * minColFrac }
        if wide.count < 2 || wide.count > maxColumns { return whole }
        // A table also has tall gutters, but its rows run ACROSS them: reading it column by
        // column shreds every row. Leave it whole so rows come out as lines, cells left to right.
        if isTable(px, w: w, bands: wide, yStart: yStart, yEnd: yEnd) { return whole }

        // Header band: top rows whose ink spans the gutters (a full-width title).
        let gutterXs = (firstX...lastX).filter { gx in !wide.contains { $0.contains(gx) } }
        var headerBottom = 0
        if !gutterXs.isEmpty {
            let limit = Int(Float(h) * 0.33)
            var lastSpan = -1, gap = 0, y = 0
            while y < limit {
                let row = y * w
                // A title crossing the gutter leaves several dark pixels per row there; a single
                // noise speck must not count (on degraded scans specks stretched the header band
                // down into the first body lines of every column, which were then merged across columns).
                var darkInGutter = 0
                for gx in gutterXs where pxLuma(px[row + gx]) < 128 { darkInGutter += 1; if darkInGutter >= minSpanInk { break } }
                let spanning = darkInGutter >= minSpanInk
                if spanning { lastSpan = y; gap = 0 }
                else if lastSpan >= 0 {
                    gap += 1
                    if Float(gap) > Float(h) * 0.04 { break }
                }
                y += 1
            }
            if lastSpan >= 0 { headerBottom = min(Int(Float(lastSpan) + Float(h) * 0.012), h - 1) }
        }

        // The relative threshold above cuts a band where ink gets sparse, which clips the ragged
        // ends of lines (the last words of a column's longest lines). Grow each band outward
        // while any appreciable ink remains (2% of typical), up to the middle of the gutter.
        let lowThr = max(Float(typical) * 0.02, 1)
        let grown: [ClosedRange<Int>] = wide.enumerated().map { i, r in
            var lo = r.lowerBound, hi = r.upperBound
            let loLimit = i == 0 ? 0 : (wide[i - 1].upperBound + r.lowerBound) / 2
            let hiLimit = i == wide.count - 1 ? w - 1 : (r.upperBound + wide[i + 1].lowerBound) / 2
            while lo > loLimit && Float(prof[lo - 1]) > lowThr { lo -= 1 }
            while hi < hiLimit && Float(prof[hi + 1]) > lowThr { hi += 1 }
            return lo...hi
        }

        let invX = 1 / scale
        let invY = Float(fullH) / Float(h)
        let cols = grown.map { r -> ClosedRange<Int> in
            let a = min(max(Int(Float(r.lowerBound) * invX), 0), fullW - 1)
            let b = min(max(Int(Float(r.upperBound) * invX), 0), fullW - 1)
            return a...max(a, b)
        }
        return PageColumns(headerBottomPx: Int(Float(headerBottom) * invY), columns: cols)
    }
}
