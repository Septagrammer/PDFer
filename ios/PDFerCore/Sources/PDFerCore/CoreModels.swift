import Foundation

/// Integer pixel rectangle (top-left origin, right/bottom exclusive).
public struct PxRect: Equatable {
    public var left: Int, top: Int, right: Int, bottom: Int
    public var width: Int { right - left }
    public var height: Int { bottom - top }
    public var centerX: Int { (left + right) / 2 }
    public var centerY: Int { (top + bottom) / 2 }

    public init(left: Int, top: Int, right: Int, bottom: Int) {
        self.left = left; self.top = top; self.right = right; self.bottom = bottom
    }

    public func contains(x: Int, y: Int) -> Bool { x >= left && x < right && y >= top && y < bottom }
    public func intersects(_ o: PxRect) -> Bool {
        left < o.right && o.left < right && top < o.bottom && o.top < bottom
    }
    public func union(_ o: PxRect) -> PxRect {
        PxRect(left: min(left, o.left), top: min(top, o.top), right: max(right, o.right), bottom: max(bottom, o.bottom))
    }
    public func inset(dx: Int, dy: Int) -> PxRect {
        PxRect(left: left + dx, top: top + dy, right: right - dx, bottom: bottom - dy)
    }
    public func offset(dx: Int, dy: Int) -> PxRect {
        PxRect(left: left + dx, top: top + dy, right: right + dx, bottom: bottom + dy)
    }
}

/// A recognized paragraph with its bounding box (OCR image pixel space).
/// `lineHeightPx` is the median height of its text lines (its glyph size); the
/// page-wide median decides whether it is a heading.
struct TextPara: Equatable {
    var box: PxRect
    var text: String
    var lineHeightPx: Int = 0
    /// Mean Vision confidence of the paragraph's lines, 0...1 (1 when unknown).
    var confidence: Float = 1
}

/// FAST / BEST map to Vision recognition options (no model download on iOS).
public enum OcrQuality: String, Codable, CaseIterable { case fast, best }
