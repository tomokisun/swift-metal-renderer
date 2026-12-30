import CoreGraphics
import Foundation
import Metal
#if canImport(MetalFX)
    import MetalFX
#endif
import QuartzCore
import simd

extension Renderer {
    /// Whether the device supports ray tracing with MetalFX temporal reconstruction.
    public var supportsLiveTracing: Bool {
        #if canImport(MetalFX)
            supportsPathTracing && MTLFXTemporalDenoisedScalerDescriptor.supportsDevice(device)
        #else
            false
        #endif
    }

    /// Prepares an animated path tracer for a fixed set of meshes.
    ///
    /// The input resolution is scaled along each axis. The output matches the drawable.
    public func makeLiveTracer(
        _ scene: Scene, camera: Camera, width: Int, height: Int,
        scale: Float = 0.6, maxDepth: Int = 4
    ) throws -> LiveTracer {
        guard supportsLiveTracing else { throw RenderError.rayTracingUnavailable }
        guard camera.isTraceable, (0.5...1).contains(scale), (1...16).contains(maxDepth),
            (64...8192).contains(width), (64...8192).contains(height),
            width * height <= 16_777_216
        else { throw RenderError.invalidTrace }
        try validate(scene)
        let states = try tracePipelines ?? TracePipelines(pipelines.library)
        tracePipelines = states
        _ = try states.integrator(features: TracePipelines.features(scene))
        return try LiveTracer(
            renderer: self, scene: scene, camera: camera, width: width, height: height,
            scale: scale, maxDepth: maxDepth, pipelines: states)
    }
}

/// A one-path-per-input-pixel renderer with moving geometry and camera reprojection.
public final class LiveTracer {
    /// The output width in pixels.
    public let width: Int
    /// The output height in pixels.
    public let height: Int
    /// The number of submitted frames since the last camera cut.
    public private(set) var frameIndex = 0

    private let film: PathTracer
    #if canImport(MetalFX)
        private let scaler: MTLFXTemporalDenoisedScaler
    #endif
    private let inputs: [MTLTexture]
    private let output: MTLTexture
    private var previousView = matrix_identity_float4x4
    private var lastFrame: MTLCommandBuffer?
    private var submittedModels: [DrawUniforms]?
    private var needsMotionReset = false

    fileprivate init(
        renderer: Renderer, scene: Scene, camera: Camera, width: Int, height: Int,
        scale: Float, maxDepth: Int, pipelines: TracePipelines
    ) throws {
        #if canImport(MetalFX)
            self.width = width
            self.height = height
            let w = Int((Float(width) * scale).rounded(.up)), h = Int((Float(height) * scale).rounded(.up))
            let device = renderer.device
            let desc = MTLFXTemporalDenoisedScalerDescriptor()
            desc.inputWidth = w
            desc.inputHeight = h
            desc.outputWidth = width
            desc.outputHeight = height
            desc.colorTextureFormat = .rgba16Float
            desc.motionTextureFormat = .rg16Float
            desc.depthTextureFormat = .r32Float
            desc.normalTextureFormat = .rgba16Float
            desc.diffuseAlbedoTextureFormat = .rgba16Float
            desc.specularAlbedoTextureFormat = .rgba16Float
            desc.roughnessTextureFormat = .r16Float
            desc.outputTextureFormat = .rgba16Float
            desc.isAutoExposureEnabled = true
            desc.isReactiveMaskTextureEnabled = true
            desc.reactiveMaskTextureFormat = .r8Unorm
            desc.requiresSynchronousInitialization = false
            guard let scaler = desc.makeTemporalDenoisedScaler(device: device) else {
                throw RenderError.rayTracingUnavailable
            }
            func input(_ name: String, _ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> MTLTexture {
                try device.texture(name, format, w, h, usage: usage.union([.shaderWrite, .shaderRead]))
            }
            let color = try input("Radiance", .rgba16Float, scaler.colorTextureUsage)
            let depth = try input("Reversed depth", .r32Float, scaler.depthTextureUsage)
            let motion = try input("Backward motion", .rg16Float, scaler.motionTextureUsage)
            let diffuse = try input("Diffuse reflectance", .rgba16Float, scaler.diffuseAlbedoTextureUsage)
            let specular = try input("Specular reflectance", .rgba16Float, scaler.specularAlbedoTextureUsage)
            let normal = try input("World normal", .rgba16Float, scaler.normalTextureUsage)
            let roughness = try input("Roughness", .r16Float, scaler.roughnessTextureUsage)
            let reactive = try input("Reactive mask", .r8Unorm, scaler.reactiveMaskTextureUsage)
            inputs = [color, depth, motion, diffuse, specular, normal, roughness, reactive]
            output = try device.texture(
                "Temporal reconstruction", .rgba16Float, width, height,
                usage: scaler.outputTextureUsage.union(.shaderRead))
            scaler.colorTexture = color
            scaler.depthTexture = depth
            scaler.motionTexture = motion
            scaler.diffuseAlbedoTexture = diffuse
            scaler.specularAlbedoTexture = specular
            scaler.normalTexture = normal
            scaler.roughnessTexture = roughness
            scaler.reactiveMaskTexture = reactive
            scaler.outputTexture = output
            scaler.isDepthReversed = true
            scaler.motionVectorScaleX = 1
            scaler.motionVectorScaleY = 1
            self.scaler = scaler
            film = try PathTracer(
                renderer: renderer, scene: scene, camera: camera, time: 0, width: w, height: h,
                settings: TraceSettings(maxDepth: maxDepth, radianceLimit: 16),
                pipelines: pipelines, live: true)
        #else
            throw RenderError.rayTracingUnavailable
        #endif
    }

    /// Invalidates temporal history after a camera cut, a seek or a lighting discontinuity.
    public func resetHistory() { frameIndex = 0 }

    /// Renders and presents an animated scene. Keep mesh, instance and material identities fixed.
    @discardableResult
    public func draw(
        _ scene: Scene, camera: Camera, time: Float, to drawable: CAMetalDrawable,
        completion: MTLCommandBufferHandler? = nil
    ) throws -> MTLCommandBuffer {
        let command = try encode(scene, camera: camera, time: time, to: drawable.texture)
        command.present(drawable)
        if let completion { command.addCompletedHandler(completion) }
        submit(command)
        return command
    }

    /// Submits a frame to a BGRA8 sRGB texture for movie rendering or testing.
    @discardableResult
    public func render(_ scene: Scene, camera: Camera, time: Float, to texture: MTLTexture) throws
        -> MTLCommandBuffer
    {
        let command = try encode(scene, camera: camera, time: time, to: texture)
        submit(command)
        return command
    }

    /// Copies the last reconstructed frame without advancing time or adding a sample.
    public func snapshot() throws -> CGImage {
        guard let lastFrame else { throw RenderError.invalidTrace }
        lastFrame.waitUntilCompleted()
        if let error = lastFrame.error { throw RenderError.execution(error.localizedDescription) }
        let target = try film.renderer.device.texture(
            "Temporal still", .bgra8Unorm_srgb, width, height,
            usage: .renderTarget, storage: .shared)
        let command = try film.commandBuffer()
        try film.present(command, input: output, to: target)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw RenderError.execution(error.localizedDescription) }
        return try target.sRGBImage()
    }

