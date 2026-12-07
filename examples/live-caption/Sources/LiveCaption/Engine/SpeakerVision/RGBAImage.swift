import CoreGraphics
import Foundation

/// Downscaled RGBA8 raster of a captured frame, origin top-left, sRGB.
/// Row 0 is the visual top row, matching CGImage pixel coordinates and
/// the normalized rects used by `TileCandidate`.
struct RGBAImage: Sendable {
    let width: Int
    let height: Int
    private let pixels: [UInt8]

    init?(cgImage: CGImage, maxWidth: Int = 640) {
        guard cgImage.width > 0, cgImage.height > 0, maxWidth > 0 else { return nil }

        let width = min(maxWidth, cgImage.width)
        let height = max(1, Int((Double(cgImage.height) * Double(width) / Double(cgImage.width)).rounded()))
        let bytesPerRow = width * 4

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        let rendered: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        guard rendered else { return nil }

        self.width = width
        self.height = height
        self.pixels = buffer
    }

    /// Straight (unpremultiplied) color in 0...1; out-of-bounds pixels are transparent black.
    func rgba(x: Int, y: Int) -> (r: Double, g: Double, b: Double, a: Double) {
        guard x >= 0, x < width, y >= 0, y < height else { return (0, 0, 0, 0) }
        let offset = (y * width + x) * 4
        let alpha = Double(pixels[offset + 3]) / 255
        guard alpha > 0 else { return (0, 0, 0, 0) }
        let r = Double(pixels[offset]) / 255 / alpha
        let g = Double(pixels[offset + 1]) / 255 / alpha
        let b = Double(pixels[offset + 2]) / 255 / alpha
        return (r, g, b, alpha)
    }

    /// Hue in degrees 0..<360, saturation and value in 0...1.
    func hsv(x: Int, y: Int) -> (h: Double, s: Double, v: Double) {
        let (r, g, b, _) = rgba(x: x, y: y)
        let maximum = max(r, g, b)
        let minimum = min(r, g, b)
        let chroma = maximum - minimum
        let value = maximum
        let saturation = maximum > 0 ? chroma / maximum : 0
        guard chroma > 0 else { return (0, saturation, value) }

        var hue: Double
        if maximum == r {
            hue = 60 * (((g - b) / chroma).truncatingRemainder(dividingBy: 6))
        } else if maximum == g {
            hue = 60 * ((b - r) / chroma + 2)
        } else {
            hue = 60 * ((r - g) / chroma + 4)
        }
        if hue < 0 { hue += 360 }
        return (hue, saturation, value)
    }
}
