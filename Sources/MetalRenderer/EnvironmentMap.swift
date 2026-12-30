import CoreImage
import Foundation
import Metal
import simd

/// A linear latitude-longitude panorama. The center looks down -Z and the top is +Y.
public struct EnvironmentMap {
    /// The multiplier applied to the incoming radiance.
    public var intensity: Float = 1
    /// Horizontal rotation in degrees around world Y.
    public var rotation: Float = 0
    let image: MTLTexture
    let distribution: MTLBuffer
    let irradiance: MTLBuffer
    let skylight: MTLBuffer
}

extension MeshLoader {
    /// Decodes an HDR, EXR or other Core Image panorama to extended linear sRGB.
    public func loadEnvironment(at url: URL) throws -> EnvironmentMap {
        guard url.isFileURL, let image = CIImage(contentsOf: url),
            let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        else { throw RenderError.invalidResource }
        let bounds = image.extent.integral
        guard bounds.width >= 2, bounds.height >= 2, bounds.width <= 16384, bounds.height <= 8192,
            bounds.width * bounds.height <= 33_554_432
        else { throw RenderError.invalidResource }
        let width = Int(bounds.width), height = Int(bounds.height)
        var values = [V4](repeating: .zero, count: width * height)
        let context = CIContext(mtlDevice: device)
        let flipped = image.oriented(.downMirrored)
        values.withUnsafeMutableBytes { bytes in
            context.render(
                flipped, toBitmap: bytes.baseAddress!, rowBytes: width * MemoryLayout<V4>.stride,
                bounds: flipped.extent, format: .RGBAf, colorSpace: space)
        }
        return try buildEnvironment(width: width, height: height) { i in
            let p = values[i]
            return V3(p.x, p.y, p.z)
        }
    }

    /// Creates image-based lighting from row-major linear radiance, top row first.
    public func makeEnvironment(pixels: [SIMD3<Float>], width: Int, height: Int) throws -> EnvironmentMap {
        guard (2...16384).contains(width), (2...8192).contains(height), pixels.count == width * height,
            pixels.count <= 33_554_432
        else { throw RenderError.invalidResource }
        return try buildEnvironment(width: width, height: height) { pixels[$0] }
    }

    private func buildEnvironment(width: Int, height: Int, read: (Int) -> V3) throws -> EnvironmentMap {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width,
            height: height, mipmapped: true)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let image = device.makeTexture(descriptor: desc), let queue = device.makeCommandQueue(),
            let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder()
        else {
            throw RenderError.allocation("Environment")
        }
        image.label = "Environment radiance"
        // Limit table size independently from the reflection texture. Aggregate every
        // texel into its cell, including subpixel bright sources such as a solar disk.
        let w = min(width, 512), h = min(height, 256)
        var cells = [SIMD3<Double>](repeating: .zero, count: w * h)
        var row = [SIMD4<Float16>](repeating: .zero, count: width)
        for y in 0..<height {
            for x in 0..<width {
                let c = read(x + y * width)
                guard c.x.isFinite && c.y.isFinite && c.z.isFinite else { throw RenderError.invalidResource }
                let rgb = simd_clamp(c, .zero, .init(repeating: 65504))
                row[x] = SIMD4<Float16>(V4(rgb, 1))
                cells[(y * h / height) * w + x * w / width] += SIMD3<Double>(rgb)
            }
            row.withUnsafeBytes {
                image.replace(
                    region: MTLRegionMake2D(0, y, width, 1), mipmapLevel: 0,
                    withBytes: $0.baseAddress!, bytesPerRow: $0.count)
            }
        }
        blit.generateMipmaps(for: image)
        blit.endEncoding()
        command.commit()

