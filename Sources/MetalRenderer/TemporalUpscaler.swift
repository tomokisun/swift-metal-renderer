import Foundation
import Metal
#if canImport(MetalFX)
    import MetalFX
#endif
import simd

public enum Past {
    case same
    case pose(Pose)
    case unknown

    public struct Pose {
        let vertices: MTLBuffer
        let transform: Instance

        public init(vertices: MTLBuffer, transform: Instance) {
            self.vertices = vertices
            self.transform = transform
        }
    }
}

public final class TemporalUpscaler {
    public static func isSupported(by device: MTLDevice) -> Bool {
        #if canImport(MetalFX)
            MTLFXTemporalScalerDescriptor.supportsDevice(device)
        #else
            false
        #endif
    }

    public let input: SIMD2<Int>
    public let output: SIMD2<Int>
    public private(set) var frameIndex = 0
    public var textureBias: Float
    var focused: MTLTexture?

    let motion, reactive, foremost: MTLTexture
    private let exposure, result: MTLTexture
    private let camera, movers, erratics, widening: MTLRenderPipelineState
    private var latest = matrix_identity_float4x4
    #if canImport(MetalFX)
        private let scaler: MTLFXTemporalScaler
    #endif

    fileprivate init(renderer: Renderer, input: SIMD2<Int>, output: SIMD2<Int>) throws {
        #if canImport(MetalFX)
            let device = renderer.device, library = renderer.pipelines.library
            guard Self.isSupported(by: device) else { throw RenderError.upscalingUnavailable }
            self.input = input
            self.output = output
            textureBias = log2(Float(input.y) / Float(output.y)) - 0.5
            let descriptor = MTLFXTemporalScalerDescriptor()
            descriptor.inputWidth = input.x
            descriptor.inputHeight = input.y
            descriptor.outputWidth = output.x
            descriptor.outputHeight = output.y
            descriptor.colorTextureFormat = .rgba16Float
            descriptor.depthTextureFormat = .depth32Float
            descriptor.motionTextureFormat = .rg16Float
            descriptor.outputTextureFormat = .rgba16Float
            descriptor.isReactiveMaskTextureEnabled = true
            descriptor.reactiveMaskTextureFormat = .r8Unorm
            descriptor.requiresSynchronousInitialization = true
            guard let scaler = descriptor.makeTemporalScaler(device: device) else {
                throw RenderError.upscalingUnavailable
            }
            self.scaler = scaler
            motion = try device.texture(
                "Backward motion", .rg16Float, input.x, input.y,
                usage: scaler.motionTextureUsage.union(.renderTarget))
            foremost = try device.texture(
                "Foremost motion", .rg16Float, input.x, input.y,
                usage: scaler.motionTextureUsage.union(.renderTarget))
            reactive = try device.texture(
                "Reactive mask", .r8Unorm, input.x, input.y,
                usage: scaler.reactiveMaskTextureUsage.union(.renderTarget))
            exposure = try device.texture("Exposure", .r16Float, 1, 1)
            result = try device.texture(
                "Upscaled HDR", .rgba16Float, output.x, output.y, usage: scaler.outputTextureUsage.union(.shaderRead))
            scaler.isDepthReversed = true
            scaler.motionVectorScaleX = 1
            scaler.motionVectorScaleY = 1
            func pipeline(
                _ vertex: String, _ fragment: String, colors: [MTLPixelFormat] = [.rg16Float, .r8Unorm]
            ) throws -> MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.label = fragment
                descriptor.vertexFunction = library.makeFunction(name: vertex)
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                for (index, color) in colors.enumerated() {
                    descriptor.colorAttachments[index].pixelFormat = color
                }
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            camera = try pipeline("fullscreen", "cameraMotionFragment")
            movers = try pipeline("moverVertex", "moverFragment")
            erratics = try pipeline("moverVertex", "erraticFragment")
            widening = try pipeline("fullscreen", "foremostMotionFragment", colors: [.rg16Float])
        #else
            throw RenderError.upscalingUnavailable
        #endif
    }

    public func reset() { frameIndex = 0 }

    var jitter: SIMD2<Float> {
        [Self.radicalInverse(frameIndex, 2), Self.radicalInverse(frameIndex, 3)] / SIMD2<Float>(input)
    }

    func upscale(
        _ color: MTLTexture, depth: MTLTexture, of models: [Model], camera view: Camera, frame: FrameUniforms,
        in command: MTLCommandBuffer
    ) throws -> MTLTexture {
        #if canImport(MetalFX)
            let now = view.viewProjection(aspectRatio: Float(input.x) / Float(input.y))
            let displacement = Displacement(
                before: frameIndex == 0 ? now : latest, jitter: jitter, size: SIMD2(input))
            try measureMotion(of: models, depth: depth, frame: frame, displacement: displacement, in: command)
            if ProcessInfo.processInfo.environment["PLAINMOTION"] == nil { try widen(depth: depth, in: command) }
            try expose(frame.atmosphere.y, in: command)
            scaler.colorTexture = color
            scaler.depthTexture = depth
            scaler.motionTexture = ProcessInfo.processInfo.environment["PLAINMOTION"] == nil ? foremost : motion
            scaler.reactiveMaskTexture = reactive
            scaler.exposureTexture = exposure
            scaler.outputTexture = result
            scaler.inputContentWidth = input.x
            scaler.inputContentHeight = input.y
            scaler.jitterOffsetX = displacement.jitter.x * displacement.size.x
            scaler.jitterOffsetY = displacement.jitter.y * displacement.size.y
            scaler.reset = frameIndex == 0
            scaler.encode(commandBuffer: command)
            latest = now
            frameIndex += 1
        #endif
        return result
    }

