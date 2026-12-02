import CoreImage
import SwiftUI
import UIKit

/// Themes a formula crop (black ink on a white page) so it never shows a white box.
/// - Light: unchanged.
/// - Sepia: the crop is multiplied onto the sepia background (white becomes the background).
/// - Dark: luminance is inverted (invert + 180 degree hue turn, so colors keep their hue), then
///   screened onto the dark background (black becomes the background).
/// The result is opaque and pre-composited on the exact reader background color.
enum FormulaImageRenderer {
    private static let context = CIContext(options: nil)
    private static let cache = NSCache<NSString, UIImage>()

    static func themed(_ source: UIImage, theme: ReaderTheme, key: String? = nil) -> UIImage {
        if theme == .light { return source }
        let k = key.map { "\($0)|\(theme.rawValue)" as NSString }
        if let k, let hit = cache.object(forKey: k) { return hit }
        let out = compose(source, theme: theme)
        if let k { cache.setObject(out, forKey: k) }
        return out
    }

    static func compose(_ source: UIImage, theme: ReaderTheme) -> UIImage {
        let size = CGSize(width: source.size.width * source.scale, height: source.size.height * source.scale)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let bg = theme.palette.background
        var drawn = source
        var blend = CGBlendMode.multiply
        if theme == .dark {
            blend = .screen
            if let cg = source.cgImage, let inv = CIFilter(name: "CIColorInvert") {
                inv.setValue(CIImage(cgImage: cg), forKey: kCIInputImageKey)
                if let hue = CIFilter(name: "CIHueAdjust"), let a = inv.outputImage {
                    hue.setValue(a, forKey: kCIInputImageKey)
                    hue.setValue(Double.pi, forKey: kCIInputAngleKey)
                    if let o = hue.outputImage, let res = context.createCGImage(o, from: o.extent) {
                        drawn = UIImage(cgImage: res, scale: 1, orientation: .up)
                    }
                }
            }
        }
        return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            bg.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            drawn.draw(in: CGRect(origin: .zero, size: size), blendMode: blend, alpha: 1)
        }
    }

    /// Points per source pixel so the formula's glyphs match the body text: the reader's body font
    /// line height divided by the page's body line height in pixels. 72/300 (a 300 dpi page) if unknown.
    static func pointsPerPixel(srcLine: Int, settings: ReaderSettings) -> CGFloat {
        guard srcLine > 0 else { return 0.24 }
        let f = ReaderText.font(size: CGFloat(settings.fontSize), serif: settings.serif)
        return f.lineHeight / CGFloat(srcLine)
    }
}

/// A complex formula shown as an image: scaled to the text size, themed, left-aligned,
/// bordered when it holds a search hit, labelled with the recognized text.
struct FormulaImageView: View {
    let url: URL
    let alt: String
    let srcLine: Int
    let settings: ReaderSettings
    let highlighted: Bool
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        Group {
            if let loaded, loaded.url == url {
                let source = loaded.image
                let themed = FormulaImageRenderer.themed(source, theme: settings.theme, key: url.path)
                let ppp = FormulaImageRenderer.pointsPerPixel(srcLine: srcLine, settings: settings)
                let natural = source.size.width * source.scale * ppp
                Image(uiImage: themed).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: natural, alignment: .leading)
                    .overlay {
                        if highlighted {
                            RoundedRectangle(cornerRadius: 4).stroke(Color(ReaderText.highlightBackground), lineWidth: 3)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(alt)
                    .accessibilityIdentifier(highlighted ? "formula.image.highlighted" : "formula.image")
            } else {
                Text(alt)
            }
        }
        .task(id: url) {
            let image = await Task.detached { UIImage(contentsOfFile: url.path) }.value
            guard !Task.isCancelled else { return }
            loaded = image.map { (url, $0) }
        }
    }
}
