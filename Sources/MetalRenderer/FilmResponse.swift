import Foundation
import Metal
import simd

/// Display processing shared by rasterization, live rays and offline exposures.
/// This never changes the radiance stored in a PFM or OpenEXR.
public struct FilmResponse: Equatable, Sendable {
    /// Fraction of light distributed through the optical point-spread function.
    public var diffusion: Float
    /// Luminance-dependent monochrome grain amplitude in display-encoded units.
    public var grain: Float
    /// Strength of the falloff toward the corners of the gate.
    public var falloff: Float
    /// Color intensity relative to scene luminance.
    public var saturation: Float
    /// Midtone contrast in log exposure space.
    public var contrast: Float
    /// Shadow white balance, in linear RGB.
    public var shadows: SIMD3<Float>
    /// Highlight white balance, in linear RGB.
    public var highlights: SIMD3<Float>

    /// A restrained, slightly warm print with cool shadows.
    public static let cinema = FilmResponse()

    /// Creates a color response. Pass nil to Renderer.filmResponse to bypass this display transform.
    public init(
        diffusion: Float = 0.055, grain: Float = 0.006, falloff: Float = 0.22,
        saturation: Float = 0.94, contrast: Float = 1.03,
        shadows: SIMD3<Float> = [0.965, 1, 1.058], highlights: SIMD3<Float> = [1.032, 1.003, 0.956]
    ) {
        self.diffusion = diffusion
        self.grain = grain
        self.falloff = falloff
        self.saturation = saturation
        self.contrast = contrast
        self.shadows = shadows
        self.highlights = highlights
    }

    var isValid: Bool {
        (0...1).contains(diffusion) && (0...0.2).contains(grain) && (0...1).contains(falloff)
            && (0...3).contains(saturation) && (0.1...3).contains(contrast)
            && length_squared(shadows).isFinite && length_squared(highlights).isFinite
            && shadows.min() >= 0 && highlights.min() >= 0
    }
}

struct FilmUniforms {
    var lens = V4.zero
    var shadows = V4.zero
    var highlights = V4.zero

    init(_ response: FilmResponse?, time: Float) {
        guard let response else { return }
        lens = [response.diffusion, response.grain, response.falloff, response.saturation]
        shadows = V4(response.shadows, response.contrast)
        highlights = V4(response.highlights, time.truncatingRemainder(dividingBy: 4096))
    }
}

extension Renderer {
    // A half-resolution, linear HDR pyramid provides several physical scattering
    // radii. Transient storage is reused by serial submissions at this resolution.
    func diffusionTexture(
        for input: MTLTexture, isGathered: Bool = false, command: MTLCommandBuffer
    ) throws -> MTLTexture {
        guard let response = filmResponse else { return input }
        guard response.isValid else { throw RenderError.invalidResource }
        guard response.diffusion > 0 else { return input }
        let w = max(1, (input.width + 1) / 2), h = max(1, (input.height + 1) / 2)
        if diffusionPyramid?.width != w || diffusionPyramid?.height != h {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: w, height: h, mipmapped: true)
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.mipmapLevelCount = min(6, descriptor.mipmapLevelCount)
            diffusionPyramid = device.makeTexture(descriptor: descriptor)
            diffusionPyramid?.label = "Lens point-spread pyramid"
        }
        guard let pyramid = diffusionPyramid, let compute = command.makeComputeCommandEncoder() else {
            throw RenderError.allocation("Lens diffusion")
        }
        compute.label = "Integrate film gate"
        let pipeline = isGathered ? pipelines.gatheredDiffusion : pipelines.diffusion
        compute.setComputePipelineState(pipeline)
        compute.setTexture(input, index: 0)
        compute.setTexture(pyramid, index: 1)
        let x = pipeline.threadExecutionWidth
        let y = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / x))
        compute.dispatchThreads(
            MTLSize(width: w, height: h, depth: 1),
            threadsPerThreadgroup: MTLSize(width: x, height: y, depth: 1))
        compute.endEncoding()
        if pyramid.mipmapLevelCount > 1 {
            guard let blit = command.makeBlitCommandEncoder() else { throw RenderError.allocation("Lens pyramid") }
            blit.generateMipmaps(for: pyramid)
            blit.endEncoding()
        }
        return pyramid
    }

    func gatheredHalo(from pyramid: MTLTexture, in command: MTLCommandBuffer) throws -> MTLTexture {
        let narrowest = log2(max(0.25, Float(pyramid.height) / 540)) + 1.25
        let level = min(max(0, Int(narrowest) - 1), pyramid.mipmapLevelCount - 1)
        let width = max(1, pyramid.width >> level), height = max(1, pyramid.height >> level)
        if halo?.width != width || halo?.height != height {
            halo = try device.texture("Lens halo", .rgba16Float, width, height, usage: [.shaderRead, .shaderWrite])
        }
        guard let halo, let compute = command.makeComputeCommandEncoder() else {
            throw RenderError.allocation("Lens halo")
        }
        compute.label = "Gather the halo"
        compute.setComputePipelineState(pipelines.halo)
        compute.setTexture(pyramid, index: 0)
        compute.setTexture(halo, index: 1)
        var nearness = Float(max(1, level + 1))
        compute.setBytes(&nearness, length: MemoryLayout<Float>.stride, index: 0)
        compute.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: pipelines.halo.threadExecutionWidth, height: 8, depth: 1))
        compute.endEncoding()
        return halo
    }
}