        // Entry 0 stores dimensions, followed by row CDFs and conditional column
        // CDFs. Each cell also records its density per steradian for the MIS weights.
        var table = [SIMD2<Float>](repeating: .zero, count: 1 + h + w * h)
        table[0] = SIMD2(Float(w), Float(h))
        var weights = [Double](repeating: 0, count: w)
        var sums = [Double](repeating: 0, count: h)
        var coefficients = [SIMD3<Double>](repeating: .zero, count: 9)
        var upper = coefficients
        var total = 0.0
        for y in 0..<h {
            let cosA = cos(Double.pi * Double(y) / Double(h))
            let cosB = cos(Double.pi * Double(y + 1) / Double(h))
            let ny = (cosA + cosB) * 0.5
            let r = sqrt(1 - ny * ny)
            let solidAngle = 2 * Double.pi * (cosA - cosB) / Double(w)
            let rows = ((y + 1) * height + h - 1) / h - (y * height + h - 1) / h
            var subtotal = 0.0
            for x in 0..<w {
                let columns = ((x + 1) * width + w - 1) / w - (x * width + w - 1) / w
                let color = cells[y * w + x] / Double(rows * columns)
                let value = max(1e-8, dot(color, [0.2126, 0.7152, 0.0722]))
                weights[x] = value
                subtotal += value * solidAngle
                let phi = 2 * Double.pi * ((Double(x) + 0.5) / Double(w) - 0.5)
                // Real spherical harmonics convolved with the clamped cosine kernel / pi.
                let basis = diffuseBasis(x: r * sin(phi), y: ny, z: -r * cos(phi))
                for k in basis.indices { coefficients[k] += color * (basis[k] * solidAngle) }
                if 2 * (y + 1) <= h && w >= 16 && h >= 16 {
                    for k in basis.indices { upper[k] += color * (basis[k] * solidAngle) }
                } else if 2 * y < h {
                    integrateSkyCell(
                        color, azimuth: phi, verticalRange: max(0, cosB)...cosA,
                        width: w, height: h, into: &upper)
                }
            }
            var prefix = 0.0
            for x in 0..<w {
                prefix += weights[x] * solidAngle
                table[1 + h + y * w + x] = [Float(prefix / subtotal), Float(weights[x])]
            }
            total += subtotal
            sums[y] = total
        }
        for y in 0..<h { table[y + 1].x = Float(sums[y] / total) }
        for i in (1 + h)..<table.count { table[i].y /= Float(total) }
        let sh = coefficients.map { V4(V3($0), 0) }
        command.waitUntilCompleted()
        if let error = command.error { throw RenderError.execution(error.localizedDescription) }
        return try EnvironmentMap(
            image: image, distribution: device.buffer(of: table, label: "Environment CDF"),
            irradiance: device.buffer(of: sh, label: "Diffuse SH"),
            skylight: device.buffer(of: upper.map { V4(V3($0), 0) }, label: "Upper hemisphere SH"))
    }

    private func integrateSkyCell(
        _ color: SIMD3<Double>, azimuth: Double, verticalRange: ClosedRange<Double>,
        width: Int, height: Int, into upper: inout [SIMD3<Double>]
    ) {
        let across = max(1, 32 / width), down = max(1, 32 / height)
        let angle = 2 * Double.pi / Double(width * across)
        let step = (verticalRange.upperBound - verticalRange.lowerBound) / Double(down)
        for j in 0..<down {
            let y = verticalRange.upperBound - (Double(j) + 0.5) * step
            let radius = sqrt(1 - y * y)
            for i in 0..<across {
                let a = azimuth + (Double(i) + 0.5 - Double(across) / 2) * angle
                let basis = diffuseBasis(x: radius * sin(a), y: y, z: -radius * cos(a))
                for k in basis.indices { upper[k] += color * (basis[k] * angle * step) }
            }
        }
    }

    private func diffuseBasis(x: Double, y: Double, z: Double) -> [Double] {
        [
            0.2820947918, 0.325735008 * x, 0.325735008 * y, 0.325735008 * z,
            0.273137107 * x * y, 0.273137107 * y * z, 0.07884789 * (3 * z * z - 1),
            0.273137107 * x * z, 0.136568554 * (x * x - y * y),
        ]
    }
}

extension PathTracer {
    /// Writes unfiltered linear radiance as an OpenEXR image without the viewer's tone curve.
    public func writeEXR(to url: URL) throws {
        let pixels = try linearPixels()
        let rgba = pixels.map { V4($0, 1) }
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB), url.isFileURL else {
            throw RenderError.invalidResource
        }
        let data = rgba.withUnsafeBytes { Data($0) }
        let image = CIImage(
            bitmapData: data, bytesPerRow: width * 16, size: CGSize(width: width, height: height),
            format: .RGBAf, colorSpace: space)
        try CIContext(mtlDevice: renderer.device).writeOpenEXRRepresentation(
            of: image.oriented(.downMirrored), to: url)
    }
}
