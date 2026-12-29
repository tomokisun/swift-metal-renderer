import Foundation
import simd
import Metal

/// Relative pitcher motion on a circular drink surface. The renderer generates
/// mixture data on the GPU and never loads a source image for this material.
public struct Pour: Sendable {
    public var oscillations: Float
    public var width: Float
    public var rate: Float
    public var blend: Float
    public init(oscillations: Float = 6.33, width: Float = 0.377, rate: Float = 0.026, blend: Float = 0.51) {
        self.oscillations = oscillations
        self.width = width
        self.rate = rate
        self.blend = blend
    }
}

extension Engine {
    /// Precompute the surface mixture once. RGB reflectance and bubble normals
    /// are evaluated separately at each actual ray hit by the material shader.
    func mixFoam(needed: Bool, pattern: Pour) throws -> MTLTexture {
        let side = needed ? 1024 : 1
        let layout = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float, width: side, height: side, mipmapped: needed)
        layout.usage = [.shaderRead, .shaderWrite]
        layout.storageMode = .private
        guard let surface = device.makeTexture(descriptor: layout) else {
            throw ArgentError.resource("Milk concentration")
        }
        if !needed { return surface }
        surface.label = "Procedural foam distribution"
        var drops = [Quad]()
        let steps = 566
        for i in (0..<steps).reversed() {
            let t = Float(i) / Float(steps)
            let theta = t * (Float.pi * 2 * pattern.oscillations) + 0.146 * sin(t * 24)
            let fade = min(1, max(0, (t - 0.87) * 9))
            let side = sin(theta)
            let intensity = min(1, max(0, (abs(side) - pattern.blend) / (0.95 - pattern.blend)))
            let white =
                (intensity * intensity * (3 - 2 * intensity) * (1 - fade) + fade)
                * (0.88 + 0.13 * sin(theta * 0.26))
            let radius: Float = pattern.rate * (1 - 0.28 * t) * (1 + 0.48 * fade + 0.12 * sin(theta * 0.43))
            let x: Float = pattern.width * side * (1 - 0.69 * t) * (1 - fade) + 0.012 * sin(11 * t)
            let y: Float = -0.279 + 0.8 * t + 0.026 * sin(theta * 0.89)
            drops.append([x, y, radius * radius, white])
        }
        let input = try upload(drops, "Sequential pour")
        guard let command = queue.makeCommandBuffer(), let compute = command.makeComputeCommandEncoder() else {
            throw ArgentError.resource("Pour")
        }
        var count = UInt32(drops.count)
        compute.setComputePipelineState(pour)
        compute.setTexture(surface, index: 0)
        compute.setBuffer(input, offset: 0, index: 0)
        compute.setBytes(&count, length: 4, index: 1)
        compute.dispatchThreads(
            MTLSize(width: side, height: side, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        compute.endEncoding()
        guard let mip = command.makeBlitCommandEncoder() else { throw ArgentError.resource("Foam scale") }
        mip.generateMipmaps(for: surface)
        mip.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw ArgentError.gpu(error.localizedDescription) }
        return surface
    }
}
