import Metal
import simd

struct DefocusUniforms {
    let inverseDistance, pixelsPerInverseMeter, largestRadius: Float
    let taps: UInt32
    let tapsPerArea: Float

    init(_ focus: Focus, camera: Camera, height: Int, quality: RenderQuality, isSized: Bool) {
        tapsPerArea = isSized ? 4 : 0
        inverseDistance = 1 / focus.distance
        pixelsPerInverseMeter = focus.apertureRadius * Float(height) / (2 * camera.verticalSlope)
        largestRadius = Float(height) * 0.018
        taps =
            switch quality {
            case .fast: 18
            case .balanced: 30
            case .high: 54
            }
    }
}

final class LensDefocus {
    private static let tile = 16

    private struct Plates {
        let source, tiles, blurred: MTLTexture

        init(device: MTLDevice, width: Int, height: Int) throws {
            source = try device.texture("Defocus source", .rgba16Float, width, height)
            tiles = try device.texture(
                "Near defocus", .r16Float, (width + tile - 1) / tile, (height + tile - 1) / tile,
                usage: [.shaderRead, .shaderWrite])
            blurred = try device.texture("Defocused image", .rgba16Float, width, height)
        }
    }

    private let library: MTLLibrary
    private var plates: Plates?
    private var measuring: MTLComputePipelineState?

    init(library: MTLLibrary) { self.library = library }

    func blur(
        _ hdr: MTLTexture, depth: MTLTexture, through lens: inout DefocusUniforms, pipelines: Pipelines,
        inHalfPrecision isHalf: Bool, in command: MTLCommandBuffer,
        pass: (String, MTLRenderPipelineState, MTLTexture) throws -> MTLRenderCommandEncoder
    ) throws -> MTLTexture {
        let width = max(1, (hdr.width + 1) / 2), height = max(1, (hdr.height + 1) / 2)
        if plates?.source.width != width || plates?.source.height != height {
            plates = try Plates(device: library.device, width: width, height: height)
        }
        let plates = plates!, measuring = try measuring ?? measuringPipeline()
        func fill(_ name: String, _ fragment: String, _ target: MTLTexture, from inputs: [MTLTexture]) throws {
            let pipeline = try pipelines.specialized.pipeline(
                "fullscreen", fragment, .defocus, colors: [.rgba16Float])
            let encoder = try pass(name, pipeline, target)
            encoder.setFragmentBytes(&lens, length: MemoryLayout<DefocusUniforms>.stride, index: 1)
            encoder.setFragmentTextures(inputs, range: 0..<inputs.count)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        try fill(
            "Defocus source", isHalf ? "halfDefocusSourceFragment" : "defocusSourceFragment", plates.source,
            from: [hdr, depth])
        guard let encoder = command.makeComputeCommandEncoder() else {
            throw RenderError.allocation("Near defocus")
        }
        encoder.label = "Near defocus"
        encoder.setComputePipelineState(measuring)
        encoder.setTextures([plates.source, plates.tiles], range: 0..<2)
        encoder.dispatchThreads(
            MTLSize(width: plates.tiles.width, height: plates.tiles.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        try fill(
            "Defocus", isHalf ? "halfDefocusFragment" : "defocusFragment", plates.blurred,
            from: [plates.source, plates.tiles])
        return plates.blurred
    }

    private func measuringPipeline() throws -> MTLComputePipelineState {
        guard let function = library.makeFunction(name: "measureNearDefocus") else {
            throw RenderError.shader("measureNearDefocus")
        }
        let state = try library.device.makeComputePipelineState(function: function)
        measuring = state
        return state
    }
}
