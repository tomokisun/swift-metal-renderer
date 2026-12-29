import CoreGraphics
import Foundation
import Metal
import ImageIO
import UniformTypeIdentifiers

/// Parameters for bounded-memory, high-resolution photography.
/// The sample count applies to every pixel, including narrow boundary tiles.
public struct CaptureOptions: Sendable {
    public var size: RenderSize
    public var samples: Int
    public var tileSide: Int
    public var maxBounces = 16
    public var seed: UInt32 = 211
    public var exposure = Exposure()
    public var denoise = true
    public var adaptiveDenoising = false
    public var radianceLimit: Float = 60
    public var grainFrame: UInt32 = 0
    public var shutterEnd: Camera?
    public var time: Float = 0
    public var duration: Float = 0

    public init(size: RenderSize, samples: Int, tileSide: Int = 768) {
        self.size = size
        self.samples = samples
        self.tileSide = tileSide
    }

    public func validate() throws {
        try size.validate()
        try exposure.validate()
        guard (1...4_000_000).contains(samples), (1...40).contains(maxBounces),
            (8...4096).contains(tileSide), radianceLimit.isFinite, radianceLimit >= 0,
            time.isFinite, duration.isFinite, duration >= 0
        else {
            throw ArgentError.invalid("タイル寸法、サンプル数、露光または光路長")
        }
        try shutterEnd?.validate()
    }
}

public struct Photograph: Sendable {
    public let image: CGImage
    /// Sum of the synchronous camera, spatial reconstruction and print GPU intervals.
    public let gpuSeconds: Double
    public let tileCount: Int

    public func savePNG(_ url: URL) throws {
        try saveSRGB(image, to: url)
    }
}

func saveSRGB(_ image: CGImage, to url: URL) throws {
    guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw ArgentError.resource("PNG")
    }
    CGImageDestinationAddImage(dst, image, nil)
    guard CGImageDestinationFinalize(dst) else { throw ArgentError.resource("PNG write") }
}

extension Model {
    /// Captures a high-resolution image, with an optional scene-linear companion.
    /// Call on a serial worker. Swift task cancellation and errors thrown by the
    /// progress callback stop the render and discard the partial EXR.
    public func photograph(
        _ pose: Camera, options: CaptureOptions, exr: URL? = nil, fullPrecision: Bool = false,
        progress: (Double) throws -> Void = { _ in }
    ) throws -> Photograph {
        try options.validate()
        try pose.validate()
        try Task.checkCancellation()
        let size = options.size
        let end = options.shutterEnd ?? pose
        let side = options.tileSide
        let halo = options.denoise && options.exposure.channel == .photo ? 7 : 0
        let budget = Double(size.width * size.height) * Double(options.samples)
        let output = try exr.map { try EXRStore(path: $0, size: size, fullPrecision: fullPrecision) }
        let plate = try makePlate(size: size, raw: false)
        var time = 0.0
        var resolved: ViewUniforms?
        var totalPixels = 0
        var count = 0
        try progress(0)
        for y in stride(from: 0, to: size.height, by: side) {
            for x in stride(from: 0, to: size.width, by: side) {
                try Task.checkCancellation()
                try autoreleasepool {
                    let w = min(side, size.width - x), h = min(side, size.height - y)
                    let a = max(0, x - halo), b = max(0, y - halo)
                    let width = min(size.width, x + w + halo) - a
                    let height = min(size.height, y + h + halo) - b
                    let camera = try camera(
                        pose, size: RenderSize(width, height), maxBounces: options.maxBounces, seed: options.seed)
                    try camera.reset(pose, shutterEnd: end, time: options.time, duration: options.duration)
                    try camera.frameTile(origin: [a, b], gate: size, pose: pose, end: end)
                    camera.printSettings = options.exposure
                    camera.denoise = options.denoise
                    camera.adaptiveDenoising = options.adaptiveDenoising
                    camera.radianceLimit = options.radianceLimit
                    camera.grainFrame = options.grainFrame
                    while camera.sampleCount < options.samples {
                        try Task.checkCancellation()
                        try camera.expose(samples: min(8, options.samples - camera.sampleCount))
                        let done =
                            Double(totalPixels) * Double(options.samples) + Double(w * h)
                            * Double(camera.sampleCount)
                        try progress(0.99 * done / budget)
                    }
                    let region = MTLRegionMake2D(x - a, y - b, w, h)
                    resolved = try camera.stitch(
                        into: plate, region: region, destination: MTLOrigin(x: x, y: y, z: 0))
                    if let output {
                        try output.write(
                            pixels: camera.linearRGB(), stride: width, source: [x - a, y - b],
                            destination: [x, y], area: RenderSize(w, h))
                    }
                    time += camera.gpuSeconds
                    totalPixels += w * h
                    count += 1
                }
            }
        }
        try Task.checkCancellation()
        guard let resolved, totalPixels == size.width * size.height, let cmd = engine.queue.makeCommandBuffer()
        else {
            throw ArgentError.resource("Full gate")
        }
        let target = try engine.printBuffer(size: size)
        let secondary = resolved.detector.x > 0 ? try makePlate(size: size, raw: true) : nil
        try engine.encodePrint(on: cmd, to: target, radiance: plate, secondary: secondary, settings: resolved)
        cmd.commit()
        cmd.waitUntilCompleted()
        if let error = cmd.error { throw ArgentError.gpu(error.localizedDescription) }
        time += max(0, cmd.gpuEndTime - cmd.gpuStartTime)
        let result = try engine.readImage(target)
        try Task.checkCancellation()
        try progress(1)
        try output?.commit()
        return Photograph(image: result, gpuSeconds: time, tileCount: count)
    }

    private func makePlate(size: RenderSize, raw: Bool) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: raw ? .rg16Float : .rgba16Float,
            width: size.width, height: size.height, mipmapped: !raw)
        descriptor.mipmapLevelCount = min(7, descriptor.mipmapLevelCount)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let result = engine.device.makeTexture(descriptor: descriptor) else {
            throw ArgentError.resource("Photographic gate")
        }
        result.label = raw ? "Photosites" : "Full reconstructed exposure"
        return result
    }
}