    private func measureMotion(
        of models: [Model], depth: MTLTexture, frame: FrameUniforms, displacement: Displacement,
        in command: MTLCommandBuffer
    ) throws {
        let pass = MTLRenderPassDescriptor()
        for (index, texture) in [motion, reactive].enumerated() {
            pass.colorAttachments[index].texture = texture
            pass.colorAttachments[index].loadAction = .dontCare
            pass.colorAttachments[index].storeAction = .store
        }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderError.allocation("Backward motion")
        }
        defer { encoder.endEncoding() }
        encoder.label = "Backward motion"
        var frame = frame, displacement = displacement
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.setVertexBytes(&displacement, length: MemoryLayout<Displacement>.stride, index: 4)
        encoder.setFragmentBytes(&displacement, length: MemoryLayout<Displacement>.stride, index: 1)
        encoder.setFragmentTexture(depth, index: 0)
        encoder.setRenderPipelineState(camera)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setFrontFacing(.counterClockwise)
        for model in models where model.isVisible {
            var draw = DrawUniforms(model), earlier = draw, vertices = model.vertices
            switch model.past {
            case .same: continue
            case .unknown: encoder.setRenderPipelineState(erratics)
            case let .pose(pose):
                guard frameIndex > 0, pose.vertices.length >= model.vertexCount * MemoryLayout<Vertex>.stride else {
                    continue
                }
                encoder.setRenderPipelineState(movers)
                earlier.transform = pose.transform
                vertices = pose.vertices
            }
            encoder.setCullMode(model.isDoubleSided ? .none : .back)
            encoder.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 1)
            encoder.setVertexBuffer(model.vertices, offset: 0, index: 2)
            encoder.setVertexBuffer(model.instances, offset: 0, index: 3)
            encoder.setVertexBuffer(vertices, offset: 0, index: 5)
            encoder.setVertexBytes(&earlier, length: MemoryLayout<DrawUniforms>.stride, index: 6)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: model.indexCount, indexType: .uint32, indexBuffer: model.indices,
                indexBufferOffset: 0, instanceCount: model.instanceCount)
        }
    }

    private func widen(depth: MTLTexture, in command: MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = foremost
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderError.allocation("Foremost motion")
        }
        encoder.label = "Foremost motion"
        encoder.setRenderPipelineState(widening)
        encoder.setFragmentTextures([depth, motion], range: 0..<2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func expose(_ gain: Float, in command: MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = exposure
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(gain), green: 0, blue: 0, alpha: 0)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderError.allocation("Exposure")
        }
        encoder.endEncoding()
    }

    private static func radicalInverse(_ frame: Int, _ base: Int) -> Float {
        var value: Float = 0, weight: Float = 1, rest = frame % 32 + 1
        while rest > 0 {
            weight /= Float(base)
            value += Float(rest % base) * weight
            rest /= base
        }
        return value - 0.5
    }
}

struct Displacement {
    var before: simd_float4x4
    var jitter: SIMD2<Float>
    var size: SIMD2<Float>
}

extension Renderer {
    public func makeTemporalUpscaler(from input: SIMD2<Int>, to output: SIMD2<Int>) throws -> TemporalUpscaler {
        guard input.min() > 0, output.x >= input.x, output.y >= input.y else { throw RenderError.invalidResource }
        return try TemporalUpscaler(renderer: self, input: input, output: output)
    }

    @discardableResult
    public func render(
        _ scene: Scene, camera: Camera, time: Float, to texture: MTLTexture, through upscaler: TemporalUpscaler
    ) throws -> MTLCommandBuffer {
        let command = try encode(scene, camera: camera, time: time, to: texture, through: upscaler)
        command.commit()
        return command
    }
}

extension FrameUniforms {
    mutating func shift(by jitter: SIMD2<Float>) {
        let shift = SIMD2(2, -2) * jitter
        viewProjection = viewProjection.shifted(by: shift)
        let turn = shift.x * right + shift.y * up
        forward -= V4(turn.x, turn.y, turn.z, 0)
    }
}

extension simd_float4x4 {
    fileprivate func shifted(by shift: SIMD2<Float>) -> Self {
        var result = self
        for column in 0..<4 {
            result[column].x += shift.x * self[column].w
            result[column].y += shift.y * self[column].w
        }
        return result
    }
}
