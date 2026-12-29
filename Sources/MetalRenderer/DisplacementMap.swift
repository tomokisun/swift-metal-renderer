import CoreGraphics
import Foundation
import ImageIO
import simd

/// A repeating scalar field for physically displacing terrain and other meshes.
/// The UV origin is at the bottom left, as in `MeshLoader.loadTexture(at:sRGB:)`.
public struct DisplacementMap: Sendable {
    /// Horizontal resolution in samples.
    public let width: Int
    /// Vertical resolution in samples.
    public let height: Int
    private let values: [Float]

    /// Creates a map from finite, row-major samples ordered from the top row down.
    public init(width: Int, height: Int, samples: [Float]) throws {
        guard width > 0, height > 0, width <= 32768, height <= 32768,
            samples.count == width * height, samples.allSatisfy(\.isFinite)
        else { throw RenderError.invalidResource }
        self.width = width
        self.height = height
        values = samples
    }

    /// Reads a local, upright 8-bit grayscale height image. Values map linearly to [0, 1].
    public init(contentsOf url: URL) throws {
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            image.bitsPerPixel == 8, image.colorSpace?.model == .monochrome,
            image.width <= 8192, image.height <= 8192,
            let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
            image.bytesPerRow >= image.width, image.bytesPerRow <= CFDataGetLength(data) / max(1, image.height)
        else { throw RenderError.invalidResource }
        var samples = [Float]()
        samples.reserveCapacity(image.width * image.height)
        withExtendedLifetime(data) {
            for row in 0..<image.height {
                let line = bytes.advanced(by: image.bytesPerRow * row)
                for x in 0..<image.width { samples.append(Float(line[x]) / 255) }
            }
        }
        try self.init(width: image.width, height: image.height, samples: samples)
    }

    /// Bilinear filtering with periodic addressing and Metal's half-texel sample centers.
    public func sample(at uv: SIMD2<Float>) -> Float {
        guard uv.x.isFinite && uv.y.isFinite else { return 0 }
        let p = SIMD2<Float>(uv.x, -uv.y)
        let scaled = (p - floor(p)) * SIMD2<Float>(Float(width), Float(height)) - 0.5
        let whole = floor(scaled)
        let t = scaled - whole
        let x0 = (Int(whole.x) + width) % width, y0 = (Int(whole.y) + height) % height
        let x1 = x0 + 1 == width ? 0 : x0 + 1, y1 = y0 + 1 == height ? 0 : y0 + 1
        let a = values[y0 * width + x0], b = values[y0 * width + x1]
        let c = values[y1 * width + x0], d = values[y1 * width + x1]
        let u = a + (b - a) * t.x, v = c + (d - c) * t.x
        return u + (v - u) * t.y
    }
}
