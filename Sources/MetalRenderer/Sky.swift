import Foundation
import simd
import Metal

/// The concentration of molecules, aerosols and ozone relative to a clear atmosphere.
public struct Atmosphere: Equatable, Sendable {
    /// Molecular scattering density.
    public var rayleigh: Float
    /// Aerosol density, primarily responsible for the bright halo around the sun.
    public var aerosols: Float
    /// Ozone density in the stratosphere.
    public var ozone: Float
    /// Height of one world unit in meters. Camera altitude is measured from sea level.
    public var metersPerUnit: Float

    /// Creates an Earth-like atmosphere.
    public init(rayleigh: Float = 1, aerosols: Float = 1, ozone: Float = 1, metersPerUnit: Float = 1) {
        self.rayleigh = rayleigh
        self.aerosols = aerosols
        self.ozone = ozone
        self.metersPerUnit = metersPerUnit
    }

    func profile(altitude: Float) -> V4 {
        [max(0, rayleigh), max(0, aerosols), max(0, ozone), max(0, min(80, altitude * metersPerUnit / 1000))]
    }

    // Integrate the direct beam once per frame. Distances and reciprocal extinction
    // coefficients use kilometers, as in the matching Metal sky-view integration.
    func transmittance(altitude: Float, elevation: Float) -> V3 {
        let h = profile(altitude: altitude).w
        let mu = max(0, elevation)
        let k: Float = 6371 + h
        let extent = sqrt(k * k * mu * mu + (90 - h) * (12742 + 90 + h)) - k * mu
        var optical = V3.zero
        for i in 0..<32 {
            let t = (Float(i) + 0.5) / 32
            let distance = t * t * extent
            let height = sqrt(k * k + distance * distance + 2 * k * mu * distance) - 6371
            let density = V3(exp(-height / 8), exp(-height / 1.2), max(0, 1 - abs(height - 25) / 15))
            optical += density * (2 * t * extent / 32)
        }
        let ray = V3(0.005802, 0.013558, 0.0331) * optical.x * max(0, rayleigh)
        let mist = V3(repeating: 0.00444 * optical.y * max(0, aerosols))
        let ozoneDepth = V3(0.00065, 0.00188, 0.000085) * optical.z * max(0, ozone)
        let extinction = ray + mist + ozoneDepth
        return V3(exp(-extinction.x), exp(-extinction.y), exp(-extinction.z))
    }
}

/// The sky is symmetric around the solar meridian. Cache optical integration by
/// altitude and elevation so panning a camera needs only a new lookup direction.
final class SkyLookup {
    let texture: MTLTexture
    let zeroIrradiance: MTLBuffer
    private var profile: V4?
    private var elevation: Float?
    private var intensity: Float?
    private var projection: MTLComputePipelineState?
    private var projectedSun: V3?
    private(set) var skylight: MTLBuffer?

    init(device: MTLDevice) throws {
        zeroIrradiance = try device.buffer(of: Array(repeating: V4.zero, count: 9), label: "Empty SH")
        texture = try device.texture(
            "Scattered sky radiance", .rgba16Float, 384, 144, usage: [.shaderWrite, .shaderRead])
    }

    func update(_ uniforms: FrameUniforms, pipeline: MTLComputePipelineState, in command: MTLCommandBuffer) throws {
        guard uniforms.environment.w == 0 else { return }
        guard profile != uniforms.sky || elevation != uniforms.sun.y || intensity != uniforms.illumination.x else {
            return
        }
        guard let encoder = command.makeComputeCommandEncoder() else { throw RenderError.allocation("Sky") }
        encoder.label = "Optical depth and in-scattering"
        var frame = uniforms
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.dispatchThreadgroups(
            MTLSize(width: texture.width / 8, height: texture.height / 8, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        profile = frame.sky
        elevation = frame.sun.y
        intensity = frame.illumination.x
        projectedSun = nil
    }

    func projectSkylight(_ uniforms: FrameUniforms, library: MTLLibrary, in command: MTLCommandBuffer) throws {
        let direction = V3(uniforms.sun.x, uniforms.sun.y, uniforms.sun.z)
        guard uniforms.environment.w == 0, projectedSun != direction else { return }
        if projection == nil {
            guard let function = library.makeFunction(name: "projectSkylight") else {
                throw RenderError.shader("projectSkylight")
            }
            guard let buffer = library.device.makeBuffer(length: 9 * MemoryLayout<V4>.stride, options: .storageModePrivate)
            else { throw RenderError.allocation("Sky harmonics") }
            projection = try library.device.makeComputePipelineState(function: function)
            skylight = buffer
        }
        guard let projection, let skylight, let encoder = command.makeComputeCommandEncoder() else {
            throw RenderError.allocation("Sky harmonics")
        }
        var frame = uniforms
        encoder.label = "Upper hemisphere SH"
        encoder.setComputePipelineState(projection)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.setBuffer(skylight, offset: 0, index: 1)
        encoder.dispatchThreadgroups(
            MTLSize(width: 9, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: projection.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        projectedSun = direction
    }
}
