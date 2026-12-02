import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Raw RGBA pixel buffer (row 0 = top). Each UInt32 is 0xAABBGGRR, i.e. bytes R,G,B,A.
/// Image processing runs on these buffers; CoreGraphics is used only for
/// resampling, rotation, and PNG encoding.
public struct PixelImage {
    public let width: Int
    public let height: Int
    var pixels: [UInt32]

    init(width: Int, height: Int, pixels: [UInt32]) {
        self.width = width; self.height = height; self.pixels = pixels
    }

    static let colorSpace = CGColorSpaceCreateDeviceRGB()
    static let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

    /// Create a white image and let `draw` paint into it (default CG coordinates, origin bottom-left).
    static func render(width: Int, height: Int, _ draw: (CGContext) -> Void) -> PixelImage {
        let w = max(width, 1), h = max(height, 1)
        var px = [UInt32](repeating: 0xFFFF_FFFF, count: w * h)
        px.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: w * 4, space: colorSpace, bitmapInfo: bitmapInfo) {
                ctx.interpolationQuality = .high
                draw(ctx)
            }
        }
        return PixelImage(width: w, height: h, pixels: px)
    }

    init(cgImage: CGImage, width: Int? = nil, height: Int? = nil) {
        let w = width ?? cgImage.width, h = height ?? cgImage.height
        let img = PixelImage.render(width: w, height: h) { ctx in
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: max(w, 1), height: max(h, 1)))
        }
        self.init(width: img.width, height: img.height, pixels: img.pixels)
    }

    public func makeCGImage() -> CGImage? {
        var copy = pixels
        return copy.withUnsafeMutableBytes { ptr -> CGImage? in
            guard let ctx = CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: PixelImage.colorSpace,
                                      bitmapInfo: PixelImage.bitmapInfo) else { return nil }
            return ctx.makeImage()
        }
    }

    func scaled(width w: Int, height h: Int) -> PixelImage {
        if w == width && h == height { return self }
        guard let cg = makeCGImage() else { return self }
        return PixelImage(cgImage: cg, width: w, height: h)
    }

    /// Rotate clockwise by `deg` around the center, same size, white background.
    func rotated(degrees deg: Double) -> PixelImage {
        guard let cg = makeCGImage() else { return self }
        let w = width, h = height
        return PixelImage.render(width: w, height: h) { ctx in
            ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
            ctx.rotate(by: CGFloat(-deg * .pi / 180))   // CG is y-up: negative = visually clockwise
            ctx.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    public func cropped(_ r: PxRect) -> PixelImage {
        let l = min(max(r.left, 0), width), t = min(max(r.top, 0), height)
        let rr = min(max(r.right, l), width), b = min(max(r.bottom, t), height)
        let w = rr - l, h = b - t
        guard w > 0, h > 0 else { return PixelImage(width: 1, height: 1, pixels: [0xFFFF_FFFF]) }
        var out = [UInt32](repeating: 0, count: w * h)
        for y in 0..<h {
            let src = (t + y) * width + l
            for x in 0..<w { out[y * w + x] = pixels[src + x] }
        }
        return PixelImage(width: w, height: h, pixels: out)
    }

    public func pngData() -> Data? {
        guard let cg = makeCGImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Downscale so the longest side is at most `maxPx`.
    public func downscaled(maxPx: Int) -> PixelImage {
        let longest = max(width, height)
        if longest <= maxPx { return self }
        let s = Double(maxPx) / Double(longest)
        return scaled(width: max(Int(Double(width) * s), 1), height: max(Int(Double(height) * s), 1))
    }
}

@inline(__always) func pxLuma(_ p: UInt32) -> Int {
    let r = Int(p & 0xFF), g = Int((p >> 8) & 0xFF), b = Int((p >> 16) & 0xFF)
    return (r * 77 + g * 150 + b * 29) >> 8
}

@inline(__always) func pxGray(_ g: Int) -> UInt32 {
    let v = UInt32(g)
    return 0xFF00_0000 | (v << 16) | (v << 8) | v
}