    private func submit(_ command: MTLCommandBuffer) {
        command.commit()
        lastFrame = command
        previousView = film.frame.viewProjection
        frameIndex += 1
    }

    private func encode(_ scene: Scene, camera: Camera, time: Float, to target: MTLTexture) throws
        -> MTLCommandBuffer
    {
        guard camera.isTraceable, time.isFinite, target.device === film.renderer.device,
            target.pixelFormat == .bgra8Unorm_srgb,
            target.width == width && target.height == height,
            target.textureType == .type2D, target.sampleCount == 1,
            target.usage == .unknown || target.usage.contains(.renderTarget)
        else { throw RenderError.invalidResource }
        try film.validateAnimation(scene)
        let command = try film.commandBuffer()
        command.label = "Live path tracing"
        let jitter = Self.jitter(frameIndex)
        film.frame = FrameUniforms(
            scene: scene, camera: camera, time: time, width: film.width, height: film.height,
            mode: .shaded, quality: .fast)
        film.exposure = scene.exposure
        film.uniforms.counts.w = 1
        film.uniforms.jitter = V4(jitter.x, jitter.y, 0, 0)
        film.uniforms.previousViewProjection = frameIndex == 0 ? film.frame.viewProjection : previousView
        if !scene.lights.isEmpty || !scene.areaLights.isEmpty {
            film.lights = try PathTracer.lightBuffer(scene, device: film.renderer.device)
        }
        let models = scene.models.map(DrawUniforms.init)
        // Immutable instance buffers depend only on their draw constants and,
        // for vegetation, the wind clock. Camera motion does not alter the TLAS.
        let refit = submittedModels != models || scene.models.contains { $0.material.surface == .grass }
        if refit {
            try film.updateTransforms(command, scene: scene)
        } else if needsMotionReset && !models.isEmpty {
            // Advance history once when an object stops. Otherwise its last
            // nonzero motion vector would be reused on every subsequent frame.
            let current = film.geometry.transforms
            guard let prior = film.geometry.previous, let copy = command.makeBlitCommandEncoder() else {
                throw RenderError.allocation("Motion history")
            }
            copy.copy(from: current, sourceOffset: 0, to: prior, destinationOffset: 0, size: current.length)
            copy.endEncoding()
        }
        try film.trace(command, index: frameIndex, layer: scene.clouds, features: TracePipelines.features(scene))
        try film.compute(film.pipelines.temporalInputs, command: command, name: "Motion and guide textures") {
            encoder in
            encoder.setBuffer(film.estimates, offset: 0, index: 0)
            encoder.setBuffer(film.guides, offset: 0, index: 1)
            encoder.setBytes(&film.frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
            for (i, texture) in inputs.enumerated() { encoder.setTexture(texture, index: i) }
        }
        #if canImport(MetalFX)
            scaler.worldToViewMatrix = camera.viewMatrix
            scaler.viewToClipMatrix = camera.projectionMatrix(aspectRatio: Float(film.width) / Float(film.height))
            scaler.jitterOffsetX = -jitter.x
            scaler.jitterOffsetY = -jitter.y
            scaler.shouldResetHistory = frameIndex == 0
            scaler.encode(commandBuffer: command)
        #endif
        try film.present(command, input: output, to: target)
        submittedModels = models
        needsMotionReset = refit
        return command
    }

    private static func jitter(_ frame: Int) -> SIMD2<Float> {
        func radicalInverse(_ base: Int) -> Float {
            var value: Float = 0, weight: Float = 1
            var k = frame % 32 + 1
            while k > 0 {
                weight /= Float(base)
                value += Float(k % base) * weight
                k /= base
            }
            return value - 0.5
        }
        return [radicalInverse(2), radicalInverse(3)]
    }
}
