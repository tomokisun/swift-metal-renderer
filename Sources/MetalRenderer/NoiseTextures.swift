import Metal
import Synchronization

/// Seamless maps are generated once and reused by all scenes on this renderer.
final class NoiseTextures: @unchecked Sendable {
    private struct Holder {
        weak var textures: NoiseTextures?
    }

    private static let shelf = Mutex<[UInt64: Holder]>([:])

    let map, volume, slopes: any MTLTexture

    static func shared(bakingOn queue: MTLCommandQueue, with pipelines: Pipelines) throws -> NoiseTextures {
        let device = queue.device
        return try shelf.withLock { shelf in
            if let ready = shelf[device.registryID]?.textures, ready.map.device === device { return ready }
            let baked = try NoiseTextures(queue: queue, pipelines: pipelines)
            shelf[device.registryID] = Holder(textures: baked)
            return baked
        }
    }

    private init(queue: MTLCommandQueue, pipelines: Pipelines) throws {
        func make(_ size: Int, volume: Bool) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm,
                width: size, height: size, mipmapped: true)
            if volume {
                desc.textureType = .type3D
                desc.depth = size
            }
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite]
            guard let texture = queue.device.makeTexture(descriptor: desc) else {
                throw RenderError.allocation("Noise")
            }
            texture.label = volume ? "Billows" : "Surface detail"
            return texture
        }
        map = try make(1024, volume: false)
        slopes = try make(1024, volume: false)
        slopes.label = "Surface gradients"
        volume = try make(128, volume: true)
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw RenderError.allocation("Noise kernels")
        }
        command.label = "Bake procedural textures"
        for (texture, pipeline) in [(map, pipelines.noise2D), (volume, pipelines.noise3D)] {
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(texture, index: 0)
            let group = MTLSize(width: 8, height: 8, depth: texture.depth == 1 ? 1 : 4)
            let grid = MTLSize(width: texture.width, height: texture.height, depth: texture.depth)
            encoder.dispatchThreadgroups(
                MTLSize(
                    width: grid.width / group.width, height: grid.height / group.height,
                    depth: grid.depth / group.depth), threadsPerThreadgroup: group)
        }
        encoder.setComputePipelineState(pipelines.gradients)
        encoder.setTexture(map, index: 0)
        encoder.setTexture(slopes, index: 1)
        encoder.dispatchThreadgroups(
            MTLSize(width: map.width / 8, height: map.height / 8, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else { throw RenderError.allocation("Mipmaps") }
        blit.generateMipmaps(for: map)
        blit.generateMipmaps(for: volume)
        blit.generateMipmaps(for: slopes)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw RenderError.execution(error.localizedDescription) }
    }
}
