import Foundation

/// A PDF that has been imported into the app's storage.
struct DocumentRef: Codable, Equatable, Identifiable {
    var id: String            // stable hash of the original content
    var title: String         // display name
    var fileName: String      // file inside Application Support/docs
    var pageCount: Int
    var addedAt: Double       // epoch milliseconds
    var lastPage: Int = 0
    var lastOpenedAt: Double = 0
    /// Detected document languages (ISO 639-1, most likely first); nil until detected.
    /// Optional so a `library.json` written before language detection still decodes.
    var languages: [String]? = nil
}

/// Integer pixel rectangle (top-left origin, right/bottom exclusive).
struct PxRect: Equatable {
    var left: Int, top: Int, right: Int, bottom: Int
    var width: Int { right - left }
    var height: Int { bottom - top }
    var centerX: Int { (left + right) / 2 }
    var centerY: Int { (top + bottom) / 2 }

    func contains(x: Int, y: Int) -> Bool { x >= left && x < right && y >= top && y < bottom }
    func intersects(_ o: PxRect) -> Bool {
        left < o.right && o.left < right && top < o.bottom && o.top < bottom
    }
    func union(_ o: PxRect) -> PxRect {
        PxRect(left: min(left, o.left), top: min(top, o.top), right: max(right, o.right), bottom: max(bottom, o.bottom))
    }
    func inset(dx: Int, dy: Int) -> PxRect {
        PxRect(left: left + dx, top: top + dy, right: right - dx, bottom: bottom - dy)
    }
    func offset(dx: Int, dy: Int) -> PxRect {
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
}

/// One ordered piece of a reflowed page.
enum PageElement: Equatable {
    case paragraph(String)
    case heading(String)
    case formula(String)
    /// `url` is the cropped image file (original colors, deskewed).
    case figure(url: URL, width: Int, height: Int)
}

/// On-disk cache form of a page layout. `image` is a file name relative to the
/// page's cache directory (container paths change between installs).
struct StoredPage: Codable, Equatable {
    var elements: [StoredElement]
}

struct StoredElement: Codable, Equatable {
    var text: String? = nil
    var image: String? = nil
    var formula: Bool = false
    var heading: Bool = false
    var w: Int = 0
    var h: Int = 0

    init(text: String? = nil, image: String? = nil, formula: Bool = false,
         heading: Bool = false, w: Int = 0, h: Int = 0) {
        self.text = text; self.image = image; self.formula = formula
        self.heading = heading; self.w = w; self.h = h
    }

    // Tolerant decoding: missing keys take defaults, unknown keys are ignored.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        image = try c.decodeIfPresent(String.self, forKey: .image)
        formula = try c.decodeIfPresent(Bool.self, forKey: .formula) ?? false
        heading = try c.decodeIfPresent(Bool.self, forKey: .heading) ?? false
        w = try c.decodeIfPresent(Int.self, forKey: .w) ?? 0
        h = try c.decodeIfPresent(Int.self, forKey: .h) ?? 0
    }
}

extension StoredPage {
    /// Convert to display elements; `dir` is the directory holding the figure crops.
    func toElements(dir: URL) -> [PageElement] {
        elements.compactMap { e in
            if let img = e.image { return .figure(url: dir.appendingPathComponent(img), width: e.w, height: e.h) }
            guard let t = e.text else { return nil }
            if e.heading { return .heading(t) }
            if e.formula { return .formula(t) }
            return .paragraph(t)
        }
    }
}

enum ReaderTheme: String, Codable, CaseIterable { case light, sepia, dark }

/// FAST / BEST map to Vision recognition options (no model download on iOS).
enum OcrQuality: String, Codable, CaseIterable { case fast, best }

struct ReaderSettings: Equatable, Codable {
    var fontSize: Int = 19
    var lineHeightMult: Double = 1.5
    var serif: Bool = true
    var theme: ReaderTheme = .light
    var quality: OcrQuality = .fast
    var enhance: Bool = true
    var justify: Bool = false

    /// Cache/OCR variant key: quality, enhance, and a tag of the OCR language set
    /// (`OCRLanguages.cacheTag`), so a cache written for another language set is a miss.
    /// Format `<fast|best>_<e0|e1>_<tag>`, e.g. `fast_e1_l22-1a2b3c4d`.
    var ocrVariant: String { ocrVariant(languages: OCRLanguages.supportedCodes) }

    func ocrVariant(languages: [String]) -> String {
        "\(quality.rawValue)_\(enhance ? "e1" : "e0")_\(OCRLanguages.cacheTag(for: languages))"
    }
}
