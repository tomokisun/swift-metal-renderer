import Metal
import simd

/// Camera-local sunlight deposition on three horizontal receiver planes.
/// The same atlas is shared by deferred shading and path tracing. A static
/// camera, sun and wave field require just one bake for the whole exposure.
final class WaterLight {
    private struct Key: Equatable {
        let time: Float
        let tile: SIMD2<Float>
        let sun: SIMD4<Float>
        let waves: Float
        let quality: RenderQuality
    }
    private var cached: Key?
    private var energy: MTLBuffer?
    private var atlas: MTLTexture?

    func texture(frame: FrameUniforms, renderer: Renderer, command: MTLCommandBuffer) throws -> MTLTexture {
        let map = renderer.noise.map
        guard frame.water.w > 0, frame.water.y > 0, frame.sun.y > 0,
            abs(frame.camera.y - frame.water.x) < 90
        else { return map }
        let tile =
            SIMD2(frame.camera.x, frame.camera.z)
            + SIMD2(frame.forward.x, frame.forward.z) * min(abs(frame.camera.y - frame.water.x), 3.8)
        let next = Key(
            time: frame.camera.w, tile: tile, sun: [frame.sun.x, frame.sun.y, frame.sun.z, frame.illumination.y],
            waves: frame.water.y, quality: renderer.quality)
        if next == cached, let atlas { return atlas }

        let size: Int, strata: Int
        switch renderer.quality {
        case .fast: (size, strata) = (256, 2)
        case .balanced: (size, strata) = (480, 3)
        case .high: (size, strata) = (768, 4)
        }
        if atlas?.width != size || energy == nil {
            let bytes = size * size * 3 * MemoryLayout<UInt32>.stride
            energy = renderer.device.makeBuffer(length: bytes, options: .storageModePrivate)
            energy?.label = "Water flux"
            atlas = try renderer.device.texture(
                "Refracted sunlight", .rgba16Float,
                size, size, usage: [.shaderRead, .shaderWrite])
        }
        guard let energy, let atlas, let clear = command.makeBlitCommandEncoder() else {
            throw RenderError.allocation("Water illumination")
        }
        clear.fill(buffer: energy, range: 0..<energy.length, value: 0)
        clear.endEncoding()
        var input = frame
        var dimensions = SIMD2<UInt32>(UInt32(size), UInt32(strata))
        for phase in 0...1 {
            guard let encoder = command.makeComputeCommandEncoder() else {
                throw RenderError.allocation("Water illumination pass")
            }
            let state = phase == 0 ? renderer.pipelines.scatterSun : renderer.pipelines.resolveSun
            let width = phase == 0 ? size * strata : size
            encoder.label = phase == 0 ? "Refract sunlight" : "Normalize flux"
            encoder.setComputePipelineState(state)
            encoder.setBuffer(energy, offset: 0, index: 0)
            encoder.setBytes(&dimensions, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            if phase == 0 { encoder.setBytes(&input, length: MemoryLayout<FrameUniforms>.stride, index: 2) }
            encoder.setTexture(phase == 0 ? map : atlas, index: 0)
            let w = state.threadExecutionWidth
            encoder.dispatchThreads(
                MTLSize(width: width, height: width, depth: 1),
                threadsPerThreadgroup: MTLSize(
                    width: w, height: min(8, state.maxTotalThreadsPerThreadgroup / w), depth: 1))
            encoder.endEncoding()
        }
        cached = next
        return atlas
    }
}
